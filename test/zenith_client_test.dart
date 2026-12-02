import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

const device = '50:C0:F0:12:34:56';

class Harness {
  final FakeAsync async;
  final FakeZenithTransport t = FakeZenithTransport();
  final states = <ZenithConnectionState>[];
  final logs = <String>[];
  final DateTime start = DateTime.utc(2026, 12, 2, 10);
  late final ZenithClient client;

  Harness(this.async, {ZenithClientOptions options = const ZenithClientOptions(rateMargin: Duration.zero)}) {
    client = ZenithClient(
      transport: t,
      options: options,
      onLog: (event, data) => logs.add(event),
      now: () => start.add(async.elapsed),
    );
    client.connection.listen(states.add);
  }

  void settle([Duration d = Duration.zero]) {
    async.elapse(d);
    async.flushMicrotasks();
  }

  /// Connect and run to the first outcome.
  ZenithConnectionState connect([String id = device]) {
    ZenithConnectionState? out;
    client.connect(id).then((s) => out = s);
    settle();
    return out ?? client.state;
  }

  List<ZenithConnectionPhase> get phases => states.map((s) => s.phase).toList();
}

Uint8List bytes(List<int> b) => Uint8List.fromList(b);

void main() {
  group('connecting', () {
    test('happy path: connecting, handshaking, ready, with device info and a time sync', () {
      fakeAsync((async) {
        final h = Harness(async);
        final outcome = h.connect();
        expect(outcome.phase, ZenithConnectionPhase.ready);
        expect(h.phases, [
          ZenithConnectionPhase.connecting,
          ZenithConnectionPhase.handshaking,
          ZenithConnectionPhase.ready,
        ]);
        expect(outcome.protocolVersion, 4);
        expect(h.client.protocolVersion, 4);
        expect(h.client.rememberedVersions, {device: 4});

        final first = h.t.sentFrames.first;
        expect(first.version, 4);
        expect(first.command, ZenithProtocol.cmdGetDeviceInfo);
        expect(first.data, [ZenithProtocol.infoAll]);

        final info = h.client.info;
        expect(info.version!.versionString, '0.1.38');
        expect(info.battery!.percent, 80);
        expect(info.battery!.charging, isFalse);
        expect(info.brightness!.percent, 50);
        expect(info.volume!.percent, 40);
        expect(info.serial!.serial, 'ZT123456789012');
        expect(info.uiMode!.mode, 0);
        expect(info.activation!.activated, isTrue);
        expect(info.unitSystem!.imperial, isFalse);

        final time = h.t.sentWith(ZenithProtocol.cmdSetDeviceInfo).single;
        expect(time.data[0], ZenithProtocol.setTime);
        final seconds = ByteData.sublistView(time.data, 1).getInt64(0);
        expect(seconds, h.start.millisecondsSinceEpoch ~/ 1000);
      });
    });

    test('requests the larger MTU and tolerates a platform that refuses', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.mtuThrows = true;
        expect(h.connect().phase, ZenithConnectionPhase.ready);
        expect(h.logs, contains('mtu'));
      });
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(requestMtu: null));
        h.t.mtuResult = 185;
        expect(h.connect().phase, ZenithConnectionPhase.ready);
        expect(h.logs, isNot(contains('mtu')));
      });
    });

    test('time sync can be turned off or sent in milliseconds', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(syncTimeOnConnect: false));
        h.connect();
        expect(h.t.sentWith(ZenithProtocol.cmdSetDeviceInfo), isEmpty);
      });
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(timeUnit: ZenithTimeUnit.milliseconds));
        h.connect();
        final time = h.t.sentWith(ZenithProtocol.cmdSetDeviceInfo).single;
        expect(ByteData.sublistView(time.data, 1).getInt64(0), h.start.millisecondsSinceEpoch);
      });
    });

    test('falls back to version 3 when the glasses ignore version 4, and remembers it', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t
          ..respondToVersions = {3}
          ..replyVersion = 3;
        final outcome = h.connect(); // runs the 3 s handshake wait for version 4
        expect(outcome.phase, ZenithConnectionPhase.handshaking);
        h.settle(const Duration(seconds: 3));
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
        expect(h.client.protocolVersion, 3);
        expect(h.t.sentFrames.take(2).map((f) => f.version), [4, 3]);
        expect(h.client.rememberedVersions[device], 3);

        // Frames queued afterwards use version 3 too.
        h.client.setProgress(10);
        h.settle();
        expect(h.t.sentWith(ZenithProtocol.cmdActivityData).last.version, 3);

        // A second connect to the same device tries the remembered version first.
        h.client.disconnect();
        h.settle();
        h.t.clearWrites();
        h.connect();
        expect(h.t.sentFrames.first.version, 3);
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
      });
    });

    test('a reply in an unsupported version gives versionMismatch and only get-device-info is sent', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.replyVersion = 9;
        final outcome = h.connect();
        expect(outcome.phase, ZenithConnectionPhase.versionMismatch);
        expect(outcome.reason, contains('firmware'));
        expect(h.client.rememberedVersions, isEmpty);
        h.t.clearWrites();
        expect(h.client.send(ZenithMessages.setBrightness(50)), isFalse);
        h.client.setFields([const ZenithField('A', 'b', 'c')]);
        expect(h.client.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoVersion)), isTrue);
        h.settle();
        expect(h.t.sentFrames.map((f) => f.command), [ZenithProtocol.cmdGetDeviceInfo]);
        expect(h.logs, contains('dropped'));
      });
    });

    test('no reply at all fails and reports the versions tried', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.scriptedDevice = false;
        ZenithConnectionState? out;
        h.client.connect(device).then((s) => out = s);
        h.settle(const Duration(seconds: 7));
        expect(out!.phase, ZenithConnectionPhase.failed);
        expect(out!.reason, contains('No reply'));
        expect(out!.reason, contains('4, 3'));
        expect(h.t.links.single.cancelledByClient, isTrue);
      });
    });

    test('a connect failure reports failed and does not retry by default', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.connectBehaviour = FakeConnectBehaviour.fail;
        final out = h.connect();
        expect(out.phase, ZenithConnectionPhase.failed);
        expect(out.reason, contains('Link error'));
        h.settle(const Duration(minutes: 5));
        expect(h.t.connectCalls.length, 1);
      });
    });

    test('a connect that never completes times out', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.connectBehaviour = FakeConnectBehaviour.hang;
        ZenithConnectionState? out;
        h.client.connect(device).then((s) => out = s);
        h.settle(const Duration(seconds: 12));
        expect(out!.phase, ZenithConnectionPhase.failed);
        expect(out!.reason, 'Connect timed out');
      });
    });

    test('a missing service fails with a setup error', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.discoverError = const ZenithTransportException('no service');
        final out = h.connect();
        expect(out.phase, ZenithConnectionPhase.failed);
        expect(out.reason, contains('Setup failed'));
      });
    });

    test('repeated failures raise the likely-another-controller hint, and a good connect clears it', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.connectBehaviour = FakeConnectBehaviour.fail;
        expect(h.connect().likelyAnotherController, isFalse);
        expect(h.connect().likelyAnotherController, isFalse);
        final third = h.connect();
        expect(third.likelyAnotherController, isTrue);
        h.t.connectBehaviour = FakeConnectBehaviour.succeed;
        final ok = h.connect();
        expect(ok.phase, ZenithConnectionPhase.ready);
        expect(ok.likelyAnotherController, isFalse);
        h.settle(const Duration(seconds: 4)); // stable: counters reset
        h.t.links.last.drop();
        h.settle();
        expect(h.client.state.likelyAnotherController, isFalse);
      });
    });

    test('retryFailedConnect keeps trying after a failed attempt', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(retryFailedConnect: true));
        h.t.failNextConnects = 2;
        h.connect();
        expect(h.client.state.phase, ZenithConnectionPhase.failed);
        h.settle(const Duration(seconds: 1)); // first delay 1 s: second attempt fails
        h.settle(const Duration(seconds: 2)); // second delay 2 s: third attempt succeeds
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
        expect(h.t.connectCalls.length, 3);
      });
    });

    test('connect while already ready on the same device does nothing new', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        ZenithConnectionState? again;
        h.client.connect(device).then((s) => again = s);
        h.settle();
        expect(again!.phase, ZenithConnectionPhase.ready);
        expect(h.t.connectCalls.length, 1);
      });
    });

    test('connecting to another device tears the first down', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        final first = h.t.links.single;
        final out = h.connect('AA:BB:CC:DD:EE:FF');
        expect(first.cancelledByClient, isTrue);
        expect(out.phase, ZenithConnectionPhase.ready);
        expect(out.deviceId, 'AA:BB:CC:DD:EE:FF');
        expect(h.t.connectCalls, [device, 'AA:BB:CC:DD:EE:FF']);
      });
    });

    test('connect while an attempt is still in progress completes the old request as disconnected', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.discoverGate = Completer<void>();
        ZenithConnectionState? first;
        h.client.connect(device).then((s) => first = s);
        h.settle();
        expect(first, isNull);
        final gate = h.t.discoverGate!;
        h.t.discoverGate = null;
        final second = h.connect();
        expect(first!.phase, ZenithConnectionPhase.disconnected);
        expect(second.phase, ZenithConnectionPhase.ready);
        gate.complete(); // the stale first attempt wakes up late
        h.settle();
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
        expect(h.t.links.first.cancelledByClient, isTrue);
      });
    });

    test('a connect after dispose throws', () async {
      final client = ZenithClient(transport: FakeZenithTransport());
      await client.dispose();
      expect(() => client.connect(device), throwsStateError);
      await client.dispose(); // second dispose is harmless
    });
  });

  group('dropping and reconnecting', () {
    test('a link that drops after a long run reconnects after the first delay', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        h.settle(const Duration(seconds: 10));
        h.t.links.last.drop();
        h.settle();
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.client.state.reason, 'Link disconnected');
        expect(h.client.state.likelyAnotherController, isFalse);
        expect(h.client.info, ZenithDeviceInfo.empty, reason: 'device info is cleared when the link goes');
        h.settle(const Duration(seconds: 1));
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
        expect(h.t.connectCalls.length, 2);
        expect(h.logs, contains('reconnect'));
      });
    });

    test('a link error mid-session is treated as a drop', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        h.settle(const Duration(seconds: 10));
        h.t.links.last.fail('boom');
        h.settle();
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.client.state.reason, contains('Link error'));
      });
    });

    test('reconnect delays back off while reconnects keep failing', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        h.settle(const Duration(seconds: 10));
        h.t.failNextConnects = 3;
        h.t.links.last.drop();
        h.settle();
        expect(h.t.connectCalls.length, 1);
        h.settle(const Duration(seconds: 1)); // attempt 2 (fails)
        expect(h.t.connectCalls.length, 2);
        h.settle(const Duration(seconds: 1));
        expect(h.t.connectCalls.length, 2, reason: 'next delay is 2 s, not 1 s');
        h.settle(const Duration(seconds: 1)); // attempt 3 (fails)
        expect(h.t.connectCalls.length, 3);
        h.settle(const Duration(seconds: 3));
        expect(h.t.connectCalls.length, 3, reason: 'next delay is 4 s');
        h.settle(const Duration(seconds: 1)); // attempt 4 (fails)
        expect(h.t.connectCalls.length, 4);
        h.settle(const Duration(seconds: 8)); // attempt 5 succeeds
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
      });
    });

    test('quick drops count as failures and raise the hint after three', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        // Reconnect delays are 1 s, 2 s, 4 s: reconnect at exactly the delay so each link lives under 3 s.
        const delays = [Duration(seconds: 1), Duration(seconds: 2)];
        for (var i = 0; i < 3; i++) {
          h.settle(const Duration(milliseconds: 500));
          h.t.links.last.drop(); // within 3 s of ready
          h.settle();
          if (i < 2) {
            expect(h.client.state.likelyAnotherController, isFalse, reason: 'drop ${i + 1}');
            h.settle(delays[i]); // reconnect and be ready again
            expect(h.client.state.phase, ZenithConnectionPhase.ready);
          }
        }
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.client.state.likelyAnotherController, isTrue);
      });
    });

    test('autoReconnect off leaves the link down', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(autoReconnect: false));
        h.connect();
        h.settle(const Duration(seconds: 10));
        h.t.links.last.drop();
        h.settle(const Duration(minutes: 5));
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.t.connectCalls.length, 1);
      });
    });

    test('an empty delay list reconnects immediately', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(reconnectDelays: []));
        h.connect();
        h.settle(const Duration(seconds: 10));
        h.t.links.last.drop();
        h.settle();
        expect(h.client.state.phase, ZenithConnectionPhase.ready);
      });
    });
  });

  group('disconnect', () {
    test('clears state synchronously, cancels the link, and ignores later events', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        final link = h.t.links.single;
        final done = h.client.disconnect();
        // Before anything is awaited:
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.client.info, ZenithDeviceInfo.empty);
        expect(h.client.pendingCount, 0);
        h.settle();
        done.then((_) {});
        expect(link.cancelledByClient, isTrue);
        expect(h.t.disconnectCalls, [device]);

        // A late device event cannot revive the old session.
        link.notify(ZenithFrame.encode(command: 0, data: bytes([0x02, 50, 0])));
        link.emit(ZenithLinkState.connected);
        h.settle(const Duration(minutes: 5));
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.client.info.battery, isNull);
        expect(h.t.connectCalls.length, 1, reason: 'no reconnect after a user disconnect');
      });
    });

    test('a late handshake step from a disconnected session does not touch the new state', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.t.discoverGate = Completer<void>();
        h.client.connect(device);
        h.settle();
        h.client.disconnect();
        h.settle();
        final writesBefore = h.t.writes.length;
        h.t.discoverGate!.complete();
        h.settle(const Duration(seconds: 30));
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
        expect(h.t.writes.length, writesBefore);
      });
    });

    test('disconnect with nothing connected is harmless', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.client.disconnect();
        h.settle();
        expect(h.client.state.phase, ZenithConnectionPhase.disconnected);
      });
    });

    test('a failing platform disconnect is swallowed', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        // FakeZenithTransport.disconnect never throws; use a throwing subclass via a wrapper client.
        final throwing = _ThrowingDisconnect();
        final c = ZenithClient(transport: throwing, now: () => h.start.add(async.elapsed));
        c.connect(device);
        h.settle();
        Object? error;
        c.disconnect().catchError((Object e) => error = e);
        h.settle();
        expect(error, isNull);
      });
    });
  });

  group('receiving', () {
    test('reassembles frames split into one-byte chunks and publishes typed streams', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        final batteries = <int>[];
        final buttons = <ZenithButtonEvent>[];
        final unknown = <ZenithIncoming>[];
        final raw = <ZenithFrame>[];
        h.client.battery.listen((b) => batteries.add(b.percent));
        h.client.buttons.listen(buttons.add);
        h.client.incoming.listen((i) {
          if (i is ZenithUnknownFrame) unknown.add(i);
        });
        h.client.frames.listen(raw.add);

        final link = h.t.links.last;
        link.notify(ZenithFrame.encode(command: 0, data: bytes([0x02, 55, 1])), chunkSize: 1);
        link.notify(ZenithFrame.encode(command: 6, data: bytes([0x01, 0x03])), chunkSize: 7);
        link.notify(ZenithFrame.encode(command: 6, data: bytes([0x01, 0x04])));
        link.notify(ZenithFrame.encode(command: 0x7E, data: bytes([1, 2, 3])));
        h.settle();
        expect(batteries, [55]);
        expect(h.client.info.battery!.charging, isTrue);
        expect(buttons.map((b) => (b.button, b.pressed)), [(ZenithRemoteButton.right, true), (ZenithRemoteButton.right, false)]);
        expect(unknown.length, 1);
        expect(raw.length, 4);
      });
    });

    test('publishes each kind of info and an info-change stream', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(syncTimeOnConnect: false));
        final changes = <ZenithDeviceInfo>[];
        h.client.infoChanges.listen(changes.add);
        h.connect();
        final got = <String>[];
        h.client.version.listen((_) => got.add('version'));
        h.client.brightness.listen((_) => got.add('brightness'));
        h.client.volume.listen((_) => got.add('volume'));
        h.client.serial.listen((_) => got.add('serial'));
        h.client.activation.listen((_) => got.add('activation'));
        h.client.unitSystem.listen((_) => got.add('unit'));
        h.client.uiMode.listen((_) => got.add('uiMode'));
        h.client.displayStatus.listen((_) => got.add('display'));

        h.t.sentFrames.clear();
        final link = h.t.links.last;
        for (final data in [
          [0x01, 0, 1, 2, 25, 3, 28],
          [0x03, 70],
          [0x04, 30],
          [0x05, 65, 66],
          [0x06, 0x1F],
          [0x07, 2],
          [0x08, 0, 30],
          [0x09, 0],
          [0x0A, 1, 0, 0, 0, 7],
          [0x0B, 1],
        ]) {
          link.notify(ZenithFrame.encode(command: 0, data: bytes(data)));
        }
        h.settle();
        expect(got, containsAll(['version', 'brightness', 'volume', 'serial', 'activation', 'unit', 'uiMode', 'display']));
        final i = h.client.info;
        expect(i.sleepTimeout!.seconds, 30);
        expect(i.accessoryBinding!.groupId, 7);
        expect(i.displayStatus!.leftGauge, isTrue);
        expect(i.unitSystem!.imperial, isTrue);
        expect(i.activation!.activated, isFalse);
        expect(changes, isNotEmpty);
      });
    });

    test('a corrupt frame is logged and the next good frame still gets through', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        final bad = ZenithFrame.encode(command: 0, data: bytes([0x03, 20]));
        bad[bad.length - 1] ^= 0xFF; // break the data so the CRC fails
        final link = h.t.links.last;
        link.notify(bad);
        link.notify(ZenithFrame.encode(command: 0, data: bytes([0x03, 66])));
        h.settle();
        expect(h.logs, contains('crcError'));
        expect(h.client.info.brightness!.percent, 66);
      });
    });

    test('logs raw rx and tx hex', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        expect(h.logs, containsAll(['connect', 'link', 'handshake', 'tx', 'rx', 'frame', 'info', 'ready']));
      });
    });
  });

  group('battery poll', () {
    test('asks for the battery every 60 s while ready and stops after disconnect', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.connect();
        h.t.clearWrites();
        h.settle(const Duration(seconds: 60));
        final polls = h.t.sentWith(ZenithProtocol.cmdGetDeviceInfo);
        expect(polls.single.data, [ZenithProtocol.infoBattery]);
        h.client.disconnect();
        h.settle();
        h.t.clearWrites();
        h.settle(const Duration(minutes: 5));
        expect(h.t.sentFrames, isEmpty);
      });
    });

    test('pollBattery off sends nothing', () {
      fakeAsync((async) {
        final h = Harness(async, options: const ZenithClientOptions(pollBattery: false));
        h.connect();
        h.t.clearWrites();
        h.settle(const Duration(minutes: 5));
        expect(h.t.sentFrames, isEmpty);
      });
    });
  });

  group('sending', () {
    ZenithClient ready(Harness h) {
      h.connect();
      h.t.clearWrites();
      return h.client;
    }

    test('nothing is sent before the link is ready', () {
      fakeAsync((async) {
        final h = Harness(async);
        h.client.setProgress(5);
        h.client.setFields([const ZenithField('a', 'b', 'c')]);
        h.settle();
        expect(h.t.writes, isEmpty);
        expect(h.client.send(ZenithMessages.setBrightness(5)), isFalse);
        expect(h.logs.where((e) => e == 'dropped').length, greaterThanOrEqualTo(3));
      });
    });

    test('setFields is coalesced and held to the 1 s floor', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setFields([const ZenithField('SPD', 'km/h', '30')]);
        h.settle();
        c.setFields([const ZenithField('SPD', 'km/h', '31')]);
        c.setFields([const ZenithField('SPD', 'km/h', '32')]);
        h.settle(const Duration(milliseconds: 500));
        final frames = h.t.sentWith(ZenithProtocol.cmdActivityData);
        expect(frames.length, 1);
        h.settle(const Duration(milliseconds: 500));
        final after = h.t.sentWith(ZenithProtocol.cmdActivityData);
        expect(after.length, 2);
        expect(String.fromCharCodes(after.last.data), contains('32'));
        expect(String.fromCharCodes(after.last.data), isNot(contains('31')));
      });
    });

    test('showNotification sends command 0x05 with both strings, ahead of normal traffic', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setProgress(10); // already in flight when the notification is queued
        c.setActivityTime(ZenithProtocol.activityStarted, 5);
        c.showNotification('Engyne', 'Off route');
        h.settle();
        final n = h.t.sentWith(ZenithProtocol.cmdNotification).single;
        expect(n.data, [0, 6, ...'Engyne'.codeUnits, 0, 9, ...'Off route'.codeUnits]);
        final order = h.t.writes.map((w) => w.isEmpty ? 0 : w[3]).toList();
        expect(order.indexOf(ZenithProtocol.cmdNotification), lessThan(order.lastIndexOf(ZenithProtocol.cmdActivityData)));
      });
    });

    test('showNotification is held to one per second by default and a newer one replaces a waiting one', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.showNotification('Engyne', 'first');
        h.settle();
        c.showNotification('Engyne', 'second');
        c.showNotification('Engyne', 'third');
        h.settle(const Duration(milliseconds: 900));
        expect(h.t.sentWith(ZenithProtocol.cmdNotification).length, 1);
        h.settle(const Duration(milliseconds: 150));
        final sent = h.t.sentWith(ZenithProtocol.cmdNotification);
        expect(sent.length, 2);
        expect(String.fromCharCodes(sent.last.data), contains('third'));
        expect(String.fromCharCodes(sent.last.data), isNot(contains('second')));
      });
    });

    test('showNotification honours its own minInterval', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.showNotification('Engyne', 'a', minInterval: const Duration(milliseconds: 200));
        h.settle();
        c.showNotification('Engyne', 'b', minInterval: const Duration(milliseconds: 200));
        h.settle(const Duration(milliseconds: 250));
        expect(h.t.sentWith(ZenithProtocol.cmdNotification).length, 2);
      });
    });

    test('field values use the 500 ms floor', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setFieldValues(['1']);
        h.settle();
        c.setFieldValues(['2']);
        h.settle(const Duration(milliseconds: 400));
        expect(h.t.sentWith(ZenithProtocol.cmdActivityData).length, 1);
        h.settle(const Duration(milliseconds: 100));
        expect(h.t.sentWith(ZenithProtocol.cmdActivityData).length, 2);
      });
    });

    test('activity, progress, popup, brightness, volume, mode, display and time frames', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setProgress(42);
        c.setActivityTime(ZenithProtocol.activityStarted, 90);
        c.showPopup('50 km');
        c.setBrightness(60);
        c.setVolume(20);
        c.setUiMode(2);
        c.setDisplayStatus(ZenithProtocol.displayMusic | ZenithProtocol.displayLeftGauge);
        c.syncTime();
        c.showReminder(name: 'GAP', value: '+12', status: 1);
        h.settle();
        final activity = h.t.sentWith(ZenithProtocol.cmdActivityData).map((f) => f.data[0]).toList();
        expect(activity, [
          ZenithProtocol.activityProgress, // already in flight when the others were queued
          ZenithProtocol.activityGoalPopup, // then high priority jumps ahead of the earlier-queued time
          ZenithProtocol.activityTime,
        ]);
        final setInfo = h.t.sentWith(ZenithProtocol.cmdSetDeviceInfo).map((f) => f.data[0]).toList();
        expect(
          setInfo,
          containsAll([
            ZenithProtocol.setBrightness,
            ZenithProtocol.setVolume,
            ZenithProtocol.setUiMode,
            ZenithProtocol.setDisplayStatus,
            ZenithProtocol.setTime,
          ]),
        );
        expect(h.t.sentWith(ZenithProtocol.cmdAiData).single.data[0], ZenithProtocol.aiReminderButton);
      });
    });

    test('sendRoute sends start then route and drops a stale passed update', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setProgress(1); // goes straight out, so the next two are still waiting
        c.setPassed(3, 10, 10);
        c.sendRoute([const ZenithPoint(1, 1), const ZenithPoint(50, 40), const ZenithPoint(120, 70)]);
        h.settle();
        final nav = h.t.sentWith(ZenithProtocol.cmdNavigation).map((f) => f.data[0]).toList();
        expect(nav, [ZenithProtocol.navStartEnd, ZenithProtocol.navFullRoute]);
        c.setPassed(2, 50, 40);
        h.settle();
        expect(h.t.sentWith(ZenithProtocol.cmdNavigation).last.data[0], ZenithProtocol.navPassedRoute);
      });
    });

    test('turn prompts and nav text, and endNavigation cancels pending nav updates', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.showTurn(ZenithNavIcon.continueLeft, 'Turn left in 200 m');
        c.setNavPositionText('km 12');
        c.setNavRouteText('Loop');
        h.settle();
        expect(h.t.sentWith(ZenithProtocol.cmdNavigation).map((f) => f.data[0]), [
          ZenithProtocol.navInfo,
          ZenithProtocol.navPositionText,
          ZenithProtocol.navRouteText,
        ]);
        h.t.clearWrites();
        // Block the next write so everything queued after it is still waiting when navigation ends.
        h.t.writeGate = Completer<void>();
        c.setProgress(1);
        c.sendRoute([const ZenithPoint(1, 1)]);
        c.setPassed(1, 1, 1);
        c.showTurn(ZenithNavIcon.arriveLeft, 'Arrive');
        c.endNavigation();
        h.t.writeGate!.complete();
        h.settle();
        final nav = h.t.sentWith(ZenithProtocol.cmdNavigation);
        expect(nav.length, 1);
        expect(nav.single.data, [ZenithProtocol.navStartEnd, 0, 0]);
      });
    });

    test('layout, info request and virtual button', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setLayout(0, [const ZenithModulePlacement(1, true, 10, 20)]);
        c.getLayoutModule(0, ZenithModules.track.id);
        c.resetLayout(1, ZenithModules.all);
        c.requestInfo();
        c.pressButton(ZenithProtocol.appButtonRight);
        h.settle();
        expect(h.t.sentWith(ZenithProtocol.cmdLayout).map((f) => f.data[0]), [
          ZenithProtocol.layoutSet,
          ZenithProtocol.layoutGet,
          ZenithProtocol.layoutReset,
        ]);
        expect(h.t.sentWith(ZenithProtocol.cmdGetDeviceInfo).single.data, [ZenithProtocol.infoAll]);
        expect(h.t.sentWith(ZenithProtocol.cmdVirtualButton).single.data, [
          ZenithProtocol.buttonFromApp,
          ZenithProtocol.appButtonRight,
        ]);
      });
    });

    test('sendRaw can override the protocol version for one frame', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        expect(c.sendRaw(0x02, [0x04, 33], version: 3), isTrue);
        expect(c.sendRaw(0x02, [0x04, 34]), isTrue);
        h.settle();
        final frames = h.t.sentWith(0x02);
        expect(frames.map((f) => f.version), [3, 4]);
      });
    });

    test('a write failure is logged and sending carries on', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        h.t.writeError = StateError('gatt busy');
        c.setProgress(1);
        h.settle();
        expect(h.logs, contains('writeError'));
        h.t.writeError = null;
        c.setProgress(2);
        h.settle();
        expect(h.t.sentWith(ZenithProtocol.cmdActivityData).length, 1);
      });
    });

    test('disconnecting drops queued messages', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        c.setFields([const ZenithField('a', 'b', 'c')]);
        h.settle();
        c.setFields([const ZenithField('a', 'b', 'd')]);
        expect(c.pendingCount, 1);
        c.disconnect();
        h.settle(const Duration(seconds: 5));
        expect(c.pendingCount, 0);
        expect(h.t.sentWith(ZenithProtocol.cmdActivityData).length, 1);
      });
    });

    test('flush completes once the outbox is empty', () {
      fakeAsync((async) {
        final h = Harness(async);
        final c = ready(h);
        var done = false;
        c.setProgress(7);
        c.flush().then((_) => done = true);
        h.settle();
        expect(done, isTrue);
      });
    });
  });

  group('dispose', () {
    test('closes the streams and can release the transport', () async {
      final t = FakeZenithTransport();
      final client = ZenithClient(transport: t);
      final done = Completer<void>();
      client.connection.listen((_) {}, onDone: done.complete);
      await client.dispose(disposeTransport: true);
      await done.future;
    });
  });
}

class _ThrowingDisconnect extends FakeZenithTransport {
  @override
  Future<void> disconnect(String deviceId) async => throw StateError('platform said no');
}
