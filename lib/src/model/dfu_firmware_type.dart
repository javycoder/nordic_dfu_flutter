/// Supported firmware image types in Nordic Semiconductor DFU packages.
enum DfuFirmwareType {
  /// SoftDevice firmware image (Legacy DFU bit mask `0x01`).
  softdevice(0x01),

  /// Bootloader firmware image (Legacy DFU bit mask `0x02`).
  bootloader(0x02),

  /// Combined SoftDevice and Bootloader image (Legacy DFU bit mask `0x03`).
  softdeviceBootloader(0x03),

  /// Application firmware image (Legacy DFU bit mask `0x04`).
  application(0x04);

  /// Creates a firmware type with its corresponding Legacy DFU bit mask.
  const DfuFirmwareType(this.legacyMask);

  /// Bit mask written to the Legacy DFU Control Point during Start DFU.
  final int legacyMask;
}
