import 'dart:typed_data';

import 'zenith_crc16.dart';
import 'zenith_protocol.dart';

/// One decoded protocol frame. The decoder is version-agnostic: [version] is whatever the device sent.
class ZenithFrame {
  final int version;
  final int command;
  final Uint8List data;

  const ZenithFrame({required this.version, required this.command, required this.data});

  /// `E987 | version | command | CRC16(data) | length | data`, big-endian.
  static Uint8List encode({required int command, required Uint8List data, int version = ZenithProtocol.version}) {
    if (data.length > 0xFFFF) throw ArgumentError.value(data.length, 'data', 'longer than 65535 bytes');
    final out = Uint8List(ZenithProtocol.headerSize + data.length);
    final crc = ZenithCrc16.compute(data);
    out[0] = ZenithProtocol.protocolIdHigh;
    out[1] = ZenithProtocol.protocolIdLow;
    out[2] = version & 0xFF;
    out[3] = command & 0xFF;
    out[4] = (crc >> 8) & 0xFF;
    out[5] = crc & 0xFF;
    out[6] = (data.length >> 8) & 0xFF;
    out[7] = data.length & 0xFF;
    out.setRange(ZenithProtocol.headerSize, out.length, data);
    return out;
  }

  @override
  String toString() => 'ZenithFrame(v$version cmd 0x${command.toRadixString(16)} ${data.length}B)';
}

/// Reassembles frames from a stream of notify chunks (the device sends at most 17 bytes at a time).
///
/// Tolerates garbage before a frame (resyncs on the next `E9 87`), several frames in one chunk and frames split
/// across any number of chunks. Drops frames whose CRC does not match (counted in [crcErrors]) and rejects absurd
/// lengths (above [maxDataLength]) so a corrupt header cannot stall the stream.
class ZenithFrameDecoder {
  /// Longest data field accepted. The largest real payload is a 1024-point route (2 + 1 + 2048 bytes).
  static const int maxDataLength = 4096;

  final List<int> _buffer = [];

  /// Frames dropped because the CRC did not match.
  int crcErrors = 0;

  /// Bytes discarded while hunting for a protocol ID or after an invalid header.
  int droppedBytes = 0;

  /// Bytes buffered while waiting for the rest of a frame.
  int get pendingBytes => _buffer.length;

  void reset() => _buffer.clear();

  /// Feed a notify chunk; returns every frame completed by it, in order.
  List<ZenithFrame> addChunk(List<int> bytes) {
    _buffer.addAll(bytes);
    final frames = <ZenithFrame>[];
    while (true) {
      final start = _findProtocolId();
      if (start < 0) break;
      if (start > 0) {
        droppedBytes += start;
        _buffer.removeRange(0, start);
      }
      if (_buffer.length < ZenithProtocol.headerSize) break;
      final length = (_buffer[6] << 8) | _buffer[7];
      if (length > maxDataLength) {
        _dropBytes(2); // skip this protocol ID and hunt for the next
        continue;
      }
      final total = ZenithProtocol.headerSize + length;
      if (_buffer.length < total) break;
      final data = Uint8List.fromList(_buffer.sublist(ZenithProtocol.headerSize, total));
      final crc = (_buffer[4] << 8) | _buffer[5];
      if (ZenithCrc16.compute(data) != crc) {
        crcErrors++;
        _dropBytes(2); // do not trust the length; resync from the next possible header
        continue;
      }
      frames.add(ZenithFrame(version: _buffer[2], command: _buffer[3], data: data));
      _buffer.removeRange(0, total);
    }
    return frames;
  }

  void _dropBytes(int n) {
    droppedBytes += n;
    _buffer.removeRange(0, n);
  }

  /// Index of the first `E9 87` (or a trailing lone `E9`, which may start one); -1 after clearing the buffer.
  int _findProtocolId() {
    for (var i = 0; i < _buffer.length; i++) {
      if (_buffer[i] != ZenithProtocol.protocolIdHigh) continue;
      if (i + 1 >= _buffer.length) return i; // lone E9 at the end: keep it
      if (_buffer[i + 1] == ZenithProtocol.protocolIdLow) return i;
    }
    droppedBytes += _buffer.length;
    _buffer.clear();
    return -1;
  }
}
