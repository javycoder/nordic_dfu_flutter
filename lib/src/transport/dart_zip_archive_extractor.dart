import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../model/dfu_error.dart';
import '../protocol/dfu_crc.dart';
import 'dfu_archive_extractor.dart';

/// Built-in zero-dependency pure Dart ZIP extractor backed by `dart:io`
/// [ZLibDecoder].
///
/// Supports Store (`0`) and Deflate (`8`) compression methods, verifies every
/// extracted file's CRC-32 checksum, strips macOS resource metadata (`__MACOSX/`
/// and `._*`), rejects path traversal entries, and enforces configurable size
/// and entry-count limits.
class DartZipArchiveExtractor implements DfuArchiveExtractor {
  /// Creates a [DartZipArchiveExtractor] with optional safety limits.
  const DartZipArchiveExtractor({
    this.maxEntries = 256,
    this.maxFileSizeBytes = 32 * 1024 * 1024,
    this.maxTotalSizeBytes = 64 * 1024 * 1024,
  });

  /// Maximum number of file entries permitted in a single archive.
  final int maxEntries;

  /// Maximum uncompressed size in bytes permitted for any single file.
  final int maxFileSizeBytes;

  /// Maximum cumulative uncompressed size in bytes across all extracted files.
  final int maxTotalSizeBytes;

  static const int _eocdSignature = 0x06054B50;
  static const int _centralDirectorySignature = 0x02014B50;
  static const int _localFileHeaderSignature = 0x04034B50;
  static const int _methodStore = 0;
  static const int _methodDeflate = 8;

  @override
  Future<Map<String, Uint8List>> extractFromFile(String zipFilePath) async {
    final File file = File(zipFilePath);
    if (!await file.exists()) {
      throw DfuError(
        type: DfuErrorType.fileNotFound,
        message: 'ZIP archive does not exist: $zipFilePath',
      );
    }
    try {
      final Uint8List bytes = await file.readAsBytes();
      return await extractFromBytes(bytes);
    } on DfuError {
      rethrow;
    } catch (error) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Failed to read ZIP archive "$zipFilePath": $error',
        cause: error,
      );
    }
  }

  @override
  Future<Map<String, Uint8List>> extractFromBytes(Uint8List zipBytes) async {
    return extractSync(zipBytes);
  }

  /// Synchronously parses and extracts all regular files from [zipBytes].
  Map<String, Uint8List> extractSync(Uint8List zipBytes) {
    if (zipBytes.length < 22) {
      throw const DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'ZIP archive is too short to contain an EOCD record.',
      );
    }

    final ByteData view = ByteData.sublistView(zipBytes);
    final int eocdOffset = _findEocdOffset(zipBytes, view);
    if (eocdOffset < 0) {
      throw const DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Invalid ZIP archive: End of Central Directory not found.',
      );
    }

    final int diskNumber = view.getUint16(eocdOffset + 4, Endian.little);
    final int cdStartDisk = view.getUint16(eocdOffset + 6, Endian.little);
    if (diskNumber != 0 || cdStartDisk != 0) {
      throw const DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Multi-disk ZIP archives are not supported.',
      );
    }

    final int totalEntries = view.getUint16(eocdOffset + 10, Endian.little);
    final int cdSize = view.getUint32(eocdOffset + 12, Endian.little);
    final int cdOffset = view.getUint32(eocdOffset + 16, Endian.little);

    if (totalEntries == 0xFFFF ||
        cdSize == 0xFFFFFFFF ||
        cdOffset == 0xFFFFFFFF) {
      throw const DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'ZIP64 archives are not supported for DFU firmware packages.',
      );
    }

    if (totalEntries > maxEntries) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'ZIP archive contains too many entries '
            '($totalEntries > $maxEntries).',
      );
    }

    if (cdOffset + cdSize > zipBytes.length) {
      throw const DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'ZIP Central Directory extends past end of archive.',
      );
    }

    final Map<String, Uint8List> extractedFiles = <String, Uint8List>{};
    int cursor = cdOffset;
    int cumulativeExtractedBytes = 0;

    for (int entryIndex = 0; entryIndex < totalEntries; entryIndex++) {
      if (cursor + 46 > zipBytes.length) {
        throw const DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'Truncated ZIP Central Directory entry.',
        );
      }

      final int signature = view.getUint32(cursor, Endian.little);
      if (signature != _centralDirectorySignature) {
        throw const DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'Corrupted ZIP Central Directory header signature.',
        );
      }

      final int bitFlags = view.getUint16(cursor + 8, Endian.little);
      final int compressionMethod = view.getUint16(cursor + 10, Endian.little);
      final int expectedCrc32 = view.getUint32(cursor + 16, Endian.little);
      final int compressedSize = view.getUint32(cursor + 20, Endian.little);
      final int uncompressedSize = view.getUint32(cursor + 24, Endian.little);
      final int nameLength = view.getUint16(cursor + 28, Endian.little);
      final int extraLength = view.getUint16(cursor + 30, Endian.little);
      final int commentLength = view.getUint16(cursor + 32, Endian.little);
      final int localHeaderOffset = view.getUint32(cursor + 42, Endian.little);

      final int nameStart = cursor + 46;
      final int nameEnd = nameStart + nameLength;
      final int nextCursor = nameEnd + extraLength + commentLength;
      if (nextCursor > zipBytes.length) {
        throw const DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'ZIP Central Directory metadata exceeds archive bounds.',
        );
      }

      final Uint8List nameBytes = zipBytes.sublist(nameStart, nameEnd);
      final bool isUtf8 = (bitFlags & 0x0800) != 0;
      final String rawName = isUtf8
          ? utf8.decode(nameBytes, allowMalformed: true)
          : utf8.decode(nameBytes, allowMalformed: true);
      cursor = nextCursor;

      // Skip directory entries and macOS resource fork metadata.
      final String normalizedPath = _validateAndNormalizeEntryPath(rawName);
      if (normalizedPath.isEmpty || _isMacOsMetadata(normalizedPath)) {
        continue;
      }

      if ((bitFlags & 0x0001) != 0) {
        throw DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'Encrypted ZIP entry is not supported: $normalizedPath',
        );
      }

      if (uncompressedSize > maxFileSizeBytes) {
        throw DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'ZIP entry "$normalizedPath" exceeds max single-file size '
              '($uncompressedSize > $maxFileSizeBytes bytes).',
        );
      }

      if (cumulativeExtractedBytes + uncompressedSize > maxTotalSizeBytes) {
        throw DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'ZIP archive exceeds max total extracted size '
              '($maxTotalSizeBytes bytes).',
        );
      }

      final Uint8List entryData = _extractLocalEntry(
        zipBytes: zipBytes,
        view: view,
        localHeaderOffset: localHeaderOffset,
        compressionMethod: compressionMethod,
        compressedSize: compressedSize,
        uncompressedSize: uncompressedSize,
        expectedCrc32: expectedCrc32,
        entryName: normalizedPath,
        remainingTotalBudget: maxTotalSizeBytes - cumulativeExtractedBytes,
      );

      cumulativeExtractedBytes += entryData.length;
      extractedFiles[normalizedPath] = entryData;
    }

    return extractedFiles;
  }

  int _findEocdOffset(Uint8List bytes, ByteData view) {
    final int maxCommentSearch = 65535;
    final int minOffset = bytes.length - 22 - maxCommentSearch > 0
        ? bytes.length - 22 - maxCommentSearch
        : 0;

    for (int offset = bytes.length - 22; offset >= minOffset; offset--) {
      if (view.getUint32(offset, Endian.little) == _eocdSignature) {
        final int commentLength = view.getUint16(offset + 20, Endian.little);
        if (offset + 22 + commentLength == bytes.length) {
          return offset;
        }
      }
    }
    return -1;
  }

  String _validateAndNormalizeEntryPath(String rawName) {
    final String slashNormalized = rawName.replaceAll('\\', '/');

    // Reject absolute paths and Windows drive prefixes (e.g. "C:/...").
    if (slashNormalized.startsWith('/') ||
        (slashNormalized.length >= 2 && slashNormalized[1] == ':')) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Unsafe absolute path in ZIP archive: $rawName',
      );
    }

    // Directory entries end with a slash; still validate segments for safety.
    final bool isDirectory = slashNormalized.endsWith('/');
    final List<String> segments = slashNormalized.split('/');
    final List<String> cleanSegments = <String>[];

    for (final String segment in segments) {
      if (segment.isEmpty || segment == '.') {
        continue;
      }
      if (segment == '..') {
        throw DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'Unsafe path traversal entry in ZIP archive: $rawName',
        );
      }
      cleanSegments.add(segment);
    }

    if (isDirectory) {
      return '';
    }
    return cleanSegments.join('/');
  }

  bool _isMacOsMetadata(String normalizedPath) {
    final List<String> segments = normalizedPath.split('/');
    if (segments.isNotEmpty && segments.first == '__MACOSX') {
      return true;
    }
    final String baseName = segments.isEmpty ? normalizedPath : segments.last;
    if (baseName.startsWith('._') || baseName == '.DS_Store') {
      return true;
    }
    return false;
  }

  Uint8List _extractLocalEntry({
    required Uint8List zipBytes,
    required ByteData view,
    required int localHeaderOffset,
    required int compressionMethod,
    required int compressedSize,
    required int uncompressedSize,
    required int expectedCrc32,
    required String entryName,
    required int remainingTotalBudget,
  }) {
    if (localHeaderOffset + 30 > zipBytes.length) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Truncated local file header for "$entryName".',
      );
    }

    final int localSignature = view.getUint32(localHeaderOffset, Endian.little);
    if (localSignature != _localFileHeaderSignature) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Invalid local file header signature for "$entryName".',
      );
    }

    final int localNameLength =
        view.getUint16(localHeaderOffset + 26, Endian.little);
    final int localExtraLength =
        view.getUint16(localHeaderOffset + 28, Endian.little);
    final int dataStart =
        localHeaderOffset + 30 + localNameLength + localExtraLength;
    final int dataEnd = dataStart + compressedSize;

    if (dataEnd > zipBytes.length) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Compressed payload for "$entryName" exceeds archive bounds.',
      );
    }

    final int effectiveMaxBytes = maxFileSizeBytes < remainingTotalBudget
        ? maxFileSizeBytes
        : remainingTotalBudget;

    final Uint8List compressedPayload =
        Uint8List.sublistView(zipBytes, dataStart, dataEnd);
    final Uint8List output;

    if (compressionMethod == _methodStore) {
      if (compressedPayload.length != uncompressedSize) {
        throw DfuError(
          type: DfuErrorType.archiveExtractionFailed,
          message: 'Stored entry "$entryName" size mismatch '
              '(${compressedPayload.length} != $uncompressedSize).',
        );
      }
      output = Uint8List.fromList(compressedPayload);
    } else if (compressionMethod == _methodDeflate) {
      if (uncompressedSize == 0 && compressedPayload.isEmpty) {
        output = Uint8List(0);
      } else {
        output = _inflateBounded(
          compressedPayload,
          maxOutputBytes: effectiveMaxBytes,
          entryName: entryName,
        );
      }
    } else {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Unsupported ZIP compression method $compressionMethod '
            'for "$entryName".',
      );
    }

    if (output.length != uncompressedSize) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Decompressed size mismatch for "$entryName" '
            '(${output.length} != $uncompressedSize).',
      );
    }

    final int actualCrc32 = DfuCrc.crc32(output);
    if (actualCrc32 != expectedCrc32) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'CRC-32 mismatch for "$entryName" '
            '(expected 0x${expectedCrc32.toRadixString(16)}, '
            'actual 0x${actualCrc32.toRadixString(16)}).',
      );
    }

    return output;
  }

  /// Inflates raw DEFLATE bytes while enforcing a strict maximum output size
  /// during decompression to guard against oversized expanded payloads.
  Uint8List _inflateBounded(
    Uint8List compressed, {
    required int maxOutputBytes,
    required String entryName,
  }) {
    final _BoundedByteSink collector = _BoundedByteSink(
      maxBytes: maxOutputBytes,
      entryName: entryName,
    );
    try {
      final ZLibDecoder decoder = ZLibDecoder(raw: true);
      final ByteConversionSink inputSink =
          decoder.startChunkedConversion(collector);
      inputSink.add(compressed);
      inputSink.close();
      return collector.toBytes();
    } on DfuError {
      rethrow;
    } catch (error) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Failed to deflate ZIP entry "$entryName": $error',
        cause: error,
      );
    }
  }
}

class _BoundedByteSink implements Sink<List<int>> {
  _BoundedByteSink({
    required this.maxBytes,
    required this.entryName,
  });

  final int maxBytes;
  final String entryName;
  final BytesBuilder _builder = BytesBuilder(copy: false);
  int _writtenBytes = 0;

  @override
  void add(List<int> data) {
    _writtenBytes += data.length;
    if (_writtenBytes > maxBytes) {
      throw DfuError(
        type: DfuErrorType.archiveExtractionFailed,
        message: 'Expanded size of ZIP entry "$entryName" exceeded '
            'configured limit ($maxBytes bytes).',
      );
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List toBytes() {
    return _builder.takeBytes();
  }
}
