import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

/// Builds a valid ZIP archive in memory for testing Store and Deflate entries.
Uint8List _buildTestZip(
  List<_TestZipEntry> entries, {
  String comment = '',
}) {
  final BytesBuilder body = BytesBuilder();
  final BytesBuilder centralDir = BytesBuilder();
  final List<int> localOffsets = <int>[];

  for (final _TestZipEntry entry in entries) {
    final Uint8List nameBytes = Uint8List.fromList(utf8.encode(entry.name));
    final Uint8List uncompressed = entry.data;
    final Uint8List payload = entry.deflate
        ? Uint8List.fromList(ZLibEncoder(raw: true).convert(uncompressed))
        : uncompressed;
    final int crc32 = entry.overrideCrc32 ?? DfuCrc.crc32(uncompressed);
    final int method = entry.deflate ? 8 : 0;
    final int reportedUncompressed =
        entry.overrideUncompressedSize ?? uncompressed.length;
    final int localOffset = body.length;
    localOffsets.add(localOffset);

    // Local File Header (30 bytes + name)
    final ByteData localHeader = ByteData(30);
    localHeader.setUint32(0, 0x04034B50, Endian.little);
    localHeader.setUint16(4, 20, Endian.little); // version needed
    localHeader.setUint16(6, 0x0800, Endian.little); // UTF-8 flag
    localHeader.setUint16(8, method, Endian.little);
    localHeader.setUint32(14, crc32, Endian.little);
    localHeader.setUint32(18, payload.length, Endian.little);
    localHeader.setUint32(22, reportedUncompressed, Endian.little);
    localHeader.setUint16(26, nameBytes.length, Endian.little);
    localHeader.setUint16(28, 0, Endian.little); // extra len

    body.add(localHeader.buffer.asUint8List());
    body.add(nameBytes);
    body.add(payload);

    // Central Directory Header (46 bytes + name)
    final ByteData cdHeader = ByteData(46);
    cdHeader.setUint32(0, 0x02014B50, Endian.little);
    cdHeader.setUint16(4, 20, Endian.little); // version made by
    cdHeader.setUint16(6, 20, Endian.little); // version needed
    cdHeader.setUint16(8, 0x0800, Endian.little); // UTF-8 flag
    cdHeader.setUint16(10, method, Endian.little);
    cdHeader.setUint32(16, crc32, Endian.little);
    cdHeader.setUint32(20, payload.length, Endian.little);
    cdHeader.setUint32(24, reportedUncompressed, Endian.little);
    cdHeader.setUint16(28, nameBytes.length, Endian.little);
    cdHeader.setUint16(30, 0, Endian.little); // extra len
    cdHeader.setUint16(32, 0, Endian.little); // comment len
    cdHeader.setUint16(34, 0, Endian.little); // disk number
    cdHeader.setUint32(42, localOffset, Endian.little);

    centralDir.add(cdHeader.buffer.asUint8List());
    centralDir.add(nameBytes);
  }

  final int cdOffset = body.length;
  final Uint8List cdBytes = centralDir.takeBytes();
  body.add(cdBytes);

  final Uint8List commentBytes = Uint8List.fromList(utf8.encode(comment));
  final ByteData eocd = ByteData(22);
  eocd.setUint32(0, 0x06054B50, Endian.little);
  eocd.setUint16(4, 0, Endian.little);
  eocd.setUint16(6, 0, Endian.little);
  eocd.setUint16(8, entries.length, Endian.little);
  eocd.setUint16(10, entries.length, Endian.little);
  eocd.setUint32(12, cdBytes.length, Endian.little);
  eocd.setUint32(16, cdOffset, Endian.little);
  eocd.setUint16(20, commentBytes.length, Endian.little);

  body.add(eocd.buffer.asUint8List());
  body.add(commentBytes);
  return body.takeBytes();
}

class _TestZipEntry {
  const _TestZipEntry({
    required this.name,
    required this.data,
    this.deflate = false,
    this.overrideCrc32,
    this.overrideUncompressedSize,
  });

  final String name;
  final Uint8List data;
  final bool deflate;
  final int? overrideCrc32;
  final int? overrideUncompressedSize;
}

void main() {
  group('DartZipArchiveExtractor', () {
    const DartZipArchiveExtractor extractor = DartZipArchiveExtractor();

    test('extracts Store and Deflate entries and verifies CRC-32', () async {
      final Uint8List appBin = Uint8List.fromList(
        List<int>.generate(2048, (int i) => (i * 17) & 0xFF),
      );
      final Uint8List manifestBytes =
          Uint8List.fromList(utf8.encode('{"manifest":{}}'));

      final Uint8List zipBytes = _buildTestZip(
        <_TestZipEntry>[
          _TestZipEntry(
            name: 'manifest.json',
            data: manifestBytes,
            deflate: false,
          ),
          _TestZipEntry(
            name: 'app.bin',
            data: appBin,
            deflate: true,
          ),
        ],
        comment: 'Nordic DFU test archive',
      );

      final Map<String, Uint8List> files =
          await extractor.extractFromBytes(zipBytes);
      expect(files.keys, unorderedEquals(<String>['manifest.json', 'app.bin']));
      expect(files['manifest.json'], equals(manifestBytes));
      expect(files['app.bin'], equals(appBin));
    });

    test('filters out __MACOSX and AppleDouble metadata files', () async {
      final Uint8List zipBytes = _buildTestZip(
        <_TestZipEntry>[
          _TestZipEntry(
            name: '__MACOSX/._manifest.json',
            data: Uint8List.fromList(<int>[1, 2, 3]),
          ),
          _TestZipEntry(
            name: 'sub/._app.bin',
            data: Uint8List.fromList(<int>[4, 5, 6]),
          ),
          _TestZipEntry(
            name: '.DS_Store',
            data: Uint8List.fromList(<int>[7, 8]),
          ),
          _TestZipEntry(
            name: 'sub/app.bin',
            data: Uint8List.fromList(<int>[0xAA, 0xBB]),
            deflate: true,
          ),
        ],
      );

      final Map<String, Uint8List> files =
          await extractor.extractFromBytes(zipBytes);
      expect(files.keys, equals(<String>['sub/app.bin']));
      expect(files['sub/app.bin'], equals(<int>[0xAA, 0xBB]));
    });

    test('rejects entries with CRC-32 mismatch', () async {
      final Uint8List zipBytes = _buildTestZip(
        <_TestZipEntry>[
          _TestZipEntry(
            name: 'app.bin',
            data: Uint8List.fromList(<int>[1, 2, 3, 4]),
            deflate: true,
            overrideCrc32: 0xDEADBEEF,
          ),
        ],
      );

      await expectLater(
        extractor.extractFromBytes(zipBytes),
        throwsA(
          isA<DfuError>().having(
            (DfuError e) => e.type,
            'type',
            DfuErrorType.archiveExtractionFailed,
          ),
        ),
      );
    });

    test('rejects path traversal and absolute paths', () async {
      for (final String unsafePath in <String>[
        '../outside.bin',
        'dir/../../evil.bin',
        '/etc/passwd',
        'C:/Windows/evil.bin',
      ]) {
        final Uint8List zipBytes = _buildTestZip(
          <_TestZipEntry>[
            _TestZipEntry(
              name: unsafePath,
              data: Uint8List.fromList(<int>[1, 2, 3]),
            ),
          ],
        );

        await expectLater(
          extractor.extractFromBytes(zipBytes),
          throwsA(
            isA<DfuError>().having(
              (DfuError e) => e.type,
              'type',
              DfuErrorType.archiveExtractionFailed,
            ),
          ),
        );
      }
    });

    test('enforces single-file and total size limits during inflation',
        () async {
      const DartZipArchiveExtractor strictExtractor = DartZipArchiveExtractor(
        maxFileSizeBytes: 512,
        maxTotalSizeBytes: 768,
      );

      // Highly compressible 4 KB payload pretending to be small in header.
      final Uint8List largeZeros = Uint8List(4096);
      final Uint8List disguisedZip = _buildTestZip(
        <_TestZipEntry>[
          _TestZipEntry(
            name: 'oversized.bin',
            data: largeZeros,
            deflate: true,
            overrideUncompressedSize: 100,
          ),
        ],
      );

      await expectLater(
        strictExtractor.extractFromBytes(disguisedZip),
        throwsA(
          isA<DfuError>().having(
            (DfuError e) => e.type,
            'type',
            DfuErrorType.archiveExtractionFailed,
          ),
        ),
      );

      // Two 400-byte entries exceeding 768-byte cumulative budget.
      final Uint8List cumulativeOverflowZip = _buildTestZip(
        <_TestZipEntry>[
          _TestZipEntry(name: 'a.bin', data: Uint8List(400)),
          _TestZipEntry(name: 'b.bin', data: Uint8List(400)),
        ],
      );

      await expectLater(
        strictExtractor.extractFromBytes(cumulativeOverflowZip),
        throwsA(
          isA<DfuError>().having(
            (DfuError e) => e.type,
            'type',
            DfuErrorType.archiveExtractionFailed,
          ),
        ),
      );
    });

    test('extractFromFile reads disk ZIP and reports missing file', () async {
      final Directory tempDir =
          await Directory.systemTemp.createTemp('nordic_dfu_zip_test_');
      try {
        final File zipFile = File('${tempDir.path}/pkg.zip');
        final Uint8List expected = Uint8List.fromList(<int>[10, 20, 30, 40]);
        await zipFile.writeAsBytes(
          _buildTestZip(
            <_TestZipEntry>[
              _TestZipEntry(name: 'app.bin', data: expected, deflate: true),
            ],
          ),
        );

        final Map<String, Uint8List> extracted =
            await extractor.extractFromFile(zipFile.path);
        expect(extracted['app.bin'], equals(expected));

        await expectLater(
          extractor.extractFromFile('${tempDir.path}/missing.zip'),
          throwsA(
            isA<DfuError>().having(
              (DfuError e) => e.type,
              'type',
              DfuErrorType.fileNotFound,
            ),
          ),
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
