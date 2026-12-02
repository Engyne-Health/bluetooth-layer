import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk_core.dart';

/// A valid 1 x 1 PNG, standing in for a user's override image.
final Uint8List tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

void main() {
  // `flutter test` runs from the package root, where the bundled default background lives.
  const bundled = 'tool/zenith_simulator/background.png';
  late Directory temp;
  ZenithSimulatorServer? server;
  final lines = <String>[];

  setUp(() {
    lines.clear();
    temp = Directory.systemTemp.createTempSync('zenith_bg_test');
  });

  tearDown(() async {
    await server?.stop();
    server = null;
    temp.deleteSync(recursive: true);
  });

  Future<ZenithSimulatorServer> startServer({String? background, String Function()? loader}) async {
    final s = ZenithSimulatorServer(
      viewerHtml: '<html/>',
      viewerHtmlLoader: loader,
      backgroundImagePath: background,
      port: 0,
      address: InternetAddress.loopbackIPv4,
      log: lines.add,
    );
    await s.start();
    server = s;
    return s;
  }

  Future<HttpClientResponse> get(ZenithSimulatorServer s, String path, HttpClient client) async {
    final request = await client.getUrl(Uri.parse('http://localhost:${s.boundPort}$path'));
    return request.close();
  }

  Future<Uint8List> body(HttpClientResponse r) async {
    final b = BytesBuilder();
    await for (final chunk in r) {
      b.add(chunk);
    }
    return b.takeBytes();
  }

  /// The `hasBackground` flag of the first state message a viewer receives.
  Future<bool?> viewerSeesBackground(ZenithSimulatorServer s) async {
    final socket = await WebSocket.connect('ws://localhost:${s.boundPort}/ws/viewer');
    try {
      final first = await socket.first.timeout(const Duration(seconds: 5));
      return (jsonDecode(first as String) as Map<String, Object?>)['hasBackground'] as bool?;
    } finally {
      await socket.close();
    }
  }

  File writeOverride(String name, [List<int>? bytes]) {
    final f = File('${temp.path}/$name');
    f.writeAsBytesSync(bytes ?? tinyPng);
    return f;
  }

  group('the bundled default', () {
    test('the repo ships a real PNG at tool/zenith_simulator/background.png', () {
      final bytes = File(bundled).readAsBytesSync();
      expect(bytes.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    });

    test('is chosen when there is no override, and served at /background with its content type', () async {
      final choice = ZenithSimulatorServer.chooseBackground(bundledPath: bundled);
      expect(choice.path, bundled);
      expect(choice.notes, isEmpty);

      final s = await startServer(background: choice.path);
      expect(s.hasBackground, isTrue);
      final client = HttpClient();
      try {
        final r = await get(s, '/background', client);
        expect(r.statusCode, 200);
        expect(r.headers.contentType?.mimeType, 'image/png');
        expect(r.headers.value(HttpHeaders.cacheControlHeader), 'no-cache');
        expect(await body(r), File(bundled).readAsBytesSync());
      } finally {
        client.close(force: true);
      }
      expect(lines, isEmpty);
    });

    test('the viewer is told a background exists', () async {
      final s = await startServer(background: bundled);
      expect(await viewerSeesBackground(s), isTrue);
    });
  });

  group('the override', () {
    test('a --background path wins over the bundled file and is the one served', () async {
      final file = writeOverride('mine.png');
      final choice = ZenithSimulatorServer.chooseBackground(override: file.path, bundledPath: bundled);
      expect(choice.path, file.path);
      expect(choice.notes, isEmpty);

      final s = await startServer(background: choice.path);
      final client = HttpClient();
      try {
        expect(await body(await get(s, '/background', client)), tinyPng);
      } finally {
        client.close(force: true);
      }
    });

    test('the ZENITH_SIM_BACKGROUND variable works, and the flag beats it', () {
      final fromEnv = writeOverride('env.png');
      final fromFlag = writeOverride('flag.png');
      final env = {'ZENITH_SIM_BACKGROUND': fromEnv.path};
      expect(ZenithSimulatorServer.chooseBackground(env: env, bundledPath: bundled).path, fromEnv.path);
      expect(
        ZenithSimulatorServer.chooseBackground(override: fromFlag.path, env: env, bundledPath: bundled).path,
        fromFlag.path,
      );
      // An empty flag falls through to the variable.
      expect(ZenithSimulatorServer.chooseBackground(override: '', env: env, bundledPath: bundled).path, fromEnv.path);
    });

    test('an override that does not exist falls back to the bundled file with a note', () {
      final choice = ZenithSimulatorServer.chooseBackground(override: '${temp.path}/missing.png', bundledPath: bundled);
      expect(choice.path, bundled);
      expect(choice.notes.single, contains('not found'));
      expect(choice.notes.single, contains('missing.png'));
    });

    test('jpg and webp overrides are served with their own content type', () async {
      final jpg = writeOverride('photo.JPG');
      final webp = writeOverride('photo.webp');
      for (final (file, type) in [(jpg, 'image/jpeg'), (webp, 'image/webp')]) {
        final s = await startServer(background: file.path);
        final client = HttpClient();
        try {
          final r = await get(s, '/background', client);
          expect(r.headers.contentType?.mimeType, type);
          await body(r);
        } finally {
          client.close(force: true);
        }
        await s.stop();
        server = null;
      }
    });
  });

  group('no background', () {
    test('with neither an override nor the bundled file there is none, with a note', () {
      final choice = ZenithSimulatorServer.chooseBackground(bundledPath: '${temp.path}/gone.png');
      expect(choice.path, isNull);
      expect(choice.notes.single, contains('plain dark screen'));
      expect(ZenithSimulatorServer.chooseBackground().path, isNull);
    });

    test('a server without one 404s /background and tells the viewer there is none', () async {
      final s = await startServer();
      expect(s.hasBackground, isFalse);
      final client = HttpClient();
      try {
        final r = await get(s, '/background', client);
        expect(r.statusCode, 404);
        await body(r);
      } finally {
        client.close(force: true);
      }
      expect(await viewerSeesBackground(s), isFalse);
    });

    test('a configured path that is missing is ignored with a warning', () async {
      final s = await startServer(background: '${temp.path}/nope.png');
      expect(s.hasBackground, isFalse);
      expect(lines.single, allOf(contains('Warning'), contains('not found'), contains('nope.png')));
      final client = HttpClient();
      try {
        final r = await get(s, '/background', client);
        expect(r.statusCode, 404);
        await body(r);
      } finally {
        client.close(force: true);
      }
    });

    test('a file that is not a png, jpg or webp is ignored with a warning', () async {
      final file = writeOverride('notes.txt', utf8.encode('hello'));
      final s = await startServer(background: file.path);
      expect(s.hasBackground, isFalse);
      expect(lines.single, allOf(contains('Warning'), contains('png, jpg or webp')));
    });
  });

  group('edits show on a browser refresh, no restart', () {
    Future<String> page(ZenithSimulatorServer s) async {
      final client = HttpClient();
      try {
        final r = await get(s, '/', client);
        return utf8.decode(await body(r));
      } finally {
        client.close(force: true);
      }
    }

    Future<Uint8List> background(ZenithSimulatorServer s) async {
      final client = HttpClient();
      try {
        final r = await get(s, '/background', client);
        return await body(r);
      } finally {
        client.close(force: true);
      }
    }

    /// Rewrites [file] and moves its modified time on, so the change is seen even on a coarse-grained clock.
    void rewrite(File file, List<int> bytes, int secondsLater) {
      file.writeAsBytesSync(bytes);
      file.setLastModifiedSync(DateTime.now().add(Duration(seconds: secondsLater)));
    }

    test('the served page changes after viewer.html is rewritten between two requests', () async {
      final file = File('${temp.path}/viewer.html')..writeAsStringSync('<html>one</html>');
      final s = await startServer(loader: file.readAsStringSync);
      expect(await page(s), '<html>one</html>');
      file.writeAsStringSync('<html>two</html>');
      expect(await page(s), '<html>two</html>');
    });

    test('a failing read serves the last good page, then recovers when the file is back', () async {
      final file = File('${temp.path}/viewer.html')..writeAsStringSync('<html>good</html>');
      final s = await startServer(loader: file.readAsStringSync);
      expect(await page(s), '<html>good</html>');
      file.deleteSync();
      expect(await page(s), '<html>good</html>', reason: 'the read throws, so the last good copy is served');
      file.writeAsStringSync('<html>back</html>');
      expect(await page(s), '<html>back</html>');
    });

    test('if the first read fails there is still the starting copy to serve', () async {
      final s = await startServer(loader: () => throw const FileSystemException('gone'));
      expect(await page(s), '<html/>');
    });

    test('the background changes after the image file is rewritten', () async {
      final file = writeOverride('bg.png');
      final s = await startServer(background: file.path);
      expect(await background(s), tinyPng);
      final other = Uint8List.fromList([...tinyPng, 0, 0, 0]);
      rewrite(file, other, 5);
      expect(await background(s), other);
      rewrite(file, tinyPng, 10);
      expect(await background(s), tinyPng);
    });

    test('an unchanged background is cached, not re-read, and still sent with no-cache', () async {
      final file = writeOverride('bg.png');
      final s = await startServer(background: file.path);
      final client = HttpClient();
      try {
        for (var i = 0; i < 2; i++) {
          final r = await get(s, '/background', client);
          expect(r.headers.value(HttpHeaders.cacheControlHeader), 'no-cache');
          expect(await body(r), tinyPng);
        }
      } finally {
        client.close(force: true);
      }
    });

    test('a background that vanishes keeps serving the last good copy', () async {
      final file = writeOverride('bg.png');
      final s = await startServer(background: file.path);
      expect(await background(s), tinyPng);
      file.deleteSync();
      expect(s.hasBackground, isTrue);
      expect(await background(s), tinyPng);
    });

    test('a background that appears after the server started is picked up', () async {
      final path = '${temp.path}/later.png';
      final s = await startServer(background: path);
      expect(s.hasBackground, isFalse);
      expect(lines.single, contains('not found'));
      File(path).writeAsBytesSync(tinyPng);
      expect(s.hasBackground, isTrue);
      expect(await background(s), tinyPng);
      expect(await viewerSeesBackground(s), isTrue);
    });

    test('the plain viewerHtml constructor still serves a fixed page', () async {
      final s = await startServer();
      expect(await page(s), '<html/>');
    });
  });

  test('backgroundContentType maps extensions case-insensitively and rejects the rest', () {
    expect(ZenithSimulatorServer.backgroundContentType('a.png'), 'image/png');
    expect(ZenithSimulatorServer.backgroundContentType('a.PNG'), 'image/png');
    expect(ZenithSimulatorServer.backgroundContentType('a.jpg'), 'image/jpeg');
    expect(ZenithSimulatorServer.backgroundContentType('a.jpeg'), 'image/jpeg');
    expect(ZenithSimulatorServer.backgroundContentType('a.webp'), 'image/webp');
    expect(ZenithSimulatorServer.backgroundContentType('a.gif'), isNull);
    expect(ZenithSimulatorServer.backgroundContentType('noextension'), isNull);
  });
}
