import 'dart:async';
import 'dart:typed_data';

import '../model/dfu_error.dart';
import '../model/dfu_firmware.dart';
import '../model/dfu_log_level.dart';
import '../model/dfu_state.dart';
import '../transport/dfu_ble_transport.dart';
import 'dfu_protocol_session.dart';
import 'dfu_uuids.dart';
import 'dfu_zip_parser.dart';

/// Executes Nordic Semiconductor Legacy DFU (`0x1530`) firmware transfers.
///
/// Supports both:
/// - Application-mode jump to bootloader (`0x01 <typeMask>` on `0x1531`)
///   followed by bootloader scan & reconnection.
/// - Bootloader-mode transfer: Start DFU (`0x01`) + 12-byte size header,
///   Init Packet (`0x02`), PRN setup (`0x08`), Receive Firmware (`0x03`) in
///   20-byte chunks, Validate (`0x04`), and Activate & Reset (`0x05`).
class LegacyDfuExecutor {
  /// Creates a [LegacyDfuExecutor].
  const LegacyDfuExecutor();

  static const int _opStartDfu = 0x01;
  static const int _opInitDfuParams = 0x02;
  static const int _opReceiveFirmwareImage = 0x03;
  static const int _opValidateFirmware = 0x04;
  static const int _opActivateAndReset = 0x05;
  static const int _opReset = 0x06;
  static const int _opPacketReceiptNotificationRequest = 0x08;
  static const int _opResponseCode = 0x10;
  static const int _opPacketReceiptNotification = 0x11;

  static const int _initParamReceive = 0x00;
  static const int _initParamComplete = 0x01;
  static const int _statusSuccess = 0x01;
  static const int _legacyPacketSize = 20;

  /// Runs Legacy DFU for [part] on the currently connected [deviceId].
  ///
  /// Returns the final connected [deviceId] used during bootloader flashing
  /// (which may differ from the input [deviceId] after jumping to bootloader).
  Future<String> executePart({
    required DfuProtocolContext context,
    required String deviceId,
    required List<DfuGattService> services,
    required DfuFirmwarePart part,
  }) async {
    String activeDeviceId = deviceId;
    List<DfuGattService> activeServices = services;

    DfuGattService? legacyService =
        DfuUuids.findService(activeServices, context.uuids.legacyServiceUuid);
    if (legacyService == null) {
      throw const DfuError(
        type: DfuErrorType.serviceNotFound,
        message: 'Legacy DFU service (0x1530) not found on peripheral.',
      );
    }

    DfuGattCharacteristic? controlPoint = DfuUuids.findCharacteristic(
      legacyService,
      context.uuids.legacyControlPointUuid,
    );
    if (controlPoint == null) {
      throw const DfuError(
        type: DfuErrorType.characteristicNotFound,
        message: 'Legacy DFU Control Point (0x1531) characteristic not found.',
      );
    }

    DfuGattCharacteristic? packetChar = DfuUuids.findCharacteristic(
      legacyService,
      context.uuids.legacyPacketUuid,
    );
    final DfuGattCharacteristic? versionChar = DfuUuids.findCharacteristic(
      legacyService,
      context.uuids.legacyVersionUuid,
    );

    final int? dfuVersion = await _readVersion(
      context: context,
      deviceId: activeDeviceId,
      serviceUuid: legacyService.uuid,
      versionChar: versionChar,
    );

    // Determine whether the device is still in Application mode and needs a
    // jump command to reboot into the DFU Bootloader.
    final bool needsBootloaderJump = packetChar == null ||
        (!context.forceDfu && dfuVersion != null && dfuVersion == 0x0001);

    if (needsBootloaderJump) {
      context.onLog(
        DfuLogLevel.info,
        'Legacy DFU device appears to be in application mode '
        '(version=${dfuVersion ?? 'unknown'}, hasPacket=${packetChar != null}); '
        'requesting jump to bootloader.',
      );
      final DfuBootloaderConnection bootloader = await _jumpToBootloader(
        context: context,
        deviceId: activeDeviceId,
        serviceUuid: legacyService.uuid,
        controlPointUuid: controlPoint.uuid,
        typeMask: part.type.legacyMask,
      );
      activeDeviceId = bootloader.deviceId;
      activeServices = bootloader.services;

      legacyService = DfuUuids.findService(
        activeServices,
        context.uuids.legacyServiceUuid,
      );
      if (legacyService == null) {
        throw const DfuError(
          type: DfuErrorType.serviceNotFound,
          message: 'Legacy DFU service (0x1530) not found after bootloader '
              'reconnection.',
        );
      }
      controlPoint = DfuUuids.findCharacteristic(
        legacyService,
        context.uuids.legacyControlPointUuid,
      );
      packetChar = DfuUuids.findCharacteristic(
        legacyService,
        context.uuids.legacyPacketUuid,
      );
      if (controlPoint == null || packetChar == null) {
        throw const DfuError(
          type: DfuErrorType.characteristicNotFound,
          message: 'Legacy DFU bootloader characteristics (0x1531/0x1532) '
              'missing after reconnection.',
        );
      }
    }

    await _flashInBootloader(
      context: context,
      deviceId: activeDeviceId,
      serviceUuid: legacyService.uuid,
      controlPointUuid: controlPoint.uuid,
      packetUuid: packetChar.uuid,
      part: part,
    );

    return activeDeviceId;
  }

  Future<int?> _readVersion({
    required DfuProtocolContext context,
    required String deviceId,
    required String serviceUuid,
    required DfuGattCharacteristic? versionChar,
  }) async {
    if (versionChar == null) {
      return null;
    }
    try {
      final Uint8List bytes = await context.transport.readCharacteristic(
        deviceId,
        serviceUuid,
        versionChar.uuid,
      );
      if (bytes.length >= 2) {
        final int version = (bytes[0] & 0xFF) | ((bytes[1] & 0xFF) << 8);
        context.onLog(
          DfuLogLevel.verbose,
          'Legacy DFU version characteristic read: 0x'
          '${version.toRadixString(16).padLeft(4, '0')}',
        );
        return version;
      }
    } catch (error) {
      context.onLog(
        DfuLogLevel.warning,
        'Unable to read Legacy DFU version characteristic: $error',
      );
    }
    return null;
  }

  Future<DfuBootloaderConnection> _jumpToBootloader({
    required DfuProtocolContext context,
    required String deviceId,
    required String serviceUuid,
    required String controlPointUuid,
    required int typeMask,
  }) async {
    context.onStateChanged(DfuState.enablingDfuMode);

    final DfuNotificationQueue queue = DfuNotificationQueue(
      transport: context.transport,
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: controlPointUuid,
    );

    try {
      await context.transport.setNotify(
        deviceId,
        serviceUuid,
        controlPointUuid,
        enable: true,
      );

      final Uint8List jumpCommand = Uint8List.fromList(
        <int>[_opStartDfu, typeMask & 0xFF],
      );
      context.onLog(
        DfuLogLevel.application,
        'Sending Legacy DFU jump-to-bootloader command '
        '[0x01, 0x${typeMask.toRadixString(16).padLeft(2, '0')}].',
      );

      try {
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          controlPointUuid,
          jumpCommand,
          withResponse: true,
        );
      } catch (error) {
        // Many Legacy DFU applications reset immediately upon receiving
        // [0x01, 0x04] before sending a GATT write response.
        if (!queue.isDisconnected) {
          final bool disconnectedSoon =
              await queue.waitForDisconnect(const Duration(seconds: 2));
          if (!disconnectedSoon) {
            throw DfuError(
              type: DfuErrorType.bleOperationFailed,
              message: 'Failed to write Legacy DFU jump command: $error',
              cause: error,
            );
          }
        }
      }

      // If the device did not immediately disconnect, wait briefly for either
      // a response notification or disconnection.
      if (!queue.isDisconnected) {
        try {
          final Uint8List response = await queue.next(
            timeout: const Duration(seconds: 3),
            operation: 'Legacy DFU jump response',
          );
          if (response.length >= 3 &&
              response[0] == _opResponseCode &&
              response[1] == _opStartDfu &&
              response[2] != _statusSuccess) {
            throw DfuError.remoteLegacy(
              response[2],
              operation: 'jump to bootloader',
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
          // Ignore best-effort disconnect error.
        }
      }
    } finally {
      await queue.dispose();
    }

    return context.reconnectInBootloader(
      currentDeviceId: deviceId,
      expectedAlternativeName: null,
    );
  }

  Future<void> _flashInBootloader({
    required DfuProtocolContext context,
    required String deviceId,
    required String serviceUuid,
    required String controlPointUuid,
    required String packetUuid,
    required DfuFirmwarePart part,
  }) async {
    await context.checkPauseAndAbort();

    final DfuNotificationQueue queue = DfuNotificationQueue(
      transport: context.transport,
      deviceId: deviceId,
      serviceUuid: serviceUuid,
      characteristicUuid: controlPointUuid,
    );

    try {
      await context.transport.setNotify(
        deviceId,
        serviceUuid,
        controlPointUuid,
        enable: true,
      );

      // Step 1: Start DFU (0x01 + typeMask) followed by 12-byte image sizes.
      context.onLog(
        DfuLogLevel.application,
        'Legacy DFU: Starting transfer '
        '(type=${part.type.name}, sd=${part.softdeviceSize}, '
        'bl=${part.bootloaderSize}, app=${part.applicationSize}).',
      );
      await context.transport.writeCharacteristic(
        deviceId,
        serviceUuid,
        controlPointUuid,
        Uint8List.fromList(<int>[_opStartDfu, part.type.legacyMask]),
        withResponse: true,
      );

      final ByteData sizeHeader = ByteData(12);
      sizeHeader.setUint32(0, part.softdeviceSize, Endian.little);
      sizeHeader.setUint32(4, part.bootloaderSize, Endian.little);
      sizeHeader.setUint32(8, part.applicationSize, Endian.little);

      await context.transport.writeCharacteristic(
        deviceId,
        serviceUuid,
        packetUuid,
        sizeHeader.buffer.asUint8List(),
        withResponse: false,
      );

      await _expectResponse(
        queue: queue,
        expectedOpCode: _opStartDfu,
        timeout: context.operationTimeout,
        operation: 'Start DFU',
      );

      // Step 2: Init Packet (0x02 0x00 -> chunks -> 0x02 0x01).
      await context.checkPauseAndAbort();
      final Uint8List initBytes = part.initPacketBytes ??
          DfuZipParser.buildLegacyInitPacket(part.binaryBytes);
      if (initBytes.isNotEmpty) {
        context.onLog(
          DfuLogLevel.application,
          'Legacy DFU: Sending init packet (${initBytes.length} bytes).',
        );
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          controlPointUuid,
          Uint8List.fromList(<int>[_opInitDfuParams, _initParamReceive]),
          withResponse: true,
        );

        for (int offset = 0;
            offset < initBytes.length;
            offset += _legacyPacketSize) {
          final int end = (offset + _legacyPacketSize < initBytes.length)
              ? offset + _legacyPacketSize
              : initBytes.length;
          final Uint8List chunk = Uint8List.sublistView(initBytes, offset, end);
          await context.transport.writeCharacteristic(
            deviceId,
            serviceUuid,
            packetUuid,
            chunk,
            withResponse: false,
          );
          if (context.packetDelay > Duration.zero) {
            await Future<void>.delayed(context.packetDelay);
          }
        }

        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          controlPointUuid,
          Uint8List.fromList(<int>[_opInitDfuParams, _initParamComplete]),
          withResponse: true,
        );

        await _expectResponse(
          queue: queue,
          expectedOpCode: _opInitDfuParams,
          timeout: context.operationTimeout,
          operation: 'Init Packet',
        );
      }

      // Step 3: Set Packet Receipt Notification interval (0x08).
      final int effectivePrn =
          (context.prnEnabled && context.prnValue > 0) ? context.prnValue : 0;
      if (effectivePrn > 0) {
        context.onLog(
          DfuLogLevel.verbose,
          'Legacy DFU: Setting PRN value to $effectivePrn.',
        );
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          controlPointUuid,
          Uint8List.fromList(<int>[
            _opPacketReceiptNotificationRequest,
            effectivePrn & 0xFF,
            (effectivePrn >> 8) & 0xFF,
          ]),
          withResponse: true,
        );
      }

      // Step 4: Receive Firmware Image (0x03) and stream 20-byte packets.
      await context.checkPauseAndAbort();
      context.onStateChanged(DfuState.uploading);
      context.onDfuProcessStarted();
      context.onBytesSent(0, part.binaryBytes.length);

      await context.transport.writeCharacteristic(
        deviceId,
        serviceUuid,
        controlPointUuid,
        Uint8List.fromList(<int>[_opReceiveFirmwareImage]),
        withResponse: true,
      );

      final Uint8List firmware = part.binaryBytes;
      int bytesSent = 0;
      int packetsSincePrn = 0;

      while (bytesSent < firmware.length) {
        await context.checkPauseAndAbort();

        final int end = (bytesSent + _legacyPacketSize < firmware.length)
            ? bytesSent + _legacyPacketSize
            : firmware.length;
        final Uint8List packet =
            Uint8List.sublistView(firmware, bytesSent, end);

        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          packetUuid,
          packet,
          withResponse: false,
        );

        bytesSent = end;
        packetsSincePrn += 1;
        context.onBytesSent(bytesSent, firmware.length);

        if (context.packetDelay > Duration.zero &&
            bytesSent < firmware.length) {
          await Future<void>.delayed(context.packetDelay);
        }

        // Wait for PRN receipt when a batch completes before the final packet.
        if (effectivePrn > 0 &&
            packetsSincePrn >= effectivePrn &&
            bytesSent < firmware.length) {
          packetsSincePrn = 0;
          await _awaitPrnNotification(
            queue: queue,
            expectedBytesSent: bytesSent,
            timeout: context.operationTimeout,
          );
        }
      }

      // Wait for final Receive Firmware Image response, tolerating an optional
      // trailing PRN notification if total packet count was a multiple of PRN.
      await _expectReceiveFirmwareComplete(
        queue: queue,
        totalBytes: firmware.length,
        timeout: context.operationTimeout,
      );

      // Step 5: Validate Firmware (0x04).
      await context.checkPauseAndAbort();
      context.onStateChanged(DfuState.validating);
      context.onLog(
        DfuLogLevel.application,
        'Legacy DFU: Validating firmware image.',
      );
      await context.transport.writeCharacteristic(
        deviceId,
        serviceUuid,
        controlPointUuid,
        Uint8List.fromList(<int>[_opValidateFirmware]),
        withResponse: true,
      );
      await _expectResponse(
        queue: queue,
        expectedOpCode: _opValidateFirmware,
        timeout: context.operationTimeout,
        operation: 'Validate Firmware',
      );

      // Step 6: Activate Image and Reset (0x05).
      context.onStateChanged(DfuState.disconnecting);
      context.onLog(
        DfuLogLevel.application,
        'Legacy DFU: Activating image and resetting peripheral.',
      );
      try {
        await context.transport.writeCharacteristic(
          deviceId,
          serviceUuid,
          controlPointUuid,
          Uint8List.fromList(<int>[_opActivateAndReset]),
          withResponse: true,
        );
      } catch (error) {
        // Devices frequently disconnect immediately when activating firmware.
        if (!queue.isDisconnected) {
          final bool disconnectedSoon =
              await queue.waitForDisconnect(const Duration(seconds: 2));
          if (!disconnectedSoon) {
            throw DfuError(
              type: DfuErrorType.bleOperationFailed,
              message: 'Failed to send Activate & Reset command: $error',
              cause: error,
            );
          }
        }
      }

      final bool disconnected =
          await queue.waitForDisconnect(const Duration(seconds: 3));
      if (!disconnected) {
        try {
          await context.transport.disconnect(deviceId);
        } catch (_) {
          // Best-effort cleanup disconnect.
        }
      }
    } on DfuError catch (error) {
      if (error.type == DfuErrorType.aborted) {
        await _sendBestEffortReset(
          context: context,
          deviceId: deviceId,
          serviceUuid: serviceUuid,
          controlPointUuid: controlPointUuid,
        );
      }
      rethrow;
    } finally {
      await queue.dispose();
    }
  }

  Future<void> _sendBestEffortReset({
    required DfuProtocolContext context,
    required String deviceId,
    required String serviceUuid,
    required String controlPointUuid,
  }) async {
    try {
      await context.transport.writeCharacteristic(
        deviceId,
        serviceUuid,
        controlPointUuid,
        Uint8List.fromList(<int>[_opReset]),
        withResponse: true,
      );
    } catch (_) {
      // Ignore errors while aborting.
    }
  }

  Future<void> _expectResponse({
    required DfuNotificationQueue queue,
    required int expectedOpCode,
    required Duration timeout,
    required String operation,
  }) async {
    final Uint8List response = await queue.next(
      timeout: timeout,
      operation: 'Legacy DFU $operation',
    );
    if (response.length < 3 || response[0] != _opResponseCode) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Unexpected Legacy DFU response for $operation: $response',
      );
    }
    if (response[1] != expectedOpCode) {
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Mismatched Legacy DFU response opcode for $operation: '
            'expected 0x${expectedOpCode.toRadixString(16)}, '
            'got 0x${response[1].toRadixString(16)}.',
      );
    }
    final int status = response[2];
    if (status != _statusSuccess) {
      throw DfuError.remoteLegacy(status, operation: operation);
    }
  }

  Future<void> _awaitPrnNotification({
    required DfuNotificationQueue queue,
    required int expectedBytesSent,
    required Duration timeout,
  }) async {
    final Uint8List response = await queue.next(
      timeout: timeout,
      operation: 'Legacy DFU PRN',
    );
    if (response.isEmpty) {
      throw const DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Received empty Legacy DFU PRN notification.',
      );
    }

    if (response[0] == _opPacketReceiptNotification && response.length >= 5) {
      final ByteData view = ByteData.sublistView(response);
      final int reportedBytes = view.getUint32(1, Endian.little);
      if (reportedBytes != expectedBytesSent) {
        throw DfuError(
          type: DfuErrorType.bytesCountMismatch,
          message: 'Legacy DFU PRN byte count mismatch: '
              'expected $expectedBytesSent, device reported $reportedBytes.',
        );
      }
      return;
    }

    if (response[0] == _opResponseCode && response.length >= 3) {
      throw DfuError.remoteLegacy(
        response[2],
        operation: 'Receive Firmware Image',
      );
    }

    throw DfuError(
      type: DfuErrorType.bleOperationFailed,
      message: 'Unexpected Legacy DFU packet during upload: $response',
    );
  }

  Future<void> _expectReceiveFirmwareComplete({
    required DfuNotificationQueue queue,
    required int totalBytes,
    required Duration timeout,
  }) async {
    while (true) {
      final Uint8List response = await queue.next(
        timeout: timeout,
        operation: 'Legacy DFU Receive Firmware completion',
      );
      if (response.isEmpty) {
        throw const DfuError(
          type: DfuErrorType.bleOperationFailed,
          message: 'Empty notification received while awaiting upload finish.',
        );
      }
      if (response[0] == _opPacketReceiptNotification && response.length >= 5) {
        final ByteData view = ByteData.sublistView(response);
        final int reportedBytes = view.getUint32(1, Endian.little);
        if (reportedBytes != totalBytes) {
          throw DfuError(
            type: DfuErrorType.bytesCountMismatch,
            message: 'Final Legacy DFU PRN byte count mismatch: '
                'expected $totalBytes, device reported $reportedBytes.',
          );
        }
        // Trailing PRN verified; now wait for the [0x10, 0x03, status] packet.
        continue;
      }
      if (response[0] == _opResponseCode &&
          response.length >= 3 &&
          response[1] == _opReceiveFirmwareImage) {
        final int status = response[2];
        if (status != _statusSuccess) {
          throw DfuError.remoteLegacy(
            status,
            operation: 'Receive Firmware Image',
          );
        }
        return;
      }
      throw DfuError(
        type: DfuErrorType.bleOperationFailed,
        message: 'Unexpected Legacy DFU completion response: $response',
      );
    }
  }
}
