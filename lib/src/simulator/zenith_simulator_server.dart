import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/zenith_messages.dart';
import '../virtual/zenith_virtual_device.dart';

/// The local web simulator for Engyne Active Glasses: a small HTTP + WebSocket server that stands in for the glasses.
///
/// - `GET /` (and `/viewer.html`) serves the viewer page, the "glasses" screen in a browser.
/// - `/ws/app` is the app's `ZenithSimulatorTransport`: it sends `{"type":"write","hex":"..."}` for each Bluetooth
///   write and gets `{"type":"notify","hex":"..."}` back. One app at a time; a new connection replaces the old one and
///   resets the virtual unit to a fresh power-on state.
/// - `/ws/viewer` is a browser tab: it is sent `{"type":"state","appConnected":bool,"state":{...}}` after every
///   change, and may send `{"type":"remote","button":"left"|"right"}`, `{"type":"battery","percent":n,"charging":b}`,
///   `{"type":"clear"}` and `{"type":"drop"}` (drop the link, as if the glasses left range).
///
/// All the glasses behaviour lives in [ZenithVirtualDevice]; this class is hosting and a relay, like ActiveLook's
/// `tool/glasses_simulator/server.dart`. Run it with `dart run tool/zenith_simulator/server.dart`.
class ZenithSimulatorServer {
  /// The port the standalone server uses (ActiveLook's simulator uses 8787).
  static const int defaultPort = 8788;

  /// How long a simulated remote button press is held before its release is sent.
  static const Duration remoteHold = Duration(milliseconds: 80);

  /// The text the standalone server prints when it is ready; the VS Code task's problem matcher waits for it.
  static const String readyLine = 'Zenith glasses simulator listening';

  final String viewerHtml;
  final int port;
  final InternetAddress? address;
  final void Function(String message)? log;
  final ZenithVirtualDevice device;

  HttpServer? _server;
  WebSocket? _app;
  final List<WebSocket> _viewers = [];
  final Set<Timer> _timers = {};
  String? _dropNote;
  bool _broadcastScheduled = false;
  bool _stopped = false;

  /// [port] 0 picks a free port (tests); [address] defaults to every IPv4 interface so the Android emulator's
  /// `10.0.2.2` reaches it. [log] receives one line per connect/disconnect (the standalone server prints them).
  ZenithSimulatorServer({
    required this.viewerHtml,
    this.port = defaultPort,
    this.address,
    this.log,
    DateTime Function()? now,
  }) : device = ZenithVirtualDevice(now: now);

  /// The port actually bound (after [start]).
  int get boundPort => _server!.port;

  /// Whether an app is connected on `/ws/app` right now.
  bool get appConnected => _app != null;

  /// Number of browser tabs connected on `/ws/viewer`.
  int get viewerCount => _viewers.length;

  Future<void> start() async {
    device.onChanged = (_) => _scheduleBroadcast();
    final server = await HttpServer.bind(address ?? InternetAddress.anyIPv4, port);
    _server = server;
    unawaited(_serve(server));
  }

  Future<void> stop() async {
    _stopped = true;
    for (final t in _timers.toList()) {
      t.cancel();
    }
    _timers.clear();
    await _app?.close();
    for (final v in _viewers.toList()) {
      await v.close();
    }
    _app = null;
    _viewers.clear();
    await _server?.close(force: true);
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      unawaited(_handle(request));
    }
  }

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (WebSocketTransformer.isUpgradeRequest(request) && (path == '/ws/app' || path == '/ws/viewer')) {
        final socket = await WebSocketTransformer.upgrade(request);
        if (path == '/ws/app') {
          _onApp(socket);
        } else {
          _onViewer(socket);
        }
        return;
      }
      if (path == '/' || path == '/viewer.html') {
        request.response.headers.contentType = ContentType.html;
        request.response.write(viewerHtml);
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (_) {
      // A request that died half way (a browser tab closed mid-load) must not take the relay down.
    }
  }

  // ---- The app -----------------------------------------------------------------------------------------------------

  void _onApp(WebSocket socket) {
    final previous = _app;
    if (previous != null) {
      _app = null;
      unawaited(previous.close());
    }
    _app = socket;
    _dropNote = null;
    device.reset();
    device.linkUp(note: 'app connected');
    log?.call('App connected');
    socket.listen(
      (message) => _onAppMessage(socket, message),
      onDone: () {
        if (!identical(_app, socket)) return;
        _app = null;
        final note = _dropNote ?? 'app disconnected';
        _dropNote = null;
        device.linkDown(note);
        log?.call('App disconnected');
      },
      onError: (_) {},
    );
  }

  void _onAppMessage(WebSocket socket, Object? message) {
    if (!identical(_app, socket) || message is! String) return;
    try {
      final json = jsonDecode(message);
      if (json is! Map || json['type'] != 'write' || json['hex'] is! String) return;
      final bytes = _fromHex(json['hex'] as String);
      _sendToApp(device.receive(bytes));
    } on FormatException {
      // Not valid JSON or hex: ignore, like a link that delivers garbage.
    }
  }

  void _sendToApp(List<Uint8List> chunks) {
    final app = _app;
    if (app == null) return;
    for (final chunk in chunks) {
      try {
        app.add(jsonEncode({'type': 'notify', 'hex': _toHex(chunk)}));
      } catch (_) {
        return; // the socket died between checks: its onDone will clean up
      }
    }
  }

  // ---- Browser viewers -----------------------------------------------------------------------------------------------

  void _onViewer(WebSocket socket) {
    _viewers.add(socket);
    log?.call('Viewer connected (${_viewers.length} total)');
    _sendState(socket);
    socket.listen(
      (message) => _onViewerMessage(message),
      onDone: () {
        _viewers.remove(socket);
        log?.call('Viewer disconnected (${_viewers.length} total)');
      },
      onError: (_) {},
    );
  }

  void _onViewerMessage(Object? message) {
    if (message is! String) return;
    final Object? json;
    try {
      json = jsonDecode(message);
    } on FormatException {
      return;
    }
    if (json is! Map) return;
    switch (json['type']) {
      case 'remote':
        final button = json['button'] == 'left' ? ZenithRemoteButton.left : ZenithRemoteButton.right;
        _sendToApp(device.remoteEvent(button, pressed: true));
        late final Timer timer;
        timer = Timer(remoteHold, () {
          _timers.remove(timer);
          if (!_stopped) _sendToApp(device.remoteEvent(button, pressed: false));
        });
        _timers.add(timer);
      case 'battery':
        final percent = json['percent'];
        if (percent is num) {
          _sendToApp(device.setBattery(percent.round(), charging: json['charging'] == true));
        }
      case 'clear':
        device.clearDisplay();
      case 'mode':
        final mode = json['mode'];
        if (mode is num) _sendToApp(device.changeUiMode(mode.round()));
      case 'config':
        final switches = json['remoteSwitchesMode'];
        if (switches is bool) device.remoteSwitchesMode = switches;
      case 'drop':
        final app = _app;
        if (app != null) {
          _dropNote = 'link dropped from the viewer';
          unawaited(app.close());
        }
    }
  }

  void _scheduleBroadcast() {
    if (_broadcastScheduled) return;
    _broadcastScheduled = true;
    scheduleMicrotask(() {
      _broadcastScheduled = false;
      for (final viewer in _viewers.toList()) {
        _sendState(viewer);
      }
    });
  }

  void _sendState(WebSocket viewer) {
    try {
      viewer.add(jsonEncode({'type': 'state', 'appConnected': appConnected, 'state': device.stateToJson()}));
    } catch (_) {
      _viewers.remove(viewer);
    }
  }

  // ---- Hex helpers -----------------------------------------------------------------------------------------------------

  static String _toHex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

  /// Parses hex (spaces allowed). Throws [FormatException] on anything else.
  static Uint8List _fromHex(String hex) {
    final clean = hex.replaceAll(RegExp(r'\s+'), '');
    if (clean.length.isOdd) throw const FormatException('odd number of hex digits');
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}
