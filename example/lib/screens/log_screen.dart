import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../probe_controller.dart';

class LogScreen extends StatefulWidget {
  final ProbeController controller;

  const LogScreen({super.key, required this.controller});

  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  final Set<LogKind> shown = {...LogKind.values};

  ProbeController get c => widget.controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final entries = c.log.where((e) => shown.contains(e.kind)).toList().reversed.toList();
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Wrap(
                spacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final k in LogKind.values)
                    FilterChip(
                      label: Text(k.name.toUpperCase()),
                      selected: shown.contains(k),
                      onSelected: (v) => setState(() => v ? shown.add(k) : shown.remove(k)),
                    ),
                  TextButton.icon(
                    icon: const Icon(Icons.copy, size: 18),
                    label: const Text('Copy'),
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: c.logText(kinds: shown)));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Log copied')));
                      }
                    },
                  ),
                  TextButton.icon(
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Clear'),
                    onPressed: c.clearLog,
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: entries.length,
                itemBuilder: (context, i) {
                  final e = entries[i];
                  final color = switch (e.kind) {
                    LogKind.tx => Colors.blue.shade700,
                    LogKind.rx => Colors.green.shade700,
                    LogKind.error => Colors.red.shade700,
                    LogKind.frame => Colors.purple.shade700,
                    LogKind.event => Theme.of(context).colorScheme.onSurface,
                  };
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                    child: SelectableText(e.line, style: TextStyle(fontFamily: 'monospace', fontSize: 11, color: color)),
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }
}
