import 'dart:convert';
import 'dart:typed_data';

import 'package:nordic_dfu_flutter/nordic_dfu_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('DfuZipParser', () {
    test('parses standard application manifest.json', () {
      final Map<String, dynamic> manifest = <String, dynamic>{
        'manifest': <String, dynamic>{
          'application': <String, dynamic>{
            'bin_file': 'firmware.bin',
            'dat_file': 'firmware.dat',
          },
        },
      };
      final Uint8List bin = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);
      final Uint8List dat = Uint8List.fromList(<int>[0xAA, 0xBB]);

      final List<DfuFirmwarePart> parts = DfuZipParser.parseExtractedFiles(
        <String, Uint8List>{
          'manifest.json':
              Uint8List.fromList(utf8.encode(jsonEncode(manifest))),
          'firmware.bin': bin,
          'firmware.dat': dat,
        },
      );

      expect(parts, hasLength(1));
      expect(parts.first.type, equals(DfuFirmwareType.application));
      expect(parts.first.binaryBytes, equals(bin));
      expect(parts.first.initPacketBytes, equals(dat));
      expect(parts.first.applicationSize, equals(5));
      expect(parts.first.softdeviceSize, equals(0));
      expect(parts.first.bootloaderSize, equals(0));
    });

    test('orders multi-part softdevice_bootloader before application', () {
      final Map<String, dynamic> manifest = <String, dynamic>{
        'manifest': <String, dynamic>{
          'application': <String, dynamic>{
            'bin_file': 'app.bin',
            'dat_file': 'app.dat',
          },
          'softdevice_bootloader': <String, dynamic>{
            'bin_file': 'sd_bl.bin',
            'dat_file': 'sd_bl.dat',
            'info_read_only_metadata': <String, dynamic>{
              'sd_size': 120,
              'bl_size': 40,
            },
          },
        },
      };

      final List<DfuFirmwarePart> parts = DfuZipParser.parseExtractedFiles(
        <String, Uint8List>{
          'pkg/manifest.json':
              Uint8List.fromList(utf8.encode(jsonEncode(manifest))),
          'pkg/sd_bl.bin': Uint8List(160),
          'pkg/sd_bl.dat': Uint8List.fromList(<int>[1, 2, 3]),
          'pkg/app.bin': Uint8List(200),
          'pkg/app.dat': Uint8List.fromList(<int>[4, 5, 6]),
        },
      );

      expect(parts, hasLength(2));
      expect(parts[0].type, equals(DfuFirmwareType.softdeviceBootloader));
      expect(parts[0].softdeviceSize, equals(120));
      expect(parts[0].bootloaderSize, equals(40));
      expect(parts[0].applicationSize, equals(0));
      expect(parts[1].type, equals(DfuFirmwareType.application));
      expect(parts[1].applicationSize, equals(200));
    });

    test('synthesizes legacy init packet from init_packet_data JSON', () {
      final Uint8List bin = Uint8List.fromList(ascii.encode('123456789'));
      final Map<String, dynamic> manifest = <String, dynamic>{
        'manifest': <String, dynamic>{
          'application': <String, dynamic>{
            'bin_file': 'app.bin',
            'init_packet_data': <String, dynamic>{
              'device_type': 0x0052,
              'device_revision': 0x0001,
              'application_version': 0x00000102,
              'softdevice_req': <int>[0x0087],
            },
          },
        },
      };

      final List<DfuFirmwarePart> parts = DfuZipParser.parseExtractedFiles(
        <String, Uint8List>{
          'manifest.json':
              Uint8List.fromList(utf8.encode(jsonEncode(manifest))),
          'app.bin': bin,
        },
      );

      final Uint8List? initPacket = parts.first.initPacketBytes;
      expect(initPacket, isNotNull);
      expect(initPacket!.length, equals(14));
      final ByteData view = ByteData.sublistView(initPacket);
      expect(view.getUint16(0, Endian.little), equals(0x0052));
      expect(view.getUint16(2, Endian.little), equals(0x0001));
      expect(view.getUint32(4, Endian.little), equals(0x00000102));
      expect(view.getUint16(8, Endian.little), equals(1));
      expect(view.getUint16(10, Endian.little), equals(0x0087));
      expect(view.getUint16(12, Endian.little), equals(0x29B1));
    });

    test('parses legacy ZIP archive without manifest.json', () {
      final List<DfuFirmwarePart> parts = DfuZipParser.parseExtractedFiles(
        <String, Uint8List>{
          'softdevice.bin': Uint8List(64),
          'application.bin': Uint8List(128),
          'application.dat': Uint8List.fromList(<int>[9, 8, 7]),
        },
      );

      expect(parts, hasLength(2));
      expect(parts[0].type, equals(DfuFirmwareType.softdevice));
      expect(parts[1].type, equals(DfuFirmwareType.application));
      expect(parts[1].initPacketBytes, equals(<int>[9, 8, 7]));
    });

    test('throws invalidFirmware when sd_size + bl_size mismatches length', () {
      final Map<String, dynamic> manifest = <String, dynamic>{
        'manifest': <String, dynamic>{
          'softdevice_bootloader': <String, dynamic>{
            'bin_file': 'sd_bl.bin',
            'sd_size': 100,
            'bl_size': 50,
          },
        },
      };

      expect(
        () => DfuZipParser.parseExtractedFiles(
          <String, Uint8List>{
            'manifest.json':
                Uint8List.fromList(utf8.encode(jsonEncode(manifest))),
            'sd_bl.bin': Uint8List(120),
          },
        ),
        throwsA(
          isA<DfuError>().having(
            (DfuError e) => e.type,
            'type',
            DfuErrorType.invalidFirmware,
          ),
        ),
      );
    });
  });
}
