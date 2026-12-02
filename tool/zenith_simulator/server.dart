// ignore_for_file: avoid_print
import 'dart:io';

import 'package:zenith_sdk/zenith_sdk_core.dart';

/// Standalone dev-tool server for the Engyne Active Glasses (Zenith) simulator.
///
/// Serves `viewer.html` (the glasses screen in a browser) and relays between the app's `ZenithSimulatorTransport`
/// (WebSocket `/ws/app`) and any browser tab (`/ws/viewer`), with a virtual Zenith unit in the middle that answers
/// the handshake and decodes every frame. See docs/virtual-glasses.md.
///
/// Usage: `dart run tool/zenith_simulator/server.dart` (works from any directory), open http://localhost:8788, then
/// run the app with the fake Active Glasses flag on.
///
/// Options:
/// - `--background <path>` (or `--background=<path>`, or the `ZENITH_SIM_BACKGROUND` environment variable): paint this
///   png/jpg/webp behind the HUD instead of the bundled `background.png`.
/// - `--port <n>`: listen on another port (default 8788).
Future<void> main(List<String> args) async {
  String? backgroundOverride;
  var port = ZenithSimulatorServer.defaultPort;
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a == '--background' && i + 1 < args.length) {
      backgroundOverride = args[++i];
    } else if (a.startsWith('--background=')) {
      backgroundOverride = a.substring('--background='.length);
    } else if (a == '--port' && i + 1 < args.length) {
      port = int.tryParse(args[++i]) ?? port;
    } else if (a.startsWith('--port=')) {
      port = int.tryParse(a.substring('--port='.length)) ?? port;
    } else if (a == '--help' || a == '-h') {
      print('dart run tool/zenith_simulator/server.dart [--background <png|jpg|webp>] [--port <n>]');
      return;
    }
  }

  // Resolve the tool's own folder from the script, so it works from any working directory.
  final dirs = <String>[
    if (Platform.script.scheme == 'file') File.fromUri(Platform.script).parent.path,
    '${Directory.current.path}/tool/zenith_simulator',
  ];
  String? toolDir;
  for (final d in dirs) {
    if (File('$d/viewer.html').existsSync()) {
      toolDir = d;
      break;
    }
  }
  if (toolDir == null) {
    stderr.writeln('viewer.html not found next to this script or in ${dirs.last} - run this from the package root.');
    exit(1);
  }

  final background = ZenithSimulatorServer.chooseBackground(
    override: backgroundOverride,
    env: Platform.environment,
    bundledPath: '$toolDir/background.png',
  );
  // viewer.html is re-read on every page load, and the background whenever its file changes, so edits show on a plain
  // browser refresh. Restart only for changes to the Dart server itself.
  final viewerFile = File('$toolDir/viewer.html');
  final server = ZenithSimulatorServer(
    viewerHtml: viewerFile.readAsStringSync(),
    viewerHtmlLoader: viewerFile.readAsStringSync,
    backgroundImagePath: background.path,
    port: port,
    log: print,
  );
  for (final note in background.notes) {
    print('Warning: $note');
  }
  await server.start();
  print('${ZenithSimulatorServer.readyLine} on http://localhost:${server.boundPort}');
  print('Background image: ${server.hasBackground ? background.path : 'none (plain dark screen)'}');
  print('Open that URL in a browser, then launch the app with the fake Active Glasses flag on.');
}
