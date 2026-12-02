import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../protocol/zenith_messages.dart';

/// Whether a queued message jumps ahead of ordinary updates (navigation prompts and popups do).
enum ZenithSendPriority { normal, high }

class _Pending {
  final int serial;
  final ZenithOutgoing message;
  final String? key;
  final Duration minInterval;
  final ZenithSendPriority priority;
  final int? version;

  _Pending(this.serial, this.message, this.key, this.minInterval, this.priority, this.version);
}

/// Serialised, rate-limited, coalescing outbox to the glasses.
///
/// - **Latest wins per key:** queueing a message under a key that is already waiting replaces it, so a slow link
///   drops stale values instead of delivering them late. A null key is never coalesced.
/// - **Rate floors:** a key is not sent again until its [minInterval] has passed since it was last sent (the spec's
///   500 ms for field values and 1000 ms for switch fields). A message that is not yet allowed does not block other
///   keys.
/// - **Priority:** high-priority messages are chosen before normal ones; otherwise first queued, first sent.
/// - **One write at a time**, each frame cut into [writeChunkSize]-byte writes (0 disables chunking).
///
/// Time comes from [now] and delays from [Timer], so tests can run under `fake_async`.
class ZenithSendQueue {
  /// Spec floor for `0x02/0x00` field values.
  static const Duration fieldValueInterval = Duration(milliseconds: 500);

  /// Spec floor for `0x02/0x06` switch fields.
  static const Duration switchFieldInterval = Duration(milliseconds: 1000);

  /// Default for [rateMargin].
  static const Duration defaultRateMargin = Duration(milliseconds: 50);

  /// Writes one chunk of bytes to the glasses and completes when acknowledged.
  final Future<void> Function(Uint8List bytes) write;

  /// The protocol version to use for messages queued without an explicit one, read at send time.
  final int Function() currentVersion;

  /// Called when a write fails; the message is dropped (it would be stale on a retry).
  final void Function(Object error, ZenithOutgoing message)? onWriteError;

  /// Called with each frame just before it is written (for logging).
  final void Function(Uint8List frame, ZenithOutgoing message)? onSend;

  final DateTime Function() now;

  /// Bytes per BLE write; 0 or less sends each frame in one write.
  final int writeChunkSize;

  /// Extra gap added to every rate floor. The glasses measure the gap between frames *arriving*, but the queue
  /// stamps a send when it starts writing, so write-latency jitter and timers firing a millisecond early can
  /// land a frame 996-999 ms after the last (the page says >= 1000 ms). The margin keeps the arrival gap above
  /// the floor. Only applied to messages that have a floor.
  final Duration rateMargin;

  final List<_Pending> _pending = [];
  final Map<String, DateTime> _lastSent = {};
  Timer? _timer;
  bool _writing = false;
  bool _disposed = false;
  int _serial = 0;
  final List<Completer<void>> _idleWaiters = [];

  ZenithSendQueue({
    required this.write,
    required this.currentVersion,
    this.onWriteError,
    this.onSend,
    DateTime Function()? now,
    this.writeChunkSize = 20,
    this.rateMargin = defaultRateMargin,
  }) : now = now ?? DateTime.now;

  /// Messages waiting to be sent.
  int get pendingCount => _pending.length;

  /// Queue [message]. [key] coalesces; [minInterval] is the floor between sends of the same key; [version] overrides
  /// the negotiated protocol version for this message only.
  void enqueue(
    ZenithOutgoing message, {
    String? key,
    Duration minInterval = Duration.zero,
    ZenithSendPriority priority = ZenithSendPriority.normal,
    int? version,
  }) {
    if (_disposed) return;
    final item = _Pending(_serial++, message, key, minInterval, priority, version);
    if (key != null) {
      final i = _pending.indexWhere((p) => p.key == key);
      if (i >= 0) {
        // Keep the original queue position (and its priority if higher) so a busy key cannot starve the others.
        final old = _pending[i];
        final merged = _Pending(
          old.serial,
          message,
          key,
          minInterval,
          priority == ZenithSendPriority.high ? priority : old.priority,
          version,
        );
        _pending[i] = merged;
        _kick();
        return;
      }
    }
    _pending.add(item);
    _kick();
  }

  /// Drop everything waiting (done on disconnect). A write already in flight completes; its result is ignored.
  void clear() {
    _pending.clear();
    _timer?.cancel();
    _timer = null;
    _completeIdleIfDone();
  }

  /// Drop the waiting message queued under [key], if any (for example a passed-route update made stale by a new route).
  void cancelKey(String key) {
    _pending.removeWhere((p) => p.key == key);
    if (_pending.isEmpty) {
      _timer?.cancel();
      _timer = null;
      _completeIdleIfDone();
    }
  }

  /// Forget the send times too (a new connection starts with a clean slate).
  void reset() {
    clear();
    _lastSent.clear();
  }

  /// Completes when nothing is waiting and nothing is being written.
  Future<void> flush() {
    if (_pending.isEmpty && !_writing) return Future<void>.value();
    final c = Completer<void>();
    _idleWaiters.add(c);
    return c.future;
  }

  void dispose() {
    _disposed = true;
    reset();
  }

  // ---- internals -------------------------------------------------------------------------------------------------

  void _kick() {
    if (_writing || _disposed) return;
    _pump();
  }

  /// The earliest time at which [p] may be sent.
  DateTime _eligibleAt(_Pending p) {
    final key = p.key;
    final last = key == null ? null : _lastSent[key];
    if (last == null) return DateTime.fromMillisecondsSinceEpoch(0);
    final floor = p.minInterval;
    return last.add(floor > Duration.zero ? floor + rateMargin : floor);
  }

  void _pump() {
    _timer?.cancel();
    _timer = null;
    if (_pending.isEmpty) {
      _completeIdleIfDone();
      return;
    }
    final t = now();
    _Pending? best;
    for (final p in _pending) {
      if (_eligibleAt(p).isAfter(t)) continue;
      if (best == null ||
          (p.priority == ZenithSendPriority.high && best.priority != ZenithSendPriority.high) ||
          (p.priority == best.priority && p.serial < best.serial)) {
        best = p;
      }
    }
    if (best == null) {
      // Everything is waiting on a rate floor: wake when the first becomes allowed.
      final earliest = _pending.map(_eligibleAt).reduce((a, b) => a.isBefore(b) ? a : b);
      final wait = earliest.difference(t);
      _timer = Timer(wait > Duration.zero ? wait : Duration.zero, _pump);
      return;
    }
    _pending.remove(best);
    unawaited(_send(best));
  }

  Future<void> _send(_Pending item) async {
    _writing = true;
    final key = item.key;
    if (key != null) _lastSent[key] = now();
    try {
      final frame = item.message.toFrame(version: item.version ?? currentVersion());
      onSend?.call(frame, item.message);
      final step = writeChunkSize > 0 ? writeChunkSize : frame.length;
      for (var i = 0; i < frame.length; i += step) {
        final end = math.min(i + step, frame.length);
        await write(Uint8List.sublistView(frame, i, end));
      }
    } catch (error) {
      onWriteError?.call(error, item.message);
    } finally {
      _writing = false;
    }
    if (_disposed) return;
    _pump();
  }

  void _completeIdleIfDone() {
    if (_pending.isNotEmpty || _writing) return;
    final waiters = List<Completer<void>>.of(_idleWaiters);
    _idleWaiters.clear();
    for (final c in waiters) {
      if (!c.isCompleted) c.complete();
    }
  }
}
