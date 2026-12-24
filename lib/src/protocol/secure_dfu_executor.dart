import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../model/dfu_error.dart';
import '../model/dfu_firmware.dart';
import '../model/dfu_log_level.dart';
import '../model/dfu_state.dart';
import '../transport/dfu_ble_transport.dart';
import 'dfu_crc.dart';
import 'dfu_protocol_session.dart';
import 'dfu_uuids.dart';

/// Executes Nordic Semiconductor Secure DFU (`0xFE59`) and Buttonless DFU
/// transfers.
///
/// Supports:
/// - Buttonless Secure DFU Without Bonds (`8EC90003`) with optional
///   Set Advertisement Name (`0x02`) and Enter Bootloader (`0x01`).
/// - Buttonless Secure DFU With Bonds (`8EC90004`).
/// - Optional Experimental nRF5 SDK 12 Buttonless DFU (`8E400001`).
/// - Secure DFU Bootloader (`8EC90001` / `8EC90002`) with MTU negotiation,
///   PRN configuration, Command Object & Data Object object-level resumption,
///   CRC-32 verification with per-object retries, and extended error decoding.
class SecureDfuExecutor {
  /// Creates a [SecureDfuExecutor].
  const SecureDfuExecutor();

  // Secure DFU Control Point opcodes.
  static const int _opCreateObject = 0x01;
  static const int _opSetPrn = 0x02;
  static const int _opCalculateChecksum = 0x03;
  static const int _opExecuteObject = 0x04;
  static const int _opSelectObject = 0x06;
  static const int _opResponseCode = 0x60;

  // Secure DFU object types.
  static const int _objectTypeCommand = 0x01;
  static const int _objectTypeData = 0x02;

  // Secure DFU result codes.
  static const int _resultSuccess = 0x01;
  static const int _resultInvalidObject = 0x05;
  static const int _resultExtendedError = 0x0B;

  // Buttonless DFU opcodes and result codes.
  static const int _buttonlessOpEnterBootloader = 0x01;
  static const int _buttonlessOpSetAdvName = 0x02;
  static const int _buttonlessOpResponse = 0x20;
  static const int _buttonlessStatusSuccess = 0x01;
  static const int _buttonlessStatusOpNotSupported = 0x02;

  static const int _maxObjectRetries = 3;

  /// Runs Secure DFU for [part] on the currently connected [deviceId].
  ///
  /// Returns the final connected [deviceId] used during bootloader flashing.
  Future<String> executePart({
    required DfuProtocolContext context,
    required String deviceId,
    required List<DfuGattService> services,
    required DfuFirmwarePart part,
  }) async {
    final Uint8List? initPacket = part.initPacketBytes;
    if (initPacket == null || initPacket.isEmpty) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Secure DFU requires a non-empty .dat init packet.',
      );
    }

    String activeDeviceId = deviceId;
    List<DfuGattService> activeServices = services;

    // 1. Check whether the peripheral is already in Secure DFU bootloader mode.
    _SecureBootloaderEndpoints? bootloaderEndpoints =
        _findBootloaderEndpoints(activeServices, context);

    // 2. Otherwise inspect for Buttonless DFU services to jump into bootloader.
    if (bootloaderEndpoints == null) {
      final DfuBootloaderConnection bootloader = await _performButtonlessJump(
        context: context,
        deviceId: activeDeviceId,
        services: activeServices,
      );
      activeDeviceId = bootloader.deviceId;
      activeServices = bootloader.services;
      bootloaderEndpoints = _findBootloaderEndpoints(activeServices, context);
      if (bootloaderEndpoints == null) {
        throw const DfuError(
          type: DfuErrorType.characteristicNotFound,
          message: 'Secure DFU bootloader characteristics (8EC90001/8EC90002) '
              'not found after jumping to bootloader.',
        );
      }
    }

    await _flashInBootloader(
      context: context,
      deviceId: activeDeviceId,
      endpoints: bootloaderEndpoints,
      initPacket: initPacket,
      firmware: part.binaryBytes,
    );

    return activeDeviceId;
  }

  _SecureBootloaderEndpoints? _findBootloaderEndpoints(
    List<DfuGattService> services,
    DfuProtocolContext context,
  ) {
    final DfuGattService? secureService =
        DfuUuids.findService(services, context.uuids.secureServiceUuid);
    if (secureService == null) {
      return null;
    }
    final DfuGattCharacteristic? controlPoint = DfuUuids.findCharacteristic(
      secureService,
      context.uuids.secureControlPointUuid,
    );
    final DfuGattCharacteristic? packet = DfuUuids.findCharacteristic(
      secureService,
      context.uuids.securePacketUuid,
    );
    if (controlPoint == null || packet == null) {
      return null;
    }
    return _SecureBootloaderEndpoints(
      serviceUuid: secureService.uuid,
      controlPointUuid: controlPoint.uuid,
      packetUuid: packet.uuid,
    );
  }

  Future<DfuBootloaderConnection> _performButtonlessJump({
    required DfuProtocolContext context,
    required String deviceId,
    required List<DfuGattService> services,
  }) async {
    final DfuGattService? buttonlessService =
        DfuUuids.findService(services, context.uuids.buttonlessServiceUuid);

    if (buttonlessService != null) {
      final DfuGattCharacteristic? withoutBonds = DfuUuids.findCharacteristic(
        buttonlessService,
        context.uuids.buttonlessWithoutBondsUuid,
      );
      if (withoutBonds != null) {
        return _jumpViaButtonless(
          context: context,
          deviceId: deviceId,
          serviceUuid: buttonlessService.uuid,
          characteristicUuid: withoutBonds.uuid,
          supportsAlternativeName: true,
          label: 'Buttonless Without Bonds',
        );
      }

      final DfuGattCharacteristic? withBonds = DfuUuids.findCharacteristic(
        buttonlessService,
        context.uuids.buttonlessWithBondsUuid,
      );
      if (withBonds != null) {
        return _jumpViaButtonless(
          context: context,
          deviceId: deviceId,
          serviceUuid: buttonlessService.uuid,
          characteristicUuid: withBonds.uuid,
          supportsAlternativeName: false,
          label: 'Buttonless With Bonds',
        );
      }
    }

    final DfuGattService? experimentalService = DfuUuids.findService(
      services,
      context.uuids.experimentalButtonlessServiceUuid,
    );
    if (experimentalService != null) {
      final DfuGattCharacteristic? experimentalChar =
          DfuUuids.findCharacteristic(
        experimentalService,
        context.uuids.experimentalButtonlessCharacteristicUuid,
      );
      if (experimentalChar != null) {
        if (!context.enableUnsafeExperimentalButtonless) {
          throw const DfuError(
            type: DfuErrorType.deviceNotSupported,
            message: 'Experimental SDK 12 Buttonless DFU service detected, '
                'but unsafe experimental buttonless mode is disabled.',
          );
        }
        return _jumpViaButtonless(
          context: context,
          deviceId: deviceId,
          serviceUuid: experimentalService.uuid,
          characteristicUuid: experimentalChar.uuid,
          supportsAlternativeName: false,
          label: 'Experimental Buttonless',
        );
      }
    }

    throw const DfuError(
      type: DfuErrorType.serviceNotFound,
      message: 'No Secure DFU bootloader or Buttonless DFU characteristic '
          'was discovered on peripheral.',
    );
  }

  Future<DfuBootloaderConnection> _jumpViaButtonless({
    required DfuProtocolContext context,
    required String deviceId,
    required String serviceUuid,
    required String characteristicUuid,
    required bool supportsAlternativeName,
    required String label,
  }) async {
    await context.checkPauseAndAbort();
    context.onStateChanged(DfuState.enablingDfuMode);
    context.onLog(
      DfuLogLevel.info,
      'Secure DFU: Entering bootloader via $label ($characteristicUuid).',
    );

    final DfuNotificationQueue queue = DfuNotificationQueue(
      transport: context.transport,
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: characteristicUuid,
    );

    String? confirmedAltName;

    try {
      await context.transport.setNotify(
        deviceId,
        serviceUuid,
        characteristicUuid,
        enable: true,
      );

      // Step A: Optionally configure a temporary advertising name (0x02) on
      // Buttonless Without Bonds so bootloader discovery is unambiguous.
      if (supportsAlternativeName &&
          context.alternativeAdvertisingNameEnabled) {
        final String candidateName =
            _resolveAlternativeName(context.alternativeAdvertisingName);
        final List<int> encodedName = utf8.encode(candidateName);
        final Uint8List nameBytes = encodedName.length > 20
            ? Uint8List.fromList(encodedName.sublist(0, 20))
            : Uint8List.fromList(encodedName);
        final String effectiveName =
            utf8.decode(nameBytes, allowMalformed: true);

        final Uint8List setNameCmd = Uint8List(2 + nameBytes.length);
        setNameCmd[0] = _buttonlessOpSetAdvName;
        setNameCmd[1] = nameBytes.length;
        setNameCmd.setRange(2, 2 + nameBytes.length, nameBytes);

        context.onLog(
          DfuLogLevel.application,
          'Secure DFU: Setting temporary bootloader advertising name '
          '"$effectiveName".',
        );
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          characteristicUuid,
          setNameCmd,
          withResponse: true,
        );

        final Uint8List nameResp = await queue.next(
          timeout: context.operationTimeout,
          operation: 'Buttonless Set Advertisement Name',
        );
        if (nameResp.length >= 3 &&
            nameResp[0] == _buttonlessOpResponse &&
            nameResp[1] == _buttonlessOpSetAdvName) {
          final int status = nameResp[2];
          if (status == _buttonlessStatusSuccess) {
            confirmedAltName = effectiveName;
          } else if (status == _buttonlessStatusOpNotSupported) {
            context.onLog(
              DfuLogLevel.warning,
              'Peripheral does not support temporary advertising name (0x02); '
              'falling back to standard bootloader discovery.',
            );
          } else {
            throw DfuError.remoteButtonless(
              status,
              operation: 'Set Advertisement Name',
            );
          }
        }
      }

      // Step B: Command peripheral to enter bootloader (0x01).
      context.onLog(
        DfuLogLevel.application,
        'Secure DFU: Writing Enter Bootloader (0x01).',
      );
      try {
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          characteristicUuid,
          Uint8List.fromList(<int>[_buttonlessOpEnterBootloader]),
          withResponse: true,
        );
      } catch (error) {
        if (!queue.isDisconnected) {
          final bool disconnectedSoon =
              await queue.waitForDisconnect(const Duration(seconds: 2));
          if (!disconnectedSoon) {
            throw DfuError(
              type: DfuErrorType.bleOperationFailed,
              message: 'Failed to write Buttonless Enter Bootloader: $error',
              cause: error,
            );
          }
        }
      }

      if (!queue.isDisconnected) {
        try {
          final Uint8List enterResp = await queue.next(
            timeout: const Duration(seconds: 4),
            operation: 'Buttonless Enter Bootloader',
          );
          if (enterResp.length >= 3 &&
              enterResp[0] == _buttonlessOpResponse &&
              enterResp[1] == _buttonlessOpEnterBootloader &&
              enterResp[2] != _buttonlessStatusSuccess) {
            throw DfuError.remoteButtonless(
              enterResp[2],
              operation: 'Enter Bootloader',
            );
          }
        } on DfuError catch (error) {
          if (error.type != DfuErrorType.bleDisconnected &&
              error.type != DfuErrorType.timeout) {
            rethrow;
          }
        }
      }

      final bool disconnected =
          await queue.waitForDisconnect(const Duration(seconds: 5));
      if (!disconnected) {
        try {
          await context.transport.disconnect(deviceId);
        } catch (_) {
          // Ignore best-effort disconnect failure.
        }
      }
    } finally {
      await queue.dispose();
    }

    return context.reconnectInBootloader(
      currentDeviceId: deviceId,
      expectedAlternativeName: confirmedAltName,
    );
  }

  Future<void> _flashInBootloader({
    required DfuProtocolContext context,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required Uint8List initPacket,
    required Uint8List firmware,
  }) async {
    await context.checkPauseAndAbort();

    // Negotiate ATT MTU for higher throughput; fall back safely to 20 bytes.
    final int packetSize = await _negotiatePacketSize(context, deviceId);
    context.onLog(
      DfuLogLevel.info,
      'Secure DFU: Effective packet payload size = $packetSize bytes.',
    );

    final DfuNotificationQueue queue = DfuNotificationQueue(
      transport: context.transport,
      deviceId: deviceId,
      serviceUuid: endpoints.serviceUuid,
      characteristicUuid: endpoints.controlPointUuid,
    );

    try {
      await context.transport.setNotify(
        deviceId,
        endpoints.serviceUuid,
        endpoints.controlPointUuid,
        enable: true,
      );

      // Set Packet Receipt Notification value (0x02).
      final int effectivePrn =
          (context.prnEnabled && context.prnValue > 0) ? context.prnValue : 0;
      context.onLog(
        DfuLogLevel.verbose,
        'Secure DFU: Setting PRN to $effectivePrn.',
      );
      await _writeControl(
        context: context,
        deviceId: deviceId,
        endpoints: endpoints,
        command: Uint8List.fromList(<int>[
          _opSetPrn,
          effectivePrn & 0xFF,
          (effectivePrn >> 8) & 0xFF,
        ]),
      );
      await _expectControlSuccess(
        queue: queue,
        expectedOpCode: _opSetPrn,
        timeout: context.operationTimeout,
        operation: 'Set PRN',
      );

      // Step 1: Transfer Command Object (init packet .dat).
      await _sendCommandObject(
        context: context,
        queue: queue,
        deviceId: deviceId,
        endpoints: endpoints,
        initPacket: initPacket,
        packetSize: packetSize,
        effectivePrn: effectivePrn,
      );

      // Step 2: Transfer Data Objects (firmware .bin).
      await _sendDataObjects(
        context: context,
        queue: queue,
        deviceId: deviceId,
        endpoints: endpoints,
        firmware: firmware,
        packetSize: packetSize,
        effectivePrn: effectivePrn,
      );

      // Step 3: Firmware validation & activation disconnect.
      context.onStateChanged(DfuState.validating);
      context.onStateChanged(DfuState.disconnecting);
      context.onLog(
        DfuLogLevel.application,
        'Secure DFU: Final object executed; waiting for peripheral reset.',
      );

      final bool disconnected =
          await queue.waitForDisconnect(const Duration(seconds: 3));
      if (!disconnected) {
        try {
          await context.transport.disconnect(deviceId);
        } catch (_) {
          // Best-effort cleanup disconnect.
        }
      }
    } finally {
      await queue.dispose();
    }
  }

  Future<int> _negotiatePacketSize(
    DfuProtocolContext context,
    String deviceId,
  ) async {
    if (context.disableMtuRequest) {
      return 20;
    }
    final int requestedMtu = context.mtu.clamp(23, 517);
    try {
      final int? negotiated =
          await context.transport.requestMtu(deviceId, requestedMtu);
      if (negotiated != null && negotiated >= 23) {
        return negotiated - 3;
      }
    } catch (error) {
      context.onLog(
        DfuLogLevel.warning,
        'Secure DFU: MTU request ($requestedMtu) failed ($error); '
        'falling back to 20-byte packets.',
      );
    }
    return 20;
  }

  Future<void> _sendCommandObject({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required Uint8List initPacket,
    required int packetSize,
    required int effectivePrn,
  }) async {
    await context.checkPauseAndAbort();
    context.onLog(
      DfuLogLevel.application,
      'Secure DFU: Selecting Command Object (${initPacket.length} bytes).',
    );

    final _SelectObjectResponse selected = await _selectObject(
      context: context,
      queue: queue,
      deviceId: deviceId,
      endpoints: endpoints,
      objectType: _objectTypeCommand,
    );

    if (initPacket.length > selected.maxSize) {
      throw DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Init packet size (${initPacket.length}) exceeds peripheral '
            'Command Object max size (${selected.maxSize}).',
      );
    }

    final int expectedFullCrc = DfuCrc.crc32(initPacket);

    // Attempt object resumption when enabled and checksum matches.
    if (!context.disableResume &&
        selected.offset > 0 &&
        selected.offset <= initPacket.length) {
      final int partialCrc =
          DfuCrc.crc32(Uint8List.sublistView(initPacket, 0, selected.offset));
      if (partialCrc == selected.crc32) {
        if (selected.offset == initPacket.length) {
          context.onLog(
            DfuLogLevel.info,
            'Secure DFU: Command Object already uploaded; executing directly.',
          );
          final int executeStatus = await _executeObjectStatus(
            context: context,
            queue: queue,
            deviceId: deviceId,
            endpoints: endpoints,
          );
          if (executeStatus == _resultSuccess) {
            return;
          }
        } else {
          context.onLog(
            DfuLogLevel.info,
            'Secure DFU: Resuming Command Object from offset '
            '${selected.offset}/${initPacket.length}.',
          );
          final bool resumed = await _streamAndVerifySlice(
            context: context,
            queue: queue,
            deviceId: deviceId,
            endpoints: endpoints,
            fullData: initPacket,
            startOffset: selected.offset,
            endOffset: initPacket.length,
            packetSize: packetSize,
            effectivePrn: effectivePrn,
            reportProgress: false,
          );
          if (resumed) {
            await _executeObjectOrThrow(
              context: context,
              queue: queue,
              deviceId: deviceId,
              endpoints: endpoints,
              operation: 'Execute Command Object',
            );
            return;
          }
        }
      }
    }

    // Fresh Command Object creation and transfer with retry on CRC mismatch.
    for (int attempt = 1; attempt <= _maxObjectRetries; attempt++) {
      await context.checkPauseAndAbort();
      await _createObject(
        context: context,
        queue: queue,
        deviceId: deviceId,
        endpoints: endpoints,
        objectType: _objectTypeCommand,
        size: initPacket.length,
      );

      final bool verified = await _streamAndVerifySlice(
        context: context,
        queue: queue,
        deviceId: deviceId,
        endpoints: endpoints,
        fullData: initPacket,
        startOffset: 0,
        endOffset: initPacket.length,
        packetSize: packetSize,
        effectivePrn: effectivePrn,
        reportProgress: false,
      );

      if (verified) {
        await _executeObjectOrThrow(
          context: context,
          queue: queue,
          deviceId: deviceId,
          endpoints: endpoints,
          operation: 'Execute Command Object',
        );
        context.onLog(
          DfuLogLevel.info,
          'Secure DFU: Command Object executed '
          '(CRC=0x${expectedFullCrc.toRadixString(16)}).',
        );
        return;
      }

      context.onLog(
        DfuLogLevel.warning,
        'Secure DFU: Command Object checksum mismatch '
        '(attempt $attempt/$_maxObjectRetries).',
      );
    }

    throw const DfuError(
      type: DfuErrorType.crcMismatch,
      message: 'Secure DFU Command Object failed CRC verification after '
          '$_maxObjectRetries attempts.',
    );
  }

  Future<void> _sendDataObjects({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required Uint8List firmware,
    required int packetSize,
    required int effectivePrn,
  }) async {
    await context.checkPauseAndAbort();
    context.onStateChanged(DfuState.uploading);
    context.onDfuProcessStarted();

    final _SelectObjectResponse selected = await _selectObject(
      context: context,
      queue: queue,
      deviceId: deviceId,
      endpoints: endpoints,
      objectType: _objectTypeData,
    );

    final int maxObjectSize = selected.maxSize;
    if (maxObjectSize <= 0) {
      throw const DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Peripheral reported invalid Secure DFU max object size (0).',
      );
    }

    int bytesSent = 0;

    // Handle object-level resumption if a prior session was interrupted.
    if (!context.disableResume &&
        selected.offset > 0 &&
        selected.offset <= firmware.length) {
      final int expectedResumeCrc =
          DfuCrc.crc32(Uint8List.sublistView(firmware, 0, selected.offset));
      if (expectedResumeCrc == selected.crc32) {
        final bool atObjectBoundary = (selected.offset % maxObjectSize == 0) ||
            (selected.offset == firmware.length);

        if (atObjectBoundary) {
          context.onLog(
            DfuLogLevel.info,
            'Secure DFU: Resuming Data Object at executed boundary '
            '${selected.offset}/${firmware.length}.',
          );
          final int executeStatus = await _executeObjectStatus(
            context: context,
            queue: queue,
            deviceId: deviceId,
            endpoints: endpoints,
            tolerateImmediateDisconnect: selected.offset == firmware.length,
          );
          if (executeStatus == _resultSuccess ||
              executeStatus == _resultInvalidObject) {
            bytesSent = selected.offset;
            context.onBytesSent(bytesSent, firmware.length);
          }
        } else {
          final int objectIndex = selected.offset ~/ maxObjectSize;
          final int objectEnd = min(
            (objectIndex + 1) * maxObjectSize,
            firmware.length,
          );
          context.onLog(
            DfuLogLevel.info,
            'Secure DFU: Completing partial Data Object '
            '${selected.offset}..$objectEnd / ${firmware.length}.',
          );
          context.onBytesSent(selected.offset, firmware.length);
          final bool verified = await _streamAndVerifySlice(
            context: context,
            queue: queue,
            deviceId: deviceId,
            endpoints: endpoints,
            fullData: firmware,
            startOffset: selected.offset,
            endOffset: objectEnd,
            packetSize: packetSize,
            effectivePrn: effectivePrn,
            reportProgress: true,
          );
          if (verified) {
            await _executeObjectOrThrow(
              context: context,
              queue: queue,
              deviceId: deviceId,
              endpoints: endpoints,
              operation: 'Execute Resumed Data Object',
              tolerateImmediateDisconnect: objectEnd == firmware.length,
            );
            bytesSent = objectEnd;
          } else {
            // Roll back to the last executed object boundary so the main loop
            // re-creates and re-uploads this unexecuted object cleanly.
            bytesSent = objectIndex * maxObjectSize;
          }
        }
      } else {
        // Unexecuted partial tail was corrupted; roll back to last executed boundary.
        bytesSent = (selected.offset ~/ maxObjectSize) * maxObjectSize;
        context.onLog(
          DfuLogLevel.warning,
          'Secure DFU: Interrupted Data Object CRC mismatch at offset '
          '${selected.offset}; resuming from executed boundary $bytesSent.',
        );
      }
    }

    if (bytesSent == 0) {
      context.onBytesSent(0, firmware.length);
    }

    while (bytesSent < firmware.length) {
      await context.checkPauseAndAbort();
      final int objectSize = min(maxObjectSize, firmware.length - bytesSent);
      final int objectEnd = bytesSent + objectSize;
      final bool isLastObject = objectEnd == firmware.length;

      bool objectCommitted = false;

      for (int attempt = 1; attempt <= _maxObjectRetries; attempt++) {
        await context.checkPauseAndAbort();

        if (context.prepareDataObjectDelay > Duration.zero) {
          await Future<void>.delayed(context.prepareDataObjectDelay);
        }

        await _createObject(
          context: context,
          queue: queue,
          deviceId: deviceId,
          endpoints: endpoints,
          objectType: _objectTypeData,
          size: objectSize,
        );

        final bool verified = await _streamAndVerifySlice(
          context: context,
          queue: queue,
          deviceId: deviceId,
          endpoints: endpoints,
          fullData: firmware,
          startOffset: bytesSent,
          endOffset: objectEnd,
          packetSize: packetSize,
          effectivePrn: effectivePrn,
          reportProgress: true,
        );

        if (!verified) {
          context.onLog(
            DfuLogLevel.warning,
            'Secure DFU: Data Object [$bytesSent..$objectEnd] CRC/offset '
            'mismatch (attempt $attempt/$_maxObjectRetries); retrying object.',
          );
          continue;
        }

        await _executeObjectOrThrow(
          context: context,
          queue: queue,
          deviceId: deviceId,
          endpoints: endpoints,
          operation: 'Execute Data Object',
          tolerateImmediateDisconnect: isLastObject,
        );

        bytesSent = objectEnd;
        objectCommitted = true;
        break;
      }

      if (!objectCommitted) {
        throw DfuError(
          type: DfuErrorType.crcMismatch,
          message: 'Secure DFU Data Object at offset $bytesSent failed '
              'CRC verification after $_maxObjectRetries attempts.',
        );
      }
    }
  }

  /// Streams `fullData[startOffset..endOffset]` over the Packet characteristic,
  /// honoring PRN checks and performing final checksum verification.
  ///
  /// Returns `true` if offset and cumulative CRC-32 match, or `false` if a
  /// mismatch occurred so the caller can retry creating the object.
  Future<bool> _streamAndVerifySlice({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required Uint8List fullData,
    required int startOffset,
    required int endOffset,
    required int packetSize,
    required int effectivePrn,
    required bool reportProgress,
  }) async {
    int cursor = startOffset;
    int packetsSentInSlice = 0;
    int runningCrc = startOffset == 0
        ? 0
        : DfuCrc.crc32(Uint8List.sublistView(fullData, 0, startOffset));

    while (cursor < endOffset) {
      await context.checkPauseAndAbort();

      final int nextCursor = min(cursor + packetSize, endOffset);
      final Uint8List chunk =
          Uint8List.sublistView(fullData, cursor, nextCursor);

      await context.transport.writeCharacteristic(
        deviceId,
        endpoints.serviceUuid,
        endpoints.packetUuid,
        chunk,
        withResponse: false,
      );

      runningCrc = DfuCrc.crc32(chunk, previousCrc: runningCrc);
      cursor = nextCursor;
      packetsSentInSlice += 1;

      if (reportProgress) {
        context.onBytesSent(cursor, fullData.length);
      }

      if (context.packetDelay > Duration.zero && cursor < endOffset) {
        await Future<void>.delayed(context.packetDelay);
      }

      // When PRN triggers, wait for the unsolicited Checksum response.
      if (effectivePrn > 0 && packetsSentInSlice % effectivePrn == 0) {
        final _ChecksumResponse prnResp = await _awaitChecksumResponse(
          queue: queue,
          timeout: context.operationTimeout,
          operation: 'PRN Checksum',
        );
        if (prnResp.offset != cursor || prnResp.crc32 != runningCrc) {
          context.onLog(
            DfuLogLevel.warning,
            'Secure DFU PRN mismatch: expected (offset=$cursor, '
            'crc=0x${runningCrc.toRadixString(16)}), got '
            '(offset=${prnResp.offset}, crc=0x${prnResp.crc32.toRadixString(16)}).',
          );
          return false;
        }
      }
    }

    // If the final packet already triggered a PRN checksum response, no extra
    // Calculate Checksum command is needed.
    if (effectivePrn > 0 &&
        packetsSentInSlice > 0 &&
        packetsSentInSlice % effectivePrn == 0) {
      return true;
    }

    await _writeControl(
      context: context,
      deviceId: deviceId,
      endpoints: endpoints,
      command: Uint8List.fromList(<int>[_opCalculateChecksum]),
    );
    final _ChecksumResponse checksum = await _awaitChecksumResponse(
      queue: queue,
      timeout: context.operationTimeout,
      operation: 'Calculate Checksum',
    );
    return checksum.offset == endOffset && checksum.crc32 == runningCrc;
  }

  Future<_SelectObjectResponse> _selectObject({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required int objectType,
  }) async {
    await _writeControl(
      context: context,
      deviceId: deviceId,
      endpoints: endpoints,
      command: Uint8List.fromList(<int>[_opSelectObject, objectType]),
    );
    final Uint8List response = await _expectControlSuccess(
      queue: queue,
      expectedOpCode: _opSelectObject,
      timeout: context.operationTimeout,
      operation: 'Select Object ($objectType)',
    );
    if (response.length < 15) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Truncated Secure DFU Select Object response: $response',
      );
    }
    final ByteData view = ByteData.sublistView(response);
    return _SelectObjectResponse(
      maxSize: view.getUint32(3, Endian.little),
      offset: view.getUint32(7, Endian.little),
      crc32: view.getUint32(11, Endian.little),
    );
  }

  Future<void> _createObject({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required int objectType,
    required int size,
  }) async {
    final ByteData cmd = ByteData(6);
    cmd.setUint8(0, _opCreateObject);
    cmd.setUint8(1, objectType);
    cmd.setUint32(2, size, Endian.little);

    await _writeControl(
      context: context,
      deviceId: deviceId,
      endpoints: endpoints,
      command: cmd.buffer.asUint8List(),
    );
    await _expectControlSuccess(
      queue: queue,
      expectedOpCode: _opCreateObject,
      timeout: context.operationTimeout,
      operation: 'Create Object ($objectType, $size B)',
    );
  }

  Future<int> _executeObjectStatus({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    bool tolerateImmediateDisconnect = false,
  }) async {
    try {
      await _writeControl(
        context: context,
        deviceId: deviceId,
        endpoints: endpoints,
        command: Uint8List.fromList(<int>[_opExecuteObject]),
      );
    } catch (error) {
      if (tolerateImmediateDisconnect && queue.isDisconnected) {
        return _resultSuccess;
      }
      rethrow;
    }

    try {
      final Uint8List response = await queue.next(
        timeout: context.operationTimeout,
        operation: 'Secure DFU Execute Object',
      );
      if (response.length < 3 ||
          response[0] != _opResponseCode ||
          response[1] != _opExecuteObject) {
        throw DfuError(
          type: DfuErrorType.bleOperationFailed,
          message: 'Unexpected Execute Object response: $response',
        );
      }
      return response[2];
    } on DfuError catch (error) {
      if (tolerateImmediateDisconnect &&
          error.type == DfuErrorType.bleDisconnected) {
        return _resultSuccess;
      }
      rethrow;
    }
  }

  Future<void> _executeObjectOrThrow({
    required DfuProtocolContext context,
    required DfuNotificationQueue queue,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required String operation,
    bool tolerateImmediateDisconnect = false,
  }) async {
    try {
      await _writeControl(
        context: context,
        deviceId: deviceId,
        endpoints: endpoints,
        command: Uint8List.fromList(<int>[_opExecuteObject]),
      );
    } catch (error) {
      if (tolerateImmediateDisconnect && queue.isDisconnected) {
        return;
      }
      rethrow;
    }

    try {
      await _expectControlSuccess(
        queue: queue,
        expectedOpCode: _opExecuteObject,
        timeout: context.operationTimeout,
        operation: operation,
      );
    } on DfuError catch (error) {
      if (tolerateImmediateDisconnect &&
          error.type == DfuErrorType.bleDisconnected) {
        return;
      }
      rethrow;
    }
  }

  Future<_ChecksumResponse> _awaitChecksumResponse({
    required DfuNotificationQueue queue,
    required Duration timeout,
    required String operation,
  }) async {
    final Uint8List response = await _expectControlSuccess(
      queue: queue,
      expectedOpCode: _opCalculateChecksum,
      timeout: timeout,
      operation: operation,
    );
    if (response.length < 11) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Truncated Secure DFU Checksum response: $response',
      );
    }
    final ByteData view = ByteData.sublistView(response);
    return _ChecksumResponse(
      offset: view.getUint32(3, Endian.little),
      crc32: view.getUint32(7, Endian.little),
    );
  }

  Future<Uint8List> _expectControlSuccess({
    required DfuNotificationQueue queue,
    required int expectedOpCode,
    required Duration timeout,
    required String operation,
  }) async {
    final Uint8List response = await queue.next(
      timeout: timeout,
      operation: 'Secure DFU $operation',
    );
    if (response.length < 3 || response[0] != _opResponseCode) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Unexpected Secure DFU response for $operation: $response',
      );
    }
    if (response[1] != expectedOpCode) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Mismatched Secure DFU response opcode for $operation: '
            'expected 0x${expectedOpCode.toRadixString(16)}, '
            'got 0x${response[1].toRadixString(16)}.',
      );
    }
    final int status = response[2];
    if (status == _resultSuccess) {
      return response;
    }
    if (status == _resultExtendedError && response.length >= 4) {
      throw DfuError.remoteSecureExtended(response[3], operation: operation);
    }
    throw DfuError.remoteSecure(status, operation: operation);
  }

  Future<void> _writeControl({
    required DfuProtocolContext context,
    required String deviceId,
    required _SecureBootloaderEndpoints endpoints,
    required Uint8List command,
  }) {
    return context.transport.writeCharacteristic(
      deviceId,
      endpoints.serviceUuid,
      endpoints.controlPointUuid,
      command,
      withResponse: true,
    );
  }

  static String _resolveAlternativeName(String? explicitName) {
    if (explicitName != null && explicitName.trim().isNotEmpty) {
      return explicitName.trim();
    }
    final Random random = Random();
    final int suffix = 10000 + random.nextInt(90000);
    return 'Dfu$suffix';
  }
}

class _SecureBootloaderEndpoints {
  const _SecureBootloaderEndpoints({
    required this.serviceUuid,
    required this.controlPointUuid,
    required this.packetUuid,
  });

  final String serviceUuid;
  final String controlPointUuid;
  final String packetUuid;
}

class _SelectObjectResponse {
  const _SelectObjectResponse({
    required this.maxSize,
    required this.offset,
    required this.crc32,
  });

  final int maxSize;
  final int offset;
  final int crc32;
}

class _ChecksumResponse {
  const _ChecksumResponse({
    required this.offset,
    required this.crc32,
  });

  final int offset;
  final int crc32;
}
