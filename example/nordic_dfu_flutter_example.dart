import 'dart:async';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';

/// Minimal skeleton demonstrating how to bridge a custom BLE plugin to
/// [DfuBleTransport] and launch a Nordic DFU update.
class ExampleBleTransport implements DfuBleTransport {
  final StreamController<DfuScanResult> _scanController =
      StreamController<DfuScanResult>.broadcast();
  final StreamController<DfuConnectionState> _connectionController =
      StreamController<DfuConnectionState>.broadcast();
  final StreamController<DfuCharacteristicValue> _valueController =
      StreamController<DfuCharacteristicValue>.broadcast();

  @override
  Stream<DfuScanResult> get scanResults => _scanController.stream;

  @override
  Stream<DfuConnectionState> get connectionStates =>
      _connectionController.stream;

  @override
  Stream<DfuCharacteristicValue> get characteristicValues =>
      _valueController.stream;

  @override
  Future<void> startScan({List<String>? serviceUuids}) async {
    // Delegate to your BLE plugin's scan method and forward discoveries into
    // _scanController.add(...).
  }

  @override
  Future<void> stopScan() async {
    // Stop scanning in your BLE plugin.
  }

  @override
  Future<void> connect(String deviceId, {Duration? timeout}) async {
    // Connect to deviceId in your BLE plugin and emit DfuConnectionStatus.connected.
  }

  @override
  Future<void> disconnect(String deviceId) async {
    // Disconnect from deviceId in your BLE plugin and emit DfuConnectionStatus.disconnected.
  }

  @override
  Future<List<DfuGattService>> discoverServices(String deviceId) async {
    // Return discovered GATT services and characteristics from your BLE plugin.
    return const <DfuGattService>[];
  }

  @override
  Future<Uint8List> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    return Uint8List(0);
  }

  @override
  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) async {}

  @override
  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enable,
  }) async {}

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async {
    return 247;
  }

  /// Releases internal stream controllers when no longer needed.
  Future<void> dispose() async {
    await _scanController.close();
    await _connectionController.close();
    await _valueController.close();
  }
}

/// Example listener extending [DfuProgressListenerAdapter].
class ConsoleDfuListener extends DfuProgressListenerAdapter {
  @override
  void onEnablingDfuMode(String deviceAddress) {
    // Notify user that the device is rebooting into bootloader mode.
  }

  @override
  void onProgressChanged(
    String deviceAddress,
    int percent,
    double speed,
    double avgSpeed,
    int currentPart,
    int partsTotal,
  ) {
    // Update progress UI (0..100%).
  }

  @override
  void onDfuCompleted(String deviceAddress) {
    // Show upgrade success state.
  }

  @override
  void onError(String deviceAddress, DfuError error) {
    // Report failure reason to user.
  }
}

Future<void> main() async {
  final ExampleBleTransport bleTransport = ExampleBleTransport();

  final DfuServiceInitiator initiator = DfuServiceInitiator(
    'AA:BB:CC:DD:EE:FF',
    bleTransport: bleTransport,
  )
      .setDeviceName('MyNordicDevice')
      .setZip('/path/to/firmware_distribution_package.zip')
      .setPacketsReceiptNotificationsEnabled(true)
      .setPacketsReceiptNotificationsValue(12)
      .setUnsafeExperimentalButtonlessServiceInSecureDfuEnabled(true)
      .setAlternativeAdvertisingNameEnabled(true)
      .setNumberOfRetries(1)
      .setProgressListener(ConsoleDfuListener())
      .setLogListener(
    FunctionDfuLogListener((DfuLogLevel level, String message) {
      // Forward logs to your application logger.
    }),
  );

  // Start DFU (replace ExampleBleTransport with a real BLE plugin adapter).
  final DfuServiceController controller = initiator.start();

  final StreamSubscription<DfuEvent> subscription =
      controller.events.listen((DfuEvent event) {
    switch (event) {
      case DfuStateChangedEvent():
        // Handle state change: event.state
        break;
      case DfuProgressChangedEvent():
        // Handle progress: event.progress.percent (0..100), event.progress.fraction (0.0..1.0)
        break;
      case DfuErrorEvent():
        // Handle error: event.error
        break;
      case DfuLogEvent():
        // Handle log: event.level, event.message
        break;
    }
  });

  final DfuResult result = await controller.done;
  await subscription.cancel();
  await bleTransport.dispose();

  if (result.isCompleted) {
    // Firmware update succeeded.
  }
}
