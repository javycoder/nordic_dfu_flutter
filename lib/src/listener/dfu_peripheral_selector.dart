import '../model/dfu_custom_uuids.dart';
import '../protocol/dfu_uuids.dart';
import '../transport/dfu_ble_transport.dart';

/// Context supplied to a [DfuPeripheralSelector] while scanning for a
/// peripheral that has rebooted into DFU bootloader mode.
class DfuPeripheralSelectionContext {
  /// Creates a [DfuPeripheralSelectionContext].
  const DfuPeripheralSelectionContext({
    required this.originalDeviceId,
    required this.uuids,
    this.originalDeviceName,
    this.alternativeAdvertisingName,
    this.rssiThreshold = -65,
  });

  /// Identifier/address of the peripheral prior to entering bootloader mode.
  final String originalDeviceId;

  /// Optional advertised name of the peripheral prior to entering bootloader mode.
  final String? originalDeviceName;

  /// Temporary advertising name requested via Secure Buttonless DFU (`0x02`).
  final String? alternativeAdvertisingName;

  /// Active DFU service and characteristic UUID configuration.
  final DfuUuidConfiguration uuids;

  /// Minimum RSSI (in dBm) required for heuristic DFU UUID / `DfuTarg` matching.
  final int rssiThreshold;
}

/// Strategy interface for selecting the target peripheral in DFU bootloader mode.
abstract class DfuPeripheralSelector {
  /// Returns service UUIDs to filter BLE scanning, or `null` to scan all
  /// nearby peripherals.
  List<String>? filterByServiceUuids(DfuPeripheralSelectionContext context);

  /// Returns `true` if [scanResult] is a valid bootloader candidate.
  bool select(
    DfuScanResult scanResult,
    DfuPeripheralSelectionContext context,
  );

  /// Returns `true` if [scanResult] is an exact identity match that can be
  /// connected immediately without waiting for the full selection window.
  bool isImmediateMatch(
    DfuScanResult scanResult,
    DfuPeripheralSelectionContext context,
  );

  /// Picks the best bootloader peripheral from collected [candidates].
  DfuScanResult? chooseBest(
    List<DfuScanResult> candidates,
    DfuPeripheralSelectionContext context,
  );
}

/// Default tiered peripheral selector for cross-platform DFU bootloader
/// reconnection (Android, iOS, HarmonyOS, and desktop).
///
/// Matching priority (highest to lowest):
/// 1. Exact match on the Secure DFU alternative advertising name.
/// 2. Exact match on physical MAC+1 (when [DfuPeripheralSelectionContext.originalDeviceId]
///    is a 6-byte MAC address) or identical device ID.
/// 3. Advertised Legacy/Secure DFU service UUID or `DfuTarg` name prefix with
///    `rssi >= rssiThreshold`, selecting the strongest signal among matches.
class DefaultDfuPeripheralSelector implements DfuPeripheralSelector {
  /// Creates a [DefaultDfuPeripheralSelector].
  const DefaultDfuPeripheralSelector();

  @override
  List<String>? filterByServiceUuids(DfuPeripheralSelectionContext context) {
    // Returning null avoids platform-specific empty-filter quirks and ensures
    // peripherals advertising only by name (e.g., DfuTarg) are still found.
    return null;
  }

  @override
  bool select(
    DfuScanResult scanResult,
    DfuPeripheralSelectionContext context,
  ) {
    return _scoreCandidate(scanResult, context) > 0;
  }

  @override
  bool isImmediateMatch(
    DfuScanResult scanResult,
    DfuPeripheralSelectionContext context,
  ) {
    final int score = _scoreCandidate(scanResult, context);
    // Tier 1 (alt name) and Tier 2a (MAC+1) are definitive bootloader matches.
    if (score >= 210) {
      return true;
    }
    // Tier 2b (same deviceId) is immediate only when no alternative name was set.
    if (score >= 200 &&
        (context.alternativeAdvertisingName == null ||
            context.alternativeAdvertisingName!.isEmpty)) {
      return true;
    }
    return false;
  }

  @override
  DfuScanResult? chooseBest(
    List<DfuScanResult> candidates,
    DfuPeripheralSelectionContext context,
  ) {
    DfuScanResult? best;
    int bestScore = 0;

    for (final DfuScanResult candidate in candidates) {
      final int score = _scoreCandidate(candidate, context);
      if (score <= 0) {
        continue;
      }
      if (best == null ||
          score > bestScore ||
          (score == bestScore && candidate.rssi > best.rssi)) {
        best = candidate;
        bestScore = score;
      }
    }

    return best;
  }

  /// Computes a tiered priority score; returns `0` if [scanResult] does not match.
  int _scoreCandidate(
    DfuScanResult scanResult,
    DfuPeripheralSelectionContext context,
  ) {
    final String? altName = context.alternativeAdvertisingName;
    final String candidateName = (scanResult.name ?? '').trim();

    // Tier 1: Exact Secure DFU temporary advertising name match.
    if (altName != null && altName.isNotEmpty && candidateName == altName) {
      return 300;
    }

    // Tier 2a: Nordic Legacy/Secure bootloader increments the LSB of the
    // 6-byte Bluetooth MAC address by 1 (wrapping 0xFF -> 0x00).
    final String? incrementedMac =
        incrementMacAddress(context.originalDeviceId);
    if (incrementedMac != null &&
        normalizeMacAddress(scanResult.deviceId) == incrementedMac) {
      return 210;
    }

    // Tier 2b: Same device identifier (iOS CBPeripheral UUID or bonded Secure DFU).
    if (scanResult.deviceId.trim().toLowerCase() ==
        context.originalDeviceId.trim().toLowerCase()) {
      return 200;
    }

    // Tier 3: DFU service UUID or DfuTarg prefix filtered by RSSI threshold.
    final bool hasDfuUuid = _advertisesDfuService(scanResult, context.uuids);
    final bool hasDfuTargName =
        candidateName.toLowerCase().startsWith('dfutarg');

    if ((hasDfuUuid || hasDfuTargName) &&
        scanResult.rssi >= context.rssiThreshold) {
      // Slightly prefer advertisements that carry both a DFU service UUID and
      // a DfuTarg name, then break ties by strongest RSSI.
      int score = 100;
      if (hasDfuUuid && hasDfuTargName) {
        score = 120;
      } else if (hasDfuUuid) {
        score = 110;
      }
      return score;
    }

    return 0;
  }

  bool _advertisesDfuService(
    DfuScanResult scanResult,
    DfuUuidConfiguration uuids,
  ) {
    for (final String advertisedUuid in scanResult.serviceUuids) {
      if (DfuUuids.matches(advertisedUuid, uuids.legacyServiceUuid) ||
          DfuUuids.matches(advertisedUuid, uuids.secureServiceUuid) ||
          DfuUuids.matches(advertisedUuid, uuids.buttonlessServiceUuid)) {
        return true;
      }
    }
    return false;
  }

  /// Normalizes a 6-byte MAC address (`AA:BB:CC:DD:EE:FF` or `AA-BB-...`) to
  /// uppercase colon-separated form, or returns `null` if [input] is not a MAC.
  static String? normalizeMacAddress(String input) {
    final String cleaned = input.trim().toUpperCase().replaceAll('-', ':');
    final List<String> parts = cleaned.split(':');
    if (parts.length != 6) {
      return null;
    }
    for (final String part in parts) {
      if (part.length != 2) {
        return null;
      }
      final int? parsed = int.tryParse(part, radix: 16);
      if (parsed == null) {
        return null;
      }
    }
    return parts.join(':');
  }

  /// Computes the MAC+1 address used by Nordic DFU bootloaders, or returns
  /// `null` if [macAddress] is not a valid 6-byte MAC address.
  static String? incrementMacAddress(String macAddress) {
    final String? normalized = normalizeMacAddress(macAddress);
    if (normalized == null) {
      return null;
    }
    final List<String> parts = normalized.split(':');
    final int lastByte = int.parse(parts[5], radix: 16);
    final int nextByte = (lastByte + 1) & 0xFF;
    parts[5] = nextByte.toRadixString(16).toUpperCase().padLeft(2, '0');
    return parts.join(':');
  }
}
