import 'package:flutter/material.dart';

import 'probe_controller.dart';
import 'screens/commands_screen.dart';
import 'screens/device_screen.dart';
import 'screens/gauges_screen.dart';
import 'screens/log_screen.dart';
import 'screens/notes_screen.dart';
import 'screens/scan_screen.dart';
import 'screens/simulator_screen.dart';

void main() => runApp(const ProbeApp());

/// A developer tool for poking Zenith-protocol glasses. Not part of any shipped app.
class ProbeApp extends StatefulWidget {
  const ProbeApp({super.key});

  @override
  State<ProbeApp> createState() => _ProbeAppState();
}

class _ProbeAppState extends State<ProbeApp> {
  final ProbeController controller = ProbeController();
  int tab = 0;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screens = <Widget>[
      ScanScreen(controller: controller, onUse: () => setState(() => tab = 1)),
      DeviceScreen(controller: controller),
      CommandsScreen(controller: controller),
      GaugesScreen(controller: controller),
      LogScreen(controller: controller),
      NotesScreen(controller: controller),
      const SimulatorScreen(),
    ];
    return MaterialApp(
      title: 'Zenith Probe',
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      home: Scaffold(
        appBar: AppBar(
          title: ListenableBuilder(
            listenable: controller,
            builder: (_, _) => Text('Zenith Probe  ·  ${controller.state.phase.name}'),
          ),
        ),
        body: SafeArea(child: IndexedStack(index: tab, children: screens)),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          destinations: const [
            NavigationDestination(icon: Icon(Icons.bluetooth_searching), label: 'Scan'),
            NavigationDestination(icon: Icon(Icons.link), label: 'Device'),
            NavigationDestination(icon: Icon(Icons.terminal), label: 'Commands'),
            NavigationDestination(icon: Icon(Icons.speed), label: 'Gauges'),
            NavigationDestination(icon: Icon(Icons.list_alt), label: 'Log'),
            NavigationDestination(icon: Icon(Icons.edit_note), label: 'Notes'),
            NavigationDestination(icon: Icon(Icons.smart_display), label: 'Simulator'),
          ],
        ),
      ),
    );
  }
}
