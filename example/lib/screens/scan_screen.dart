import 'package:flutter/material.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

import '../probe_controller.dart';

class ScanScreen extends StatelessWidget {
  final ProbeController controller;
  final VoidCallback onUse;

  const ScanScreen({super.key, required this.controller, required this.onUse});

  static const _labels = {
    ZenithScanStrategy.serviceUuid: 'a: 128-bit service UUID filter',
    ZenithScanStrategy.nameOrUuid16: 'b: unfiltered, name C01 or UUID 8FE4',
    ZenithScanStrategy.macPrefix: 'c: unfiltered, MAC prefix 50:C0:F0',
  };

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final results = controller.scanResults.values.toList()..sort((a, b) => b.rssi.compareTo(a.rssi));
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    "The glasses must not be connected to the Cybersight app or listed in the phone's Bluetooth settings.",
                    style: TextStyle(fontStyle: FontStyle.italic),
                  ),
                  const SizedBox(height: 8),
                  DropdownButton<ZenithScanStrategy>(
                    isExpanded: true,
                    value: controller.strategy,
                    items: [for (final s in ZenithScanStrategy.values) DropdownMenuItem(value: s, child: Text(_labels[s]!))],
                    onChanged: controller.scanning ? null : (s) => controller.setStrategy(s!),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show every advertisement (ignore the strategy)'),
                    value: controller.showAllAdverts,
                    onChanged: controller.scanning ? null : controller.setShowAllAdverts,
                  ),
                  Row(
                    children: [
                      FilledButton(
                        onPressed: controller.scanning ? controller.stopScan : controller.startScan,
                        child: Text(controller.scanning ? 'Stop scan' : 'Start scan'),
                      ),
                      const SizedBox(width: 12),
                      Text('${results.length} seen'),
                    ],
                  ),
                  if (controller.scanError != null)
                    Text(controller.scanError!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                itemCount: results.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final r = results[i];
                  final matches = [
                    for (final s in ZenithScanStrategy.values)
                      if (zenithScanMatches(s, r)) s.name,
                  ];
                  return ListTile(
                    isThreeLine: true,
                    title: Text('${r.name.isEmpty ? '(no name)' : r.name}   ${r.rssi} dBm'),
                    subtitle: Text(
                      '${r.id}\n'
                      'uuids: ${r.serviceUuids.isEmpty ? '-' : r.serviceUuids.join(', ')}\n'
                      'mfr: ${r.manufacturerData.isEmpty ? '-' : hex(r.manufacturerData)}\n'
                      'matches: ${matches.isEmpty ? 'none' : matches.join(', ')}  connectable: ${r.connectable}',
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                    ),
                    trailing: TextButton(
                      onPressed: () {
                        controller.deviceId = r.id;
                        controller.note('selected ${r.id} "${r.name}" uuids=${r.serviceUuids} mfr=${hex(r.manufacturerData)}');
                        onUse();
                      },
                      child: const Text('Use'),
                    ),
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
