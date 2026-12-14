/// CRC16-CCITT-FALSE (poly 0x1021, init 0xFFFF, MSB first, no final xor)
/// per spec Appendix B; nibble-table form, verified against the firmware's
/// implementation and the Appendix-A wire vectors.
///
/// Port of SimpleTrackerJava `core/.../logic/v2/V2Crc.java`.
abstract final class V2Crc {
  static const List<int> _table = [
    0x0000, 0x1021, 0x2042, 0x3063, 0x4084, 0x50A5, 0x60C6, 0x70E7, //
    0x8108, 0x9129, 0xA14A, 0xB16B, 0xC18C, 0xD1AD, 0xE1CE, 0xF1EF,
  ];

  /// Package-visible nibble for the codec's incremental CRC.
  static int tableNibble(int index) => _table[index];

  static int compute(List<int> data, int offset, int len) {
    var crc = 0xFFFF;
    for (var i = 0; i < len; i++) {
      crc ^= (data[offset + i] & 0xFF) << 8;
      for (var shift = 0; shift < 2; shift++) {
        crc = ((crc << 4) & 0xFFFF) ^ _table[(crc >> 12) & 0x0F];
      }
    }
    return crc;
  }
}
