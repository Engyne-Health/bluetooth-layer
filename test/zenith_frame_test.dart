import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

Uint8List _hex(String s) {
  final clean = s.replaceAll(RegExp(r'\s'), '');
  return Uint8List.fromList([
    for (var i = 0; i < clean.length; i += 2) int.parse(clean.substring(i, i + 2), radix: 16),
  ]);
}

/// The page's switch-field example frame (46 data bytes, CRC E0E0, version 0x03).
Uint8List _switchFieldFrame() => _hex(
  'E9 87 03 02 E0 E0 00 2E 06 04 44 69 73 74 02 4B 6D 00 03 53 50 44 04 6B 6D 2F 68 00 04 47 52 41 44 01 25 00 0B '
  '4C 41 50 20 41 56 47 20 53 50 44 04 6B 6D 2F 68 00',
);

const _versionFrameHex = 'E9 87 03 00 B6 F6 00 07 01 00 01 26 19 03 1C';

void main() {
  group('ZenithCrc16', () {
    test('page vector: switch-field example data gives E0E0', () {
      final data = _switchFieldFrame().sublist(8);
      expect(data.length, 46);
      expect(ZenithCrc16.compute(data), 0xE0E0);
    });

    test('page vector: version reply data gives B6F6', () {
      expect(ZenithCrc16.compute(_hex('01 00 01 26 19 03 1C')), 0xB6F6);
    });

    test('data [0x00] gives 0x0000, matching the get-all-info example', () {
      expect(ZenithCrc16.compute([0x00]), 0x0000);
    });

    test('empty input is 0 and bytes are masked to 8 bits', () {
      expect(ZenithCrc16.compute(const []), 0);
      expect(ZenithCrc16.compute([0x1FF]), ZenithCrc16.compute([0xFF]));
    });
  });

  group('ZenithFrame.encode', () {
    test('get-all-info with version 0x03 reproduces the documented bytes', () {
      final bytes = ZenithFrame.encode(command: 0x00, data: Uint8List.fromList([0x00]), version: 0x03);
      expect(bytes, _hex('E9 87 03 00 00 00 00 01 00'));
    });

    test('default version is 0x04', () {
      final bytes = ZenithFrame.encode(command: 0x02, data: Uint8List.fromList([1, 2, 3]));
      expect(bytes[2], 0x04);
      expect(bytes[3], 0x02);
      expect(bytes.sublist(6, 8), [0, 3]);
    });

    test('switch-field data encodes to the page frame (version 3)', () {
      final data = _switchFieldFrame().sublist(8);
      expect(ZenithFrame.encode(command: 0x02, data: data, version: 3), _switchFieldFrame());
    });

    test('rejects data over 65535 bytes', () {
      expect(() => ZenithFrame.encode(command: 0, data: Uint8List(0x10000)), throwsArgumentError);
    });

    test('toString names the command', () {
      final f = ZenithFrame(version: 4, command: 0x0A, data: Uint8List(2));
      expect(f.toString(), contains('0xa'));
    });
  });

  group('ZenithFrameDecoder', () {
    test('decodes the version reply (version-agnostic, 0x03 header)', () {
      final d = ZenithFrameDecoder();
      final frames = d.addChunk(_hex(_versionFrameHex));
      expect(frames, hasLength(1));
      expect(frames.single.version, 3);
      expect(frames.single.command, 0);
      expect(frames.single.data, _hex('01 00 01 26 19 03 1C'));
      expect(d.crcErrors, 0);
      expect(d.pendingBytes, 0);
    });

    test('reassembles at every split point', () {
      final bytes = _switchFieldFrame();
      for (var split = 1; split < bytes.length; split++) {
        final d = ZenithFrameDecoder();
        final first = d.addChunk(bytes.sublist(0, split));
        final second = d.addChunk(bytes.sublist(split));
        expect([...first, ...second], hasLength(1), reason: 'split at $split');
        expect((first + second).single.data.length, 46);
      }
    });

    test('reassembles from 17-byte chunks and random chunk sizes', () {
      final bytes = _switchFieldFrame();
      final d = ZenithFrameDecoder();
      final got = <ZenithFrame>[];
      for (var i = 0; i < bytes.length; i += 17) {
        got.addAll(d.addChunk(bytes.sublist(i, min(i + 17, bytes.length))));
      }
      expect(got, hasLength(1));

      final rnd = Random(42);
      for (var run = 0; run < 200; run++) {
        final dec = ZenithFrameDecoder();
        final out = <ZenithFrame>[];
        var i = 0;
        while (i < bytes.length) {
          final n = 1 + rnd.nextInt(17);
          out.addAll(dec.addChunk(bytes.sublist(i, min(i + n, bytes.length))));
          i += n;
        }
        expect(out, hasLength(1));
      }
    });

    test('two frames in one chunk, and a frame plus the start of another', () {
      final a = _hex(_versionFrameHex);
      final b = _switchFieldFrame();
      final d = ZenithFrameDecoder();
      expect(d.addChunk([...a, ...b]), hasLength(2));

      final d2 = ZenithFrameDecoder();
      final first = d2.addChunk([...a, ...b.sublist(0, 10)]);
      expect(first, hasLength(1));
      expect(d2.pendingBytes, 10);
      expect(d2.addChunk(b.sublist(10)), hasLength(1));
    });

    test('resyncs after leading garbage, including a lone E9 and E9 not followed by 87', () {
      final d = ZenithFrameDecoder();
      final frames = d.addChunk([0x00, 0x11, 0xE9, 0x12, 0xE9, 0xE9, ..._hex(_versionFrameHex)]);
      expect(frames, hasLength(1));
      expect(d.droppedBytes, greaterThan(0));
    });

    test('a trailing lone E9 is kept and completed by the next chunk', () {
      final frame = _hex(_versionFrameHex);
      final d = ZenithFrameDecoder();
      expect(d.addChunk([0x55, 0xE9]), isEmpty);
      expect(d.pendingBytes, 1);
      expect(d.addChunk(frame.sublist(1)), hasLength(1));
    });

    test('pure garbage is discarded', () {
      final d = ZenithFrameDecoder();
      expect(d.addChunk([1, 2, 3, 4, 5]), isEmpty);
      expect(d.pendingBytes, 0);
      expect(d.droppedBytes, 5);
    });

    test('bad CRC is dropped, counted, and the next good frame still decodes', () {
      final bad = _hex(_versionFrameHex);
      bad[4] ^= 0xFF;
      final d = ZenithFrameDecoder();
      final frames = d.addChunk([...bad, ..._hex(_versionFrameHex)]);
      expect(frames, hasLength(1));
      expect(d.crcErrors, 1);
    });

    test('absurd length is rejected and the stream recovers', () {
      final d = ZenithFrameDecoder();
      final huge = _hex('E9 87 04 00 00 00 FF FF');
      final frames = d.addChunk([...huge, ..._hex(_versionFrameHex)]);
      expect(frames, hasLength(1));
      expect(d.pendingBytes, 0);
    });

    test('an empty data field is a valid frame (CRC 0)', () {
      final d = ZenithFrameDecoder();
      final frames = d.addChunk(ZenithFrame.encode(command: 0x06, data: Uint8List(0)));
      expect(frames.single.data, isEmpty);
    });

    test('reset clears buffered bytes', () {
      final d = ZenithFrameDecoder();
      d.addChunk(_hex(_versionFrameHex).sublist(0, 9));
      expect(d.pendingBytes, 9);
      d.reset();
      expect(d.pendingBytes, 0);
    });

    test('round trip of encoded frames through 17-byte chunks, large route', () {
      final route = ZenithMessages.navRoute([for (var i = 0; i < 1024; i++) ZenithPoint(i % 131, i % 81)]);
      final bytes = route.toFrame();
      final d = ZenithFrameDecoder();
      final out = <ZenithFrame>[];
      for (var i = 0; i < bytes.length; i += 17) {
        out.addAll(d.addChunk(bytes.sublist(i, min(i + 17, bytes.length))));
      }
      expect(out, hasLength(1));
      expect(out.single.data.length, 3 + 2048);
    });
  });
}
