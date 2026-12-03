import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

import '../nav_icon_names.dart';
import '../probe_controller.dart';
import 'ride_demo_card.dart';

/// One tap, one frame: every button here sends exactly one command with no coalescing and no rate floor, so the
/// log shows what was sent and the glasses' reaction can be matched to it.
class CommandsScreen extends StatefulWidget {
  final ProbeController controller;

  const CommandsScreen({super.key, required this.controller});

  @override
  State<CommandsScreen> createState() => _CommandsScreenState();
}

class _CommandsScreenState extends State<CommandsScreen> {
  ProbeController get c => widget.controller;

  TextEditingController _t(String text) => TextEditingController(text: text);

  // Switch fields: four entries.
  late final List<List<TextEditingController>> switchRows = [
    [_t('SPD'), _t('km/h'), _t('32.5')],
    [_t('HR'), _t('bpm'), _t('148')],
    [_t('GAP'), _t('s'), _t('+12')],
    [_t('ZONE'), _t(''), _t('Z3 8:42')],
  ];
  late final fieldValues = _t('12.3,25,-,140');
  late final progress = _t('42');
  int activityState = ZenithProtocol.activityStarted;
  late final activitySeconds = _t('125');
  late final popup = _t('50 km reached');
  late final notifApp = _t('Engyne');
  late final notifTitle = _t('Off route - turn around');
  late final avgStatus = _t('120120');
  late final dashLeftId = _t('3');
  late final dashLeftValue = _t('25.5');
  late final dashRightId = _t('5');
  late final dashRightValue = _t('140');
  String routeShape = 'square';
  late final routePoints = _t('40');
  late final passedCount = _t('10');
  late final passedX = _t('20');
  late final passedY = _t('30');
  int iconId = ZenithNavIcon.continueLeft;
  late final turnText = _t('Turn left in 200 m');
  late final positionText = _t('km 12.4');
  late final routeText = _t('Sunday loop');
  late final brightness = _t('60');
  late final volume = _t('40');
  int displayMask = 0;
  int layoutMode = 0;
  int layoutModule = ZenithModules.ride1.id;
  bool layoutVisible = true;
  late final layoutX = _t('0');
  late final layoutY = _t('0');
  late final aiName = _t('GAP');
  late final aiValue = _t('+12');
  int aiStatus = 1;
  bool aiAuto = false;
  late final rawCommand = _t('00');
  late final rawData = _t('00');
  int? rawVersion;

  @override
  void dispose() {
    for (final r in switchRows) {
      for (final t in r) {
        t.dispose();
      }
    }
    for (final t in [
      fieldValues, progress, activitySeconds, popup, notifApp, notifTitle, avgStatus, dashLeftId, dashLeftValue, dashRightId,
      dashRightValue, routePoints, passedCount, passedX, passedY, turnText, positionText, routeText, brightness,
      volume, layoutX, layoutY, aiName, aiValue, rawCommand, rawData,
    ]) {
      t.dispose();
    }
    super.dispose();
  }

  int _int(TextEditingController t, [int fallback = 0]) => int.tryParse(t.text.trim()) ?? fallback;

  void _err(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  // ---- Route shapes in the 130 x 80 area ------------------------------------------------------------------------

  List<ZenithPoint> _shape() {
    final n = _int(routePoints, 40).clamp(2, ZenithProtocol.navMaxPoints);
    const w = ZenithProtocol.navWidth;
    const h = ZenithProtocol.navHeight;
    final pts = <ZenithPoint>[];
    for (var i = 0; i < n; i++) {
      final f = i / (n - 1);
      switch (routeShape) {
        case 'diagonal':
          pts.add(ZenithPoint((f * w).round(), (f * h).round()));
        case 'zigzag':
          pts.add(ZenithPoint((f * w).round(), (i.isEven ? h * 0.25 : h * 0.75).round()));
        case 'circle':
          pts.add(ZenithPoint((w / 2 + (w / 2 - 2) * math.cos(f * 2 * math.pi)).round(), (h / 2 + (h / 2 - 2) * math.sin(f * 2 * math.pi)).round()));
        default: // square, walked clockwise from the top-left
          final p = f * 4;
          final side = p.floor().clamp(0, 3);
          final t = p - side;
          final m = 6;
          final x0 = m, x1 = w - m, y0 = m, y1 = h - m;
          final (x, y) = switch (side) {
            0 => (x0 + (x1 - x0) * t, y0.toDouble()),
            1 => (x1.toDouble(), y0 + (y1 - y0) * t),
            2 => (x1 - (x1 - x0) * t, y1.toDouble()),
            _ => (x0.toDouble(), y1 - (y1 - y0) * t),
          };
          pts.add(ZenithPoint(x.round(), y.round()));
      }
    }
    return pts;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(8),
        children: [
          if (c.state.phase != ZenithConnectionPhase.ready && c.state.phase != ZenithConnectionPhase.versionMismatch)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: const Padding(padding: EdgeInsets.all(12), child: Text('Not connected: commands are not sent. Connect on the Device tab.')),
            ),
          RideDemoCard(controller: c),
          _section('Options', [
            SwitchListTile(
              dense: true,
              title: const Text('Send with protocol version 3 (instead of the negotiated one)'),
              value: c.sendVersion3,
              onChanged: c.setSendVersion3,
            ),
            Row(
              children: [
                const Text('Time-sync unit  '),
                SegmentedButton<ZenithTimeUnit>(
                  segments: const [
                    ButtonSegment(value: ZenithTimeUnit.seconds, label: Text('seconds')),
                    ButtonSegment(value: ZenithTimeUnit.milliseconds, label: Text('ms')),
                  ],
                  selected: {c.timeUnit},
                  onSelectionChanged: (s) => c.setTimeUnit(s.first),
                ),
              ],
            ),
            const Text('Changing the unit rebuilds the client and disconnects.', style: TextStyle(fontSize: 12)),
          ]),
          _section('Switch fields (0x02/0x06)', [
            for (var i = 0; i < switchRows.length; i++)
              Row(
                children: [
                  Expanded(flex: 3, child: _field('Name ${i + 1}', switchRows[i][0])),
                  const SizedBox(width: 6),
                  Expanded(flex: 2, child: _field('Unit', switchRows[i][1])),
                  const SizedBox(width: 6),
                  Expanded(flex: 3, child: _field('Value', switchRows[i][2])),
                ],
              ),
            Wrap(
              spacing: 8,
              children: [
                _btn('Send (all four)', () => c.send(ZenithMessages.switchFields([for (final r in switchRows) ZenithField(r[0].text, r[1].text, r[2].text)]))),
                _btn('Send first only', () => c.send(ZenithMessages.switchFields([ZenithField(switchRows[0][0].text, switchRows[0][1].text, switchRows[0][2].text)]))),
                _btn('Special characters', () => c.send(ZenithMessages.switchFields(const [ZenithField('å ø æ', 'ä ö', 'ü é ñ')]))),
              ],
            ),
          ]),
          _section('Field values (0x02/0x00)', [
            _field('Comma-separated, "-" = not displayed', fieldValues),
            _btn('Send', () => c.send(ZenithMessages.fieldValues([for (final v in fieldValues.text.split(',')) v.trim() == '-' ? null : v.trim()]))),
          ]),
          _section('Activity', [
            Row(children: [
              Expanded(child: _field('Progress %', progress, number: true)),
              const SizedBox(width: 8),
              _btn('Send progress', () => c.send(ZenithMessages.activityProgress(_int(progress)))),
            ]),
            Row(children: [
              DropdownButton<int>(
                value: activityState,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('ended')),
                  DropdownMenuItem(value: 1, child: Text('started')),
                  DropdownMenuItem(value: 2, child: Text('paused')),
                ],
                onChanged: (v) => setState(() => activityState = v!),
              ),
              const SizedBox(width: 8),
              Expanded(child: _field('Elapsed seconds', activitySeconds, number: true)),
              const SizedBox(width: 8),
              _btn('Send time', () => c.send(ZenithMessages.activityTime(activityState, _int(activitySeconds)))),
            ]),
            Row(children: [
              Expanded(child: _field('Goal popup text', popup)),
              const SizedBox(width: 8),
              _btn('Popup', () => c.send(ZenithMessages.goalPopup(popup.text))),
            ]),
            Row(children: [
              Expanded(child: _field('Notification app name', notifApp)),
              const SizedBox(width: 8),
              Expanded(flex: 2, child: _field('Notification title', notifTitle)),
              const SizedBox(width: 8),
              _btn('Notification popup', () => c.send(ZenithMessages.notification(notifApp.text, notifTitle.text))),
            ]),
            Row(children: [
              Expanded(child: _field('Average status x6 (0/1/2)', avgStatus)),
              const SizedBox(width: 8),
              _btn('Send', () {
                final digits = avgStatus.text.trim().split('').map((d) => int.tryParse(d) ?? 0).toList();
                if (digits.length != 6) return _err('Need exactly 6 digits');
                c.send(ZenithMessages.averageStatus(digits));
              }),
            ]),
            Row(children: [
              Expanded(child: _field('Left id', dashLeftId, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('Left value', dashLeftValue, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('Right id', dashRightId, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('Right value', dashRightValue, number: true)),
            ]),
            _btn('Send dashboard fields (0x02/0x02)', () => c.send(ZenithMessages.dashboardFields(
              leftFieldId: _int(dashLeftId),
              leftValue: double.tryParse(dashLeftValue.text) ?? 0,
              rightFieldId: _int(dashRightId),
              rightValue: double.tryParse(dashRightValue.text) ?? 0,
            ))),
          ]),
          _section('Navigation (0x08, 130 x 80 area)', [
            Row(children: [
              DropdownButton<String>(
                value: routeShape,
                items: [for (final s in const ['square', 'circle', 'zigzag', 'diagonal']) DropdownMenuItem(value: s, child: Text(s))],
                onChanged: (v) => setState(() => routeShape = v!),
              ),
              const SizedBox(width: 8),
              SizedBox(width: 90, child: _field('Points', routePoints, number: true)),
            ]),
            Wrap(spacing: 8, children: [
              _btn('Start + route', () {
                final pts = _shape();
                c.send(ZenithMessages.navStart(pts.length));
                c.send(ZenithMessages.navRoute(pts));
              }),
              _btn('Route only (0x01)', () => c.send(ZenithMessages.navRoute(_shape()))),
              _btn('Start only', () => c.send(ZenithMessages.navStart(_shape().length))),
              _btn('End', () => c.send(ZenithMessages.navEnd())),
            ]),
            Row(children: [
              Expanded(child: _field('Passed', passedCount, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('x', passedX, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('y', passedY, number: true)),
            ]),
            Wrap(spacing: 8, children: [
              _btn('Send passed', () => c.send(ZenithMessages.navPassed(_int(passedCount, 1), _int(passedX), _int(passedY)))),
              _btn('Step along shape', () {
                final pts = _shape();
                final next = (_int(passedCount, 0) + 1).clamp(1, pts.length);
                final p = pts[next - 1];
                passedCount.text = '$next';
                passedX.text = '${p.x}';
                passedY.text = '${p.y}';
                c.send(ZenithMessages.navPassed(next, p.x, p.y));
              }),
            ]),
            Row(children: [
              DropdownButton<int>(
                value: iconId,
                items: [for (final e in navIconNames.entries) DropdownMenuItem(value: e.key, child: Text('${e.key}  ${e.value}', style: const TextStyle(fontSize: 13)))],
                onChanged: (v) => setState(() => iconId = v!),
              ),
            ]),
            Row(children: [
              Expanded(child: _field('Turn text', turnText)),
              const SizedBox(width: 8),
              _btn('Send turn', () => c.send(ZenithMessages.navInfo(iconId, turnText.text))),
            ]),
            Row(children: [
              Expanded(child: _field('Position text (0x04)', positionText)),
              const SizedBox(width: 8),
              _btn('Send', () => c.send(ZenithMessages.navPositionText(positionText.text))),
            ]),
            Row(children: [
              Expanded(child: _field('Route info text (0x03)', routeText)),
              const SizedBox(width: 8),
              _btn('Send', () => c.send(ZenithMessages.navRouteText(routeText.text))),
            ]),
          ]),
          _section('Device settings (0x01)', [
            Row(children: [
              Expanded(child: _field('Brightness 1-100', brightness, number: true)),
              const SizedBox(width: 8),
              _btn('Set', () => c.send(ZenithMessages.setBrightness(_int(brightness, 50)))),
            ]),
            Row(children: [
              Expanded(child: _field('Volume 0-100', volume, number: true)),
              const SizedBox(width: 8),
              _btn('Set', () => c.send(ZenithMessages.setVolume(_int(volume, 50)))),
            ]),
            Wrap(spacing: 8, children: [
              for (final m in const [(0, 'Default / Standard'), (1, 'Gauge / Dashboard'), (2, 'Minimal / Focus')])
                _btn('UI mode ${m.$1}: ${m.$2}', () => c.send(ZenithMessages.setUiMode(m.$1))),
            ]),
            Wrap(spacing: 4, children: [
              for (final b in const [(1, 'music'), (2, 'call'), (4, 'message'), (8, 'left gauge'), (16, 'right gauge')])
                FilterChip(
                  label: Text(b.$2),
                  selected: displayMask & b.$1 != 0,
                  onSelected: (v) => setState(() => displayMask = v ? displayMask | b.$1 : displayMask & ~b.$1),
                ),
            ]),
            _btn('Send display status', () => c.send(ZenithMessages.setDisplayStatus(displayMask))),
            _btn('Sync time now (${c.timeUnit.name})', () => c.send(ZenithMessages.syncTime(DateTime.now(), unit: c.timeUnit))),
          ]),
          _section('Layout (0x09, screen 640 x 480)', [
            Row(children: [
              DropdownButton<int>(
                value: layoutMode,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('mode 0')),
                  DropdownMenuItem(value: 1, child: Text('mode 1')),
                  DropdownMenuItem(value: 2, child: Text('mode 2')),
                ],
                onChanged: (v) => setState(() => layoutMode = v!),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButton<int>(
                  isExpanded: true,
                  value: layoutModule,
                  items: [
                    for (final m in ZenithModules.values) DropdownMenuItem(value: m.id, child: Text('${m.id} ${m.name} ${m.width}x${m.height}', overflow: TextOverflow.ellipsis)),
                    const DropdownMenuItem(value: ZenithModules.all, child: Text('255 All modules')),
                  ],
                  onChanged: (v) => setState(() => layoutModule = v!),
                ),
              ),
            ]),
            Row(children: [
              Expanded(child: _field('x', layoutX, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('y', layoutY, number: true)),
              Switch(value: layoutVisible, onChanged: (v) => setState(() => layoutVisible = v)),
              const Text('visible'),
            ]),
            Wrap(spacing: 8, children: [
              _btn('Get', () => c.send(ZenithMessages.layoutGetModule(layoutMode, layoutModule))),
              _btn('Set', () {
                if (layoutModule == ZenithModules.all) return _err('Pick one module to set');
                c.send(ZenithMessages.layoutSetModules(layoutMode, [ZenithModulePlacement(layoutModule, layoutVisible, _int(layoutX), _int(layoutY))]));
              }),
              _btn('Reset', () => c.send(ZenithMessages.layoutReset(layoutMode, layoutModule))),
            ]),
          ]),
          _section('Virtual button (0x06, from app)', [
            Wrap(spacing: 8, children: [
              _btn('Left', () => c.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonLeft))),
              _btn('Right', () => c.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonRight))),
              _btn('Power', () => c.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonPower))),
            ]),
            const Text('Button presses from a handlebar remote appear in the Log as frames (cmd 0x6).', style: TextStyle(fontSize: 12)),
          ]),
          _section('AI reminder (0x03/0x0A, 0x0B)', [
            Row(children: [
              Expanded(child: _field('Name', aiName)),
              const SizedBox(width: 6),
              Expanded(child: _field('Value', aiValue)),
              DropdownButton<int>(
                value: aiStatus,
                items: const [
                  DropdownMenuItem(value: 0, child: Text('same')),
                  DropdownMenuItem(value: 1, child: Text('up')),
                  DropdownMenuItem(value: 2, child: Text('down')),
                ],
                onChanged: (v) => setState(() => aiStatus = v!),
              ),
            ]),
            Row(children: [
              Switch(value: aiAuto, onChanged: (v) => setState(() => aiAuto = v)),
              const Text('auto-triggered (0x0B)'),
              const SizedBox(width: 8),
              _btn('Send', () => c.send(ZenithMessages.aiReminder(name: aiName.text, value: aiValue.text, status: aiStatus, auto: aiAuto))),
            ]),
          ]),
          _section('Raw hex', [
            Row(children: [
              SizedBox(width: 80, child: _field('Cmd (hex)', rawCommand)),
              const SizedBox(width: 6),
              Expanded(child: _field('Data (hex)', rawData)),
            ]),
            Row(children: [
              DropdownButton<int?>(
                value: rawVersion,
                items: const [
                  DropdownMenuItem(value: null, child: Text('version: default')),
                  DropdownMenuItem(value: 3, child: Text('version 3')),
                  DropdownMenuItem(value: 4, child: Text('version 4')),
                ],
                onChanged: (v) => setState(() => rawVersion = v),
              ),
              const SizedBox(width: 8),
              _btn('Send raw', () {
                final cmd = parseHex(rawCommand.text);
                final data = parseHex(rawData.text);
                if (cmd == null || cmd.length != 1) return _err('Command must be one hex byte');
                if (data == null) return _err('Data is not valid hex');
                c.sendRaw(cmd[0], data, version: rawVersion);
              }),
            ]),
          ]),
        ],
      ),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(
    child: ExpansionTile(
      title: Text(title),
      childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _field(String label, TextEditingController controller, {bool number = false}) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: TextField(
      controller: controller,
      keyboardType: number ? const TextInputType.numberWithOptions(decimal: true, signed: true) : TextInputType.text,
      decoration: InputDecoration(labelText: label, isDense: true, border: const OutlineInputBorder()),
    ),
  );

  Widget _btn(String label, VoidCallback onPressed) => FilledButton.tonal(onPressed: onPressed, child: Text(label));
}
