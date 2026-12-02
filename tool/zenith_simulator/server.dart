// ignore_for_file: avoid_print
import 'dart:io';

import 'package:zenith_sdk/zenith_sdk_core.dart';

/// Standalone dev-tool server for the Engyne Active Glasses (Zenith) simulator.
///
/// Serves `viewer.html` (the glasses screen in a browser) and relays between the app's `ZenithSimulatorTransport`
/// (WebSocket `/ws/app`) and any browser tab (`/ws/viewer`), with a virtual Zenith unit in the middle that answers
/// the handshake and decodes every frame. See docs/virtual-glasses.md.
///
/// Usage: `dart run tool/zenith_simulator/server.dart` from the Bluetooth-Layer package root, open
/// http://localhost:8788, then run the app with the fake Active Glasses flag on.
Future<void> main(List<String> args) async {
  final viewerFile = File('${Directory.current.path}/tool/zenith_simulator/viewer.html');
  if (!viewerFile.existsSync()) {
    stderr.writeln('viewer.html not found at ${viewerFile.path} - run this from the Bluetooth-Layer package root.');
    exit(1);
  }
  final server = ZenithSimulatorServer(viewerHtml: viewerFile.readAsStringSync(), log: print);
  await server.start();
  print('${ZenithSimulatorServer.readyLine} on http://localhost:${server.boundPort}');
  print('Open that URL in a browser, then launch the app with the fake Active Glasses flag on.');
}
