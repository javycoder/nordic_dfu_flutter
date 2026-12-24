import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('DfuCrc', () {
    test('crc16Ccitt matches standard CCITT-FALSE check value 0x29B1', () {
      final List<int> input = ascii.encode('123456789');
      expect(DfuCrc.crc16Ccitt(input), equals(0x29B1));
    });

    test('crc16Ccitt returns initial value 0xFFFF for empty data', () {
      expect(DfuCrc.crc16Ccitt(const <int>[]), equals(0xFFFF));
    });

    test('crc32 matches standard IEEE 802.3 check value 0xCBF43926', () {
      final List<int> input = ascii.encode('123456789');
      expect(DfuCrc.crc32(input), equals(0xCBF43926));
    });

    test('crc32 returns 0 for empty data', () {
      expect(DfuCrc.crc32(const <int>[]), equals(0));
    });

    test('crc32 supports incremental chaining across chunks', () {
      final Uint8List full = Uint8List.fromList(
        List<int>.generate(1024, (int i) => (i * 31 + 7) & 0xFF),
      );
      final int direct = DfuCrc.crc32(full);

      int incremental = 0;
      for (int offset = 0; offset < full.length; offset += 137) {
        final int end = offset + 137 < full.length ? offset + 137 : full.length;
        incremental = DfuCrc.crc32(
          full.sublist(offset, end),
          previousCrc: incremental,
        );
      }

      expect(incremental, equals(direct));
    });
  });
}
