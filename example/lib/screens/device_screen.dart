import 'package:flutter/material.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

import '../probe_controller.dart';

class DeviceScreen extends StatefulWidget {
  final ProbeController controller;

  const DeviceScreen({super.key, required this.controller});

  @override
  State<DeviceScreen> createState() => _DeviceScreenState();
}

class _DeviceScreenState extends State<DeviceScreen> {
  late final TextEditingController idField = TextEditingController(text: widget.controller.deviceId);

  ProbeController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.addListener(_syncId);
  }

  void _syncId() {
    if (idField.text != c.deviceId) idField.text = c.deviceId;
  }

  @override
  void dispose() {
    c.removeListener(_syncId);
    idField.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.state;
        final info = c.info;
        final ready = s.phase == ZenithConnectionPhase.ready || s.phase == ZenithConnectionPhase.versionMismatch;
        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            TextField(
              controller: idField,
              decoration: const InputDecoration(labelText: 'Device id (MAC on Android, UUID on iOS)'),
              onChanged: (v) => c.deviceId = v,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                FilledButton(onPressed: c.connect, child: const Text('Connect')),
                const SizedBox(width: 8),
                OutlinedButton(onPressed: c.disconnect, child: const Text('Disconnect')),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Retry failed connects'),
              value: c.retryFailedConnect,
              onChanged: (v) {
                c.retryFailedConnect = v;
                c.applyOptions();
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Sync time on connect'),
              value: c.syncTimeOnConnect,
              onChanged: (v) {
                c.syncTimeOnConnect = v;
                c.applyOptions();
              },
            ),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('State: ${s.phase.name}', style: Theme.of(context).textTheme.titleMedium),
                    if (s.reason != null) Text('Reason: ${s.reason}'),
                    if (s.protocolVersion != null) Text('Protocol version in use: ${s.protocolVersion}'),
                    Text('Attempt: ${s.attempt}'),
                    if (s.likelyAnotherController)
                      Text(
                        'Probably held by another controller (Cybersight app, watch, bike computer).',
                        style: TextStyle(color: Theme.of(context).colorScheme.error),
                      ),
                    if (s.phase == ZenithConnectionPhase.versionMismatch)
                      const Text('Protocol version mismatch: only get-device-info is sent.'),
                  ],
                ),
              ),
            ),
            Wrap(
              spacing: 8,
              children: [
                ActionChip(
                  label: const Text('Get all info'),
                  onPressed: ready ? () => c.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll)) : null,
                ),
                for (final e in const {
                  'Version': ZenithProtocol.infoVersion,
                  'Battery': ZenithProtocol.infoBattery,
                  'Brightness': ZenithProtocol.infoBrightness,
                  'Volume': ZenithProtocol.infoVolume,
                  'SN': ZenithProtocol.infoSerial,
                  'Display': ZenithProtocol.infoDisplayStatus,
                  'UI mode': ZenithProtocol.infoUiMode,
                  'Sleep': ZenithProtocol.infoSleepTimeout,
                  'Activation': ZenithProtocol.infoActivation,
                  'Binding': ZenithProtocol.infoAccessoryBinding,
                  'Units': ZenithProtocol.infoUnitSystem,
                }.entries)
                  ActionChip(
                    label: Text(e.key),
                    onPressed: ready ? () => c.send(ZenithMessages.getDeviceInfo(e.value)) : null,
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Device info (latest)', style: Theme.of(context).textTheme.titleMedium),
                    _row(
                      'Firmware',
                      info.version == null
                          ? null
                          : '${info.version!.versionString}  built ${info.version!.compileDate.toIso8601String().substring(0, 10)}',
                    ),
                    _row(
                      'Battery',
                      info.battery == null ? null : '${info.battery!.percent}%  ${info.battery!.charging ? 'charging' : 'discharging'}',
                    ),
                    _row('Brightness', info.brightness == null ? null : '${info.brightness!.percent}%'),
                    _row('Volume', info.volume == null ? null : '${info.volume!.percent}%'),
                    _row('Serial', info.serial?.serial),
                    _row(
                      'Display status',
                      info.displayStatus == null
                          ? null
                          : 'bits ${info.displayStatus!.bits.toRadixString(2).padLeft(5, '0')}  '
                                'music ${info.displayStatus!.music} call ${info.displayStatus!.call} '
                                'message ${info.displayStatus!.message} left ${info.displayStatus!.leftGauge} '
                                'right ${info.displayStatus!.rightGauge}',
                    ),
                    _row('UI mode (read)', info.uiMode == null ? null : '${info.uiMode!.mode}  (0 Standard, 1 Dashboard, 2 Focus)'),
                    _row(
                      'Sleep timeout',
                      info.sleepTimeout == null ? null : '${info.sleepTimeout!.seconds} s${info.sleepTimeout!.alwaysOn ? ' (always on)' : ''}',
                    ),
                    _row('Activated', info.activation == null ? null : '${info.activation!.activated}'),
                    _row(
                      'Accessory binding',
                      info.accessoryBinding == null ? null : 'type ${info.accessoryBinding!.deviceType} group ${info.accessoryBinding!.groupId}',
                    ),
                    _row('Unit system', info.unitSystem == null ? null : (info.unitSystem!.imperial ? 'imperial' : 'metric')),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _row(String label, String? value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 2),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 130, child: Text(label)),
        Expanded(child: Text(value ?? '-', style: const TextStyle(fontFamily: 'monospace'))),
      ],
    ),
  );
}
