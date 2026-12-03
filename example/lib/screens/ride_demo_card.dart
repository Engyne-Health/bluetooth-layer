import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

import '../probe_controller.dart';

/// One-tap "start a ride" for the probe: sends what Engyne sends at the start of a ride, in the same order, then keeps
/// the glasses fed with changing test data until stopped. Frames are spaced out (never faster than the 500 ms field
/// floor) and one frame per tick, so the log shows exactly what each frame did.
///
/// Start sequence (as seen in Engyne's own log): activity started, four ride fields, navigation start, the route,
/// route-info text, position text, then a turn. Then every second: one of activity-time resync (15 s), a new turn
/// (6 s), new field values (odd seconds) or a step along the route (even seconds).
class RideDemoCard extends StatefulWidget {
  final ProbeController controller;

  const RideDemoCard({super.key, required this.controller});

  @override
  State<RideDemoCard> createState() => _RideDemoCardState();
}

class _RideDemoCardState extends State<RideDemoCard> {
  static const _routeCount = 53;
  static const _gap = Duration(milliseconds: 600);
  static const _turns = [
    (ZenithNavIcon.continueLeft, 'Turn left'),
    (ZenithNavIcon.continueRight, 'Turn right'),
    (ZenithNavIcon.continueStraight, 'Straight on'),
    (ZenithNavIcon.arriveStraight, 'Arrive'),
  ];

  ProbeController get c => widget.controller;

  Timer? _timer;
  int _run = 0;
  bool _running = false;
  int _seconds = 0;
  int _passed = 1;
  int _turnIndex = 0;
  String _status = 'Idle';

  @override
  void dispose() {
    _timer?.cancel();
    _run++;
    super.dispose();
  }

  bool get _ready => c.state.phase == ZenithConnectionPhase.ready;

  /// A circle in the 130 x 80 navigation area, walked clockwise from the right-hand side.
  List<ZenithPoint> _route() {
    const w = ZenithProtocol.navWidth;
    const h = ZenithProtocol.navHeight;
    return [
      for (var i = 0; i < _routeCount; i++)
        ZenithPoint(
          (w / 2 + (w / 2 - 4) * math.cos(i / (_routeCount - 1) * 2 * math.pi)).round(),
          (h / 2 + (h / 2 - 4) * math.sin(i / (_routeCount - 1) * 2 * math.pi)).round(),
        ),
    ];
  }

  List<ZenithField> _fields(int seconds) {
    final speed = 30 + 4 * math.sin(seconds / 5);
    final power = 220 + (60 * math.sin(seconds / 7)).round();
    final gap = (seconds ~/ 4) % 2 == 0 ? '-0:28' : '+0:12';
    return [
      ZenithField('SPD', 'km/h', speed.toStringAsFixed(1)),
      ZenithField('GAP', '', gap),
      ZenithField('POS', '', '${3 + (seconds ~/ 20) % 3}/7'),
      ZenithField('PWR', 'W', '$power'),
    ];
  }

  String _turnText() {
    return '${_turns[_turnIndex % _turns.length].$2} in 450 ft';
  }

  Future<void> _start() async {
    if (!_ready) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Not connected: connect on the Device tab.')));
      return;
    }
    _timer?.cancel();
    final run = ++_run;
    final route = _route();
    setState(() {
      _running = true;
      _seconds = 0;
      _passed = 1;
      _turnIndex = 0;
      _status = 'Starting...';
    });

    Future<void> step(String label, ZenithOutgoing message) async {
      if (run != _run || !mounted) return;
      setState(() => _status = 'Sent: $label');
      c.send(message);
      await Future<void>.delayed(_gap);
    }

    await step('activity started', ZenithMessages.activityTime(ZenithProtocol.activityStarted, 0));
    await step('ride fields', ZenithMessages.switchFields(_fields(0)));
    await step('navigation start', ZenithMessages.navStart(route.length));
    await step('route', ZenithMessages.navRoute(route));
    await step('route info text', ZenithMessages.navRouteText('30 km loop'));
    await step('position text', ZenithMessages.navPositionText('Church Lane'));
    await step('turn', ZenithMessages.navInfo(_turns[0].$1, _turnText()));
    if (run != _run || !mounted) return;
    setState(() => _status = 'Running');
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick(route));
  }

  void _tick(List<ZenithPoint> route) {
    if (!mounted || !_ready) return;
    _seconds++;
    if (_seconds % 15 == 0) {
      c.send(ZenithMessages.activityTime(ZenithProtocol.activityStarted, _seconds));
    } else if (_seconds % 6 == 0) {
      _turnIndex++;
      c.send(ZenithMessages.navInfo(_turns[_turnIndex % _turns.length].$1, _turnText()));
    } else if (_seconds.isOdd) {
      c.send(ZenithMessages.switchFields(_fields(_seconds)));
    } else {
      _passed = math.min(_passed + 1, route.length);
      final p = route[_passed - 1];
      c.send(ZenithMessages.navPassed(_passed, p.x, p.y));
    }
    setState(() => _status = 'Running: ${_seconds}s, route $_passed/${route.length}');
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _run++;
    if (_ready) {
      c.send(ZenithMessages.activityTime(ZenithProtocol.activityEnded, _seconds));
      c.send(ZenithMessages.navEnd());
    }
    setState(() {
      _running = false;
      _status = 'Stopped';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Ride demo', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            const Text(
              'Starts an activity and feeds the glasses fields, a route, turns and progress, like a ride in Engyne.',
              style: TextStyle(fontSize: 12),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton(onPressed: _running ? null : _start, child: const Text('Start ride demo')),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: _running ? _stop : null, child: const Text('Stop')),
                const SizedBox(width: 12),
                Expanded(child: Text(_status, style: const TextStyle(fontSize: 12))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
