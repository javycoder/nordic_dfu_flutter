import 'dart:io';
import 'dart:typed_data';

import '../protocol/dfu_zip_parser.dart';
import '../transport/dart_zip_archive_extractor.dart';
import '../transport/dfu_archive_extractor.dart';
import 'dfu_error.dart';
import 'dfu_firmware_type.dart';

/// A single firmware image part inside a [DfuFirmware] bundle.
class DfuFirmwarePart {
  /// Creates a [DfuFirmwarePart].
  DfuFirmwarePart({
    required this.type,
    required this.binaryBytes,
    this.initPacketBytes,
    int? softdeviceSize,
    int? bootloaderSize,
    int? applicationSize,
    this.fileName,
  })  : softdeviceSize = softdeviceSize ??
            (type == DfuFirmwareType.softdevice ? binaryBytes.length : 0),
        bootloaderSize = bootloaderSize ??
            (type == DfuFirmwareType.bootloader ? binaryBytes.length : 0),
        applicationSize = applicationSize ??
            (type == DfuFirmwareType.application ? binaryBytes.length : 0);

  /// Image category (SoftDevice, Bootloader, SoftDevice+Bootloader, or App).
  final DfuFirmwareType type;

  /// Raw binary image payload (`.bin` bytes).
  final Uint8List binaryBytes;

  /// Optional init packet bytes (`.dat` file contents).
  final Uint8List? initPacketBytes;

  /// SoftDevice size in bytes (used in Legacy DFU 12-byte size header).
  final int softdeviceSize;

  /// Bootloader size in bytes (used in Legacy DFU 12-byte size header).
  final int bootloaderSize;

  /// Application size in bytes (used in Legacy DFU 12-byte size header).
  final int applicationSize;

  /// Optional original binary filename for logging.
  final String? fileName;
}

/// Firmware package input for `DfuServiceInitiator`.
///
/// Supports Nordic `.zip` distribution packages (from file path or raw bytes),
/// single raw `.bin` files with optional `.dat` init packets, or pre-parsed
/// [DfuFirmwarePart] lists.
class DfuFirmware {
  DfuFirmware._({
    this.zipFilePath,
    this.zipBytes,
    this.binaryFilePath,
    this.initPacketFilePath,
    this.binaryType,
    List<DfuFirmwarePart>? parts,
  }) : _parts = parts;

  /// References a Nordic DFU `.zip` distribution package on the filesystem.
  factory DfuFirmware.fromZipFile(String path) {
    return DfuFirmware._(zipFilePath: path);
  }

  /// References a Nordic DFU `.zip` distribution package held in memory.
  factory DfuFirmware.fromZipBytes(Uint8List bytes) {
    return DfuFirmware._(zipBytes: bytes);
  }

  /// References a standalone `.bin` firmware file with an optional `.dat` file.
  factory DfuFirmware.fromBinaryFile(
    String binaryPath, {
    String? initPacketPath,
    DfuFirmwareType type = DfuFirmwareType.application,
  }) {
    return DfuFirmware._(
      binaryFilePath: binaryPath,
      initPacketFilePath: initPacketPath,
      binaryType: type,
    );
  }

  /// Creates a [DfuFirmware] directly from pre-loaded firmware parts.
  factory DfuFirmware.fromParts(List<DfuFirmwarePart> parts) {
    if (parts.isEmpty) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Firmware parts list must not be empty.',
      );
    }
    return DfuFirmware._(parts: List<DfuFirmwarePart>.unmodifiable(parts));
  }

  /// Eagerly extracts and parses a `.zip` firmware file into [DfuFirmwarePart]s.
  static Future<DfuFirmware> loadFromZipFile(
    String path, {
    DfuArchiveExtractor? extractor,
  }) async {
    final DfuFirmware firmware = DfuFirmware.fromZipFile(path);
    final List<DfuFirmwarePart> parts = await firmware.resolveParts(
      archiveExtractor: extractor,
    );
    return DfuFirmware.fromParts(parts);
  }

  /// Eagerly extracts and parses in-memory `.zip` bytes into [DfuFirmwarePart]s.
  static Future<DfuFirmware> loadFromZipBytes(
    Uint8List bytes, {
    DfuArchiveExtractor? extractor,
  }) async {
    final DfuFirmware firmware = DfuFirmware.fromZipBytes(bytes);
    final List<DfuFirmwarePart> parts = await firmware.resolveParts(
      archiveExtractor: extractor,
    );
    return DfuFirmware.fromParts(parts);
  }

  /// Path to a `.zip` firmware package, if created with [DfuFirmware.fromZipFile].
  final String? zipFilePath;

  /// Raw `.zip` archive bytes, if created with [DfuFirmware.fromZipBytes].
  final Uint8List? zipBytes;

  /// Path to a `.bin` firmware file, if created with [DfuFirmware.fromBinaryFile].
  final String? binaryFilePath;

  /// Optional path to a `.dat` init packet file.
  final String? initPacketFilePath;

  /// Firmware type for [binaryFilePath].
  final DfuFirmwareType? binaryType;

  final List<DfuFirmwarePart>? _parts;

  /// Pre-loaded parts if already resolved, or `null` for lazy file/zip sources.
  List<DfuFirmwarePart>? get parts => _parts;

  /// Resolves this firmware reference into an ordered list of [DfuFirmwarePart]s.
  ///
  /// Multi-part packages are ordered with SoftDevice / Bootloader before
  /// Application, matching the Nordic DFU specification.
  Future<List<DfuFirmwarePart>> resolveParts({
    DfuArchiveExtractor? archiveExtractor,
  }) async {
    if (_parts != null) {
      return _parts;
    }

    final DfuArchiveExtractor extractor =
        archiveExtractor ?? const DartZipArchiveExtractor();

    if (zipFilePath != null) {
      final File file = File(zipFilePath!);
      if (!await file.exists()) {
        throw DfuError(
          type: DfuErrorType.fileNotFound,
          message: 'Firmware ZIP file does not exist: $zipFilePath',
        );
      }
      final Map<String, Uint8List> files =
          await extractor.extractFromFile(zipFilePath!);
      return DfuZipParser.parseExtractedFiles(files);
    }

    if (zipBytes != null) {
      final Map<String, Uint8List> files =
          await extractor.extractFromBytes(zipBytes!);
      return DfuZipParser.parseExtractedFiles(files);
    }

    if (binaryFilePath != null) {
      final File binFile = File(binaryFilePath!);
      if (!await binFile.exists()) {
        throw DfuError(
          type: DfuErrorType.fileNotFound,
          message: 'Firmware binary file does not exist: $binaryFilePath',
        );
      }
      final Uint8List binaryData = await binFile.readAsBytes();
      if (binaryData.isEmpty) {
        throw DfuError(
          type: DfuErrorType.invalidFirmware,
          message: 'Firmware binary file is empty: $binaryFilePath',
        );
      }

      Uint8List? initData;
      if (initPacketFilePath != null) {
        final File datFile = File(initPacketFilePath!);
        if (!await datFile.exists()) {
          throw DfuError(
            type: DfuErrorType.fileNotFound,
            message: 'Init packet file does not exist: $initPacketFilePath',
          );
        }
        initData = await datFile.readAsBytes();
      }

      final DfuFirmwareType resolvedType =
          binaryType ?? DfuFirmwareType.application;
      return <DfuFirmwarePart>[
        DfuFirmwarePart(
          type: resolvedType,
          binaryBytes: binaryData,
          initPacketBytes: initData,
          fileName: binFile.uri.pathSegments.isEmpty
              ? binaryFilePath
              : binFile.uri.pathSegments.last,
        ),
      ];
    }

    throw const DfuError(
      type: DfuErrorType.invalidFirmware,
      message: 'No firmware source was configured.',
    );
  }
}
