import 'dart:async';

import 'package:flutter/foundation.dart';

/// Which gauge a sweep drives.
enum GaugeSide { left, right }

enum GaugeSweepState { idle, running, paused, finished }

/// Parses a field ID typed as decimal ("6") or hex ("0x06", "06h", "1F"): hex when it has a 0x prefix, an h suffix or
/// a-f letters, otherwise decimal. Null when it is not a number or is outside 0-255.
int? parseFieldId(String text) {
  var t = text.trim().toLowerCase();
  if (t.isEmpty) return null;
  var radix = 10;
  if (t.startsWith('0x')) {
    radix = 16;
    t = t.substring(2);
  } else if (t.endsWith('h')) {
    radix = 16;
    t = t.substring(0, t.length - 1);
  } else if (RegExp(r'[a-f]').hasMatch(t)) {
    radix = 16;
  }
  final value = int.tryParse(t, radix: radix);
  if (value == null || value < 0 || value > 255) return null;
  return value;
}

/// The page's *activity* field names (0x02 section). The dashboard field-ID table is missing from the page, so these are
/// only a guess at what a gauge ID means until the real glasses say otherwise.
const Map<int, String> guessedFieldNames = {
  0x00: 'empty',
  0x01: 'duration (deprecated)',
  0x02: 'distance',
  0x03: 'speed',
  0x04: 'cadence',
  0x05: 'heart rate',
  0x06: 'power',
  0x07: 'altitude & climb',
  0x08: 'calories',
  0x09: 'slope',
  0x0A: 'incline',
  0x0B: 'acceleration',
  0x0C: 'heading',
};

/// Name for [id] from [guessedFieldNames], or `ID n` when the page does not list it.
String guessedFieldName(int id) => guessedFieldNames[id] ?? 'ID $id';

/// Steps one gauge through a range of field IDs, one every [interval], so the tester can see which ID shows what on the
/// real glasses. Pure logic: every step is reported through [onStep] and nothing else is sent. Time comes from
/// `Timer.periodic`, so tests can run it under `fakeAsync`.
///
/// The interval is held at or above [minInterval] (the spec's 500 ms floor for activity data).
class GaugeSweep extends ChangeNotifier {
  static const Duration minInterval = Duration(milliseconds: 500);

  GaugeSide side;
  int start;
  int end;
  Duration interval;

  /// Called once per step with the gauge side and the field ID to send.
  final void Function(GaugeSide side, int id) onStep;

  GaugeSweepState _state = GaugeSweepState.idle;
  int? _current;
  Timer? _timer;

  GaugeSweep({
    required this.onStep,
    this.side = GaugeSide.left,
    this.start = 0x00,
    this.end = 0x14,
    Duration interval = const Duration(seconds: 3),
  }) : interval = interval < minInterval ? minInterval : interval;

  GaugeSweepState get state => _state;
  bool get running => _state == GaugeSweepState.running;
  bool get paused => _state == GaugeSweepState.paused;

  /// The ID last sent, or null before the first step.
  int? get currentId => _current;

  /// Steps in the range, counting [start] to [end] inclusive (0 for an empty or invalid range).
  int get total => end < start ? 0 : end - start + 1;

  /// 1-based position of [currentId] in the range (0 before the first step).
  int get position => _current == null ? 0 : _current! - start + 1;

  /// Change the interval (clamped to [minInterval]); applies to the next tick while running.
  void setInterval(Duration value) {
    interval = value < minInterval ? minInterval : value;
    if (running) _arm();
    notifyListeners();
  }

  /// Begin from [start]: sends the first ID straight away, then one every [interval].
  void startSweep() {
    _timer?.cancel();
    if (total == 0 || start < 0 || end > 255) {
      _state = GaugeSweepState.idle;
      notifyListeners();
      return;
    }
    _state = GaugeSweepState.running;
    _emit(start);
    _arm();
  }

  /// Hold on the current ID.
  void pause() {
    if (!running) return;
    _timer?.cancel();
    _timer = null;
    _state = GaugeSweepState.paused;
    notifyListeners();
  }

  /// Carry on after [pause]: the next ID goes out one [interval] from now (the current ID stays on the glasses).
  void resume() {
    if (!paused) return;
    _state = GaugeSweepState.running;
    _arm();
    notifyListeners();
  }

  /// Stop and forget the position.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _state = GaugeSweepState.idle;
    _current = null;
    notifyListeners();
  }

  /// Send the ID after the current one now (pauses a running sweep; starts at [start] from idle).
  void next() {
    final cur = _current;
    final id = cur == null ? start : cur + 1;
    if (id > end) return;
    _manual(id);
  }

  /// Send the ID before the current one now (pauses a running sweep).
  void previous() {
    final cur = _current;
    if (cur == null || cur <= start) return;
    _manual(cur - 1);
  }

  void _manual(int id) {
    if (running) {
      _timer?.cancel();
      _timer = null;
      _state = GaugeSweepState.paused;
    } else if (_state == GaugeSweepState.idle || _state == GaugeSweepState.finished) {
      _state = GaugeSweepState.paused;
    }
    _emit(id);
  }

  void _arm() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => _tick());
  }

  void _tick() {
    final cur = _current;
    final id = cur == null ? start : cur + 1;
    if (id > end) {
      _timer?.cancel();
      _timer = null;
      _state = GaugeSweepState.finished;
      notifyListeners();
      return;
    }
    _emit(id);
  }

  void _emit(int id) {
    _current = id;
    onStep(side, id);
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
