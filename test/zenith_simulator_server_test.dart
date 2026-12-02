import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk_core.dart';

String hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

Uint8List fromHex(String h) =>
    Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);

/// A socket that buffers every JSON message it receives (listening straight away, so it keeps answering the
/// server's close handshake), with helpers to wait for one.
class Peer {
  final WebSocket socket;
  final List<Map<String, Object?>> _buffer = [];
  Completer<void>? _waiting;

  Peer._(this.socket) {
    socket.listen((m) {
      _buffer.add(jsonDecode(m as String) as Map<String, Object?>);
      final waiting = _waiting;
      if (waiting != null && !waiting.isCompleted) waiting.complete();
    }, onError: (_) {});
  }

  static Future<Peer> connect(int port, String path) async =>
      Peer._(await WebSocket.connect('ws://localhost:$port$path'));

  void send(Map<String, Object?> json) => socket.add(jsonEncode(json));

  void write(ZenithOutgoing message, {int version = 4}) =>
      send({'type': 'write', 'hex': hex(message.toFrame(version: version))});

  /// The next message that satisfies [test], skipping (and discarding) others; fails after [timeout].
  Future<Map<String, Object?>> next(
    bool Function(Map<String, Object?>) test, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      while (_buffer.isNotEmpty) {
        final m = _buffer.removeAt(0);
        if (test(m)) return m;
      }
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('no matching message');
      _waiting = Completer<void>();
      await _waiting!.future.timeout(left, onTimeout: () {});
    }
  }

  /// Notify chunks until [count] whole frames can be decoded.
  Future<List<ZenithFrame>> frames(int count) async {
    final decoder = ZenithFrameDecoder();
    final out = <ZenithFrame>[];
    while (out.length < count) {
      final m = await next((m) => m['type'] == 'notify');
      out.addAll(decoder.addChunk(fromHex(m['hex'] as String)));
    }
    return out;
  }

  Future<void> close() async {
    await socket.close();
  }
}

void main() {
  late ZenithSimulatorServer server;
  final lines = <String>[];

  setUp(() async {
    lines.clear();
    server = ZenithSimulatorServer(
      viewerHtml: '<html>viewer</html>',
      port: 0,
      address: InternetAddress.loopbackIPv4,
      log: lines.add,
    );
    await server.start();
  });

  tearDown(() => server.stop());

  Future<String> get(String path) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(Uri.parse('http://localhost:${server.boundPort}$path'));
      final response = await request.close();
      final body = await utf8.decodeStream(response);
      return '${response.statusCode} $body';
    } finally {
      client.close(force: true);
    }
  }

  test('serves the viewer page on / and /viewer.html, and 404s anything else', () async {
    expect(await get('/'), '200 <html>viewer</html>');
    expect(await get('/viewer.html'), '200 <html>viewer</html>');
    expect((await get('/nope')).startsWith('404'), isTrue);
    expect((await get('/ws/app')).startsWith('404'), isTrue); // a plain GET is not a WebSocket upgrade
  });

  test('the app writes get-info and gets the version reply back, split into notify chunks', () async {
    final app = await Peer.connect(server.boundPort, '/ws/app');
    app.write(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll));
    final replies = await app.frames(11);
    final parsed = replies.map(ZenithMessages.parse).toList();
    expect(parsed.whereType<ZenithVersionInfo>().single.versionString, '0.1.38');
    expect(server.appConnected, isTrue);
    await app.close();
    await _until(() => !server.appConnected);
    expect(lines, containsAll(['App connected', 'App disconnected']));
  });

  test('a switch-field frame from the app reaches the viewer as state JSON', () async {
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    final first = await viewer.next((m) => m['type'] == 'state');
    expect(first['appConnected'], isFalse);
    final app = await Peer.connect(server.boundPort, '/ws/app');
    app.write(
      ZenithMessages.switchFields([const ZenithField('GAP', 's', '+12'), const ZenithField('SPD', 'km/h', '31.0')]),
    );
    final state = await viewer.next((m) => ((m['state'] as Map)['switchFields'] as List).isNotEmpty);
    expect(state['appConnected'], isTrue);
    final fields = (state['state'] as Map)['switchFields'] as List;
    expect(fields.first, {'name': 'GAP', 'unit': 's', 'value': '+12'});
    expect(fields.last, {'name': 'SPD', 'unit': 'km/h', 'value': '31.0'});
    await app.close();
    await viewer.close();
  });

  test('a notification popup from the app reaches the viewer as state JSON', () async {
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await viewer.next((m) => m['type'] == 'state');
    final app = await Peer.connect(server.boundPort, '/ws/app');
    app.write(ZenithMessages.notification('Engyne', 'Off route'));
    final state = await viewer.next((m) => (m['state'] as Map)['notification'] != null);
    final n = (state['state'] as Map)['notification'] as Map;
    expect(n['appName'], 'Engyne');
    expect(n['title'], 'Off route');
    expect(n['shownAtMs'], isA<int>());
    await app.close();
    await viewer.close();
  });

  test('a remote press from the viewer reaches the app as press then release', () async {
    final app = await Peer.connect(server.boundPort, '/ws/app');
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await _until(() => server.viewerCount == 1 && server.appConnected);
    viewer.send({'type': 'remote', 'button': 'right'});
    final events = (await app.frames(2)).map(ZenithMessages.parse).cast<ZenithButtonEvent>().toList();
    expect(events.map((e) => e.button), [ZenithRemoteButton.right, ZenithRemoteButton.right]);
    expect(events.map((e) => e.pressed), [true, false]);
    viewer.send({'type': 'remote', 'button': 'left'});
    final left = (await app.frames(2)).map(ZenithMessages.parse).cast<ZenithButtonEvent>().first;
    expect(left.button, ZenithRemoteButton.left);
    await app.close();
    await viewer.close();
  });

  test('battery, clear and drop commands from the viewer act on the unit', () async {
    final app = await Peer.connect(server.boundPort, '/ws/app');
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await _until(() => server.viewerCount == 1 && server.appConnected);

    viewer.send({'type': 'battery', 'percent': 12, 'charging': true});
    final battery = ZenithMessages.parse((await app.frames(1)).single) as ZenithBatteryInfo;
    expect((battery.percent, battery.charging), (12, true));

    app.write(ZenithMessages.activityProgress(70));
    await viewer.next((m) => (m['state'] as Map)['progressPercent'] == 70);
    viewer.send({'type': 'clear'});
    await viewer.next((m) => (m['state'] as Map)['progressPercent'] == null);

    viewer.send({'type': 'drop'});
    await _until(() => !server.appConnected);
    final note = await viewer.next(
      (m) => ((m['state'] as Map)['log'] as List).any((e) => (e as Map)['summary'] == 'link dropped from the viewer'),
    );
    expect(note['appConnected'], isFalse);
    await viewer.close();
  });

  test('a new app connection replaces the old one and resets the unit', () async {
    final first = await Peer.connect(server.boundPort, '/ws/app');
    first.write(ZenithMessages.activityProgress(33));
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await viewer.next((m) => (m['state'] as Map)['progressPercent'] == 33);
    final second = await Peer.connect(server.boundPort, '/ws/app');
    await viewer.next((m) => (m['state'] as Map)['progressPercent'] == null && m['appConnected'] == true);
    await _until(() => first.socket.closeCode != null);
    expect(server.appConnected, isTrue);
    await second.close();
    await viewer.close();
  });

  test('garbage from the app or the viewer is ignored and the relay keeps working', () async {
    final app = await Peer.connect(server.boundPort, '/ws/app');
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await _until(() => server.viewerCount == 1 && server.appConnected);
    app.socket.add('not json');
    app.socket.add(jsonEncode({'type': 'write', 'hex': 'XYZ'}));
    app.socket.add(jsonEncode({'type': 'write', 'hex': 'ABC'}));
    app.socket.add(jsonEncode({'type': 'other'}));
    app.socket.add(jsonEncode([1, 2]));
    app.socket.add(Uint8List.fromList([1, 2, 3]));
    viewer.socket.add('not json');
    viewer.socket.add(jsonEncode([1]));
    viewer.socket.add(jsonEncode({'type': 'battery', 'percent': 'high'}));
    viewer.socket.add(Uint8List.fromList([9]));
    app.write(ZenithMessages.activityProgress(21));
    await viewer.next((m) => (m['state'] as Map)['progressPercent'] == 21);
    await app.close();
    await viewer.close();
  });

  test('drop and remote with no app connected do nothing', () async {
    final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
    await viewer.next((m) => m['type'] == 'state');
    viewer.send({'type': 'drop'});
    viewer.send({'type': 'remote', 'button': 'left'});
    viewer.send({'type': 'battery', 'percent': 50});
    await viewer.next((m) => (m['state'] as Map)['battery'] == 50);
    expect(server.appConnected, isFalse);
    await viewer.close();
    await _until(() => server.viewerCount == 0);
    expect(lines.any((l) => l.startsWith('Viewer disconnected')), isTrue);
  });

  group('UI modes from the viewer', () {
    test('the app setting the UI mode shows up in the viewer straight away', () async {
      final app = await Peer.connect(server.boundPort, '/ws/app');
      final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
      await _until(() => server.viewerCount == 1 && server.appConnected);
      app.write(ZenithMessages.setUiMode(1));
      final state = await viewer.next((m) => (m['state'] as Map)['uiMode'] == 1);
      expect((state['state'] as Map)['uiMode'], 1);
      app.write(ZenithMessages.setDisplayStatus(0x18));
      await viewer.next((m) => (m['state'] as Map)['displayStatusBits'] == 0x18);
      app.write(ZenithMessages.layoutSetModules(1, [const ZenithModulePlacement(0x03, true, 200, 60)]));
      final layout = await viewer.next((m) => (((m['state'] as Map)['layout'] as Map)['1'] as Map?)?['3'] != null);
      expect((((layout['state'] as Map)['layout'] as Map)['1'] as Map)['3'], {'visible': true, 'x': 200, 'y': 60});
      await app.close();
      await viewer.close();
    });

    test('with the checkbox on, a right press gives the app the button event AND the new UI mode', () async {
      final app = await Peer.connect(server.boundPort, '/ws/app');
      final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
      await _until(() => server.viewerCount == 1 && server.appConnected);
      viewer.send({'type': 'config', 'remoteSwitchesMode': true});
      final configured = await viewer.next((m) => (m['state'] as Map)['remoteSwitchesMode'] == true);
      expect((configured['state'] as Map)['remoteSwitchesMode'], isTrue);
      viewer.send({'type': 'remote', 'button': 'right'});
      final parsed = (await app.frames(3)).map(ZenithMessages.parse).toList();
      expect(parsed[0], isA<ZenithButtonEvent>().having((e) => e.pressed, 'pressed', isTrue));
      expect(parsed[1], isA<ZenithUiModeInfo>().having((e) => e.mode, 'mode', 1));
      expect(parsed[2], isA<ZenithButtonEvent>().having((e) => e.pressed, 'pressed', isFalse));
      final state = await viewer.next((m) => (m['state'] as Map)['uiMode'] == 1);
      expect((state['state'] as Map)['uiMode'], 1);
      await app.close();
      await viewer.close();
    });

    test('with the checkbox off, a right press gives the app only the button events', () async {
      final app = await Peer.connect(server.boundPort, '/ws/app');
      final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
      await _until(() => server.viewerCount == 1 && server.appConnected);
      viewer.send({'type': 'config', 'remoteSwitchesMode': true});
      await viewer.next((m) => (m['state'] as Map)['remoteSwitchesMode'] == true);
      viewer.send({'type': 'config', 'remoteSwitchesMode': false});
      await viewer.next((m) => (m['state'] as Map)['remoteSwitchesMode'] == false);
      viewer.send({'type': 'remote', 'button': 'right'});
      final events = (await app.frames(2)).map(ZenithMessages.parse).toList();
      expect(events, everyElement(isA<ZenithButtonEvent>()));
      // Nothing else was pushed: asking for the UI mode still says 0.
      app.write(ZenithMessages.getDeviceInfo(ZenithProtocol.infoUiMode));
      final reply = ZenithMessages.parse((await app.frames(1)).single);
      expect(reply, isA<ZenithUiModeInfo>().having((e) => e.mode, 'mode', 0));
      await app.close();
      await viewer.close();
    });

    test('clicking a mode name in the viewer changes the unit and tells the app', () async {
      final app = await Peer.connect(server.boundPort, '/ws/app');
      final viewer = await Peer.connect(server.boundPort, '/ws/viewer');
      await _until(() => server.viewerCount == 1 && server.appConnected);
      viewer.send({'type': 'mode', 'mode': 2});
      final info = ZenithMessages.parse((await app.frames(1)).single);
      expect(info, isA<ZenithUiModeInfo>().having((e) => e.mode, 'mode', 2));
      final state = await viewer.next((m) => (m['state'] as Map)['uiMode'] == 2);
      expect((state['state'] as Map)['uiMode'], 2);
      // The same mode again, a non-number and a non-bool config are ignored.
      viewer.send({'type': 'mode', 'mode': 2});
      viewer.send({'type': 'mode', 'mode': 'x'});
      viewer.send({'type': 'config', 'remoteSwitchesMode': 'yes'});
      viewer.send({'type': 'mode', 'mode': 0});
      final next = ZenithMessages.parse((await app.frames(1)).single);
      expect(next, isA<ZenithUiModeInfo>().having((e) => e.mode, 'mode', 0), reason: 'only the real change was sent');
      await app.close();
      await viewer.close();
    });
  });
}

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
