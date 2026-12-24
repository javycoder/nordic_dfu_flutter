/// Checksum utilities used by Nordic Legacy DFU, Secure DFU, and ZIP decoding.
class DfuCrc {
  DfuCrc._();

  /// Precomputed IEEE 802.3 CRC-32 lookup table (reflected polynomial `0xEDB88320`).
  static final List<int> _crc32Table = _buildCrc32Table();

  /// Computes CRC-16/CCITT-FALSE (polynomial `0x1021`, initial value `0xFFFF`,
  /// non-reflected, no final XOR) as used by Nordic Legacy DFU init packets.
  ///
  /// For ASCII `"123456789"`, this returns `0x29B1`.
  static int crc16Ccitt(List<int> data, {int initialValue = 0xFFFF}) {
    int crc = initialValue & 0xFFFF;
    for (int i = 0; i < data.length; i++) {
      final int byte = data[i] & 0xFF;
      crc = ((crc >> 8) & 0xFF) | ((crc << 8) & 0xFF00);
      crc ^= byte;
      crc ^= (crc & 0xFF) >> 4;
      crc ^= (crc << 12) & 0xFFFF;
      crc ^= ((crc & 0xFF) << 5) & 0xFFFF;
    }
    return crc & 0xFFFF;
  }

  /// Computes IEEE 802.3 CRC-32 (polynomial `0xEDB88320`) as used by Nordic
  /// Secure DFU and standard ZIP archives.
  ///
  /// Supply [previousCrc] to compute an incremental running checksum across
  /// multiple chunks: `crc32(part2, previousCrc: crc32(part1)) == crc32(part1 + part2)`.
  ///
  /// For ASCII `"123456789"`, this returns `0xCBF43926`.
  static int crc32(List<int> data, {int previousCrc = 0}) {
    int crc = (previousCrc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
    for (int i = 0; i < data.length; i++) {
      final int tableIndex = (crc ^ (data[i] & 0xFF)) & 0xFF;
      crc = ((crc >>> 8) ^ _crc32Table[tableIndex]) & 0xFFFFFFFF;
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static List<int> _buildCrc32Table() {
    final List<int> table = List<int>.filled(256, 0);
    for (int i = 0; i < 256; i++) {
      int value = i;
      for (int bit = 0; bit < 8; bit++) {
        if ((value & 1) != 0) {
          value = (value >>> 1) ^ 0xEDB88320;
        } else {
          value = value >>> 1;
        }
      }
      table[i] = value & 0xFFFFFFFF;
    }
    return table;
  }
}
