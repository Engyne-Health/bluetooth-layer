import 'dart:async';

import 'package:flutter/material.dart';

import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import 'zenith_nav_icon_names.dart';
import 'zenith_virtual_glasses.dart';
import 'zenith_virtual_layout.dart';
import 'zenith_virtual_state.dart';

/// Local palette. This is debug tooling inside the library, so it does not use the Engyne colour tokens.
abstract final class _C {
  static const Color screen = Color(0xFF05080A);
  static const Color slot = Color(0xFF101A22);
  static const Color slotBorder = Color(0xFF2B3A47);
  static const Color text = Color(0xFFEAF2F8);
  static const Color muted = Color(0xFF8FA3B3);
  static const Color route = Color(0xFF6F8296);
  static const Color passed = Color(0xFF3DDC84);
  static const Color accent = Color(0xFF4FC3F7);
  static const Color warn = Color(0xFFFFB74D);
  static const Color bad = Color(0xFFFF6B6B);
}

const Duration _popupLife = Duration(seconds: 5);
const Duration _notificationLife = Duration(seconds: 6);
const Duration _popupFade = Duration(seconds: 1);
const List<String> _modeNames = ['Default', 'Gauge', 'Minimal'];

/// The virtual glasses as a picture: the 640 x 480 display in Default UI mode (scaled to fit), with controls and a
/// frame log underneath. Place it where it has a bounded height (it scrolls inside that). It does not dispose
/// [glasses]; dispose the view before the glasses.
///
/// The module layout is approximate: sizes come from the protocol page, positions are invented (see
/// [ZenithVirtualLayout]). It shows what the app sent, not how the real glasses would draw it.
class ZenithGlassesSimulatorView extends StatelessWidget {
  final ZenithVirtualGlasses glasses;
  final bool showLog;

  const ZenithGlassesSimulatorView({super.key, required this.glasses, this.showLog = true});

  @override
  Widget build(BuildContext context) {
    return _Live(
      glasses: glasses,
      builder: (context, s, now) => SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Caption(state: s),
              const SizedBox(height: 6),
              _Screen(state: s, now: now),
              const SizedBox(height: 8),
              _Controls(glasses: glasses, state: s),
              if (s.warnings.isNotEmpty) ...[const SizedBox(height: 8), _Warnings(state: s)],
              if (showLog) ...[const SizedBox(height: 8), _LogList(state: s)],
            ],
          ),
        ),
      ),
    );
  }
}

/// Rebuilds on every state change and, while something time-based is showing (a running clock, a popup), a few times
/// a second so it can tick and fade. Idle, it schedules nothing.
class _Live extends StatefulWidget {
  final ZenithVirtualGlasses glasses;
  final Widget Function(BuildContext context, ZenithVirtualState state, DateTime now) builder;

  const _Live({required this.glasses, required this.builder});

  @override
  State<_Live> createState() => _LiveState();
}

class _LiveState extends State<_Live> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    widget.glasses.state.addListener(_changed);
  }

  @override
  void didUpdateWidget(_Live old) {
    super.didUpdateWidget(old);
    if (!identical(old.glasses, widget.glasses)) {
      old.glasses.state.removeListener(_changed);
      widget.glasses.state.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.glasses.state.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  bool _needsTick(ZenithVirtualState s, DateTime now) {
    if (s.activityState == ZenithActivityState.started) return true;
    final popup = s.popup;
    if (popup != null && now.difference(popup.shownAt) < _popupLife) return true;
    final note = s.notification;
    if (note != null && now.difference(note.shownAt) < _notificationLife) return true;
    final reminder = s.aiReminder;
    return reminder != null && now.difference(reminder.shownAt) < _popupLife;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.glasses.state.value;
    final now = widget.glasses.now();
    if (_timer == null && _needsTick(s, now)) {
      _timer = Timer(const Duration(milliseconds: 200), () {
        _timer = null;
        if (mounted) setState(() {});
      });
    }
    return widget.builder(context, s, now);
  }
}

class _Caption extends StatelessWidget {
  final ZenithVirtualState state;

  const _Caption({required this.state});

  @override
  Widget build(BuildContext context) {
    final mode = state.uiMode.clamp(0, 2);
    final note = mode == 0 ? '' : ' (this view draws the Default layout; Gauge shows the dashboard fields)';
    return Text(
      'UI mode ${_modeNames[mode]} ($mode)$note  ·  brightness ${state.brightness}%  ·  '
      'battery ${state.battery}%${state.charging ? ' charging' : ''}',
      key: const ValueKey('zv-caption'),
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

class _Screen extends StatelessWidget {
  final ZenithVirtualState state;
  final DateTime now;

  const _Screen({required this.state, required this.now});

  Widget _module(ZenithModule module, Widget child) {
    final p = ZenithVirtualLayout.placement(state, module.id);
    if (!p.visible) return const SizedBox.shrink();
    return Positioned(
      left: p.x.toDouble(),
      top: p.y.toDouble(),
      width: module.width.toDouble(),
      height: module.height.toDouble(),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = state;
    final rides = [ZenithModules.ride1, ZenithModules.ride2, ZenithModules.ride3, ZenithModules.ride4];
    final popup = s.popup;
    final popupAge = popup == null ? null : now.difference(popup.shownAt);
    final reminder = s.aiReminder;
    final reminderAge = reminder == null ? null : now.difference(reminder.shownAt);
    final note = s.notification;
    final noteAge = note == null ? null : now.difference(note.shownAt);
    final batteryLow = s.battery <= 15 && !s.charging;
    return AspectRatio(
      aspectRatio: ZenithProtocol.screenWidth / ZenithProtocol.screenHeight,
      child: FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(
          width: ZenithProtocol.screenWidth.toDouble(),
          height: ZenithProtocol.screenHeight.toDouble(),
          child: Opacity(
            opacity: (0.25 + 0.75 * s.brightness / 100).clamp(0.25, 1.0),
            // Material's body style carries a tall line height that would overflow the slots; pin it.
            child: DefaultTextStyle.merge(
              style: const TextStyle(height: 1.1, decoration: TextDecoration.none),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: _C.screen,
                  border: Border.all(color: _C.slotBorder, width: 2),
                ),
                child: Stack(
                  children: [
                    for (var i = 0; i < rides.length; i++) _module(rides[i], _RideSlot(index: i, state: s)),
                    _module(ZenithModules.infoBar, _InfoBar(state: s, now: now)),
                    _module(ZenithModules.indicatorBar, _IndicatorBar(percent: s.progressPercent)),
                    if (s.activityState == ZenithActivityState.paused)
                      _module(
                        ZenithModules.pause,
                        const Icon(Icons.pause_circle, key: ValueKey('zv-paused'), color: _C.warn, size: 27),
                      ),
                    if (batteryLow)
                      _module(
                        ZenithModules.lowBattery,
                        const _Banner(text: 'LOW BATTERY', color: _C.bad, key: ValueKey('zv-low-battery')),
                      ),
                    _module(ZenithModules.navigation, _NavModule(state: s)),
                    _module(ZenithModules.directionPrompt, _DirectionPrompt(iconId: s.turnIconId)),
                    if (s.uiMode == 1 && s.dashboard != null) ...[
                      _module(
                        ZenithModules.leftGauge,
                        _Gauge(id: s.dashboard!.leftFieldId, value: s.dashboard!.leftValue),
                      ),
                      _module(
                        ZenithModules.rightGauge,
                        _Gauge(id: s.dashboard!.rightFieldId, value: s.dashboard!.rightValue),
                      ),
                    ],
                    if (reminder != null && reminderAge! < _popupLife)
                      _module(
                        ZenithModules.message,
                        _Banner(
                          key: const ValueKey('zv-reminder'),
                          text:
                              '${reminder.name ?? ''} ${reminder.value ?? ''} '
                                      '${const ['', '▲', '▼'][reminder.status.clamp(0, 2)]}'
                                  .trim(),
                          color: _C.accent,
                        ),
                      ),
                    if (note != null && noteAge! < _notificationLife)
                      _module(
                        ZenithModules.message,
                        _NotificationCard(
                          key: const ValueKey('zv-notification'),
                          appName: note.appName,
                          title: note.title,
                        ),
                      ),
                    if (popup != null && popupAge! < _popupLife)
                      _module(
                        ZenithModules.goalAchieved,
                        Opacity(
                          opacity: popupAge > _popupLife - _popupFade
                              ? ((_popupLife - popupAge).inMilliseconds / _popupFade.inMilliseconds).clamp(0.0, 1.0)
                              : 1,
                          child: _Banner(text: popup.text, color: _C.passed, key: const ValueKey('zv-popup')),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  final String text;
  final Color color;

  const _Banner({super.key, required this.text, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.18),
        border: Border.all(color: color),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(color: color, fontSize: 18, fontWeight: FontWeight.w700),
      ),
    );
  }
}

/// A notification popup (command 0x05): the app name small, the title larger (up to two lines).
class _NotificationCard extends StatelessWidget {
  final String appName;
  final String title;

  const _NotificationCard({super.key, required this.appName, required this.title});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _C.warn.withValues(alpha: 0.18),
        border: Border.all(color: _C.warn),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(appName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: _C.muted, fontSize: 13)),
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: _C.warn, fontSize: 20, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }
}

class _RideSlot extends StatelessWidget {
  final int index;
  final ZenithVirtualState state;

  const _RideSlot({required this.index, required this.state});

  @override
  Widget build(BuildContext context) {
    var label = '';
    var unit = '';
    var value = '';
    if (index < state.switchFields.length) {
      final f = state.switchFields[index];
      label = f.name;
      unit = f.unit;
      value = f.value;
    } else if (state.switchFields.isEmpty && index < state.fieldValues.length) {
      label = 'F${index + 1}';
      value = state.fieldValues[index] ?? '';
    }
    return Container(
      key: ValueKey('zv-ride-$index'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: _C.muted, fontSize: 10),
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  value.isEmpty ? '--' : value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _C.text, fontSize: 22, fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                flex: 0,
                child: Text(
                  unit,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _C.muted, fontSize: 10),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _elapsedText(ZenithVirtualState s, DateTime now) {
  var seconds = s.elapsedSeconds;
  final received = s.activityReceivedAt;
  if (s.activityState == ZenithActivityState.started && received != null) {
    final extra = now.difference(received).inSeconds;
    if (extra > 0) seconds += extra;
  }
  String two(int n) => n.toString().padLeft(2, '0');
  return '${seconds ~/ 3600}:${two(seconds % 3600 ~/ 60)}:${two(seconds % 60)}';
}

/// The unit's clock from the last time sync, in UTC (the page does not say how the glasses treat time zones), or null.
String? _deviceClock(ZenithVirtualState s, DateTime now) {
  final synced = s.syncedUnixTime;
  final at = s.timeSyncedAt;
  if (synced == null || at == null) return null;
  final base = synced > 100000000000 ? synced : synced * 1000; // seconds, or milliseconds if it looks like them
  final t = DateTime.fromMillisecondsSinceEpoch(base + now.difference(at).inMilliseconds, isUtc: true);
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}Z';
}

class _InfoBar extends StatelessWidget {
  final ZenithVirtualState state;
  final DateTime now;

  const _InfoBar({required this.state, required this.now});

  @override
  Widget build(BuildContext context) {
    final glyph = switch (state.activityState) {
      ZenithActivityState.started => '▶',
      ZenithActivityState.paused => '⏸',
      ZenithActivityState.ended => '■',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              '$glyph ${_elapsedText(state, now)}',
              key: const ValueKey('zv-clock'),
              style: const TextStyle(color: _C.text, fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              '${_deviceClock(state, now) ?? '--:--'} · ${state.battery}%',
              key: const ValueKey('zv-device-clock'),
              style: const TextStyle(color: _C.muted, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }
}

class _IndicatorBar extends StatelessWidget {
  final int? percent;

  const _IndicatorBar({required this.percent});

  @override
  Widget build(BuildContext context) {
    final p = (percent ?? 0).clamp(0, 100);
    return Container(
      key: const ValueKey('zv-progress'),
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      alignment: Alignment.bottomCenter,
      child: FractionallySizedBox(
        heightFactor: p / 100,
        widthFactor: 1,
        child: const ColoredBox(color: _C.accent),
      ),
    );
  }
}

class _Gauge extends StatelessWidget {
  final int id;
  final double value;

  const _Gauge({required this.id, required this.value});

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(
        'field $id\n${value.toStringAsFixed(1)}',
        textAlign: TextAlign.center,
        style: const TextStyle(color: _C.text, fontSize: 16),
      ),
    );
  }
}

class _NavModule extends StatelessWidget {
  final ZenithVirtualState state;

  const _NavModule({required this.state});

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Container(
      key: const ValueKey('zv-nav'),
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: s.navActive ? _C.accent : _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Row(
        children: [
          CustomPaint(
            key: const ValueKey('zv-route'),
            size: Size(ZenithProtocol.navWidth.toDouble(), ZenithProtocol.navHeight.toDouble()),
            painter: _RoutePainter(points: s.routePoints, passedCount: s.passedCount, lastPassed: s.lastPassed),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (s.turnText != null)
                  Text(
                    s.turnText!,
                    key: const ValueKey('zv-turn-text'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _C.text, fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                if (s.positionText != null)
                  Text(
                    s.positionText!,
                    key: const ValueKey('zv-position-text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _C.muted, fontSize: 11),
                  ),
                if (s.routeText != null)
                  Text(
                    s.routeText!,
                    key: const ValueKey('zv-route-text'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: _C.muted, fontSize: 11),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The route in the 130 x 80 navigation area: the whole route in grey, the passed part in green, a ring at the last
/// passed point.
class _RoutePainter extends CustomPainter {
  final List<ZenithPoint> points;
  final int passedCount;
  final ZenithPoint? lastPassed;

  _RoutePainter({required this.points, required this.passedCount, required this.lastPassed});

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / ZenithProtocol.navWidth;
    final sy = size.height / ZenithProtocol.navHeight;
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..color = _C.slotBorder
        ..style = PaintingStyle.stroke,
    );
    if (points.isEmpty) return;
    Offset at(ZenithPoint p) => Offset(p.x * sx, p.y * sy);
    Path path(Iterable<ZenithPoint> pts) {
      final out = Path();
      var first = true;
      for (final p in pts) {
        final o = at(p);
        if (first) {
          out.moveTo(o.dx, o.dy);
          first = false;
        } else {
          out.lineTo(o.dx, o.dy);
        }
      }
      return out;
    }

    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(path(points), line..color = _C.route);
    final passed = passedCount.clamp(0, points.length);
    if (passed >= 2) canvas.drawPath(path(points.take(passed)), line..color = _C.passed);
    final marker = lastPassed ?? (passed > 0 ? points[passed - 1] : points.first);
    canvas.drawCircle(at(marker), 4, Paint()..color = _C.text);
    canvas.drawCircle(
      at(marker),
      4,
      Paint()
        ..color = _C.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_RoutePainter old) =>
      old.points != points || old.passedCount != passedCount || old.lastPassed != lastPassed;
}

/// The turn icon: a simple glyph chosen from the icon's name (not the real artwork), with its ID.
class _DirectionPrompt extends StatelessWidget {
  final int? iconId;

  const _DirectionPrompt({required this.iconId});

  @override
  Widget build(BuildContext context) {
    final id = iconId;
    if (id == null) return const SizedBox.shrink();
    final name = zenithNavIconNames[id];
    final glyph = _glyphFor(name);
    return Container(
      key: const ValueKey('zv-turn-icon'),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: _C.slot,
        border: Border.all(color: _C.slotBorder),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Row(
        children: [
          Transform.rotate(
            angle: glyph.turns * 3.141592653589793 / 180,
            child: Icon(glyph.icon, color: _C.text, size: 26),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              '#$id\n${name ?? 'unknown'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _C.muted, fontSize: 8),
            ),
          ),
        ],
      ),
    );
  }
}

({IconData icon, double turns}) _glyphFor(String? name) {
  if (name == null) return (icon: Icons.help_outline, turns: 0);
  if (name.contains('uturn')) return (icon: Icons.u_turn_left, turns: 0);
  if (name.startsWith('roundabout') || name.startsWith('rotary')) {
    return (icon: name.contains('Right') ? Icons.roundabout_right : Icons.roundabout_left, turns: 0);
  }
  if (name.startsWith('arrive') || name == 'flag') return (icon: Icons.flag, turns: 0);
  if (name == 'close') return (icon: Icons.close, turns: 0);
  if (name == 'invalid') return (icon: Icons.block, turns: 0);
  final degrees = name.contains('SharpLeft')
      ? -135.0
      : name.contains('SlightLeft')
      ? -45.0
      : name.contains('Left')
      ? -90.0
      : name.contains('SharpRight')
      ? 135.0
      : name.contains('SlightRight')
      ? 45.0
      : name.contains('Right')
      ? 90.0
      : 0.0;
  return (icon: Icons.arrow_upward, turns: degrees);
}

class _Controls extends StatelessWidget {
  final ZenithVirtualGlasses glasses;
  final ZenithVirtualState state;

  const _Controls({required this.glasses, required this.state});

  @override
  Widget build(BuildContext context) {
    final s = state;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FilledButton.tonal(
              key: const ValueKey('zv-left'),
              onPressed: () => glasses.pressRemote(ZenithRemoteButton.left),
              child: const Text('Left remote'),
            ),
            FilledButton.tonal(
              key: const ValueKey('zv-right'),
              onPressed: () => glasses.pressRemote(ZenithRemoteButton.right),
              child: const Text('Right remote'),
            ),
            OutlinedButton(
              key: const ValueKey('zv-clear'),
              onPressed: glasses.clearDisplay,
              child: const Text('Clear display'),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Switch(
                  key: const ValueKey('zv-available'),
                  value: s.available,
                  onChanged: (v) => glasses.setConnected(v),
                ),
                Text(s.available ? 'In range' : 'Out of range'),
              ],
            ),
          ],
        ),
        Row(
          children: [
            Text('Battery ${s.battery}%'),
            Expanded(
              child: Slider(
                key: const ValueKey('zv-battery'),
                min: 1,
                max: 100,
                value: s.battery.toDouble().clamp(1, 100),
                onChanged: (v) => glasses.setBattery(v.round(), charging: s.charging),
              ),
            ),
            Checkbox(
              key: const ValueKey('zv-charging'),
              value: s.charging,
              onChanged: (v) => glasses.setBattery(s.battery, charging: v ?? false),
            ),
            const Text('Charging'),
          ],
        ),
        Text(
          'link ${s.linked ? 'up' : 'down'}  ·  ${s.framesReceived} frames, ${s.bytesReceived} bytes from the app  ·  '
          '${s.crcErrors} CRC errors  ·  ${s.warnings.length} warnings',
          key: const ValueKey('zv-status'),
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

class _Warnings extends StatelessWidget {
  final ZenithVirtualState state;

  const _Warnings({required this.state});

  @override
  Widget build(BuildContext context) {
    final shown = state.warnings.reversed.take(30).toList();
    return Container(
      key: const ValueKey('zv-warnings'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: _C.warn.withValues(alpha: 0.12),
        border: Border.all(color: _C.warn),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Warnings (newest first)', style: Theme.of(context).textTheme.labelMedium),
          for (final w in shown) Text('• $w', style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}

class _LogList extends StatelessWidget {
  final ZenithVirtualState state;

  const _LogList({required this.state});

  @override
  Widget build(BuildContext context) {
    final log = state.log;
    String two(int n) => n.toString().padLeft(2, '0');
    return Container(
      key: const ValueKey('zv-log'),
      height: 240,
      decoration: BoxDecoration(
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(4),
      ),
      child: ListView.builder(
        itemCount: log.length,
        itemBuilder: (context, i) {
          final e = log[log.length - 1 - i]; // newest first
          final arrow = switch (e.direction) {
            ZenithVirtualDirection.fromApp => 'app → glasses',
            ZenithVirtualDirection.toApp => 'glasses → app',
            ZenithVirtualDirection.note => 'note',
          };
          final t = e.time;
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')} '
              '$arrow  ${e.summary}${e.hex.isEmpty ? '' : '\n    ${e.hex}'}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
          );
        },
      ),
    );
  }
}
