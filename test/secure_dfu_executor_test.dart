import 'dart:async';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

import 'fake_dfu_ble_transport.dart';

void main() {
  group('SecureDfuExecutor end-to-end', () {
    test(
        'Buttonless Without Bonds sets temporary name (0x02), enters bootloader (0x01), negotiates MTU, and flashes multi-object firmware',
        () async {
      final Uint8List initDat =
          Uint8List.fromList(<int>[0x12, 0x34, 0x56, 0x78]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(700, (int i) => (i * 29 + 3) & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'app-secure-1',
        initialMode: FakePeripheralMode.secureButtonlessWithoutBonds,
        bootloaderDeviceId: 'boot-secure-random-id',
        bootloaderRssi: -75, // Below -65 dBm, proving Tier 1 alt-name matched!
        negotiatedMtu: 103, // 100-byte packets
        secureMaxObjectSize: 256,
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'app-secure-1',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .setAlternativeAdvertisingNameEnabled(true)
          .setAlternativeAdvertisingName('DfuTest99')
          .setPacketsReceiptNotificationsEnabled(true)
          .setPacketsReceiptNotificationsValue(2)
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      // Buttonless writes must include 0x02 (Set Name) followed by 0x01 (Enter Bootloader).
      expect(transport.buttonlessWrites, hasLength(2));
      expect(transport.buttonlessWrites[0][0], equals(0x02));
      expect(transport.buttonlessWrites[1], equals(<int>[0x01]));
      expect(transport.completedInitPackets.first, equals(initDat));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test(
        'Buttonless Without Bonds skips 0x02 when alternativeAdvertisingNameEnabled is false',
        () async {
      final Uint8List initDat = Uint8List.fromList(<int>[0xAA, 0xBB, 0xCC]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(300, (int i) => i & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'app-mc1-like',
        initialMode: FakePeripheralMode.secureButtonlessWithoutBonds,
        bootloaderDeviceId: 'boot-mc1-like',
        bootloaderDefaultName: 'DfuTarg',
        bootloaderRssi: -50,
        failMtuRequest: true, // Verify graceful fallback to 20-byte packets.
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'app-mc1-like',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .setAlternativeAdvertisingNameEnabled(false)
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      expect(transport.buttonlessWrites, hasLength(1));
      expect(transport.buttonlessWrites.first, equals(<int>[0x01]));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('Buttonless With Bonds (8EC90004) jumps directly without setting name',
        () async {
      final Uint8List initDat = Uint8List.fromList(<int>[1, 2, 3, 4]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(260, (int i) => (i * 3) & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'bonded-device-id',
        initialMode: FakePeripheralMode.secureButtonlessWithBonds,
        bootloaderDeviceId: 'bonded-device-id',
        bootloaderRssi: -70,
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'bonded-device-id',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .setRebootTime(Duration.zero)
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue);
      expect(transport.buttonlessWrites, hasLength(1));
      expect(transport.buttonlessWrites.first, equals(<int>[0x01]));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('Experimental Buttonless (8E400001) requires opt-in flag', () async {
      final Uint8List initDat = Uint8List.fromList(<int>[1, 2, 3]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(128, (int i) => i),
      );

      // Disabled by default -> deviceNotSupported
      final FakeDfuBleTransport blockedTransport = FakeDfuBleTransport(
        initialDeviceId: 'exp-dev',
        initialMode: FakePeripheralMode.secureExperimentalButtonless,
      );
      final DfuResult blockedResult = await DfuServiceInitiator(
        'exp-dev',
        bleTransport: blockedTransport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .start()
          .done;
      await blockedTransport.dispose();

      expect(blockedResult.isFailed, isTrue);
      expect(
        blockedResult.error?.type,
        equals(DfuErrorType.deviceNotSupported),
      );

      // Opted in -> succeeds
      final FakeDfuBleTransport allowedTransport = FakeDfuBleTransport(
        initialDeviceId: 'exp-dev',
        initialMode: FakePeripheralMode.secureExperimentalButtonless,
        bootloaderDeviceId: 'exp-boot',
        bootloaderRssi: -55,
      );
      final DfuResult okResult = await DfuServiceInitiator(
        'exp-dev',
        bleTransport: allowedTransport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .setUnsafeExperimentalButtonlessServiceInSecureDfuEnabled(true)
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .start()
          .done;
      await allowedTransport.dispose();

      expect(okResult.isCompleted, isTrue);
      expect(allowedTransport.completedFirmwareParts.first, equals(appBin));
    });

    test('resumes partial Data Object cleanly when offset & CRC match',
        () async {
      final Uint8List initDat = Uint8List.fromList(<int>[9, 8, 7, 6]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(600, (int i) => (i * 11) & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'resume-boot',
        initialMode: FakePeripheralMode.secureBootloader,
        secureMaxObjectSize: 256,
        initialSecureDataOffset: 300, // 1 full object (256) + 44 partial bytes
        initialSecureDataBytes: appBin,
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'resume-boot',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .setDisableResume(false)
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      // Only the 3rd object (bytes 512..600) required a fresh Create Object.
      expect(transport.dataObjectCreateCount, equals(1));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('retries Data Object on transient CRC-32 mismatch and succeeds',
        () async {
      final Uint8List initDat = Uint8List.fromList(<int>[1, 1, 2, 3]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(512, (int i) => (i * 5) & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'crc-retry-boot',
        initialMode: FakePeripheralMode.secureBootloader,
        secureMaxObjectSize: 256,
        corruptFirstDataObjectChecksumOnce: true,
      );

      final DfuResult result = await DfuServiceInitiator(
        'crc-retry-boot',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .start()
          .done;
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      // 2 objects total, with 1 retry on the first object => 3 Create calls.
      expect(transport.dataObjectCreateCount, equals(3));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('flashes multi-part package (SD+BL then App) sequentially', () async {
      final Uint8List sdBlInit = Uint8List.fromList(<int>[0x01, 0x02]);
      final Uint8List sdBlBin = Uint8List.fromList(
        List<int>.generate(200, (int i) => (i + 1) & 0xFF),
      );
      final Uint8List appInit = Uint8List.fromList(<int>[0x03, 0x04]);
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(320, (int i) => (i + 100) & 0xFF),
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'multi-boot',
        initialMode: FakePeripheralMode.secureBootloader,
        bootloaderDeviceId: 'multi-boot',
        bootloaderRssi: -45,
        secureMaxObjectSize: 256,
      );

      final Set<int> seenParts = <int>{};
      final DfuServiceController controller = DfuServiceInitiator(
        'multi-boot',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.softdeviceBootloader,
                binaryBytes: sdBlBin,
                initPacketBytes: sdBlInit,
                softdeviceSize: 150,
                bootloaderSize: 50,
              ),
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: appInit,
              ),
            ]),
          )
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .start();

      final StreamSubscription<DfuEvent> sub =
          controller.events.listen((DfuEvent event) {
        if (event is DfuProgressChangedEvent) {
          seenParts.add(event.progress.currentPart);
          expect(event.progress.totalParts, equals(2));
        }
      });

      final DfuResult result = await controller.done;
      await sub.cancel();
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      expect(seenParts, equals(<int>{1, 2}));
      expect(transport.completedFirmwareParts, hasLength(2));
      expect(transport.completedFirmwareParts[0], equals(sdBlBin));
      expect(transport.completedFirmwareParts[1], equals(appBin));
    });

    test(
        'decodes Secure DFU Extended Error (0x0B + 0x04 Firmware Version Failure)',
        () async {
      final Uint8List initDat = Uint8List.fromList(<int>[0xDE, 0xAD]);
      final Uint8List appBin = Uint8List.fromList(<int>[1, 2, 3, 4]);

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'ext-err-boot',
        initialMode: FakePeripheralMode.secureBootloader,
        secureExecuteExtendedError: 0x04,
      );

      final DfuResult result = await DfuServiceInitiator(
        'ext-err-boot',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
                initPacketBytes: initDat,
              ),
            ]),
          )
          .start()
          .done;
      await transport.dispose();

      expect(result.isFailed, isTrue);
      expect(
        result.error?.type,
        equals(DfuErrorType.remoteSecureExtendedError),
      );
      expect(result.error?.code, equals(0x04));
      expect(result.error?.message, contains('Firmware version failure'));
    });
  });
}
