import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';
import 'package:zenith_sdk/zenith_sdk_core.dart';

Future<void> _until(bool Function() condition, {Duration timeout = const Duration(seconds: 5)}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late ZenithSimulatorServer server;
  late ZenithSimulatorTransport transport;

  setUp(() async {
    server = ZenithSimulatorServer(viewerHtml: '<html></html>', port: 0, address: InternetAddress.loopbackIPv4);
    await server.start();
    transport = ZenithSimulatorTransport(uri: ZenithSimulatorTransport.uriFor(port: server.boundPort));
  });

  tearDown(() async {
    await transport.dispose();
    await server.stop();
  });

  test('uriFor builds the app endpoint, with the emulator host if asked', () {
    expect(ZenithSimulatorTransport.uriFor().toString(), 'ws://localhost:8788/ws/app');
    expect(ZenithSimulatorTransport.uriFor(host: '10.0.2.2', port: 9000).toString(), 'ws://10.0.2.2:9000/ws/app');
  });

  test('scan reports the one virtual unit, like the real advert: not on the 128-bit UUID filter', () async {
    final first = await transport.scan(ZenithScanStrategy.nameOrUuid16).first;
    expect(first.id, ZenithSimulatorTransport.virtualDeviceId);
    expect(first.name, 'C01 (virtual)');
    final all = await transport.scan(ZenithScanStrategy.serviceUuid, matchOnly: false).first;
    expect(all.id, first.id);
    final filtered = transport.scan(ZenithScanStrategy.serviceUuid).timeout(const Duration(milliseconds: 200));
    await expectLater(filtered.first, throwsA(isA<TimeoutException>()));
  });

  test('a ZenithClient against the simulator reaches ready and shows its data on the unit', () async {
    final client = ZenithClient(transport: transport, options: const ZenithClientOptions(pollBattery: false));
    final state = await client.connect(ZenithSimulatorTransport.virtualDeviceId).timeout(const Duration(seconds: 8));
    expect(state.phase, ZenithConnectionPhase.ready);
    expect(client.info.version?.versionString, '0.1.38');
    client.setFields([const ZenithField('GAP', 's', '+9')]);
    await client.flush();
    await _until(() => server.device.state.switchFields.isNotEmpty);
    expect(server.device.state.switchFields.single.value, '+9');
    // The server's time sync landed too.
    await _until(() => server.device.state.syncedUnixTime != null);

    await client.dispose();
  });

  test('connect fails with a helpful message when the simulator is not running', () async {
    await server.stop();
    final lonely = ZenithSimulatorTransport(uri: ZenithSimulatorTransport.uriFor(port: 1));
    final states = <ZenithLinkState>[];
    final error = Completer<Object>();
    lonely.connect(lonely.deviceId, timeout: const Duration(seconds: 2)).listen(states.add, onError: error.complete);
    final e = await error.future.timeout(const Duration(seconds: 5));
    expect(e, isA<ZenithTransportException>());
    expect(e.toString(), contains('dart run tool/zenith_simulator/server.dart'));
    expect(states, [ZenithLinkState.connecting]);
    await lonely.dispose();
  });

  test('connect to an unknown device id fails, and nothing works without a connection', () async {
    final error = Completer<Object>();
    transport.connect('some-other-glasses').listen(null, onError: error.complete);
    expect(await error.future, isA<ZenithTransportException>());
    expect(() => transport.notifications(transport.deviceId), throwsA(isA<ZenithTransportException>()));
    await expectLater(transport.write(transport.deviceId, Uint8List(1)), throwsA(isA<ZenithTransportException>()));
    await expectLater(transport.discoverServices(transport.deviceId), throwsA(isA<ZenithTransportException>()));
    expect(await transport.requestMtu(transport.deviceId, 500), 247);
  });

  test('a dropped link (viewer drop, server stop, or disconnect) ends the link stream', () async {
    final states = <ZenithLinkState>[];
    final done = Completer<void>();
    transport.connect(transport.deviceId).listen(states.add, onDone: done.complete);
    await _until(() => states.contains(ZenithLinkState.connected));
    await transport.discoverServices(transport.deviceId);
    final notified = <Uint8List>[];
    transport.notifications(transport.deviceId).listen(notified.add);
    await transport.write(transport.deviceId, ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery).toFrame());
    await _until(() => notified.isNotEmpty);

    await server.stop();
    await done.future.timeout(const Duration(seconds: 5));
    expect(states.last, ZenithLinkState.disconnected);
  });

  test('disconnect() closes the link and cancelling the subscription disconnects too', () async {
    final states = <ZenithLinkState>[];
    final sub = transport.connect(transport.deviceId).listen(states.add);
    await _until(() => states.contains(ZenithLinkState.connected));
    await transport.disconnect(transport.deviceId);
    await _until(() => states.contains(ZenithLinkState.disconnected));
    await _until(() => !server.appConnected);
    await sub.cancel();

    final again = transport.connect(transport.deviceId).listen((_) {});
    await _until(() => server.appConnected);
    await again.cancel();
    await _until(() => !server.appConnected);
  });

  test('a second connect() replaces the first link', () async {
    final first = <ZenithLinkState>[];
    transport.connect(transport.deviceId).listen(first.add);
    await _until(() => first.contains(ZenithLinkState.connected));
    final second = <ZenithLinkState>[];
    transport.connect(transport.deviceId).listen(second.add);
    await _until(() => second.contains(ZenithLinkState.connected));
    expect(server.appConnected, isTrue);
  });

  test('after dispose, connecting fails', () async {
    await transport.dispose();
    await transport.dispose(); // idempotent
    final error = Completer<Object>();
    transport.connect(transport.deviceId).listen(null, onError: error.complete);
    expect(await error.future, isA<ZenithTransportException>());
    await expectLater(
      transport.scan(ZenithScanStrategy.nameOrUuid16).first.timeout(const Duration(milliseconds: 200)),
      throwsA(isA<TimeoutException>()),
    );
  });
}
