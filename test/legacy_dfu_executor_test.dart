import 'dart:async';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

import 'fake_dfu_ble_transport.dart';

void main() {
  group('LegacyDfuExecutor end-to-end', () {
    test(
        'jumps from application mode, reconnects to virtual DfuTarg, and flashes byte-exact firmware',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(1024, (int i) => (i * 13 + 5) & 0xFF),
      );
      final Uint8List initDat = DfuZipParser.buildLegacyInitPacket(appBin);

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'virtual-app-01',
        initialMode: FakePeripheralMode.legacyApp,
        bootloaderDeviceId: 'virtual-boot-99',
        bootloaderDefaultName: 'DfuTarg',
        bootloaderRssi: -55,
      )..extraScanAdvertisements = <DfuScanResult>[
          // Distant weak DfuTarg should be ignored.
          const DfuScanResult(
            deviceId: 'virtual-far-away',
            name: 'DfuTarg',
            rssi: -82,
            serviceUuids: <String>[DfuUuids.legacyDfuService],
          ),
        ];

      final List<DfuState> observedStates = <DfuState>[];
      final List<int> observedPercents = <int>[];

      final DfuServiceController controller = DfuServiceInitiator(
        'virtual-app-01',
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
          .setPacketsReceiptNotificationsEnabled(true)
          .setPacketsReceiptNotificationsValue(10)
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .start();

      final StreamSubscription<DfuEvent> sub =
          controller.events.listen((DfuEvent event) {
        if (event is DfuStateChangedEvent) {
          observedStates.add(event.state);
        } else if (event is DfuProgressChangedEvent) {
          observedPercents.add(event.progress.percent);
        }
      });

      final DfuResult result = await controller.done;
      await sub.cancel();
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      expect(
        transport.connectedHistory,
        equals(<String>['virtual-app-01', 'virtual-boot-99']),
      );
      expect(transport.completedInitPackets, hasLength(1));
      expect(transport.completedInitPackets.first, equals(initDat));
      expect(transport.completedFirmwareParts, hasLength(1));
      expect(transport.completedFirmwareParts.first, equals(appBin));
      expect(observedStates, contains(DfuState.enablingDfuMode));
      expect(observedStates, contains(DfuState.uploading));
      expect(observedStates, contains(DfuState.validating));
      expect(observedStates.last, equals(DfuState.completed));
      expect(observedPercents.first, equals(0));
      expect(observedPercents.last, equals(100));
    });

    test('synthesizes compatible CRC-16 init packet when .dat is omitted',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(240, (int i) => i & 0xFF),
      );
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'AA:BB:CC:DD:EE:01',
        initialMode: FakePeripheralMode.legacyBootloader,
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'AA:BB:CC:DD:EE:01',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
              ),
            ]),
          )
          .setRebootTime(Duration.zero)
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue);
      expect(transport.completedInitPackets, hasLength(1));
      expect(transport.completedInitPackets.first.length, equals(14));
      final int expectedCrc = DfuCrc.crc16Ccitt(appBin);
      final int actualCrc = ByteData.sublistView(
        transport.completedInitPackets.first,
      ).getUint16(12, Endian.little);
      expect(actualCrc, equals(expectedCrc));
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('supports pause and resume mid-upload without data loss', () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(400, (int i) => (i * 7) & 0xFF),
      );
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'boot-01',
        initialMode: FakePeripheralMode.legacyBootloader,
      );

      late DfuServiceController controller;
      bool pausedOnce = false;
      transport.onPacketReceivedHook = (int received) {
        if (!pausedOnce && received >= 100) {
          pausedOnce = true;
          controller.pause();
          expect(controller.isPaused, isTrue);
          Timer(const Duration(milliseconds: 30), () {
            controller.resume();
          });
        }
      };

      controller = DfuServiceInitiator(
        'boot-01',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
              ),
            ]),
          )
          .setPacketDelay(const Duration(milliseconds: 1))
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(pausedOnce, isTrue);
      expect(controller.isPaused, isFalse);
      expect(result.isCompleted, isTrue);
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });

    test('abort while paused unblocks immediately and sends Legacy Reset 0x06',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(400, (int i) => i & 0xFF),
      );
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'boot-02',
        initialMode: FakePeripheralMode.legacyBootloader,
      );

      late DfuServiceController controller;
      bool triggered = false;
      transport.onPacketReceivedHook = (int received) {
        if (!triggered && received >= 60) {
          triggered = true;
          controller.pause();
          Timer(const Duration(milliseconds: 20), () {
            controller.abort();
          });
        }
      };

      controller = DfuServiceInitiator(
        'boot-02',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
              ),
            ]),
          )
          .setPacketDelay(const Duration(milliseconds: 1))
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isAborted, isTrue);
      expect(controller.isAborted, isTrue);
      expect(controller.currentState, equals(DfuState.aborted));
      expect(transport.resetCommandReceived, isTrue);
    });

    test('maps Legacy DFU remote Validate CRC error (0x05) to DfuError',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(120, (int i) => i & 0xFF),
      );
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'boot-err',
        initialMode: FakePeripheralMode.legacyBootloader,
        legacyValidateErrorStatus: 0x05,
      );

      final DfuServiceController controller = DfuServiceInitiator(
        'boot-err',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
              ),
            ]),
          )
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isFailed, isTrue);
      expect(result.error?.type, equals(DfuErrorType.remoteLegacyError));
      expect(result.error?.code, equals(0x05));
    });
  });
}
