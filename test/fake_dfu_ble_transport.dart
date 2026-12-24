import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';

/// Simulated peripheral mode for [FakeDfuBleTransport].
enum FakePeripheralMode {
  legacyApp,
  legacyBootloader,
  secureButtonlessWithoutBonds,
  secureButtonlessWithBonds,
  secureExperimentalButtonless,
  secureBootloader,
  noDfuService,
}

/// Deterministic in-memory [DfuBleTransport] implementing full Nordic Legacy
/// DFU (`0x1530`) and Secure DFU (`0xFE59`) peripheral state machines for tests.
class FakeDfuBleTransport implements DfuBleTransport {
  FakeDfuBleTransport({
    required this.initialDeviceId,
    required this.initialMode,
    this.bootloaderDeviceId = 'boot-virtual-id',
    this.bootloaderDefaultName = 'DfuTarg',
    this.bootloaderRssi = -52,
    this.legacyAppVersion = 0x0001,
    this.legacyBootloaderVersion = 0x0008,
    this.negotiatedMtu = 247,
    this.failMtuRequest = false,
    this.secureMaxObjectSize = 256,
    this.failInitialConnectCount = 0,
    this.legacyValidateErrorStatus,
    this.secureExecuteExtendedError,
    this.corruptFirstDataObjectChecksumOnce = false,
    this.initialSecureDataOffset = 0,
    this.initialSecureDataBytes,
    this.customUuids = DfuUuidConfiguration.standard,
  }) : _currentMode = initialMode;

  final String initialDeviceId;
  final FakePeripheralMode initialMode;
  final String bootloaderDeviceId;
  final String bootloaderDefaultName;
  final int bootloaderRssi;
  final int legacyAppVersion;
  final int legacyBootloaderVersion;
  final int? negotiatedMtu;
  final bool failMtuRequest;
  final int secureMaxObjectSize;
  int failInitialConnectCount;
  final int? legacyValidateErrorStatus;
  final int? secureExecuteExtendedError;
  bool corruptFirstDataObjectChecksumOnce;
  final int initialSecureDataOffset;
  final Uint8List? initialSecureDataBytes;
  final DfuUuidConfiguration customUuids;

  final StreamController<DfuScanResult> _scanController =
      StreamController<DfuScanResult>.broadcast();
  final StreamController<DfuConnectionState> _connectionController =
      StreamController<DfuConnectionState>.broadcast();
  final StreamController<DfuCharacteristicValue> _valueController =
      StreamController<DfuCharacteristicValue>.broadcast();

  FakePeripheralMode _currentMode;
  String? _connectedDeviceId;
  String? _activeAlternativeName;
  bool _scanning = false;

  // Recorded diagnostic artifacts for assertions.
  final List<String> connectedHistory = <String>[];
  final List<Uint8List> buttonlessWrites = <Uint8List>[];
  final List<Uint8List> legacyControlWrites = <Uint8List>[];
  final List<Uint8List> completedFirmwareParts = <Uint8List>[];
  final List<Uint8List> completedInitPackets = <Uint8List>[];
  bool resetCommandReceived = false;
  int dataObjectCreateCount = 0;

  // Legacy DFU peripheral state.
  int _legacyExpectedSize = 0;
  int _legacyPrn = 0;
  int _legacyPacketsSincePrn = 0;
  bool _legacyReceivingInit = false;
  bool _legacyReceivingFirmware = false;
  BytesBuilder _legacyInitBuffer = BytesBuilder();
  BytesBuilder _legacyFirmwareBuffer = BytesBuilder();

  // Secure DFU peripheral state.
  int _securePrn = 0;
  int _securePacketsInObject = 0;
  int _secureActiveObjectType = 0;
  int _secureCurrentObjectTargetEnd = 0;
  BytesBuilder _secureCommandBuffer = BytesBuilder();
  List<int> _secureDataCommitted = <int>[];
  List<int> _secureDataWorking = <int>[];
  bool _securePreloadedApplied = false;

  /// Hook invoked before each firmware packet write so tests can trigger pause
  /// or abort deterministically mid-transfer.
  void Function(int bytesReceivedSoFar)? onPacketReceivedHook;

  /// Additional advertisements emitted during scanning (e.g., weak decoys).
  List<DfuScanResult> extraScanAdvertisements = <DfuScanResult>[];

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
    _scanning = true;
    scheduleMicrotask(() {
      if (!_scanning || _scanController.isClosed) {
        return;
      }
      for (final DfuScanResult extra in extraScanAdvertisements) {
        _scanController.add(extra);
      }

      final bool isLegacy = _currentMode == FakePeripheralMode.legacyBootloader;
      final bool isSecure = _currentMode == FakePeripheralMode.secureBootloader;
      if (isLegacy || isSecure) {
        _scanController.add(
          DfuScanResult(
            deviceId: bootloaderDeviceId,
            name: _activeAlternativeName ?? bootloaderDefaultName,
            rssi: bootloaderRssi,
            serviceUuids: <String>[
              isLegacy
                  ? customUuids.legacyServiceUuid
                  : customUuids.secureServiceUuid,
            ],
          ),
        );
      }
    });
  }

  @override
  Future<void> stopScan() async {
    _scanning = false;
  }

  @override
  Future<void> connect(String deviceId, {Duration? timeout}) async {
    if (failInitialConnectCount > 0 && deviceId == initialDeviceId) {
      failInitialConnectCount -= 1;
      throw StateError('Simulated initial connection failure');
    }
    _connectedDeviceId = deviceId;
    connectedHistory.add(deviceId);
    _connectionController.add(
      DfuConnectionState(
        deviceId: deviceId,
        status: DfuConnectionStatus.connected,
      ),
    );
  }

  @override
  Future<void> disconnect(String deviceId) async {
    if (_connectedDeviceId == deviceId) {
      _connectedDeviceId = null;
    }
    if (_currentMode == FakePeripheralMode.secureBootloader &&
        _secureDataCommitted.isNotEmpty) {
      snapshotCommittedPart();
    }
    _connectionController.add(
      DfuConnectionState(
        deviceId: deviceId,
        status: DfuConnectionStatus.disconnected,
      ),
    );
  }

  @override
  Future<List<DfuGattService>> discoverServices(String deviceId) async {
    switch (_currentMode) {
      case FakePeripheralMode.legacyApp:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.legacyServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.legacyControlPointUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  notify: true,
                ),
              ),
              DfuGattCharacteristic(
                uuid: customUuids.legacyPacketUuid,
                properties: const DfuCharacteristicProperties(
                  writeWithoutResponse: true,
                ),
              ),
              DfuGattCharacteristic(
                uuid: customUuids.legacyVersionUuid,
                properties: const DfuCharacteristicProperties(read: true),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.legacyBootloader:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.legacyServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.legacyControlPointUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  notify: true,
                ),
              ),
              DfuGattCharacteristic(
                uuid: customUuids.legacyPacketUuid,
                properties: const DfuCharacteristicProperties(
                  writeWithoutResponse: true,
                ),
              ),
              DfuGattCharacteristic(
                uuid: customUuids.legacyVersionUuid,
                properties: const DfuCharacteristicProperties(read: true),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.secureButtonlessWithoutBonds:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.buttonlessServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.buttonlessWithoutBondsUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  indicate: true,
                ),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.secureButtonlessWithBonds:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.buttonlessServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.buttonlessWithBondsUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  indicate: true,
                ),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.secureExperimentalButtonless:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.experimentalButtonlessServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.experimentalButtonlessCharacteristicUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  notify: true,
                ),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.secureBootloader:
        return <DfuGattService>[
          DfuGattService(
            uuid: customUuids.secureServiceUuid,
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(
                uuid: customUuids.secureControlPointUuid,
                properties: const DfuCharacteristicProperties(
                  write: true,
                  notify: true,
                ),
              ),
              DfuGattCharacteristic(
                uuid: customUuids.securePacketUuid,
                properties: const DfuCharacteristicProperties(
                  writeWithoutResponse: true,
                ),
              ),
            ],
          ),
        ];

      case FakePeripheralMode.noDfuService:
        return const <DfuGattService>[
          DfuGattService(
            uuid: '0000180F-0000-1000-8000-00805F9B34FB',
            characteristics: <DfuGattCharacteristic>[
              DfuGattCharacteristic(uuid: '2A19'),
            ],
          ),
        ];
    }
  }

  @override
  Future<Uint8List> readCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
  ) async {
    if (DfuUuids.matches(characteristicUuid, customUuids.legacyVersionUuid)) {
      final int ver = _currentMode == FakePeripheralMode.legacyApp
          ? legacyAppVersion
          : legacyBootloaderVersion;
      return Uint8List.fromList(<int>[ver & 0xFF, (ver >> 8) & 0xFF]);
    }
    return Uint8List(0);
  }

  @override
  Future<void> setNotify(
    String deviceId,
    String serviceUuid,
    String characteristicUuid, {
    required bool enable,
  }) async {}

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async {
    if (failMtuRequest) {
      throw StateError('Simulated MTU negotiation error');
    }
    return negotiatedMtu;
  }

  @override
  Future<void> writeCharacteristic(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value, {
    required bool withResponse,
  }) async {
    if (_currentMode == FakePeripheralMode.legacyApp) {
      await _handleLegacyAppWrite(
        deviceId,
        serviceUuid,
        characteristicUuid,
        value,
      );
      return;
    }
    if (_currentMode == FakePeripheralMode.legacyBootloader) {
      await _handleLegacyBootloaderWrite(
        deviceId,
        serviceUuid,
        characteristicUuid,
        value,
      );
      return;
    }
    if (_currentMode == FakePeripheralMode.secureButtonlessWithoutBonds ||
        _currentMode == FakePeripheralMode.secureButtonlessWithBonds ||
        _currentMode == FakePeripheralMode.secureExperimentalButtonless) {
      await _handleButtonlessWrite(
        deviceId,
        serviceUuid,
        characteristicUuid,
        value,
      );
      return;
    }
    if (_currentMode == FakePeripheralMode.secureBootloader) {
      await _handleSecureBootloaderWrite(
        deviceId,
        serviceUuid,
        characteristicUuid,
        value,
      );
      return;
    }
  }

  Future<void> _handleLegacyAppWrite(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value,
  ) async {
    legacyControlWrites.add(Uint8List.fromList(value));
    if (value.isNotEmpty && value[0] == 0x01) {
      _emitNotification(
        deviceId,
        serviceUuid,
        characteristicUuid,
        Uint8List.fromList(<int>[0x10, 0x01, 0x01]),
      );
      _currentMode = FakePeripheralMode.legacyBootloader;
      scheduleMicrotask(() {
        unawaited(disconnect(deviceId));
      });
    }
  }

  Future<void> _handleLegacyBootloaderWrite(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value,
  ) async {
    if (DfuUuids.matches(
      characteristicUuid,
      customUuids.legacyControlPointUuid,
    )) {
      legacyControlWrites.add(Uint8List.fromList(value));
      final int op = value[0];
      switch (op) {
        case 0x01: // Start DFU
          _legacyExpectedSize = 0;
          _legacyInitBuffer = BytesBuilder();
          _legacyFirmwareBuffer = BytesBuilder();
          _legacyReceivingInit = false;
          _legacyReceivingFirmware = false;
          break;

        case 0x02: // Init Packet
          if (value.length >= 2 && value[1] == 0x00) {
            _legacyReceivingInit = true;
          } else if (value.length >= 2 && value[1] == 0x01) {
            _legacyReceivingInit = false;
            completedInitPackets.add(_legacyInitBuffer.takeBytes());
            _emitNotification(
              deviceId,
              serviceUuid,
              characteristicUuid,
              Uint8List.fromList(<int>[0x10, 0x02, 0x01]),
            );
          }
          break;

        case 0x08: // Set PRN
          if (value.length >= 3) {
            _legacyPrn = value[1] | (value[2] << 8);
          }
          break;

        case 0x03: // Receive Firmware Image
          _legacyReceivingFirmware = true;
          _legacyPacketsSincePrn = 0;
          break;

        case 0x04: // Validate
          final int status = legacyValidateErrorStatus ?? 0x01;
          _emitNotification(
            deviceId,
            serviceUuid,
            characteristicUuid,
            Uint8List.fromList(<int>[0x10, 0x04, status]),
          );
          break;

        case 0x05: // Activate & Reset
          completedFirmwareParts.add(_legacyFirmwareBuffer.takeBytes());
          scheduleMicrotask(() {
            unawaited(disconnect(deviceId));
          });
          break;

        case 0x06: // Reset (Abort)
          resetCommandReceived = true;
          scheduleMicrotask(() {
            unawaited(disconnect(deviceId));
          });
          break;
      }
      return;
    }

    // Legacy Packet Characteristic (0x1532)
    if (DfuUuids.matches(characteristicUuid, customUuids.legacyPacketUuid)) {
      if (_legacyExpectedSize == 0 && value.length == 12) {
        final ByteData view = ByteData.sublistView(value);
        final int sd = view.getUint32(0, Endian.little);
        final int bl = view.getUint32(4, Endian.little);
        final int app = view.getUint32(8, Endian.little);
        _legacyExpectedSize = sd + bl + app;
        _emitNotification(
          deviceId,
          serviceUuid,
          customUuids.legacyControlPointUuid,
          Uint8List.fromList(<int>[0x10, 0x01, 0x01]),
        );
        return;
      }

      if (_legacyReceivingInit) {
        _legacyInitBuffer.add(value);
        return;
      }

      if (_legacyReceivingFirmware) {
        _legacyFirmwareBuffer.add(value);
        _legacyPacketsSincePrn += 1;
        final int received = _legacyFirmwareBuffer.length;
        onPacketReceivedHook?.call(received);

        if (_legacyPrn > 0 &&
            _legacyPacketsSincePrn >= _legacyPrn &&
            received < _legacyExpectedSize) {
          _legacyPacketsSincePrn = 0;
          final ByteData prnPacket = ByteData(5);
          prnPacket.setUint8(0, 0x11);
          prnPacket.setUint32(1, received, Endian.little);
          _emitNotification(
            deviceId,
            serviceUuid,
            customUuids.legacyControlPointUuid,
            prnPacket.buffer.asUint8List(),
          );
        }

        if (received >= _legacyExpectedSize) {
          _legacyReceivingFirmware = false;
          _emitNotification(
            deviceId,
            serviceUuid,
            customUuids.legacyControlPointUuid,
            Uint8List.fromList(<int>[0x10, 0x03, 0x01]),
          );
        }
      }
    }
  }

  Future<void> _handleButtonlessWrite(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value,
  ) async {
    buttonlessWrites.add(Uint8List.fromList(value));
    final int op = value[0];
    if (op == 0x02 && value.length >= 2) {
      final int len = value[1];
      _activeAlternativeName = utf8.decode(value.sublist(2, 2 + len));
      _emitNotification(
        deviceId,
        serviceUuid,
        characteristicUuid,
        Uint8List.fromList(<int>[0x20, 0x02, 0x01]),
      );
      return;
    }
    if (op == 0x01) {
      _emitNotification(
        deviceId,
        serviceUuid,
        characteristicUuid,
        Uint8List.fromList(<int>[0x20, 0x01, 0x01]),
      );
      _currentMode = FakePeripheralMode.secureBootloader;
      scheduleMicrotask(() {
        unawaited(disconnect(deviceId));
      });
    }
  }

  Future<void> _handleSecureBootloaderWrite(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value,
  ) async {
    if (DfuUuids.matches(
      characteristicUuid,
      customUuids.secureControlPointUuid,
    )) {
      final int op = value[0];
      switch (op) {
        case 0x02: // Set PRN
          _securePrn = value[1] | (value[2] << 8);
          _emitNotification(
            deviceId,
            serviceUuid,
            characteristicUuid,
            Uint8List.fromList(<int>[0x60, 0x02, 0x01]),
          );
          break;

        case 0x06: // Select Object
          final int objType = value[1];
          _secureActiveObjectType = objType;
          int maxSize = 256;
          int offset = 0;
          int crc = 0;
          if (objType == 0x01) {
            maxSize = 512;
            offset = 0;
            crc = 0;
          } else if (objType == 0x02) {
            maxSize = secureMaxObjectSize;
            if (!_securePreloadedApplied &&
                initialSecureDataOffset > 0 &&
                initialSecureDataBytes != null) {
              _securePreloadedApplied = true;
              final int executedEnd =
                  (initialSecureDataOffset ~/ secureMaxObjectSize) *
                      secureMaxObjectSize;
              _secureDataCommitted =
                  initialSecureDataBytes!.sublist(0, executedEnd).toList();
              _secureDataWorking = initialSecureDataBytes!
                  .sublist(0, initialSecureDataOffset)
                  .toList();
            }
            offset = _secureDataWorking.length;
            crc = DfuCrc.crc32(_secureDataWorking);
          }
          final ByteData resp = ByteData(15);
          resp.setUint8(0, 0x60);
          resp.setUint8(1, 0x06);
          resp.setUint8(2, 0x01);
          resp.setUint32(3, maxSize, Endian.little);
          resp.setUint32(7, offset, Endian.little);
          resp.setUint32(11, crc, Endian.little);
          _emitNotification(
            deviceId,
            serviceUuid,
            characteristicUuid,
            resp.buffer.asUint8List(),
          );
          break;

        case 0x01: // Create Object
          final int objType = value[1];
          final int size =
              ByteData.sublistView(value).getUint32(2, Endian.little);
          _secureActiveObjectType = objType;
          _securePacketsInObject = 0;
          if (objType == 0x01) {
            _secureCommandBuffer = BytesBuilder();
            _secureCurrentObjectTargetEnd = size;
          } else if (objType == 0x02) {
            dataObjectCreateCount += 1;
            _secureDataWorking = List<int>.from(_secureDataCommitted);
            _secureCurrentObjectTargetEnd = _secureDataCommitted.length + size;
          }
          _emitNotification(
            deviceId,
            serviceUuid,
            characteristicUuid,
            Uint8List.fromList(<int>[0x60, 0x01, 0x01]),
          );
          break;

        case 0x03: // Calculate Checksum
          _emitSecureChecksum(deviceId, serviceUuid, characteristicUuid);
          break;

        case 0x04: // Execute Object
          if (secureExecuteExtendedError != null &&
              _secureActiveObjectType == 0x01) {
            _emitNotification(
              deviceId,
              serviceUuid,
              characteristicUuid,
              Uint8List.fromList(
                <int>[0x60, 0x04, 0x0B, secureExecuteExtendedError!],
              ),
            );
            return;
          }
          if (_secureActiveObjectType == 0x01) {
            completedInitPackets.add(_secureCommandBuffer.takeBytes());
            _secureDataCommitted = <int>[];
            _secureDataWorking = <int>[];
          } else if (_secureActiveObjectType == 0x02) {
            _secureDataCommitted = List<int>.from(_secureDataWorking);
            // If this is a shorter trailing object or equals expected firmware,
            // keep latest committed buffer available for inspection.
          }
          _emitNotification(
            deviceId,
            serviceUuid,
            characteristicUuid,
            Uint8List.fromList(<int>[0x60, 0x04, 0x01]),
          );
          break;
      }
      return;
    }

    // Secure Packet Characteristic (8EC90002)
    if (DfuUuids.matches(characteristicUuid, customUuids.securePacketUuid)) {
      _securePacketsInObject += 1;
      if (_secureActiveObjectType == 0x01) {
        _secureCommandBuffer.add(value);
      } else if (_secureActiveObjectType == 0x02) {
        _secureDataWorking.addAll(value);
        onPacketReceivedHook?.call(_secureDataWorking.length);
      }

      if (_securePrn > 0 && _securePacketsInObject % _securePrn == 0) {
        _emitSecureChecksum(
          deviceId,
          serviceUuid,
          customUuids.secureControlPointUuid,
        );
      }
    }
  }

  void _emitSecureChecksum(
    String deviceId,
    String serviceUuid,
    String controlPointUuid,
  ) {
    final int offset;
    int crc;
    if (_secureActiveObjectType == 0x01) {
      final Uint8List bytes = _secureCommandBuffer.toBytes();
      offset = bytes.length;
      crc = DfuCrc.crc32(bytes);
    } else {
      offset = _secureDataWorking.length;
      crc = DfuCrc.crc32(_secureDataWorking);
      if (corruptFirstDataObjectChecksumOnce &&
          offset >= _secureCurrentObjectTargetEnd) {
        corruptFirstDataObjectChecksumOnce = false;
        crc = (crc ^ 0x12345678) & 0xFFFFFFFF;
      }
    }

    final ByteData resp = ByteData(11);
    resp.setUint8(0, 0x60);
    resp.setUint8(1, 0x03);
    resp.setUint8(2, 0x01);
    resp.setUint32(3, offset, Endian.little);
    resp.setUint32(7, crc, Endian.little);
    _emitNotification(
      deviceId,
      serviceUuid,
      controlPointUuid,
      resp.buffer.asUint8List(),
    );
  }

  /// Captures the latest committed Secure DFU firmware bytes (for assertions).
  Uint8List get latestSecureCommittedFirmware =>
      Uint8List.fromList(_secureDataCommitted);

  /// Records committed Secure DFU firmware when disconnecting after a part.
  void snapshotCommittedPart() {
    if (_secureDataCommitted.isNotEmpty) {
      completedFirmwareParts.add(Uint8List.fromList(_secureDataCommitted));
      _secureDataCommitted = <int>[];
      _secureDataWorking = <int>[];
    }
  }

  void _emitNotification(
    String deviceId,
    String serviceUuid,
    String characteristicUuid,
    Uint8List value,
  ) {
    scheduleMicrotask(() {
      if (!_valueController.isClosed) {
        _valueController.add(
          DfuCharacteristicValue(
            deviceId: deviceId,
            serviceUuid: serviceUuid,
            characteristicUuid: characteristicUuid,
            value: value,
          ),
        );
      }
    });
  }

  Future<void> dispose() async {
    await _scanController.close();
    await _connectionController.close();
    await _valueController.close();
  }
}
