# nordic_dfu_flutter

[中文文档 (README_zh.md)](https://github.com/javycoder/nordic_dfu_flutter/blob/main/README_zh.md)

A pure Dart **Nordic Semiconductor BLE DFU** (Device Firmware Update) library with **zero third-party runtime dependencies**. By decoupling BLE I/O (`DfuBleTransport`) and archive extraction (`DfuArchiveExtractor`), it runs uniformly across **Android, iOS, HarmonyOS, macOS, Windows, Linux, and Dart CLI**.

## Features

- **Zero Third-Party Runtime Dependencies**: Pure Dart (`sdk: '>=3.4.0 <4.0.0'`), independent of any specific BLE plugin or native platform SDK.
- **Full Legacy & Secure DFU Protocol Coverage**:
  - **Legacy DFU (`0x1530`)**: Application-mode jump to bootloader (`0x01 <typeMask>`), Start DFU + 12-byte image size header, Init Packet (`.dat` or auto-generated compatibility fallback), PRN flow control, 20-byte chunk streaming, pause/resume/abort, validation (`0x04`), and activate & reset (`0x05`).
  - **Secure DFU (`0xFE59`)**: Buttonless Without Bonds (`8EC90003`, with optional `0x02` temporary advertising name), Buttonless With Bonds (`8EC90004`), optional Experimental nRF5 SDK 12 Buttonless (`8E400001`), ATT MTU negotiation, Command/Data Object transfers, object-level resumption, CRC-32 verification with per-object retries, and extended error decoding.
  - **Multi-Part Distribution Packages**: Automatically parses `manifest.json` and flashes SoftDevice / Bootloader (or `softdevice_bootloader`) before Application in Nordic specification order.
- **Built-In Pure Dart ZIP Extractor**: Uses `dart:io` `ZLibDecoder(raw: true)` out of the box (Store & Deflate, CRC-32 verification, macOS metadata filtering, path traversal protection, and bounded decompression size limits), while allowing injection of any custom `DfuArchiveExtractor`.
- **Cross-Platform Tiered Bootloader Reconnection**: Designed for both physical MAC platforms (Android) and virtual/opaque peripheral ID platforms (iOS, HarmonyOS) via `DefaultDfuPeripheralSelector`:
  1. Exact match on the Secure DFU temporary advertising name;
  2. Physical `MAC + 1` or identical device identifier;
  3. Advertised DFU service UUID (`0x1530` / `0xFE59`) or `DfuTarg` name prefix with RSSI threshold filtering (default `-65 dBm`), selecting the strongest signal; overridable via custom `DfuPeripheralSelector`.
- **Familiar SDK API + Idiomatic Dart Streams**: Fluent `DfuServiceInitiator`, `DfuServiceController`, and `DfuProgressListener` inspired by Nordic Android and iOS DFU libraries, complemented by `controller.events` (`Stream<DfuEvent>`) and `controller.done` (`Future<DfuResult>`).

## Installation

Add `nordic_dfu_flutter` to your `pubspec.yaml`:

```yaml
dependencies:
  nordic_dfu_flutter: ^0.1.1
```

## Quick Start

### 1. Implement `DfuBleTransport`

Bridge your preferred BLE plugin (for example `flutter_blue_plus`, `flutter_reactive_ble`, or a custom platform plugin) to `DfuBleTransport`:

```dart
class MyBleTransport implements DfuBleTransport {
  @override
  Stream<DfuScanResult> get scanResults => ...;

  @override
  Stream<DfuConnectionState> get connectionStates => ...;

  @override
  Stream<DfuCharacteristicValue> get characteristicValues => ...;

  @override
  Future<void> startScan({List<String>? serviceUuids}) async => ...;

  @override
  Future<void> stopScan() async => ...;

  @override
  Future<void> connect(String deviceId, {Duration? timeout}) async => ...;

  @override
  Future<void> disconnect(String deviceId) async => ...;

  @override
  Future<List<DfuGattService>> discoverServices(String deviceId) async => ...;

  @override
  Future<Uint8List> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async => ...;

  @override
  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) async => ...;

  @override
  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enable,
  }) async => ...;

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async => ...;
}
```

See [`example/nordic_dfu_flutter_example.dart`](https://github.com/javycoder/nordic_dfu_flutter/blob/main/example/nordic_dfu_flutter_example.dart) for a complete template.

> **Note**: Buttonless Secure DFU characteristics (`8EC90003` / `8EC90004`) use GATT Indications. Ensure your `setNotify` implementation configures the CCCD for either Notification or Indication according to characteristic properties.

### 2. Run a DFU Session

```dart
import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';

Future<void> upgradeDevice(DfuBleTransport bleTransport) async {
  final DfuServiceController controller = DfuServiceInitiator(
    'AA:BB:CC:DD:EE:FF',
    bleTransport: bleTransport,
  )
      .setDeviceName('MyNordicDevice')
      .setZip('/path/to/firmware.zip')
      .setPacketsReceiptNotificationsEnabled(true)
      .setPacketsReceiptNotificationsValue(12)
      .setAlternativeAdvertisingNameEnabled(true)
      .setUnsafeExperimentalButtonlessServiceInSecureDfuEnabled(true)
      .setNumberOfRetries(1)
      .start();

  final subscription = controller.events.listen((DfuEvent event) {
    switch (event) {
      case DfuStateChangedEvent():
        print('State: ${event.state}');
      case DfuProgressChangedEvent():
        print('Progress: ${event.progress.percent}% '
            '(part ${event.progress.currentPart}/${event.progress.totalParts})');
      case DfuErrorEvent():
        print('Error: ${event.error}');
      case DfuLogEvent():
        print('[${event.level.name}] ${event.message}');
    }
  });

  final DfuResult result = await controller.done;
  await subscription.cancel();

  if (result.isCompleted) {
    print('DFU completed in ${result.elapsed}');
  } else if (result.isAborted) {
    print('DFU aborted by caller');
  } else {
    print('DFU failed: ${result.error}');
  }
}
```

### 3. Pause, Resume, Abort & Custom Extractors

```dart
controller.pause();
controller.resume();
controller.abort();

// Optional: plug in a platform-native ZIP extractor.
final initiator = DfuServiceInitiator(
  deviceId,
  bleTransport: bleTransport,
  archiveExtractor: myNativeZipExtractor,
);
```

### 4. Custom UUIDs & Peripheral Selector

```dart
final initiator = DfuServiceInitiator(deviceId, bleTransport: bleTransport)
    .setCustomUuids(
      const DfuUuidConfiguration(
        secureServiceUuid: '0000FE59-0000-1000-8000-00805F9B34FB',
      ),
    )
    .setRssiThreshold(-70)
    .setPeripheralSelector(myCustomSelector);
```

## Supported Protocols & Standard UUIDs

| Protocol | Service UUID | Characteristics |
| --- | --- | --- |
| Legacy DFU | `00001530-1212-EFDE-1523-785FEABCD123` | Control Point `0x1531`, Packet `0x1532`, Version `0x1534` |
| Secure DFU Bootloader | `0000FE59-0000-1000-8000-00805F9B34FB` | Control Point `8EC90001-...`, Packet `8EC90002-...` |
| Buttonless Secure DFU | `0000FE59-0000-1000-8000-00805F9B34FB` | Without Bonds `8EC90003-...`, With Bonds `8EC90004-...` |
| Experimental Buttonless (SDK 12) | `8E400001-F315-4F60-9FB8-838830DAEA50` | `8E400001-F315-4F60-9FB8-838830DAEA50` (opt-in) |

## License

Released under the [BSD-3-Clause License](https://github.com/javycoder/nordic_dfu_flutter/blob/main/LICENSE).
