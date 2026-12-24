import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

import 'fake_dfu_ble_transport.dart';

class _RecordingProgressListener extends DfuProgressListenerAdapter {
  final List<String> calls = <String>[];
  final List<int> percents = <int>[];
  DfuError? lastError;

  @override
  void onDeviceConnecting(String deviceAddress) => calls.add('connecting');

  @override
  void onDeviceConnected(String deviceAddress) => calls.add('connected');

  @override
  void onDfuProcessStarting(String deviceAddress) => calls.add('starting');

  @override
  void onDfuProcessStarted(String deviceAddress) => calls.add('started');

  @override
  void onProgressChanged(
    String deviceAddress,
    int percent,
    double speed,
    double avgSpeed,
    int currentPart,
    int partsTotal,
  ) {
    percents.add(percent);
  }

  @override
  void onFirmwareValidating(String deviceAddress) => calls.add('validating');

  @override
  void onDeviceDisconnecting(String deviceAddress) =>
      calls.add('disconnecting');

  @override
  void onDeviceDisconnected(String deviceAddress) => calls.add('disconnected');

  @override
  void onDfuCompleted(String deviceAddress) => calls.add('completed');

  @override
  void onError(String deviceAddress, DfuError error) {
    calls.add('error');
    lastError = error;
  }
}

class _FakeArchiveExtractor implements DfuArchiveExtractor {
  _FakeArchiveExtractor(this.files);

  final Map<String, Uint8List> files;
  bool invoked = false;

  @override
  Future<Map<String, Uint8List>> extractFromBytes(Uint8List zipBytes) async {
    invoked = true;
    return files;
  }

  @override
  Future<Map<String, Uint8List>> extractFromFile(String zipFilePath) async {
    invoked = true;
    return files;
  }
}

void main() {
  group('DfuServiceInitiator & DfuSessionRunner', () {
    test('throws synchronously if start() is called without firmware', () {
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'dev-1',
        initialMode: FakePeripheralMode.legacyBootloader,
      );

      expect(
        () => DfuServiceInitiator('dev-1', bleTransport: transport).start(),
        throwsA(
          isA<DfuError>().having(
            (DfuError e) => e.type,
            'type',
            DfuErrorType.invalidFirmware,
          ),
        ),
      );

      unawaited(transport.dispose());
    });

    test('enforces global single-session mutex against concurrent DFU runs',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(600, (int i) => i & 0xFF),
      );
      final FakeDfuBleTransport transport1 = FakeDfuBleTransport(
        initialDeviceId: 'dev-1',
        initialMode: FakePeripheralMode.legacyBootloader,
      );
      final FakeDfuBleTransport transport2 = FakeDfuBleTransport(
        initialDeviceId: 'dev-2',
        initialMode: FakePeripheralMode.legacyBootloader,
      );

      final Completer<void> startedUploading = Completer<void>();
      transport1.onPacketReceivedHook = (int received) {
        if (!startedUploading.isCompleted && received > 0) {
          startedUploading.complete();
        }
      };

      final DfuServiceController first = DfuServiceInitiator(
        'dev-1',
        bleTransport: transport1,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: appBin,
              ),
            ]),
          )
          .setPacketDelay(const Duration(milliseconds: 2))
          .start();

      await startedUploading.future;

      final DfuServiceController second = DfuServiceInitiator(
        'dev-2',
        bleTransport: transport2,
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

      final DfuResult secondResult = await second.done;
      final DfuResult firstResult = await first.done;

      await transport1.dispose();
      await transport2.dispose();

      expect(secondResult.isFailed, isTrue);
      expect(
        secondResult.error?.type,
        equals(DfuErrorType.sessionAlreadyRunning),
      );
      expect(firstResult.isCompleted, isTrue);
    });

    test('recovers from initial connection failure via automatic rescan retry',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(160, (int i) => i & 0xFF),
      );
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'AA:BB:CC:DD:EE:01',
        initialMode: FakePeripheralMode.legacyBootloader,
        bootloaderDeviceId: 'AA:BB:CC:DD:EE:02',
        failInitialConnectCount: 1,
      );

      final _RecordingProgressListener listener = _RecordingProgressListener();
      final List<String> logs = <String>[];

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
          .setNumberOfRetries(1)
          .setRebootTime(Duration.zero)
          .setBootloaderSelectionWindow(const Duration(milliseconds: 20))
          .setProgressListener(listener)
          .setLogListener(
            FunctionDfuLogListener(
              (DfuLogLevel level, String message) => logs.add(message),
            ),
          )
          .start();

      final DfuResult result = await controller.done;
      await transport.dispose();

      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      expect(transport.connectedHistory, equals(<String>['AA:BB:CC:DD:EE:02']));
      expect(listener.calls, contains('completed'));
      expect(listener.percents.first, equals(0));
      expect(listener.percents.last, equals(100));
      expect(logs, isNotEmpty);
    });

    test('fails with serviceNotFound when peripheral exposes no DFU service',
        () async {
      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'no-dfu',
        initialMode: FakePeripheralMode.noDfuService,
      );
      final _RecordingProgressListener listener = _RecordingProgressListener();

      final DfuResult result = await DfuServiceInitiator(
        'no-dfu',
        bleTransport: transport,
      )
          .withFirmware(
            DfuFirmware.fromParts(<DfuFirmwarePart>[
              DfuFirmwarePart(
                type: DfuFirmwareType.application,
                binaryBytes: Uint8List.fromList(<int>[1, 2, 3]),
              ),
            ]),
          )
          .setProgressListener(listener)
          .start()
          .done;
      await transport.dispose();

      expect(result.isFailed, isTrue);
      expect(result.error?.type, equals(DfuErrorType.serviceNotFound));
      expect(listener.lastError?.type, equals(DfuErrorType.serviceNotFound));
    });

    test('supports custom DfuArchiveExtractor and custom UUID overrides',
        () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(100, (int i) => (i + 10) & 0xFF),
      );
      final Uint8List initDat = Uint8List.fromList(<int>[0x10, 0x20, 0x30]);
      final Map<String, dynamic> manifest = <String, dynamic>{
        'manifest': <String, dynamic>{
          'application': <String, dynamic>{
            'bin_file': 'custom.bin',
            'dat_file': 'custom.dat',
          },
        },
      };

      final _FakeArchiveExtractor customExtractor = _FakeArchiveExtractor(
        <String, Uint8List>{
          'manifest.json':
              Uint8List.fromList(utf8.encode(jsonEncode(manifest))),
          'custom.bin': appBin,
          'custom.dat': initDat,
        },
      );

      const DfuUuidConfiguration customUuids = DfuUuidConfiguration(
        secureServiceUuid: '12345678-1234-5678-1234-56789ABCDEF0',
        secureControlPointUuid: '12345678-1234-5678-1234-56789ABCDEF1',
        securePacketUuid: '12345678-1234-5678-1234-56789ABCDEF2',
      );

      final FakeDfuBleTransport transport = FakeDfuBleTransport(
        initialDeviceId: 'custom-uuid-boot',
        initialMode: FakePeripheralMode.secureBootloader,
        customUuids: customUuids,
      );

      final DfuResult result = await DfuServiceInitiator(
        'custom-uuid-boot',
        bleTransport: transport,
        archiveExtractor: customExtractor,
      )
          .setZipBytes(Uint8List.fromList(<int>[0, 1, 2]))
          .setCustomUuids(customUuids)
          .start()
          .done;
      await transport.dispose();

      expect(customExtractor.invoked, isTrue);
      expect(result.isCompleted, isTrue, reason: 'Error: ${result.error}');
      expect(transport.completedFirmwareParts.first, equals(appBin));
    });
  });
}
