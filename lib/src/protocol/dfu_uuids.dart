import '../transport/dfu_ble_transport.dart';

/// Standard Nordic Semiconductor BLE DFU GATT service and characteristic UUIDs,
/// together with case-insensitive 16-bit / 128-bit matching helpers.
class DfuUuids {
  DfuUuids._();

  /// Bluetooth SIG 128-bit base suffix (`0000xxxx-0000-1000-8000-00805f9b34fb`).
  static const String _sigBaseSuffix = '-0000-1000-8000-00805f9b34fb';

  /// Nordic Legacy DFU 128-bit base suffix (`0000xxxx-1212-efde-1523-785feabcd123`).
  static const String _nordicLegacyBaseSuffix = '-1212-efde-1523-785feabcd123';

  /// Legacy DFU Service UUID (`0x1530`).
  static const String legacyDfuService = '00001530-1212-EFDE-1523-785FEABCD123';

  /// Legacy DFU Control Point Characteristic UUID (`0x1531`).
  static const String legacyDfuControlPoint =
      '00001531-1212-EFDE-1523-785FEABCD123';

  /// Legacy DFU Packet Characteristic UUID (`0x1532`).
  static const String legacyDfuPacket = '00001532-1212-EFDE-1523-785FEABCD123';

  /// Legacy DFU Version Characteristic UUID (`0x1534`).
  static const String legacyDfuVersion = '00001534-1212-EFDE-1523-785FEABCD123';

  /// Secure DFU Service UUID (`0xFE59`).
  static const String secureDfuService = '0000FE59-0000-1000-8000-00805F9B34FB';

  /// Secure DFU Control Point Characteristic UUID (`8EC90001-...`).
  static const String secureDfuControlPoint =
      '8EC90001-F315-4F60-9FB8-838830DAEA50';

  /// Secure DFU Packet Characteristic UUID (`8EC90002-...`).
  static const String secureDfuPacket = '8EC90002-F315-4F60-9FB8-838830DAEA50';

  /// Buttonless Secure DFU Characteristic UUID without bonds (`8EC90003-...`).
  static const String buttonlessDfuWithoutBonds =
      '8EC90003-F315-4F60-9FB8-838830DAEA50';

  /// Buttonless Secure DFU Characteristic UUID with bonds (`8EC90004-...`).
  static const String buttonlessDfuWithBonds =
      '8EC90004-F315-4F60-9FB8-838830DAEA50';

  /// Experimental nRF5 SDK 12 Buttonless DFU Service UUID (`8E400001-...`).
  static const String experimentalButtonlessDfuService =
      '8E400001-F315-4F60-9FB8-838830DAEA50';

  /// Experimental nRF5 SDK 12 Buttonless DFU Characteristic UUID (`8E400001-...`).
  static const String experimentalButtonlessDfuCharacteristic =
      '8E400001-F315-4F60-9FB8-838830DAEA50';

  /// Normalizes a UUID string by trimming whitespace, stripping an optional
  /// `0x` prefix, and lowercasing.
  static String normalize(String uuid) {
    String cleaned = uuid.trim().toLowerCase();
    if (cleaned.startsWith('0x')) {
      cleaned = cleaned.substring(2);
    }
    return cleaned;
  }

  /// Returns `true` if two BLE UUID strings refer to the same UUID.
  ///
  /// Handles case differences, optional `0x` prefixes, 16-bit Bluetooth SIG
  /// shorthand (`FE59` vs `0000fe59-0000-1000-8000-00805f9b34fb`), and Nordic
  /// Legacy DFU 16-bit shorthand (`1530` vs `00001530-1212-efde-1523-785feabcd123`).
  static bool matches(String a, String b) {
    final String left = normalize(a);
    final String right = normalize(b);
    if (left.isEmpty || right.isEmpty) {
      return false;
    }
    if (left == right) {
      return true;
    }
    if (_isShort16BitHex(left) && right.length == 36) {
      return _matchesShortAgainstFull(left, right);
    }
    if (_isShort16BitHex(right) && left.length == 36) {
      return _matchesShortAgainstFull(right, left);
    }
    return false;
  }

  /// Finds the first GATT service in [services] whose UUID matches [targetUuid].
  static DfuGattService? findService(
    List<DfuGattService> services,
    String targetUuid,
  ) {
    for (final DfuGattService service in services) {
      if (matches(service.uuid, targetUuid)) {
        return service;
      }
    }
    return null;
  }

  /// Finds the first GATT characteristic in [service] whose UUID matches
  /// [targetUuid].
  static DfuGattCharacteristic? findCharacteristic(
    DfuGattService service,
    String targetUuid,
  ) {
    for (final DfuGattCharacteristic characteristic
        in service.characteristics) {
      if (matches(characteristic.uuid, targetUuid)) {
        return characteristic;
      }
    }
    return null;
  }

  static bool _isShort16BitHex(String value) {
    if (value.length != 4) {
      return false;
    }
    return int.tryParse(value, radix: 16) != null;
  }

  static bool _matchesShortAgainstFull(String shortHex, String fullUuid) {
    final String sigExpanded = '0000$shortHex$_sigBaseSuffix';
    if (fullUuid == sigExpanded) {
      return true;
    }
    final String nordicExpanded = '0000$shortHex$_nordicLegacyBaseSuffix';
    if (fullUuid == nordicExpanded) {
      return true;
    }
    return false;
  }
}
