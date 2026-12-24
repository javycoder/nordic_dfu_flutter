import 'dart:convert';
import 'dart:typed_data';

import '../model/dfu_error.dart';
import '../model/dfu_firmware.dart';
import '../model/dfu_firmware_type.dart';
import 'dfu_crc.dart';

/// Parses extracted Nordic DFU `.zip` distribution files into ordered
/// [DfuFirmwarePart] entries.
///
/// Supports:
/// - Standard `manifest.json` packages for both Legacy DFU and Secure DFU
///   (single-part and multi-part SoftDevice / Bootloader / Application).
/// - Legacy `.zip` packages without `manifest.json` containing named binaries
///   such as `softdevice.bin`, `bootloader.bin`, `application.bin`, or a single
///   `.bin` image.
class DfuZipParser {
  DfuZipParser._();

  /// Parses [extractedFiles] (normalized relative paths to raw bytes) into an
  /// ordered list of [DfuFirmwarePart]s.
  static List<DfuFirmwarePart> parseExtractedFiles(
    Map<String, Uint8List> extractedFiles,
  ) {
    if (extractedFiles.isEmpty) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Firmware ZIP archive contains no regular files.',
      );
    }

    final Map<String, Uint8List> normalized = <String, Uint8List>{};
    for (final MapEntry<String, Uint8List> entry in extractedFiles.entries) {
      final String key = entry.key.replaceAll('\\', '/').trim();
      if (key.isNotEmpty) {
        normalized[key] = entry.value;
      }
    }

    final MapEntry<String, Uint8List>? manifestEntry =
        _findManifestEntry(normalized);
    if (manifestEntry != null) {
      return _parseManifest(manifestEntry.key, manifestEntry.value, normalized);
    }

    return _parseLegacyWithoutManifest(normalized);
  }

  /// Builds a standard 14-byte Nordic Legacy DFU init packet containing
  /// wildcard device/version fields and the CRC-16-CCITT of [binaryBytes].
  ///
  /// Used as a compatibility fallback when flashing a raw `.bin` file over
  /// Legacy DFU without an accompanying `.dat` file.
  static Uint8List buildLegacyInitPacket(
    Uint8List binaryBytes, {
    int deviceType = 0xFFFF,
    int deviceRevision = 0xFFFF,
    int applicationVersion = 0xFFFFFFFF,
    List<int> softdeviceReq = const <int>[0xFFFE],
  }) {
    final List<int> sdList =
        softdeviceReq.isEmpty ? const <int>[0xFFFE] : softdeviceReq;
    final int packetLength = 2 + 2 + 4 + 2 + (sdList.length * 2) + 2;
    final ByteData data = ByteData(packetLength);
    int offset = 0;

    data.setUint16(offset, deviceType & 0xFFFF, Endian.little);
    offset += 2;

    data.setUint16(offset, deviceRevision & 0xFFFF, Endian.little);
    offset += 2;

    data.setUint32(offset, applicationVersion & 0xFFFFFFFF, Endian.little);
    offset += 4;

    data.setUint16(offset, sdList.length & 0xFFFF, Endian.little);
    offset += 2;

    for (final int sdId in sdList) {
      data.setUint16(offset, sdId & 0xFFFF, Endian.little);
      offset += 2;
    }

    final int crc16 = DfuCrc.crc16Ccitt(binaryBytes);
    data.setUint16(offset, crc16, Endian.little);

    return data.buffer.asUint8List();
  }

  static MapEntry<String, Uint8List>? _findManifestEntry(
    Map<String, Uint8List> files,
  ) {
    for (final MapEntry<String, Uint8List> entry in files.entries) {
      final String lower = entry.key.toLowerCase();
      if (lower == 'manifest.json' || lower.endsWith('/manifest.json')) {
        return entry;
      }
    }
    return null;
  }

  static List<DfuFirmwarePart> _parseManifest(
    String manifestPath,
    Uint8List manifestBytes,
    Map<String, Uint8List> files,
  ) {
    final dynamic decoded;
    try {
      decoded = jsonDecode(utf8.decode(manifestBytes));
    } catch (error) {
      throw DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Failed to decode manifest.json: $error',
        cause: error,
      );
    }

    if (decoded is! Map<String, dynamic>) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'manifest.json root must be a JSON object.',
      );
    }

    final dynamic manifestObject = decoded['manifest'];
    if (manifestObject is! Map<String, dynamic>) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'manifest.json is missing the "manifest" object.',
      );
    }

    final String baseDir = _parentDirectory(manifestPath);
    final List<DfuFirmwarePart> parts = <DfuFirmwarePart>[];

    // Nordic DFU multi-part order:
    // 1. softdevice_bootloader (if combined)
    // 2. softdevice
    // 3. bootloader
    // 4. application
    final Map<String, DfuFirmwareType> orderedKeys = <String, DfuFirmwareType>{
      'softdevice_bootloader': DfuFirmwareType.softdeviceBootloader,
      'softdevice': DfuFirmwareType.softdevice,
      'bootloader': DfuFirmwareType.bootloader,
      'application': DfuFirmwareType.application,
    };

    for (final MapEntry<String, DfuFirmwareType> spec in orderedKeys.entries) {
      final dynamic section = manifestObject[spec.key];
      if (section == null) {
        continue;
      }
      if (section is! Map<String, dynamic>) {
        throw DfuError(
          type: DfuErrorType.invalidFirmware,
          message: 'manifest.json section "${spec.key}" must be an object.',
        );
      }

      parts.add(
        _parseManifestSection(
          sectionKey: spec.key,
          type: spec.value,
          section: section,
          baseDir: baseDir,
          files: files,
        ),
      );
    }

    if (parts.isEmpty) {
      throw const DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'manifest.json does not declare any supported firmware image.',
      );
    }

    return parts;
  }

  static DfuFirmwarePart _parseManifestSection({
    required String sectionKey,
    required DfuFirmwareType type,
    required Map<String, dynamic> section,
    required String baseDir,
    required Map<String, Uint8List> files,
  }) {
    final dynamic rawBinName = section['bin_file'];
    if (rawBinName is! String || rawBinName.trim().isEmpty) {
      throw DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'manifest.json "$sectionKey" is missing "bin_file".',
      );
    }

    final String binFileName = rawBinName.trim();
    final Uint8List? binBytes = _resolveFile(files, baseDir, binFileName);
    if (binBytes == null || binBytes.isEmpty) {
      throw DfuError(
        type: DfuErrorType.invalidFirmware,
        message: 'Firmware binary "$binFileName" referenced by "$sectionKey" '
            'was not found or is empty.',
      );
    }

    Uint8List? datBytes;
    final dynamic rawDatName = section['dat_file'];
    if (rawDatName is String && rawDatName.trim().isNotEmpty) {
      final String datFileName = rawDatName.trim();
      datBytes = _resolveFile(files, baseDir, datFileName);
      if (datBytes == null) {
        throw DfuError(
          type: DfuErrorType.invalidFirmware,
          message: 'Init packet "$datFileName" referenced by "$sectionKey" '
              'was not found in archive.',
        );
      }
    } else if (section['init_packet_data'] is Map<String, dynamic>) {
      datBytes = _buildLegacyInitPacketFromJson(
        section['init_packet_data'] as Map<String, dynamic>,
        binBytes,
      );
    }

    int sdSize = 0;
    int blSize = 0;
    int appSize = 0;

    if (type == DfuFirmwareType.softdevice) {
      sdSize = binBytes.length;
    } else if (type == DfuFirmwareType.bootloader) {
      blSize = binBytes.length;
    } else if (type == DfuFirmwareType.application) {
      appSize = binBytes.length;
    } else if (type == DfuFirmwareType.softdeviceBootloader) {
      final Map<String, dynamic>? metadata =
          section['info_read_only_metadata'] is Map<String, dynamic>
              ? section['info_read_only_metadata'] as Map<String, dynamic>
              : null;
      sdSize =
          _readInt(section['sd_size']) ?? _readInt(metadata?['sd_size']) ?? 0;
      blSize =
          _readInt(section['bl_size']) ?? _readInt(metadata?['bl_size']) ?? 0;
      if (sdSize == 0 && blSize == 0) {
        throw const DfuError(
          type: DfuErrorType.invalidFirmware,
          message: 'manifest.json "softdevice_bootloader" must declare '
              '"sd_size" and "bl_size".',
        );
      }
      if (sdSize + blSize != binBytes.length) {
        throw DfuError(
          type: DfuErrorType.invalidFirmware,
          message:
              'softdevice_bootloader sd_size ($sdSize) + bl_size ($blSize) '
              'does not match binary length (${binBytes.length}).',
        );
      }
    }

    return DfuFirmwarePart(
      type: type,
      binaryBytes: binBytes,
      initPacketBytes: datBytes,
      softdeviceSize: sdSize,
      bootloaderSize: blSize,
      applicationSize: appSize,
      fileName: binFileName,
    );
  }

  static Uint8List _buildLegacyInitPacketFromJson(
    Map<String, dynamic> initData,
    Uint8List binBytes,
  ) {
    final int deviceType = _readInt(initData['device_type']) ?? 0xFFFF;
    final int deviceRevision = _readInt(initData['device_revision']) ?? 0xFFFF;
    final int appVersion =
        _readInt(initData['application_version']) ?? 0xFFFFFFFF;
    final List<int> sdReq = <int>[];
    final dynamic rawSdReq = initData['softdevice_req'];
    if (rawSdReq is List) {
      for (final dynamic item in rawSdReq) {
        final int? parsed = _readInt(item);
        if (parsed != null) {
          sdReq.add(parsed);
        }
      }
    }
    if (sdReq.isEmpty) {
      sdReq.add(0xFFFE);
    }

    final int? explicitCrc = _readInt(initData['firmware_crc16']);
    if (explicitCrc == null) {
      return buildLegacyInitPacket(
        binBytes,
        deviceType: deviceType,
        deviceRevision: deviceRevision,
        applicationVersion: appVersion,
        softdeviceReq: sdReq,
      );
    }

    final int packetLength = 2 + 2 + 4 + 2 + (sdReq.length * 2) + 2;
    final ByteData data = ByteData(packetLength);
    int offset = 0;
    data.setUint16(offset, deviceType & 0xFFFF, Endian.little);
    offset += 2;
    data.setUint16(offset, deviceRevision & 0xFFFF, Endian.little);
    offset += 2;
    data.setUint32(offset, appVersion & 0xFFFFFFFF, Endian.little);
    offset += 4;
    data.setUint16(offset, sdReq.length & 0xFFFF, Endian.little);
    offset += 2;
    for (final int sdId in sdReq) {
      data.setUint16(offset, sdId & 0xFFFF, Endian.little);
      offset += 2;
    }
    data.setUint16(offset, explicitCrc & 0xFFFF, Endian.little);
    return data.buffer.asUint8List();
  }

  static List<DfuFirmwarePart> _parseLegacyWithoutManifest(
    Map<String, Uint8List> files,
  ) {
    final List<DfuFirmwarePart> parts = <DfuFirmwarePart>[];

    final Map<String, DfuFirmwareType> knownNames = <String, DfuFirmwareType>{
      'softdevice.bin': DfuFirmwareType.softdevice,
      'bootloader.bin': DfuFirmwareType.bootloader,
      'application.bin': DfuFirmwareType.application,
    };

    for (final MapEntry<String, DfuFirmwareType> spec in knownNames.entries) {
      final Uint8List? binBytes = _resolveFile(files, '', spec.key);
      if (binBytes == null || binBytes.isEmpty) {
        continue;
      }
      final String datName = spec.key.replaceAll('.bin', '.dat');
      final Uint8List? datBytes = _resolveFile(files, '', datName);
      parts.add(
        DfuFirmwarePart(
          type: spec.value,
          binaryBytes: binBytes,
          initPacketBytes: datBytes,
          fileName: spec.key,
        ),
      );
    }

    if (parts.isNotEmpty) {
      return parts;
    }

    // Fallback: a single .bin file inside the archive.
    final List<MapEntry<String, Uint8List>> binEntries =
        <MapEntry<String, Uint8List>>[];
    for (final MapEntry<String, Uint8List> entry in files.entries) {
      if (entry.key.toLowerCase().endsWith('.bin')) {
        binEntries.add(entry);
      }
    }

    if (binEntries.length == 1 && binEntries.first.value.isNotEmpty) {
      final MapEntry<String, Uint8List> binEntry = binEntries.first;
      final String expectedDat =
          '${binEntry.key.substring(0, binEntry.key.length - 4)}.dat';
      Uint8List? datBytes = _resolveFile(files, '', expectedDat);
      if (datBytes == null) {
        for (final MapEntry<String, Uint8List> entry in files.entries) {
          if (entry.key.toLowerCase().endsWith('.dat')) {
            datBytes = entry.value;
            break;
          }
        }
      }
      return <DfuFirmwarePart>[
        DfuFirmwarePart(
          type: DfuFirmwareType.application,
          binaryBytes: binEntry.value,
          initPacketBytes: datBytes,
          fileName: binEntry.key,
        ),
      ];
    }

    throw const DfuError(
      type: DfuErrorType.invalidFirmware,
      message: 'ZIP archive does not contain manifest.json or recognizable '
          'Nordic DFU firmware binaries.',
    );
  }

  static String _parentDirectory(String path) {
    final int lastSlash = path.lastIndexOf('/');
    if (lastSlash < 0) {
      return '';
    }
    return path.substring(0, lastSlash);
  }

  static Uint8List? _resolveFile(
    Map<String, Uint8List> files,
    String baseDir,
    String fileName,
  ) {
    final String cleanName = fileName.replaceAll('\\', '/');
    final String candidatePath =
        baseDir.isEmpty ? cleanName : '$baseDir/$cleanName';

    if (files.containsKey(candidatePath)) {
      return files[candidatePath];
    }

    final String lowerCandidate = candidatePath.toLowerCase();
    for (final MapEntry<String, Uint8List> entry in files.entries) {
      if (entry.key.toLowerCase() == lowerCandidate) {
        return entry.value;
      }
    }

    final String lowerBaseName = _baseName(cleanName).toLowerCase();
    for (final MapEntry<String, Uint8List> entry in files.entries) {
      if (_baseName(entry.key).toLowerCase() == lowerBaseName) {
        return entry.value;
      }
    }

    return null;
  }

  static String _baseName(String path) {
    final int lastSlash = path.lastIndexOf('/');
    if (lastSlash < 0) {
      return path;
    }
    return path.substring(lastSlash + 1);
  }

  static int? _readInt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }
}
