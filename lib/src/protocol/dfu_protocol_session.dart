import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../model/dfu_custom_uuids.dart';
import '../model/dfu_error.dart';
import '../model/dfu_log_level.dart';
import '../model/dfu_state.dart';
import '../transport/dfu_ble_transport.dart';
import 'dfu_uuids.dart';

/// Callback to reboot into DFU bootloader mode and reconnect to the peripheral.
typedef DfuBootloaderReconnectCallback = Future<DfuBootloaderConnection>
    Function({
  required String currentDeviceId,
  String? expectedAlternativeName,
});

/// Represents an active BLE connection after switching into bootloader mode.
class DfuBootloaderConnection {
  /// Creates a [DfuBootloaderConnection].
  const DfuBootloaderConnection({
    required this.deviceId,
    required this.services,
  });

  /// Connected peripheral identifier (may differ from the original ID).
  final String deviceId;

  /// Discovered GATT services on [deviceId].
  final List<DfuGattService> services;
}

/// Shared execution hooks passed from the session runner to DFU protocol
/// executors.
class DfuProtocolContext {
  /// Creates a [DfuProtocolContext].
  const DfuProtocolContext({
    required this.transport,
    required this.uuids,
    required this.prnEnabled,
    required this.prnValue,
    required this.forceDfu,
    required this.enableUnsafeExperimentalButtonless,
    required this.alternativeAdvertisingNameEnabled,
    required this.alternativeAdvertisingName,
    required this.disableResume,
    required this.mtu,
    required this.disableMtuRequest,
    required this.prepareDataObjectDelay,
    required this.packetDelay,
    required this.operationTimeout,
    required this.onStateChanged,
    required this.onDfuProcessStarted,
    required this.onBytesSent,
    required this.onLog,
    required this.checkPauseAndAbort,
    required this.isAborted,
    required this.reconnectInBootloader,
  });

  /// Active BLE transport implementation.
  final DfuBleTransport transport;

  /// Active GATT UUID configuration.
  final DfuUuidConfiguration uuids;

  /// Whether Packet Receipt Notifications (PRN) are enabled.
  final bool prnEnabled;

  /// Number of packets between PRN notifications when [prnEnabled] is `true`.
  final int prnValue;

  /// Whether Legacy DFU skips application-mode version probing.
  final bool forceDfu;

  /// Whether experimental nRF5 SDK 12 Buttonless DFU (`8E400001`) is allowed.
  final bool enableUnsafeExperimentalButtonless;

  /// Whether Secure Buttonless DFU sets a temporary advertising name (`0x02`).
  final bool alternativeAdvertisingNameEnabled;

  /// Explicit temporary advertising name, or `null` to generate one.
  final String? alternativeAdvertisingName;

  /// Whether Secure DFU object-level resumption is disabled.
  final bool disableResume;

  /// Preferred ATT MTU for Secure DFU (clamped to `23..517`).
  final int mtu;

  /// Whether to skip ATT MTU negotiation in Secure DFU.
  final bool disableMtuRequest;

  /// Delay inserted before creating each Secure DFU Data Object.
  final Duration prepareDataObjectDelay;

  /// Optional delay inserted between consecutive DFU packet writes.
  final Duration packetDelay;

  /// Timeout applied to individual protocol control-point responses.
  final Duration operationTimeout;

  /// Emits a DFU lifecycle state transition.
  final void Function(DfuState state) onStateChanged;

  /// Notifies listeners that firmware packet streaming has begun.
  final void Function() onDfuProcessStarted;

  /// Reports bytes transferred so far for the current firmware part.
  final void Function(int bytesSent, int totalBytes) onBytesSent;

  /// Emits a diagnostic log entry.
  final void Function(DfuLogLevel level, String message) onLog;

  /// Suspends execution while paused and throws [DfuErrorType.aborted] if aborted.
  final Future<void> Function() checkPauseAndAbort;

  /// Returns `true` if the session has been aborted.
  final bool Function() isAborted;

  /// Waits for disconnect/reboot, scans, and reconnects to the DFU bootloader.
  final DfuBootloaderReconnectCallback reconnectInBootloader;
}

/// Buffered FIFO reader for GATT notifications/indications on one characteristic.
///
/// Subscribing before writing prevents missing fast responses that arrive
/// before the GATT write Future completes. Also tracks unexpected disconnects.
class DfuNotificationQueue {
  /// Creates and immediately subscribes a [DfuNotificationQueue].
  DfuNotificationQueue({
    required DfuBleTransport transport,
    required this.deviceId,
    required this.serviceUuid,
    required this.characteristicUuid,
  }) {
    _valueSubscription = transport.characteristicValues.listen(
      (DfuCharacteristicValue event) {
        if (event.deviceId != deviceId) {
          return;
        }
        if (!DfuUuids.matches(event.serviceUuid, serviceUuid)) {
          return;
        }
        if (!DfuUuids.matches(event.characteristicUuid, characteristicUuid)) {
          return;
        }
        final Completer<Uint8List>? waiter = _pendingWaiter;
        if (waiter != null && !waiter.isCompleted) {
          _pendingWaiter = null;
          waiter.complete(event.value);
        } else {
          _buffer.addLast(event.value);
        }
      },
    );

    _connectionSubscription = transport.connectionStates.listen(
      (DfuConnectionState state) {
        if (state.deviceId != deviceId) {
          return;
        }
        if (state.status == DfuConnectionStatus.disconnected) {
          _disconnected = true;
          if (!_disconnectCompleter.isCompleted) {
            _disconnectCompleter.complete();
          }
          final Completer<Uint8List>? waiter = _pendingWaiter;
          if (waiter != null && !waiter.isCompleted) {
            _pendingWaiter = null;
            waiter.completeError(
              const DfuError(
                type: DfuErrorType.bleDisconnected,
                message: 'Peripheral disconnected while awaiting DFU response.',
              ),
            );
          }
        }
      },
    );
  }

  /// Target BLE device identifier.
  final String deviceId;

  /// Target GATT service UUID.
  final String serviceUuid;

  /// Target GATT characteristic UUID.
  final String characteristicUuid;

  final Queue<Uint8List> _buffer = Queue<Uint8List>();
  final Completer<void> _disconnectCompleter = Completer<void>();
  late final StreamSubscription<DfuCharacteristicValue> _valueSubscription;
  late final StreamSubscription<DfuConnectionState> _connectionSubscription;
  Completer<Uint8List>? _pendingWaiter;
  bool _disconnected = false;
  bool _closed = false;

  /// Whether a disconnect event has already been observed for [deviceId].
  bool get isDisconnected => _disconnected;

  /// Future that completes when [deviceId] emits [DfuConnectionStatus.disconnected].
  Future<void> get onDisconnected => _disconnectCompleter.future;

  /// Waits for the next notification/indication payload up to [timeout].
  Future<Uint8List> next({
    required Duration timeout,
    String operation = 'DFU response',
  }) async {
    if (_buffer.isNotEmpty) {
      return _buffer.removeFirst();
    }
    if (_disconnected) {
      throw const DfuError(
        type: DfuErrorType.bleDisconnected,
        message:
            'Peripheral already disconnected before receiving DFU response.',
      );
    }

    final Completer<Uint8List> waiter = Completer<Uint8List>();
    _pendingWaiter = waiter;

    try {
      return await waiter.future.timeout(
        timeout,
        onTimeout: () {
          if (identical(_pendingWaiter, waiter)) {
            _pendingWaiter = null;
          }
          throw DfuError(
            type: DfuErrorType.timeout,
            message: 'Timed out waiting for $operation after '
                '${timeout.inMilliseconds} ms.',
          );
        },
      );
    } catch (_) {
      if (identical(_pendingWaiter, waiter)) {
        _pendingWaiter = null;
      }
      rethrow;
    }
  }

  /// Waits for [deviceId] to disconnect, returning `true` if disconnect occurred
  /// before [timeout] and `false` otherwise.
  Future<bool> waitForDisconnect(Duration timeout) async {
    if (_disconnected) {
      return true;
    }
    try {
      await _disconnectCompleter.future.timeout(timeout);
      return true;
    } on TimeoutException {
      return false;
    }
  }

  /// Cancels all underlying stream subscriptions.
  Future<void> dispose() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await _valueSubscription.cancel();
    await _connectionSubscription.cancel();
  }
}
