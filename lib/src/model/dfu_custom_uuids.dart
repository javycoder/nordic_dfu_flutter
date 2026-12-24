import '../protocol/dfu_uuids.dart';

/// Custom GATT UUID overrides for Legacy DFU, Secure DFU, and Buttonless DFU.
///
/// All fields default to the official Nordic Semiconductor DFU specification
/// UUIDs. Override only the UUIDs customized by your peripheral firmware.
class DfuUuidConfiguration {
  /// Creates a [DfuUuidConfiguration] using standard Nordic UUIDs by default.
  const DfuUuidConfiguration({
    this.legacyServiceUuid = DfuUuids.legacyDfuService,
    this.legacyControlPointUuid = DfuUuids.legacyDfuControlPoint,
    this.legacyPacketUuid = DfuUuids.legacyDfuPacket,
    this.legacyVersionUuid = DfuUuids.legacyDfuVersion,
    this.secureServiceUuid = DfuUuids.secureDfuService,
    this.secureControlPointUuid = DfuUuids.secureDfuControlPoint,
    this.securePacketUuid = DfuUuids.secureDfuPacket,
    this.buttonlessServiceUuid = DfuUuids.secureDfuService,
    this.buttonlessWithoutBondsUuid = DfuUuids.buttonlessDfuWithoutBonds,
    this.buttonlessWithBondsUuid = DfuUuids.buttonlessDfuWithBonds,
    this.experimentalButtonlessServiceUuid =
        DfuUuids.experimentalButtonlessDfuService,
    this.experimentalButtonlessCharacteristicUuid =
        DfuUuids.experimentalButtonlessDfuCharacteristic,
  });

  /// Default configuration containing standard Nordic Semiconductor UUIDs.
  static const DfuUuidConfiguration standard = DfuUuidConfiguration();

  /// Legacy DFU Service UUID (default `00001530-1212-EFDE-1523-785FEABCD123`).
  final String legacyServiceUuid;

  /// Legacy DFU Control Point Characteristic UUID (`0x1531`).
  final String legacyControlPointUuid;

  /// Legacy DFU Packet Characteristic UUID (`0x1532`).
  final String legacyPacketUuid;

  /// Legacy DFU Version Characteristic UUID (`0x1534`).
  final String legacyVersionUuid;

  /// Secure DFU Service UUID (default `0000FE59-0000-1000-8000-00805F9B34FB`).
  final String secureServiceUuid;

  /// Secure DFU Control Point Characteristic UUID (`8EC90001-...`).
  final String secureControlPointUuid;

  /// Secure DFU Packet Characteristic UUID (`8EC90002-...`).
  final String securePacketUuid;

  /// Secure DFU Buttonless Service UUID (default `0xFE59`).
  final String buttonlessServiceUuid;

  /// Buttonless DFU Characteristic UUID without bonds (`8EC90003-...`).
  final String buttonlessWithoutBondsUuid;

  /// Buttonless DFU Characteristic UUID with bonds (`8EC90004-...`).
  final String buttonlessWithBondsUuid;

  /// Experimental SDK 12 Buttonless DFU Service UUID (`8E400001-...`).
  final String experimentalButtonlessServiceUuid;

  /// Experimental SDK 12 Buttonless DFU Characteristic UUID (`8E400001-...`).
  final String experimentalButtonlessCharacteristicUuid;

  /// Returns a copy of this configuration with selected UUIDs replaced.
  DfuUuidConfiguration copyWith({
    String? legacyServiceUuid,
    String? legacyControlPointUuid,
    String? legacyPacketUuid,
    String? legacyVersionUuid,
    String? secureServiceUuid,
    String? secureControlPointUuid,
    String? securePacketUuid,
    String? buttonlessServiceUuid,
    String? buttonlessWithoutBondsUuid,
    String? buttonlessWithBondsUuid,
    String? experimentalButtonlessServiceUuid,
    String? experimentalButtonlessCharacteristicUuid,
  }) {
    return DfuUuidConfiguration(
      legacyServiceUuid: legacyServiceUuid ?? this.legacyServiceUuid,
      legacyControlPointUuid:
          legacyControlPointUuid ?? this.legacyControlPointUuid,
      legacyPacketUuid: legacyPacketUuid ?? this.legacyPacketUuid,
      legacyVersionUuid: legacyVersionUuid ?? this.legacyVersionUuid,
      secureServiceUuid: secureServiceUuid ?? this.secureServiceUuid,
      secureControlPointUuid:
          secureControlPointUuid ?? this.secureControlPointUuid,
      securePacketUuid: securePacketUuid ?? this.securePacketUuid,
      buttonlessServiceUuid:
          buttonlessServiceUuid ?? this.buttonlessServiceUuid,
      buttonlessWithoutBondsUuid:
          buttonlessWithoutBondsUuid ?? this.buttonlessWithoutBondsUuid,
      buttonlessWithBondsUuid:
          buttonlessWithBondsUuid ?? this.buttonlessWithBondsUuid,
      experimentalButtonlessServiceUuid: experimentalButtonlessServiceUuid ??
          this.experimentalButtonlessServiceUuid,
      experimentalButtonlessCharacteristicUuid:
          experimentalButtonlessCharacteristicUuid ??
              this.experimentalButtonlessCharacteristicUuid,
    );
  }
}
