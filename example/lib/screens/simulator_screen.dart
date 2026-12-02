import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

/// Runs a real [ZenithClient] against [ZenithVirtualGlasses], so the probe can be exercised without hardware (for
/// example on an emulator). It shows what the protocol layer would put on the glasses, not how the real unit draws it.
class SimulatorScreen extends StatefulWidget {
  const SimulatorScreen({super.key});

  @override
  State<SimulatorScreen> createState() => _SimulatorScreenState();
}

class _SimulatorScreenState extends State<SimulatorScreen> {
  late final ZenithVirtualGlasses glasses = ZenithVirtualGlasses();
  late final ZenithClient client = ZenithClient(transport: glasses.transport);
  StreamSubscription<ZenithConnectionState>? _sub;
  Timer? _demo;
  int _tick = 0;
  ZenithConnectionState _state = const ZenithConnectionState(phase: ZenithConnectionPhase.disconnected);

  /// A loop in the 130 x 80 navigation area.
  static const List<ZenithPoint> _route = [
    ZenithPoint(10, 70),
    ZenithPoint(10, 20),
    ZenithPoint(40, 10),
    ZenithPoint(80, 12),
    ZenithPoint(115, 30),
    ZenithPoint(120, 60),
    ZenithPoint(90, 72),
    ZenithPoint(40, 70),
  ];

  @override
  void initState() {
    super.initState();
    _sub = client.connection.listen((s) {
      if (mounted) setState(() => _state = s);
    });
  }

  @override
  void dispose() {
    _demo?.cancel();
    _sub?.cancel();
    client.dispose();
    glasses.dispose();
    super.dispose();
  }

  bool get _ready => _state.phase == ZenithConnectionPhase.ready;

  void _sendFields(int tick) {
    final speed = 30 + 6 * math.sin(tick / 5);
    client.setFields([
      ZenithField('SPD', 'km/h', speed.toStringAsFixed(1)),
      ZenithField('GAP', 's', '+${(tick % 30) + 1}'),
      ZenithField('Dist', 'km', (tick * 0.008).toStringAsFixed(2)),
      ZenithField('PWR', 'W', '${210 + (tick * 7) % 60}'),
    ]);
  }

  void _toggleDemo() {
    if (_demo != null) {
      _demo!.cancel();
      setState(() => _demo = null);
      client.setActivityTime(ZenithProtocol.activityPaused, _tick);
      return;
    }
    client.sendRoute(_route);
    client.showTurn(ZenithNavIcon.continueRight, 'Turn right in 200 m');
    setState(() {
      _demo = Timer.periodic(const Duration(seconds: 1), (_) {
        _tick++;
        _sendFields(_tick);
        client.setProgress((_tick * 2) % 101);
        if (_tick % 30 == 1) client.setActivityTime(ZenithProtocol.activityStarted, _tick);
        final passed = 1 + (_tick ~/ 4) % _route.length;
        final p = _route[passed - 1];
        client.setPassed(passed, p.x, p.y);
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(8),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Client: ${_state.phase.name}'),
              FilledButton(
                onPressed: () {
                  if (_state.phase == ZenithConnectionPhase.disconnected) {
                    client.connect(glasses.deviceId);
                  } else {
                    _demo?.cancel();
                    _demo = null;
                    client.disconnect();
                  }
                },
                child: Text(_state.phase == ZenithConnectionPhase.disconnected ? 'Connect' : 'Disconnect'),
              ),
              OutlinedButton(onPressed: _ready ? _toggleDemo : null, child: Text(_demo == null ? 'Demo ride' : 'Stop')),
              OutlinedButton(
                onPressed: _ready ? () => client.showPopup('Lap ${1 + _tick ~/ 30} done') : null,
                child: const Text('Popup'),
              ),
              OutlinedButton(
                onPressed: _ready ? () => client.showTurn(ZenithNavIcon.roundaboutLeft, 'Take the 2nd exit') : null,
                child: const Text('Roundabout'),
              ),
              OutlinedButton(
                onPressed: _ready ? () => client.setBrightness(30 + (_tick * 13) % 70) : null,
                child: const Text('Brightness'),
              ),
              OutlinedButton(
                onPressed: _ready ? () => client.setUiMode(1) : null,
                child: const Text('Gauge mode'),
              ),
              OutlinedButton(
                onPressed: _ready ? () => client.setUiMode(0) : null,
                child: const Text('Default mode'),
              ),
            ],
          ),
        ),
        Expanded(child: ZenithGlassesSimulatorView(glasses: glasses)),
      ],
    );
  }
}
