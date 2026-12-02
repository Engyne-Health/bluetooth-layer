import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

ZenithOutgoing msg(int cmd, [List<int> data = const [0]]) => ZenithOutgoing(cmd, Uint8List.fromList(data));

class Rig {
  final FakeAsync async;
  final writes = <Uint8List>[];
  final errors = <Object>[];
  final sent = <String>[];
  Duration writeTime = Duration.zero;
  Object? failWith;
  int version = 4;
  late final ZenithSendQueue queue;
  final DateTime start = DateTime.utc(2026, 12, 2);

  Rig(this.async, {int chunk = 20}) {
    queue = ZenithSendQueue(
      write: (bytes) async {
        if (writeTime > Duration.zero) await Future<void>.delayed(writeTime);
        final f = failWith;
        if (f != null) throw f;
        writes.add(bytes);
      },
      currentVersion: () => version,
      onWriteError: (e, m) => errors.add(e),
      onSend: (frame, m) => sent.add('${m.command}:${m.data.first}'),
      now: () => start.add(async.elapsed),
      rateMargin: Duration.zero, // the existing timing tests assert the exact floors
      writeChunkSize: chunk,
    );
  }

  void settle([Duration d = Duration.zero]) {
    async.elapse(d);
    async.flushMicrotasks();
  }

  /// Commands (second byte of each message's first data byte is not needed): list of (command, firstDataByte).
  List<String> get order => sent;
}

void main() {
  test('sends a frame as 20-byte write-with-response chunks, in order', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.queue.enqueue(msg(2, List.generate(50, (i) => i)));
      r.settle();
      expect(r.writes.map((w) => w.length), [20, 20, 18]);
      final joined = r.writes.expand((w) => w).toList();
      expect(joined.length, 58); // 8-byte header + 50
      expect(joined.sublist(0, 2), [0xE9, 0x87]);
      expect(joined[2], 4); // current version
    });
  });

  test('writeChunkSize 0 sends each frame in one write', () {
    fakeAsync((async) {
      final r = Rig(async, chunk: 0);
      r.queue.enqueue(msg(2, List.generate(50, (i) => i)));
      r.settle();
      expect(r.writes.length, 1);
      expect(r.writes.single.length, 58);
    });
  });

  test('a per-message version overrides the current version', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.queue.enqueue(msg(0), version: 3);
      r.queue.enqueue(msg(1));
      r.settle();
      expect(r.writes[0][2], 3);
      expect(r.writes[1][2], 4);
    });
  });

  test('writes are serialised: the next frame waits for the previous write to finish', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 100);
      r.queue.enqueue(msg(1, [1]));
      r.queue.enqueue(msg(2, [2]));
      r.settle();
      expect(r.writes, isEmpty);
      r.settle(const Duration(milliseconds: 100));
      expect(r.writes.length, 1);
      r.settle(const Duration(milliseconds: 100));
      expect(r.writes.length, 2);
    });
  });

  test('latest value wins for a key while a write is in flight', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 50);
      r.queue.enqueue(msg(1, [1]), key: 'busy');
      r.settle(); // first is in flight
      r.queue.enqueue(msg(2, [10]), key: 'k');
      r.queue.enqueue(msg(2, [11]), key: 'k');
      r.queue.enqueue(msg(2, [12]), key: 'k');
      expect(r.queue.pendingCount, 1);
      r.settle(const Duration(seconds: 1));
      expect(r.order, ['1:1', '2:12']);
    });
  });

  test('a rate floor spaces a key out and the waiting value is the latest', () {
    fakeAsync((async) {
      final r = Rig(async);
      const floor = Duration(milliseconds: 1000);
      r.queue.enqueue(msg(2, [1]), key: 'sf', minInterval: floor);
      r.settle();
      expect(r.order, ['2:1']);
      r.queue.enqueue(msg(2, [2]), key: 'sf', minInterval: floor);
      r.settle(const Duration(milliseconds: 400));
      r.queue.enqueue(msg(2, [3]), key: 'sf', minInterval: floor);
      r.settle(const Duration(milliseconds: 500));
      expect(r.order, ['2:1'], reason: 'still inside the 1000 ms floor');
      r.settle(const Duration(milliseconds: 100));
      expect(r.order, ['2:1', '2:3'], reason: 'sent at 1000 ms with the latest value');
    });
  });

  test('a key waiting on its floor does not block other keys', () {
    fakeAsync((async) {
      final r = Rig(async);
      const floor = Duration(seconds: 1);
      r.queue.enqueue(msg(2, [1]), key: 'sf', minInterval: floor);
      r.settle();
      r.queue.enqueue(msg(2, [2]), key: 'sf', minInterval: floor);
      r.queue.enqueue(msg(3, [9]), key: 'other');
      r.settle();
      expect(r.order, ['2:1', '3:9']);
      r.settle(floor);
      expect(r.order, ['2:1', '3:9', '2:2']);
    });
  });

  test('field values use a 500 ms floor and switch fields a 1000 ms floor', () {
    expect(ZenithSendQueue.fieldValueInterval, const Duration(milliseconds: 500));
    expect(ZenithSendQueue.switchFieldInterval, const Duration(milliseconds: 1000));
  });

  test('high priority is sent before normal, otherwise first in first out', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 10);
      r.queue.enqueue(msg(1, [0]), key: 'blocker');
      r.settle(); // blocker in flight
      r.queue.enqueue(msg(2, [1]), key: 'a');
      r.queue.enqueue(msg(2, [2]), key: 'b');
      r.queue.enqueue(msg(8, [3]), key: 'nav', priority: ZenithSendPriority.high);
      r.settle(const Duration(seconds: 1));
      expect(r.order, ['1:0', '8:3', '2:1', '2:2']);
    });
  });

  test('re-queuing a key as high priority upgrades it and keeps its position', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 10);
      r.queue.enqueue(msg(1, [0]), key: 'blocker');
      r.settle();
      r.queue.enqueue(msg(2, [1]), key: 'a');
      r.queue.enqueue(msg(2, [2]), key: 'b');
      r.queue.enqueue(msg(2, [5]), key: 'b', priority: ZenithSendPriority.high);
      r.settle(const Duration(seconds: 1));
      expect(r.order, ['1:0', '2:5', '2:1']);
    });
  });

  test('a null key is never coalesced', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 10);
      r.queue.enqueue(msg(1, [0]), key: 'blocker');
      r.settle();
      r.queue.enqueue(msg(2, [1]));
      r.queue.enqueue(msg(2, [2]));
      expect(r.queue.pendingCount, 2);
      r.settle(const Duration(seconds: 1));
      expect(r.order, ['1:0', '2:1', '2:2']);
    });
  });

  test('clear drops waiting messages and flush completes', () {
    fakeAsync((async) {
      final r = Rig(async)..writeTime = const Duration(milliseconds: 10);
      var flushed = false;
      r.queue.enqueue(msg(1, [0]), key: 'a');
      r.settle();
      r.queue.enqueue(msg(2, [1]), key: 'b');
      r.queue.enqueue(msg(2, [2]), key: 'c', minInterval: const Duration(seconds: 5));
      r.queue.flush().then((_) => flushed = true);
      r.queue.clear();
      r.settle(const Duration(seconds: 1));
      expect(r.queue.pendingCount, 0);
      expect(r.order, ['1:0']);
      expect(flushed, isTrue);
    });
  });

  test('flush completes immediately when idle and after pending messages are sent', () {
    fakeAsync((async) {
      final r = Rig(async);
      var done = 0;
      r.queue.flush().then((_) => done++);
      r.settle();
      expect(done, 1);
      r.queue.enqueue(msg(2, [1]), key: 'k', minInterval: const Duration(seconds: 1));
      r.settle();
      r.queue.enqueue(msg(2, [2]), key: 'k', minInterval: const Duration(seconds: 1));
      r.queue.flush().then((_) => done++);
      r.settle();
      expect(done, 1, reason: 'second message still waiting on the floor');
      r.settle(const Duration(seconds: 1));
      expect(done, 2);
    });
  });

  test('cancelKey removes a waiting message and can idle the queue', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.queue.enqueue(msg(2, [1]), key: 'k', minInterval: const Duration(seconds: 1));
      r.settle();
      r.queue.enqueue(msg(2, [2]), key: 'k', minInterval: const Duration(seconds: 1));
      var flushed = false;
      r.queue.flush().then((_) => flushed = true);
      r.queue.cancelKey('k');
      r.queue.cancelKey('missing');
      r.settle(const Duration(seconds: 2));
      expect(r.order, ['2:1']);
      expect(flushed, isTrue);
    });
  });

  test('a failed write is reported, dropped, and the next message still goes', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.failWith = StateError('link gone');
      r.queue.enqueue(msg(2, [1]), key: 'a');
      r.settle();
      expect(r.errors.length, 1);
      r.failWith = null;
      r.queue.enqueue(msg(2, [2]), key: 'b');
      r.settle();
      expect(r.writes.length, 1);
      expect(r.queue.pendingCount, 0);
    });
  });

  test('reset forgets send times so the first message after it is not delayed', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.queue.enqueue(msg(2, [1]), key: 'k', minInterval: const Duration(seconds: 10));
      r.settle();
      r.queue.reset();
      r.queue.enqueue(msg(2, [2]), key: 'k', minInterval: const Duration(seconds: 10));
      r.settle();
      expect(r.order, ['2:1', '2:2']);
    });
  });

  test('dispose stops everything and ignores later messages', () {
    fakeAsync((async) {
      final r = Rig(async);
      r.queue.enqueue(msg(2, [1]), key: 'k', minInterval: const Duration(seconds: 10));
      r.settle();
      r.queue.enqueue(msg(2, [2]), key: 'k', minInterval: const Duration(seconds: 10));
      r.queue.dispose();
      r.queue.enqueue(msg(3, [3]));
      r.settle(const Duration(seconds: 30));
      expect(r.order, ['2:1']);
      expect(r.queue.pendingCount, 0);
    });
  });

  test('the default margin keeps every same-key gap above the floor, even with uneven write times', () {
    fakeAsync((async) {
      final starts = <Duration>[];
      var writeMs = 0;
      final q = ZenithSendQueue(
        write: (bytes) async {
          await Future<void>.delayed(Duration(milliseconds: writeMs));
          starts.add(async.elapsed);
        },
        currentVersion: () => 4,
        now: () => DateTime.fromMillisecondsSinceEpoch(0).add(async.elapsed),
        writeChunkSize: 0,
      );
      const floor = Duration(milliseconds: 1000);
      for (var i = 0; i < 6; i++) {
        writeMs = i.isEven ? 20 : 1; // arrival jitter: slow write, then fast write
        q.enqueue(msg(2, [i]), key: 'sf', minInterval: floor);
        async.elapse(const Duration(milliseconds: 1500));
      }
      expect(starts.length, 6);
      for (var i = 1; i < starts.length; i++) {
        expect(starts[i] - starts[i - 1], greaterThanOrEqualTo(floor));
      }
      q.dispose();
    });
  });

  test('the margin applies only to messages that have a floor', () {
    fakeAsync((async) {
      final r = Rig(async);
      final q = ZenithSendQueue(
        write: (b) async {},
        currentVersion: () => 4,
        now: () => DateTime.fromMillisecondsSinceEpoch(0).add(async.elapsed),
      );
      expect(q.rateMargin, ZenithSendQueue.defaultRateMargin);
      expect(ZenithSendQueue.defaultRateMargin, const Duration(milliseconds: 50));
      q.dispose();
      r.queue.dispose();
    });
  });

  test('works with the real clock default', () async {
    final written = <Uint8List>[];
    final q = ZenithSendQueue(write: (b) async => written.add(b), currentVersion: () => 4);
    q.enqueue(msg(2, [1]));
    await q.flush();
    expect(written.length, 1);
    q.dispose();
  });
}
