/// CRC-16/IBM exactly as the protocol page's `crc_IBM` C code: init 0x0000, reflected polynomial 0xA001, no final XOR.
abstract final class ZenithCrc16 {
  static int compute(List<int> bytes) {
    var crc = 0x0000;
    for (final b in bytes) {
      crc ^= b & 0xFF;
      for (var i = 0; i < 8; i++) {
        if (crc & 1 != 0) {
          crc = (crc >> 1) ^ 0xA001;
        } else {
          crc >>= 1;
        }
      }
    }
    return crc & 0xFFFF;
  }
}
