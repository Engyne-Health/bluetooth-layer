import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../protocol/zenith_messages.dart';
import '../virtual/zenith_virtual_device.dart';

/// The local web simulator for Engyne Active Glasses: a small HTTP + WebSocket server that stands in for the glasses.
///
/// - `GET /` (and `/viewer.html`) serves the viewer page, the "glasses" screen in a browser. With a [viewerHtmlLoader]
///   it is re-read on every request, so editing the page needs only a browser refresh.
/// - `GET /background` serves the photo the viewer paints behind the HUD (see [backgroundImagePath]); 404 when there
///   is none.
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

  /// The viewer page to serve. With a [viewerHtmlLoader] this is only the starting copy and the fallback.
  final String viewerHtml;

  /// Called on every `GET /` to read the current viewer page (the standalone tool reads `viewer.html` from disk), so
  /// edits show on a browser refresh without restarting the server. If it throws, the last good copy is served.
  final String Function()? viewerHtmlLoader;

  /// The background photo to serve at `/background` (png, jpg or webp), or null for none. A path that does not exist
  /// or has another extension is ignored with a log line. Use [chooseBackground] to pick it from the bundled file, an
  /// override flag and an environment variable.
  final String? backgroundImagePath;
  final int port;
  final InternetAddress? address;
  final void Function(String message)? log;
  final ZenithVirtualDevice device;

  Uint8List? _backgroundBytes;
  String? _backgroundType;
  DateTime? _backgroundModified;
  int? _backgroundSize;
  String? _lastGoodHtml;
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
    String? viewerHtml,
    this.viewerHtmlLoader,
    this.backgroundImagePath,
    this.port = defaultPort,
    this.address,
    this.log,
    DateTime Function()? now,
  }) : viewerHtml = viewerHtml ?? '',
       assert(viewerHtml != null || viewerHtmlLoader != null, 'give a viewerHtml or a viewerHtmlLoader'),
       device = ZenithVirtualDevice(now: now);

  /// The port actually bound (after [start]).
  int get boundPort => _server!.port;

  /// Whether an app is connected on `/ws/app` right now.
  bool get appConnected => _app != null;

  /// Number of browser tabs connected on `/ws/viewer`.
  int get viewerCount => _viewers.length;

  /// Whether a background photo is loaded and being served at `/background`. Checks the file each time, so a photo
  /// that appears after the server started is picked up.
  bool get hasBackground => _refreshBackground();

  /// The content type for a background image path by extension, or null when the extension is not supported.
  static String? backgroundContentType(String path) {
    final dot = path.lastIndexOf('.');
    if (dot < 0) return null;
    return switch (path.substring(dot + 1).toLowerCase()) {
      'png' => 'image/png',
      'jpg' || 'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      _ => null,
    };
  }

  /// Picks the background photo: [override] (the `--background` flag, else [env]'s `ZENITH_SIM_BACKGROUND`) when it
  /// names a readable file, otherwise the [bundledPath] shipped with the tool, otherwise none (the viewer then falls
  /// back to a plain dark screen). [notes] says what happened (a missing override, a missing bundled file).
  static ({String? path, List<String> notes}) chooseBackground({
    String? override,
    Map<String, String>? env,
    String? bundledPath,
  }) {
    final notes = <String>[];
    final wanted = (override != null && override.isNotEmpty) ? override : env?['ZENITH_SIM_BACKGROUND'];
    if (wanted != null && wanted.isNotEmpty) {
      if (File(wanted).existsSync()) return (path: wanted, notes: notes);
      notes.add('Background override not found at $wanted - using the bundled background instead');
    }
    if (bundledPath != null && File(bundledPath).existsSync()) return (path: bundledPath, notes: notes);
    notes.add('No background image available - the viewer will use a plain dark screen');
    return (path: null, notes: notes);
  }

  Future<void> start() async {
    _loadBackground();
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
      if (path == '/background') {
        final bytes = _refreshBackground() ? _backgroundBytes : null;
        if (bytes == null) {
          request.response.statusCode = HttpStatus.notFound;
          await request.response.close();
          return;
        }
        request.response.headers.set(HttpHeaders.contentTypeHeader, _backgroundType!);
        request.response.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
        request.response.add(bytes);
        await request.response.close();
        return;
      }
      if (path == '/' || path == '/viewer.html') {
        request.response.headers.contentType = ContentType.html;
        request.response.write(_currentViewerHtml());
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
    } catch (_) {
      // A request that died half way (a browser tab closed mid-load) must not take the relay down.
    }
  }

  /// The viewer page to serve now: freshly loaded when there is a loader, else the fixed copy; a failing load serves
  /// the last good copy.
  String _currentViewerHtml() {
    final loader = viewerHtmlLoader;
    if (loader == null) return viewerHtml;
    try {
      return _lastGoodHtml = loader();
    } catch (_) {
      return _lastGoodHtml ?? viewerHtml;
    }
  }

  void _loadBackground() {
    final path = backgroundImagePath;
    if (path == null) return;
    final type = backgroundContentType(path);
    if (type == null) {
      log?.call('Warning: background image $path is not a png, jpg or webp file - ignored');
      return;
    }
    _backgroundType = type;
    if (!File(path).existsSync()) {
      log?.call('Warning: background image not found at $path - ignored (it is picked up if it appears later)');
      return;
    }
    _refreshBackground();
  }

  /// Re-reads the background file when its modified time or size changed (one cheap stat per call, bytes cached
  /// otherwise). A file that vanished or cannot be read keeps the last good copy. Returns whether there is one.
  bool _refreshBackground() {
    final path = backgroundImagePath;
    if (path == null || _backgroundType == null) return _backgroundBytes != null;
    try {
      final file = File(path);
      final stat = file.statSync();
      if (stat.type == FileSystemEntityType.notFound) return _backgroundBytes != null;
      if (_backgroundBytes == null || stat.modified != _backgroundModified || stat.size != _backgroundSize) {
        _backgroundBytes = file.readAsBytesSync();
        _backgroundModified = stat.modified;
        _backgroundSize = stat.size;
      }
    } catch (_) {
      // keep the last good copy
    }
    return _backgroundBytes != null;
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
      viewer.add(
        jsonEncode({
          'type': 'state',
          'appConnected': appConnected,
          'hasBackground': hasBackground,
          'state': device.stateToJson(),
        }),
      );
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
