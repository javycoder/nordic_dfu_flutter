# nordic_dfu_flutter

[English Documentation (README_en.md)](README_en.md)

基于纯 Dart 实现的 **Nordic Semiconductor BLE DFU** 固件升级协议库，零第三方运行时依赖，通过可插拔的蓝牙传输层（`DfuBleTransport`）与归档解压层（`DfuArchiveExtractor`），可在 **Android、iOS、HarmonyOS（鸿蒙）、macOS、Windows、Linux 及 Dart CLI** 全平台无缝运行。

## 核心特性

- **零第三方运行时依赖**：纯 Dart 实现（`sdk: '>=3.4.0 <4.0.0'`），不绑定任何特定 BLE 插件或原生 SDK，天然兼容 Flutter 全平台及鸿蒙（OpenHarmony / HarmonyOS）。
- **双代 Nordic DFU 协议完整覆盖**：
  - **Legacy DFU（`0x1530`）**：支持应用态跳转 Bootloader（`0x01 <typeMask>`）、Start DFU + 12 字节长度头、Init Packet（`.dat` 或兼容自动生成）、PRN 流控、20 字节分包传输、暂停/恢复/中止、校验（`0x04`）与激活重启（`0x05`）。
  - **Secure DFU（`0xFE59`）**：支持无绑定 Buttonless（`8EC90003`，可选 `0x02` 临时广播名切换）、有绑定 Buttonless（`8EC90004`）、可选实验性 nRF5 SDK 12 Buttonless（`8E400001`）、ATT MTU 协商、Command/Data Object 分对象传输、对象级断点续传、CRC-32 校验与失败重试，以及全部扩展错误码解析。
  - **多部件 `.zip` 分发包**：按 Nordic 规范自动解析 `manifest.json`，依次刷写 SoftDevice / Bootloader（或 `softdevice_bootloader`）与 Application。
- **内置纯 Dart ZIP 解析器**：默认基于 `dart:io` 的 `ZLibDecoder(raw: true)` 实现开箱即用的 `.zip` 解压（支持 Store / Deflate、CRC-32 校验、过滤 `__MACOSX` 与 `._*`、防御路径穿越与体积超限），同时支持通过 `DfuArchiveExtractor` 注入平台原生解压实现。
- **跨平台分级 Bootloader 回连策略**：针对鸿蒙/iOS 等使用随机虚拟蓝牙地址的平台，内置分级匹配选择器（`DefaultDfuPeripheralSelector`）：
  1. 优先精确匹配 Secure DFU 临时广播名；
  2. 其次匹配物理 `MAC + 1` 或原设备标识；
  3. 最后按 DFU 服务 UUID（`0x1530` / `0xFE59`）或 `DfuTarg` 名称前缀结合信号强度门槛（默认 `-65 dBm`）择强回连；并支持外部注入自定义 `DfuPeripheralSelector`。
- **双风格公开 API**：对标 Nordic Android `dfu` 与 iOS `iOSDFULibrary` 的链式 `DfuServiceInitiator`、`DfuServiceController` 与 `DfuProgressListener`，同时在 Controller 上提供 Dart 惯用的 `events` 广播流与 `done` Future。

## 安装

在 `pubspec.yaml` 中添加依赖：

```yaml
dependencies:
  nordic_dfu_flutter: ^0.1.0
```

## 快速上手

### 1. 实现 `DfuBleTransport` 适配你的蓝牙插件

将任意 BLE 插件（如 `flutter_blue_plus`、`flutter_reactive_ble` 或自研三端/鸿蒙蓝牙插件）桥接到 `DfuBleTransport`：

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

> **提示**：Buttonless Secure DFU 特征（`8EC90003` / `8EC90004`）使用 GATT Indication。请确保你的 `setNotify` 实现会根据特征属性正确开启 Notification 或 Indication。

### 2. 启动 DFU 固件升级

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
        print('状态变更: ${event.state}');
      case DfuProgressChangedEvent():
        print('升级进度: ${event.progress.percent}% '
            '(${event.progress.currentPart}/${event.progress.totalParts})');
      case DfuErrorEvent():
        print('升级失败: ${event.error}');
      case DfuLogEvent():
        print('[${event.level.name}] ${event.message}');
    }
  });

  final DfuResult result = await controller.done;
  await subscription.cancel();

  if (result.isCompleted) {
    print('升级成功，耗时 ${result.elapsed}');
  } else if (result.isAborted) {
    print('用户已中止升级');
  } else {
    print('升级失败: ${result.error}');
  }
}
```

### 3. 暂停、恢复、中止与自定义解压器

```dart
// 运行期间控制传输
controller.pause();
controller.resume();
controller.abort();

// 可选：注入平台原生 ZIP 解压实现替代内置纯 Dart 解压器
final initiator = DfuServiceInitiator(
  deviceId,
  bleTransport: bleTransport,
  archiveExtractor: myNativeZipExtractor,
);
```

### 4. 自定义 UUID 与外设选择器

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

## 支持的协议与 UUID 速查

| 协议分支 | Service UUID | 关键 Characteristic UUID |
| --- | --- | --- |
| Legacy DFU | `00001530-1212-EFDE-1523-785FEABCD123` | Control Point `0x1531`、Packet `0x1532`、Version `0x1534` |
| Secure DFU Bootloader | `0000FE59-0000-1000-8000-00805F9B34FB` | Control Point `8EC90001-...`、Packet `8EC90002-...` |
| Buttonless Secure DFU | `0000FE59-0000-1000-8000-00805F9B34FB` | Without Bonds `8EC90003-...`、With Bonds `8EC90004-...` |
| Experimental Buttonless (SDK 12) | `8E400001-F315-4F60-9FB8-838830DAEA50` | `8E400001-F315-4F60-9FB8-838830DAEA50`（需显式开启） |

## 开源协议

本项目基于 [BSD-3-Clause License](LICENSE) 开源。
