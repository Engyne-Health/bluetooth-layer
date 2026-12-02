import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_probe/gauge_sweep.dart';

void main() {
  group('parseFieldId', () {
    test('decimal, 0x hex, h-suffix hex and bare hex letters', () {
      expect(parseFieldId('6'), 6);
      expect(parseFieldId(' 20 '), 20);
      expect(parseFieldId('0x14'), 0x14);
      expect(parseFieldId('0X0c'), 0x0C);
      expect(parseFieldId('1Fh'), 0x1F);
      expect(parseFieldId('1f'), 0x1F);
      expect(parseFieldId('255'), 255);
    });

    test('rejects empty, out-of-range and junk', () {
      expect(parseFieldId(''), isNull);
      expect(parseFieldId('256'), isNull);
      expect(parseFieldId('-1'), isNull);
      expect(parseFieldId('0xZZ'), isNull);
      expect(parseFieldId('abc g'), isNull);
    });
  });

  group('guessedFieldName', () {
    test('uses the page activity names and falls back to ID n', () {
      expect(guessedFieldName(3), 'speed');
      expect(guessedFieldName(6), 'power');
      expect(guessedFieldName(0x0C), 'heading');
      expect(guessedFieldName(0x20), 'ID 32');
    });
  });

  group('GaugeSweep', () {
    late List<(GaugeSide, int)> steps;
    GaugeSweep make({int start = 0, int end = 3, Duration interval = const Duration(seconds: 3), GaugeSide? side}) {
      steps = [];
      return GaugeSweep(
        onStep: (s, id) => steps.add((s, id)),
        start: start,
        end: end,
        interval: interval,
        side: side ?? GaugeSide.left,
      );
    }

    test('sends the first ID at once and then one per interval until the end', () {
      fakeAsync((async) {
        final s = make();
        s.startSweep();
        expect(steps, [(GaugeSide.left, 0)]);
        expect(s.running, isTrue);
        expect(s.currentId, 0);
        expect(s.position, 1);
        expect(s.total, 4);

        async.elapse(const Duration(seconds: 3));
        expect(steps.last, (GaugeSide.left, 1));
        async.elapse(const Duration(seconds: 6));
        expect(steps.map((e) => e.$2), [0, 1, 2, 3]);
        expect(s.state, GaugeSweepState.running, reason: 'finishes on the tick after the last ID');
        async.elapse(const Duration(seconds: 3));
        expect(s.state, GaugeSweepState.finished);
        expect(steps.length, 4);
        async.elapse(const Duration(seconds: 30));
        expect(steps.length, 4, reason: 'no more steps after it finished');
        s.dispose();
      });
    });

    test('the right gauge side is passed through', () {
      fakeAsync((async) {
        final s = make(side: GaugeSide.right)..startSweep();
        expect(steps.single, (GaugeSide.right, 0));
        s.dispose();
      });
    });

    test('pause holds the ID and resume continues one interval later', () {
      fakeAsync((async) {
        final s = make(end: 5)..startSweep();
        async.elapse(const Duration(seconds: 3));
        expect(steps.map((e) => e.$2), [0, 1]);
        s.pause();
        expect(s.paused, isTrue);
        async.elapse(const Duration(seconds: 20));
        expect(steps.length, 2, reason: 'nothing sent while paused');
        s.resume();
        expect(s.running, isTrue);
        expect(steps.length, 2, reason: 'resume does not resend');
        async.elapse(const Duration(seconds: 3));
        expect(steps.map((e) => e.$2), [0, 1, 2]);
        s.dispose();
      });
    });

    test('pause and resume are ignored in the wrong state', () {
      fakeAsync((async) {
        final s = make();
        s.pause();
        s.resume();
        expect(s.state, GaugeSweepState.idle);
        s.startSweep();
        s.resume();
        expect(s.running, isTrue);
        s.dispose();
      });
    });

    test('stop cancels and forgets the position', () {
      fakeAsync((async) {
        final s = make()..startSweep();
        s.stop();
        expect(s.state, GaugeSweepState.idle);
        expect(s.currentId, isNull);
        expect(s.position, 0);
        async.elapse(const Duration(seconds: 30));
        expect(steps.length, 1);
        s.dispose();
      });
    });

    test('starting again restarts from the first ID', () {
      fakeAsync((async) {
        final s = make(start: 2, end: 4)..startSweep();
        async.elapse(const Duration(seconds: 3));
        s.startSweep();
        expect(steps.map((e) => e.$2), [2, 3, 2]);
        s.dispose();
      });
    });

    test('an empty range does nothing', () {
      fakeAsync((async) {
        final s = make(start: 5, end: 4)..startSweep();
        expect(steps, isEmpty);
        expect(s.state, GaugeSweepState.idle);
        expect(s.total, 0);
        s.dispose();
      });
    });

    test('a range past 255 does nothing', () {
      fakeAsync((async) {
        final s = make(start: 250, end: 300)..startSweep();
        expect(steps, isEmpty);
        s.dispose();
      });
    });

    test('the interval is held at the 500 ms floor', () {
      fakeAsync((async) {
        final s = make(interval: const Duration(milliseconds: 100), end: 10);
        expect(s.interval, GaugeSweep.minInterval);
        s.startSweep();
        async.elapse(const Duration(milliseconds: 2000));
        // first step at once, then 500, 1000, 1500, 2000 ms
        expect(steps.length, 5);
        s.setInterval(const Duration(milliseconds: 1));
        expect(s.interval, GaugeSweep.minInterval);
        s.dispose();
      });
    });

    test('changing the interval while running re-arms the timer', () {
      fakeAsync((async) {
        final s = make(end: 20)..startSweep();
        s.setInterval(const Duration(seconds: 1));
        async.elapse(const Duration(seconds: 3));
        expect(steps.map((e) => e.$2), [0, 1, 2, 3]);
        s.dispose();
      });
    });

    test('next and previous step by hand and pause a running sweep', () {
      fakeAsync((async) {
        final s = make(end: 5);
        s.next(); // from idle: starts at the first ID, paused
        expect(steps.map((e) => e.$2), [0]);
        expect(s.paused, isTrue);
        s.next();
        s.next();
        expect(steps.map((e) => e.$2), [0, 1, 2]);
        s.previous();
        expect(steps.last.$2, 1);
        s.previous();
        s.previous(); // already at the start: ignored
        expect(steps.last.$2, 0);
        async.elapse(const Duration(seconds: 30));
        expect(steps.length, 5, reason: 'a manual stepper does not auto-advance');
        s.dispose();
      });
    });

    test('next at the end is ignored and previous before any step is ignored', () {
      fakeAsync((async) {
        final s = make(start: 0, end: 1);
        s.previous();
        expect(steps, isEmpty);
        s.next();
        s.next();
        s.next();
        expect(steps.map((e) => e.$2), [0, 1]);
        s.dispose();
      });
    });

    test('next while running stops the timer and holds there', () {
      fakeAsync((async) {
        final s = make(end: 9)..startSweep();
        s.next();
        expect(s.paused, isTrue);
        expect(steps.map((e) => e.$2), [0, 1]);
        async.elapse(const Duration(seconds: 30));
        expect(steps.length, 2);
        s.dispose();
      });
    });

    test('listeners are notified on every change', () {
      fakeAsync((async) {
        final s = make();
        var n = 0;
        s.addListener(() => n++);
        s.startSweep();
        s.pause();
        s.resume();
        s.stop();
        expect(n, greaterThanOrEqualTo(4));
        s.dispose();
      });
    });
  });
}
