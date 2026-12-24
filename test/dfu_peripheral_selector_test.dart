import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('DefaultDfuPeripheralSelector', () {
    const DefaultDfuPeripheralSelector selector =
        DefaultDfuPeripheralSelector();

    test('Tier 1: prioritizes exact Secure DFU alternative advertising name',
        () {
      const DfuPeripheralSelectionContext context =
          DfuPeripheralSelectionContext(
        originalDeviceId: 'AA:BB:CC:DD:EE:01',
        alternativeAdvertisingName: 'Dfu48291',
        uuids: DfuUuidConfiguration.standard,
      );

      final List<DfuScanResult> candidates = <DfuScanResult>[
        const DfuScanResult(
          deviceId: 'AA:BB:CC:DD:EE:02',
          name: 'DfuTarg',
          rssi: -40,
          serviceUuids: <String>[DfuUuids.secureDfuService],
        ),
        const DfuScanResult(
          deviceId: '99:88:77:66:55:44',
          name: 'Dfu48291',
          rssi: -78,
        ),
      ];

      final DfuScanResult? best = selector.chooseBest(candidates, context);
      expect(best?.deviceId, equals('99:88:77:66:55:44'));
      expect(selector.isImmediateMatch(candidates[1], context), isTrue);
    });

    test('Tier 2: matches MAC+1 with 0xFF wraparound over generic DfuTarg', () {
      const DfuPeripheralSelectionContext context =
          DfuPeripheralSelectionContext(
        originalDeviceId: '11:22:33:44:55:FF',
        uuids: DfuUuidConfiguration.standard,
      );

      expect(
        DefaultDfuPeripheralSelector.incrementMacAddress('11:22:33:44:55:FF'),
        equals('11:22:33:44:55:00'),
      );

      final List<DfuScanResult> candidates = <DfuScanResult>[
        const DfuScanResult(
          deviceId: '66:77:88:99:AA:BB',
          name: 'DfuTarg',
          rssi: -35,
          serviceUuids: <String>[DfuUuids.legacyDfuService],
        ),
        const DfuScanResult(
          deviceId: '11:22:33:44:55:00',
          name: 'DfuTarg',
          rssi: -70,
        ),
      ];

      final DfuScanResult? best = selector.chooseBest(candidates, context);
      expect(best?.deviceId, equals('11:22:33:44:55:00'));
      expect(selector.isImmediateMatch(candidates[1], context), isTrue);
    });

    test(
        'Tier 3: virtual random ID selects strongest DFU UUID / DfuTarg >= -65 dBm',
        () {
      const DfuPeripheralSelectionContext context =
          DfuPeripheralSelectionContext(
        originalDeviceId: 'virtual-app-id-1234',
        uuids: DfuUuidConfiguration.standard,
        rssiThreshold: -65,
      );

      final List<DfuScanResult> candidates = <DfuScanResult>[
        // Too weak -> rejected
        const DfuScanResult(
          deviceId: 'virtual-weak',
          name: 'DfuTarg',
          rssi: -80,
          serviceUuids: <String>['1530'],
        ),
        // Valid candidate #1
        const DfuScanResult(
          deviceId: 'virtual-medium',
          name: 'DfuTarg',
          rssi: -62,
          serviceUuids: <String>[DfuUuids.legacyDfuService],
        ),
        // Strongest valid candidate #2
        const DfuScanResult(
          deviceId: 'virtual-strong',
          name: 'DfuTarg',
          rssi: -48,
          serviceUuids: <String>[DfuUuids.legacyDfuService],
        ),
        // Unrelated strong device -> rejected
        const DfuScanResult(
          deviceId: 'virtual-other',
          name: 'SomeHeadphones',
          rssi: -30,
          serviceUuids: <String>['180F'],
        ),
      ];

      expect(selector.select(candidates[0], context), isFalse);
      expect(selector.select(candidates[3], context), isFalse);
      expect(selector.select(candidates[1], context), isTrue);
      expect(selector.select(candidates[2], context), isTrue);

      final DfuScanResult? best = selector.chooseBest(candidates, context);
      expect(best?.deviceId, equals('virtual-strong'));
    });

    test('same deviceId matches immediately when no alternative name is set',
        () {
      const DfuPeripheralSelectionContext context =
          DfuPeripheralSelectionContext(
        originalDeviceId: '5F1B9E2A-4D3C-4E8B-8A10-123456789ABC',
        uuids: DfuUuidConfiguration.standard,
      );

      const DfuScanResult candidate = DfuScanResult(
        deviceId: '5f1b9e2a-4d3c-4e8b-8a10-123456789abc',
        name: 'DfuTarg',
        rssi: -75,
      );

      expect(selector.select(candidate, context), isTrue);
      expect(selector.isImmediateMatch(candidate, context), isTrue);
    });
  });
}
