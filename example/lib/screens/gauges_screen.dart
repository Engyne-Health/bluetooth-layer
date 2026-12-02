import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

import '../gauge_sweep.dart';
import '../probe_controller.dart';

/// Finds the dashboard (gauge) field-ID mapping on real glasses: the page's 0x02/0x02 command refers to a "field mapping
/// table" that is not published, so this tab sends chosen IDs, sweeps a range of IDs one at a time, and records what the
/// gauge showed.
class GaugesScreen extends StatefulWidget {
  final ProbeController controller;

  const GaugesScreen({super.key, required this.controller});

  @override
  State<GaugesScreen> createState() => _GaugesScreenState();
}

class _GaugesScreenState extends State<GaugesScreen> {
  ProbeController get c => widget.controller;

  static const _resultIds = 32; // 0x00 .. 0x1F

  late final leftId = TextEditingController(text: '3');
  late final leftValue = TextEditingController(text: '25.0');
  late final rightId = TextEditingController(text: '6');
  late final rightValue = TextEditingController(text: '90.0');

  late final sweepStart = TextEditingController(text: '0x00');
  late final sweepEnd = TextEditingController(text: '0x14');
  late final sweepSeconds = TextEditingController(text: '3');
  late final sweepValue = TextEditingController(text: '25.0');
  GaugeSide sweepSide = GaugeSide.left;

  late final GaugeSweep sweep = GaugeSweep(onStep: _onSweepStep);

  @override
  void dispose() {
    sweep.dispose();
    for (final t in [leftId, leftValue, rightId, rightValue, sweepStart, sweepEnd, sweepSeconds, sweepValue]) {
      t.dispose();
    }
    super.dispose();
  }

  void _err(String message) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));

  double _value(TextEditingController t, [double fallback = 0]) => double.tryParse(t.text.trim()) ?? fallback;

  // ---- Sending ---------------------------------------------------------------------------------------------------

  /// Send both gauges in one 0x02/0x02 frame (the command always carries a left and a right entry).
  void _sendBoth({required int left, required double leftV, required int right, required double rightV}) {
    c.send(ZenithMessages.dashboardFields(leftFieldId: left, leftValue: leftV, rightFieldId: right, rightValue: rightV));
  }

  void _sendManual() {
    final l = parseFieldId(leftId.text);
    final r = parseFieldId(rightId.text);
    if (l == null || r == null) return _err('IDs must be 0-255 (decimal, or hex like 0x06)');
    _sendBoth(left: l, leftV: _value(leftValue), right: r, rightV: _value(rightValue));
  }

  void _preset(int l, int r) {
    leftId.text = '$l';
    rightId.text = '$r';
    _sendManual();
  }

  /// One sweep step: the swept side gets [id] and the sweep value; the other side keeps what the manual fields say.
  void _onSweepStep(GaugeSide side, int id) {
    final v = _value(sweepValue, 25);
    final otherId = parseFieldId(side == GaugeSide.left ? rightId.text : leftId.text) ?? 0;
    final otherV = _value(side == GaugeSide.left ? rightValue : leftValue);
    final sideName = side == GaugeSide.left ? 'LEFT' : 'RIGHT';
    c.note('gauge sweep: $sideName id=0x${id.toRadixString(16).padLeft(2, '0')} ($id, guess: ${guessedFieldName(id)}) '
        'value=$v - note what the gauge shows');
    if (side == GaugeSide.left) {
      _sendBoth(left: id, leftV: v, right: otherId, rightV: otherV);
    } else {
      _sendBoth(left: otherId, leftV: otherV, right: id, rightV: v);
    }
  }

  bool _applySweepSettings() {
    final s = parseFieldId(sweepStart.text);
    final e = parseFieldId(sweepEnd.text);
    final secs = double.tryParse(sweepSeconds.text.trim());
    if (s == null || e == null || e < s) {
      _err('Sweep range must be IDs 0-255 with end >= start');
      return false;
    }
    if (secs == null || secs <= 0) {
      _err('Interval must be a number of seconds (minimum 0.5)');
      return false;
    }
    sweep
      ..side = sweepSide
      ..start = s
      ..end = e;
    sweep.setInterval(Duration(milliseconds: (secs * 1000).round()));
    sweepSeconds.text = (sweep.interval.inMilliseconds / 1000).toString();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([c, sweep]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(8),
        children: [
          if (c.state.phase != ZenithConnectionPhase.ready && c.state.phase != ZenithConnectionPhase.versionMismatch)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text('Not connected: nothing is sent. Connect on the Device tab.'),
              ),
            ),
          _section('1. Gauge mode', true, [
            const Text(
              'Gauges only show in UI mode 1 (Gauge / Dashboard). Switch, then send IDs below and watch the lens.',
              style: TextStyle(fontSize: 12),
            ),
            Wrap(spacing: 8, children: [
              FilledButton.tonal(
                onPressed: () => c.send(ZenithMessages.setUiMode(1)),
                child: const Text('Switch to Gauge mode (1)'),
              ),
              FilledButton.tonal(
                onPressed: () => c.send(ZenithMessages.setUiMode(0)),
                child: const Text('Back to Default (0)'),
              ),
              FilledButton.tonal(
                onPressed: () => c.send(ZenithMessages.setDisplayStatus(ZenithProtocol.displayLeftGauge | ZenithProtocol.displayRightGauge)),
                child: const Text('Show both gauges (0x01/0x04)'),
              ),
            ]),
          ]),
          _section('2. Send chosen IDs (0x02/0x02)', true, [
            Row(children: [
              Expanded(child: _field('Left id (dec or 0x..)', leftId)),
              const SizedBox(width: 6),
              Expanded(child: _field('Left value', leftValue, number: true)),
            ]),
            Row(children: [
              Expanded(child: _field('Right id (dec or 0x..)', rightId)),
              const SizedBox(width: 6),
              Expanded(child: _field('Right value', rightValue, number: true)),
            ]),
            Wrap(spacing: 8, children: [
              FilledButton(onPressed: _sendManual, child: const Text('Send')),
              OutlinedButton(onPressed: () => _preset(3, 6), child: const Text('speed / power')),
              OutlinedButton(onPressed: () => _preset(5, 4), child: const Text('HR / cadence')),
              OutlinedButton(onPressed: () => _preset(2, 7), child: const Text('distance / altitude')),
            ]),
            const Text(
              'Try values with a known scale: send 25.0 then 90.0 and note whether the gauge reads km/h, m/s, W or %.',
              style: TextStyle(fontSize: 12),
            ),
          ]),
          _section('3. Sweep a range of IDs', true, [
            Row(children: [
              const Text('Gauge  '),
              SegmentedButton<GaugeSide>(
                segments: const [
                  ButtonSegment(value: GaugeSide.left, label: Text('left')),
                  ButtonSegment(value: GaugeSide.right, label: Text('right')),
                ],
                selected: {sweepSide},
                onSelectionChanged: sweep.running ? null : (s) => setState(() => sweepSide = s.first),
              ),
            ]),
            Row(children: [
              Expanded(child: _field('From id', sweepStart)),
              const SizedBox(width: 6),
              Expanded(child: _field('To id', sweepEnd)),
              const SizedBox(width: 6),
              Expanded(child: _field('Every (s)', sweepSeconds, number: true)),
              const SizedBox(width: 6),
              Expanded(child: _field('Value', sweepValue, number: true)),
            ]),
            const Text(
              'The other gauge keeps the id/value from step 2. Minimum interval 0.5 s.',
              style: TextStyle(fontSize: 12),
            ),
            Wrap(spacing: 8, children: [
              FilledButton(
                onPressed: sweep.running
                    ? null
                    : () {
                        if (_applySweepSettings()) sweep.startSweep();
                      },
                child: const Text('Start'),
              ),
              FilledButton.tonal(onPressed: sweep.running ? sweep.pause : null, child: const Text('Pause')),
              FilledButton.tonal(
                onPressed: sweep.paused
                    ? () {
                        if (_applySweepSettings()) sweep.resume();
                      }
                    : null,
                child: const Text('Resume'),
              ),
              FilledButton.tonal(onPressed: sweep.state == GaugeSweepState.idle ? null : sweep.stop, child: const Text('Stop')),
              OutlinedButton(
                onPressed: () {
                  if (_applySweepSettings()) sweep.previous();
                },
                child: const Text('◀ prev id'),
              ),
              OutlinedButton(
                onPressed: () {
                  if (_applySweepSettings()) sweep.next();
                },
                child: const Text('next id ▶'),
              ),
            ]),
            const SizedBox(height: 8),
            _currentIdCard(context),
          ]),
          _section('4. What did the gauge show?', false, [
            const Text(
              'Type what each ID did (e.g. "speed, 0-60, looked like km/h" or "nothing"). Saved on this phone.',
              style: TextStyle(fontSize: 12),
            ),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: c.gaugeResultsText()));
                  if (mounted) _err('Results copied');
                },
                child: const Text('Copy results'),
              ),
            ),
            for (var id = 0; id < _resultIds; id++) _resultRow(id),
          ]),
        ],
      ),
    );
  }

  Widget _currentIdCard(BuildContext context) {
    final id = sweep.currentId;
    final theme = Theme.of(context);
    final String status = switch (sweep.state) {
      GaugeSweepState.idle => 'idle',
      GaugeSweepState.running => 'running',
      GaugeSweepState.paused => 'paused',
      GaugeSweepState.finished => 'finished',
    };
    return Card(
      color: theme.colorScheme.secondaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Text(
              id == null ? '--' : '0x${id.toRadixString(16).padLeft(2, '0').toUpperCase()}  ($id)',
              style: theme.textTheme.displayMedium?.copyWith(fontWeight: FontWeight.bold),
            ),
            Text(
              id == null ? 'no ID sent yet' : '${sweep.side.name} gauge - guess: ${guessedFieldName(id)}',
              style: theme.textTheme.titleMedium,
            ),
            Text('$status - step ${sweep.position} of ${sweep.total}'),
          ],
        ),
      ),
    );
  }

  Widget _resultRow(int id) {
    final r = c.gaugeResults[id];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(children: [
        SizedBox(
          width: 82,
          child: Text('0x${id.toRadixString(16).padLeft(2, '0')} ($id)\n${guessedFieldName(id)}', style: const TextStyle(fontSize: 11)),
        ),
        Expanded(
          child: _ResultField(
            key: ValueKey('l$id'),
            label: 'left',
            initial: r?.left ?? '',
            onChanged: (t) => c.setGaugeResult(id, left: t),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: _ResultField(
            key: ValueKey('r$id'),
            label: 'right',
            initial: r?.right ?? '',
            onChanged: (t) => c.setGaugeResult(id, right: t),
          ),
        ),
      ]),
    );
  }

  Widget _section(String title, bool initiallyExpanded, List<Widget> children) => Card(
    child: ExpansionTile(
      initiallyExpanded: initiallyExpanded,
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
}

/// A text field that owns its controller, so the result grid does not rebuild what the tester is typing.
class _ResultField extends StatefulWidget {
  final String label;
  final String initial;
  final ValueChanged<String> onChanged;

  const _ResultField({super.key, required this.label, required this.initial, required this.onChanged});

  @override
  State<_ResultField> createState() => _ResultFieldState();
}

class _ResultFieldState extends State<_ResultField> {
  late final TextEditingController controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    style: const TextStyle(fontSize: 12),
    decoration: InputDecoration(labelText: widget.label, isDense: true, border: const OutlineInputBorder()),
    onChanged: widget.onChanged,
  );
}
