import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

/// A virtual unit with a link open and every notify chunk recorded.
class Rig {
  final FakeAsync async;
  final DateTime start = DateTime.utc(2026, 12, 2, 10);
  late final ZenithVirtualGlasses glasses;
  final List<Uint8List> chunks = [];
  final List<ZenithLinkState> linkStates = [];
  StreamSubscription<ZenithLinkState>? linkSub;

  Rig(this.async, {Duration? replyDelay}) {
    glasses = ZenithVirtualGlasses(replyDelay: replyDelay, now: () => start.add(async.elapsed));
  }

  String get id => glasses.deviceId;
  ZenithVirtualState get s => glasses.state.value;

  void link() {
    linkSub = glasses.connect(id).listen(linkStates.add);
    glasses.notifications(id).listen(chunks.add);
    async.flushMicrotasks();
  }

  void send(ZenithOutgoing message, {int version = 4}) => write(message.toFrame(version: version));

  void raw(int command, List<int> data, {int version = 4}) =>
      write(ZenithFrame.encode(command: command, data: Uint8List.fromList(data), version: version));

  void write(Uint8List bytes) {
    glasses.write(id, bytes);
    async.flushMicrotasks();
  }

  /// Frames the glasses sent back, reassembled from the recorded notify chunks.
  List<ZenithFrame> get replies {
    final decoder = ZenithFrameDecoder();
    return [for (final c in chunks) ...decoder.addChunk(c)];
  }

  void tick([Duration d = Duration.zero]) {
    async.elapse(d);
    async.flushMicrotasks();
  }

  bool warned(String fragment) => s.warnings.any((w) => w.contains(fragment));
}

void main() {
  group('as a transport for the real client', () {
    test('the client reaches ready, reads the device info and syncs the time', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses(now: () => DateTime.utc(2026, 12, 2, 10).add(async.elapsed));
        final client = ZenithClient(
          transport: g.transport,
          now: () => DateTime.utc(2026, 12, 2, 10).add(async.elapsed),
        );
        ZenithConnectionState? outcome;
        client.connect(g.deviceId).then((v) => outcome = v);
        async.elapse(const Duration(milliseconds: 10));
        async.flushMicrotasks();
        expect(outcome?.phase, ZenithConnectionPhase.ready);
        expect(client.info.version?.versionString, '0.1.38');
        expect(client.info.version?.compileDate, DateTime(2025, 3, 28));
        expect(client.info.serial?.serial, 'ZV000000000001');
        expect(client.info.serial?.serial.length, 14);
        expect(client.info.battery?.percent, 80);
        expect(client.info.battery?.charging, isFalse);
        expect(client.info.brightness?.percent, 50);
        expect(client.info.volume?.percent, 40);
        expect(client.info.activation?.activated, isTrue);
        expect(client.info.unitSystem?.imperial, isFalse);
        expect(client.info.uiMode?.mode, 0);
        expect(client.info.sleepTimeout?.seconds, 30);
        expect(g.state.value.linked, isTrue);
        expect(g.state.value.syncedUnixTime, DateTime.utc(2026, 12, 2, 10).millisecondsSinceEpoch ~/ 1000);
        expect(g.state.value.log.any((e) => e.direction == ZenithVirtualDirection.toApp), isTrue);
        client.dispose(disposeTransport: true);
        async.flushMicrotasks();
      });
    });

    test('the client sends data through the queue and the virtual unit decodes it, including split writes', () {
      fakeAsync((async) {
        final now = DateTime.utc(2026, 12, 2, 10);
        final g = ZenithVirtualGlasses(now: () => now.add(async.elapsed));
        final client = ZenithClient(transport: g.transport, now: () => now.add(async.elapsed));
        client.connect(g.deviceId);
        async.elapse(const Duration(milliseconds: 10));
        client.setFields(const [
          ZenithField('GAP', 's', '+12'),
          ZenithField('LAP AVG SPD', 'km/h', '31.4'),
          ZenithField('Dist', 'Km', '42.17'),
          ZenithField('POS', '', '3rd'),
        ]);
        client.setProgress(42);
        client.setActivityTime(ZenithProtocol.activityStarted, 125);
        client.showTurn(ZenithNavIcon.continueLeft, 'Turn left in 200 m');
        async.elapse(const Duration(seconds: 3));
        final s = g.state.value;
        expect(s.switchFields.map((f) => f.name), ['GAP', 'LAP AVG SPD', 'Dist', 'POS']);
        expect(s.switchFields[1].value, '31.4');
        expect(s.switchFields[3].unit, '');
        expect(s.progressPercent, 42);
        expect(s.activityState, ZenithActivityState.started);
        expect(s.elapsedSeconds, 125);
        expect(s.turnIconId, ZenithNavIcon.continueLeft);
        expect(s.turnText, 'Turn left in 200 m');
        expect(s.warnings, isEmpty, reason: 'the client rate-limits itself, so no violations: ${s.warnings}');
        client.dispose(disposeTransport: true);
        async.flushMicrotasks();
      });
    });

    test('the remote button reaches client.buttons', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses(now: () => DateTime.utc(2026).add(async.elapsed));
        final client = ZenithClient(transport: g.transport, now: () => DateTime.utc(2026).add(async.elapsed));
        final events = <ZenithButtonEvent>[];
        client.connect(g.deviceId);
        async.elapse(const Duration(milliseconds: 10));
        client.buttons.listen(events.add);
        g.pressRemote(ZenithRemoteButton.right);
        async.elapse(const Duration(milliseconds: 200));
        g.pressRemote(ZenithRemoteButton.left, hold: const Duration(milliseconds: 500));
        async.elapse(const Duration(seconds: 1));
        expect(events.map((e) => (e.button, e.pressed)), [
          (ZenithRemoteButton.right, true),
          (ZenithRemoteButton.right, false),
          (ZenithRemoteButton.left, true),
          (ZenithRemoteButton.left, false),
        ]);
        client.dispose(disposeTransport: true);
        async.flushMicrotasks();
      });
    });

    test('a reply delay makes the handshake take that long', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses(
          replyDelay: const Duration(milliseconds: 400),
          now: () => DateTime.utc(2026).add(async.elapsed),
        );
        final client = ZenithClient(transport: g.transport, now: () => DateTime.utc(2026).add(async.elapsed));
        client.connect(g.deviceId);
        async.elapse(const Duration(milliseconds: 100));
        expect(client.state.phase, isNot(ZenithConnectionPhase.ready));
        async.elapse(const Duration(milliseconds: 600));
        expect(client.state.phase, ZenithConnectionPhase.ready);
        client.dispose(disposeTransport: true);
        async.flushMicrotasks();
      });
    });

    test('setConnected(false) drops the link; setConnected(true) lets the client reconnect', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses(now: () => DateTime.utc(2026).add(async.elapsed));
        final client = ZenithClient(
          transport: g.transport,
          now: () => DateTime.utc(2026).add(async.elapsed),
          options: const ZenithClientOptions(quickDropThreshold: Duration.zero),
        );
        client.connect(g.deviceId);
        async.elapse(const Duration(seconds: 1));
        expect(client.state.phase, ZenithConnectionPhase.ready);
        g.setConnected(false);
        async.elapse(const Duration(seconds: 5));
        expect(g.state.value.linked, isFalse);
        expect(g.state.value.available, isFalse);
        expect(client.state.phase, isNot(ZenithConnectionPhase.ready));
        g.setConnected(true);
        async.elapse(const Duration(seconds: 60));
        expect(client.state.phase, ZenithConnectionPhase.ready);
        expect(g.state.value.linked, isTrue);
        client.dispose(disposeTransport: true);
        async.flushMicrotasks();
      });
    });
  });

  group('transport behaviour', () {
    test('scan: matches the 16-bit UUID, name and MAC strategies, but not the 128-bit filter (like the real unit)', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses();
        final found = <String, List<ZenithScanResult>>{};
        for (final strategy in ZenithScanStrategy.values) {
          final list = found[strategy.name] = [];
          g.scan(strategy).listen(list.add);
        }
        async.flushMicrotasks();
        expect(found['nameOrUuid16'], hasLength(1));
        expect(found['macPrefix'], hasLength(1));
        expect(found['serviceUuid'], isEmpty);
        final advert = found['nameOrUuid16']!.single;
        expect(advert.id, 'virtual-zenith');
        expect(advert.name, 'C01 (virtual)');
        expect(advert.serviceUuids, ['8fe4']);
        // matchOnly false reports it whatever the strategy.
        final all = <ZenithScanResult>[];
        g.scan(ZenithScanStrategy.serviceUuid, matchOnly: false).listen(all.add);
        async.flushMicrotasks();
        expect(all, hasLength(1));
      });
    });

    test('scan finds nothing while out of range', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses()..setConnected(false);
        final found = <ZenithScanResult>[];
        g.scan(ZenithScanStrategy.nameOrUuid16).listen(found.add);
        async.flushMicrotasks();
        expect(found, isEmpty);
      });
    });

    test('connect fails for another device id, while out of range, and after dispose', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses();
        final errors = <Object>[];
        g.connect('someone-else').listen((_) {}, onError: errors.add);
        async.flushMicrotasks();
        expect(errors.single, isA<ZenithTransportException>());
        g.setConnected(false);
        g.connect(g.deviceId).listen((_) {}, onError: errors.add);
        async.flushMicrotasks();
        expect(errors, hasLength(2));
        g.setConnected(true);
        g.dispose();
        g.connect(g.deviceId).listen((_) {}, onError: errors.add);
        async.flushMicrotasks();
        expect(errors, hasLength(3));
      });
    });

    test('discovery, notifications and writes need an open link; MTU is granted up to 247', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses();
        expect(g.discoverServices(g.deviceId), throwsA(isA<ZenithTransportException>()));
        expect(() => g.notifications(g.deviceId), throwsA(isA<ZenithTransportException>()));
        expect(g.write(g.deviceId, Uint8List(1)), throwsA(isA<ZenithTransportException>()));
        async.flushMicrotasks();
        int? mtu;
        g.requestMtu(g.deviceId, 512).then((v) => mtu = v);
        async.flushMicrotasks();
        expect(mtu, 247);
        g.requestMtu(g.deviceId, 10).then((v) => mtu = v);
        async.flushMicrotasks();
        expect(mtu, 23);
      });
    });

    test('a second connect replaces the first link; cancelling the subscription closes the link', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        expect(r.s.linked, isTrue);
        final first = r.linkSub!;
        final second = r.glasses.connect(r.id).listen((_) {});
        async.flushMicrotasks();
        expect(r.s.linked, isTrue);
        second.cancel();
        async.flushMicrotasks();
        expect(r.s.linked, isFalse);
        expect(r.s.log.any((e) => e.summary.contains('closed by the app')), isTrue);
        first.cancel();
      });
    });

    test('disconnect drops the link and announces it', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.glasses.disconnect('not-this-device');
        async.flushMicrotasks();
        expect(r.s.linked, isTrue);
        r.glasses.disconnect(r.id);
        async.flushMicrotasks();
        expect(r.s.linked, isFalse);
        expect(r.linkStates.last, ZenithLinkState.disconnected);
        expect(r.s.log.last.summary, contains('link dropped'));
      });
    });

    test('dispose is idempotent and silences further changes', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.glasses.dispose();
        r.glasses.dispose();
        r.glasses.setBattery(10);
        r.glasses.clearDisplay();
        r.glasses.setConnected(false);
        r.glasses.pressRemote(ZenithRemoteButton.left);
        async.flushMicrotasks();
      });
    });
  });

  group('device info', () {
    test('every info type has a well-formed reply; "all" sends all eleven, chunks are at most 17 bytes', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll));
        expect(r.chunks, isNotEmpty);
        expect(r.chunks.every((c) => c.length <= ZenithProtocol.maxDeviceToHostChunk), isTrue);
        expect(r.chunks.any((c) => c.length > 1), isTrue);
        final parsed = r.replies.map(ZenithMessages.parse).toList();
        expect(parsed, hasLength(11));
        expect(parsed.whereType<ZenithVersionInfo>().single.versionString, '0.1.38');
        expect(parsed.whereType<ZenithBatteryInfo>().single.percent, 80);
        expect(parsed.whereType<ZenithBrightnessInfo>().single.percent, 50);
        expect(parsed.whereType<ZenithVolumeInfo>().single.percent, 40);
        expect(parsed.whereType<ZenithSerialNumber>().single.serial, hasLength(14));
        expect(parsed.whereType<ZenithDisplayStatus>().single.bits, 0);
        expect(parsed.whereType<ZenithUiModeInfo>().single.mode, 0);
        expect(parsed.whereType<ZenithSleepTimeout>().single.seconds, 30);
        expect(parsed.whereType<ZenithActivationStatus>().single.activated, isTrue);
        expect(parsed.whereType<ZenithAccessoryBinding>().single.bound, isFalse);
        expect(parsed.whereType<ZenithUnitSystem>().single.imperial, isFalse);
        // The raw version reply is the page's example: data 01 00 01 26 19 03 1C.
        expect(r.replies.first.data, [0x01, 0x00, 0x01, 0x26, 0x19, 0x03, 0x1C]);
      });
    });

    test('a single type gets a single reply, and an unknown type a warning', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery));
        expect(r.replies, hasLength(1));
        expect(ZenithMessages.parse(r.replies.single), isA<ZenithBatteryInfo>());
        r.send(ZenithMessages.getDeviceInfo(0x7F));
        expect(r.replies, hasLength(1));
        expect(r.warned('Unknown device-info type'), isTrue);
      });
    });

    test('settings the app sets are what the unit then reports', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.setBrightness(77));
        r.send(ZenithMessages.setVolume(12));
        r.send(ZenithMessages.setUiMode(2));
        r.send(ZenithMessages.setDisplayStatus(ZenithProtocol.displayMusic | ZenithProtocol.displayRightGauge));
        expect(r.s.brightness, 77);
        expect(r.s.volume, 12);
        expect(r.s.uiMode, 2);
        expect(r.s.displayStatusBits, 0x11);
        r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll));
        final parsed = r.replies.map(ZenithMessages.parse).toList();
        expect(parsed.whereType<ZenithBrightnessInfo>().single.percent, 77);
        expect(parsed.whereType<ZenithVolumeInfo>().single.percent, 12);
        expect(parsed.whereType<ZenithUiModeInfo>().single.mode, 2);
        final display = parsed.whereType<ZenithDisplayStatus>().single;
        expect(display.music, isTrue);
        expect(display.rightGauge, isTrue);
        expect(display.leftGauge, isFalse);
        expect(r.s.warnings, isEmpty);
      });
    });

    test('time sync is stored; milliseconds draw a note; seconds do not', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        final t = DateTime.utc(2026, 12, 2, 9, 30);
        r.send(ZenithMessages.syncTime(t));
        expect(r.s.syncedUnixTime, t.millisecondsSinceEpoch ~/ 1000);
        expect(r.s.timeSyncedAt, r.start);
        expect(r.s.warnings, isEmpty);
        r.send(ZenithMessages.syncTime(t, unit: ZenithTimeUnit.milliseconds));
        expect(r.s.syncedUnixTime, t.millisecondsSinceEpoch);
        expect(r.warned('looks like milliseconds'), isTrue);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setTime, 0, 0, 0, 0, 0, 0, 0, 0]);
        expect(r.warned('not a plausible Unix timestamp'), isTrue);
      });
    });

    test('battery changes are pushed unasked, with charging, and clamped', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.glasses.setBattery(12, charging: true);
        r.tick();
        var parsed = ZenithMessages.parse(r.replies.last) as ZenithBatteryInfo;
        expect((parsed.percent, parsed.charging), (12, true));
        expect(r.s.battery, 12);
        r.glasses.setBattery(400);
        r.tick();
        parsed = ZenithMessages.parse(r.replies.last) as ZenithBatteryInfo;
        expect((parsed.percent, parsed.charging), (100, false));
        r.glasses.setBattery(-5);
        expect(r.s.battery, 1);
      });
    });

    test('factory reset wipes settings and display but keeps counters and the log; ADFU only warns', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.setBrightness(90));
        r.send(ZenithMessages.activityProgress(60));
        final framesBefore = r.s.framesReceived;
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setFactoryReset]);
        expect(r.s.brightness, 50);
        expect(r.s.progressPercent, isNull);
        expect(r.s.framesReceived, framesBefore + 1);
        expect(r.s.linked, isTrue);
        expect(r.warned('Factory reset'), isTrue);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setEnterAdfu]);
        expect(r.warned('Enter-ADFU'), isTrue);
      });
    });
  });

  group('activity data', () {
    test(
      'switch fields, field values, goal popup, dashboard, average, progress and activity time all update state',
      () {
        fakeAsync((async) {
          final r = Rig(async);
          r.link();
          r.send(
            ZenithMessages.switchFields(const [ZenithField('Dist', 'Km', '12.3'), ZenithField('SPD', 'km/h', '')]),
          );
          expect(r.s.switchFields.map((f) => (f.name, f.unit, f.value)), [('Dist', 'Km', '12.3'), ('SPD', 'km/h', '')]);
          r.tick(const Duration(seconds: 1));
          r.send(ZenithMessages.fieldValues(['31.4', null, '']));
          expect(r.s.fieldValues, ['31.4', null, '']);
          r.send(ZenithMessages.goalPopup('50 km reached'));
          expect(r.s.popup?.text, '50 km reached');
          expect(r.s.popup?.shownAt, r.start.add(const Duration(seconds: 1)));
          r.send(ZenithMessages.dashboardFields(leftFieldId: 3, leftValue: 12.5, rightFieldId: 5, rightValue: 3.25));
          expect(r.s.dashboard?.leftFieldId, 3);
          expect(r.s.dashboard?.leftValue, 12.5);
          expect(r.s.dashboard?.rightValue, 3.25);
          r.send(ZenithMessages.averageStatus([0, 1, 2, 0, 1, 2]));
          expect(r.s.averageStatus, [0, 1, 2, 0, 1, 2]);
          r.send(ZenithMessages.activityProgress(55));
          expect(r.s.progressPercent, 55);
          r.send(ZenithMessages.activityTime(ZenithProtocol.activityPaused, 3725));
          expect(r.s.activityState, ZenithActivityState.paused);
          expect(r.s.elapsedSeconds, 3725);
          expect(r.s.activityReceivedAt, r.start.add(const Duration(seconds: 1)));
          r.send(ZenithMessages.activityTime(ZenithProtocol.activityEnded, 0));
          expect(r.s.activityState, ZenithActivityState.ended);
          expect(r.s.warnings, isEmpty);
        });
      },
    );

    test('UTF-8 in field text survives (å ø æ ä ö ü) and invalid UTF-8 draws a warning', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.switchFields(const [ZenithField('Hastighet å', 'km/t', 'æøö')]));
        expect(r.s.switchFields.single.name, 'Hastighet å');
        expect(r.s.switchFields.single.value, 'æøö');
        r.tick(const Duration(seconds: 2));
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activitySwitchField, 2, 0xFF, 0xFE, 0, 0]);
        expect(r.warned('not valid UTF-8'), isTrue);
      });
    });

    test('rate floors: field values under 500 ms and switch fields under 1000 ms draw warnings, not failures', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.fieldValues(['1']));
        r.tick(const Duration(milliseconds: 400));
        r.send(ZenithMessages.fieldValues(['2']));
        expect(r.warned('Field values (0x02/0x00) sent 400 ms'), isTrue);
        expect(r.s.fieldValues, ['2'], reason: 'applied anyway');
        r.tick(const Duration(milliseconds: 600));
        r.send(ZenithMessages.fieldValues(['3']));
        expect(r.s.warnings.where((w) => w.contains('Field values')), hasLength(1));
        r.send(ZenithMessages.switchFields(const [ZenithField('a', '', '1')]));
        r.tick(const Duration(milliseconds: 800));
        r.send(ZenithMessages.switchFields(const [ZenithField('a', '', '2')]));
        expect(r.warned('Switch field (0x02/0x06) sent 800 ms'), isTrue);
        r.tick(const Duration(seconds: 1));
        r.send(ZenithMessages.switchFields(const [ZenithField('a', '', '3')]));
        expect(r.s.warnings.where((w) => w.contains('Switch field (0x02/0x06)')), hasLength(1));
      });
    });

    test('length caps and malformed frames draw warnings', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        // name 26 bytes, unit 11, value 11: each is over its cap
        r.raw(ZenithProtocol.cmdActivityData, [
          ZenithProtocol.activitySwitchField,
          26,
          ...List.filled(26, 0x41),
          11,
          ...List.filled(11, 0x42),
          11,
          ...List.filled(11, 0x43),
        ]);
        expect(r.warned('name length 26 exceeds 25'), isTrue);
        expect(r.warned('unit length 11 exceeds 10'), isTrue);
        expect(r.warned('value length 11 exceeds 10'), isTrue);
        r.tick(const Duration(seconds: 1));
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activityFieldValue, 11, ...List.filled(11, 0x31)]);
        expect(r.warned('Field value length 11 exceeds 10'), isTrue);
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activityProgress]); // progress byte missing
        expect(r.warned('Malformed frame'), isTrue);
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activityProgress, 150]);
        expect(r.warned('Progress 150 is above 100'), isTrue);
        expect(r.s.progressPercent, 100);
        r.raw(ZenithProtocol.cmdActivityData, [0x77]);
        expect(r.warned('Unknown activity sub-command 0x77'), isTrue);
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activityAverageUpdate, 1, 2, 3]);
        expect(r.warned('Average update carries 3 status bytes'), isTrue);
        expect(r.warned('Average status 3 is outside 0 to 2'), isTrue);
        expect(r.s.averageStatus, [1, 2, 2, 0, 0, 0]);
        r.raw(ZenithProtocol.cmdActivityData, [ZenithProtocol.activityTime, 9, 0, 0, 0, 5]);
        expect(r.warned('Activity state 9 is outside 0 to 2'), isTrue);
      });
    });
  });

  group('AI reminders and the app button', () {
    test('reminders store name, value, direction and trigger; other AI states are accepted quietly', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.aiReminder(name: 'SPD', value: '31', status: 1, auto: true));
        expect(r.s.aiReminder?.name, 'SPD');
        expect(r.s.aiReminder?.value, '31');
        expect(r.s.aiReminder?.status, 1);
        expect(r.s.aiReminder?.auto, isTrue);
        r.send(ZenithMessages.aiReminder(name: null, value: null));
        expect(r.s.aiReminder?.name, isNull);
        expect(r.s.aiReminder?.auto, isFalse);
        r.raw(ZenithProtocol.cmdAiData, [ZenithProtocol.aiStart]);
        expect(r.s.log.last.summary, contains('not simulated'));
        r.raw(ZenithProtocol.cmdAiData, [ZenithProtocol.aiReminderButton, 30, ...List.filled(30, 0x41), 0xFF, 7]);
        expect(r.warned('Reminder name length 30 exceeds 25'), isTrue);
        expect(r.warned('Reminder status 7'), isTrue);
      });
    });

    test('a virtual button from the app is recorded; bad sources and buttons warn', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonPower));
        expect(r.s.lastAppButton, 'power');
        expect(r.s.lastAppButtonAt, r.start);
        r.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonLeft));
        expect(r.s.lastAppButton, 'left');
        r.send(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonRight));
        expect(r.s.lastAppButton, 'right');
        r.raw(ZenithProtocol.cmdVirtualButton, [ZenithProtocol.buttonFromDevice, 1]);
        expect(r.warned('source 1'), isTrue);
        r.raw(ZenithProtocol.cmdVirtualButton, [ZenithProtocol.buttonFromApp, 9]);
        expect(r.warned('Virtual button 9'), isTrue);
        expect(r.s.lastAppButton, 'right');
      });
    });
  });

  group('navigation', () {
    test('start, route, passed, texts and a turn prompt update state; end clears it', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        const route = [ZenithPoint(0, 0), ZenithPoint(40, 20), ZenithPoint(90, 30), ZenithPoint(130, 80)];
        r.send(ZenithMessages.navStart(route.length));
        expect(r.s.navActive, isTrue);
        expect(r.s.navExpectedPoints, 4);
        r.send(ZenithMessages.navRoute(route));
        expect(r.s.routePoints.map((p) => (p.x, p.y)), [(0, 0), (40, 20), (90, 30), (130, 80)]);
        r.send(ZenithMessages.navPassed(2, 40, 20));
        expect(r.s.passedCount, 2);
        expect((r.s.lastPassed?.x, r.s.lastPassed?.y), (40, 20));
        r.send(ZenithMessages.navRouteText('12.4 km left'));
        r.send(ZenithMessages.navPositionText('Main St'));
        r.send(ZenithMessages.navInfo(ZenithNavIcon.roundaboutRight, 'Take the 2nd exit'));
        expect(r.s.routeText, '12.4 km left');
        expect(r.s.positionText, 'Main St');
        expect(r.s.turnIconId, ZenithNavIcon.roundaboutRight);
        expect(r.s.turnText, 'Take the 2nd exit');
        expect(r.s.warnings, isEmpty);
        r.send(ZenithMessages.navEnd());
        expect(r.s.navActive, isFalse);
        expect(r.s.routePoints, isEmpty);
        expect(r.s.turnText, isNull);
        expect(r.s.passedCount, 0);
      });
    });

    test('route problems draw warnings: no points, wrong count, off-area points, passed before a route', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.navPassed(1, 5, 5));
        expect(r.warned('before any route was sent'), isTrue);
        r.send(ZenithMessages.navStart(10));
        r.raw(ZenithProtocol.cmdNavigation, [ZenithProtocol.navFullRoute, 0, 0]);
        expect(r.warned('Route has 0 points'), isTrue);
        r.raw(ZenithProtocol.cmdNavigation, [ZenithProtocol.navFullRoute, 0, 2, 5, 5, 200, 200, 9]);
        expect(r.warned('1 route point(s) lie outside'), isTrue);
        expect(r.warned('extra byte'), isTrue);
        expect(r.warned('announced 10'), isTrue);
        r.send(ZenithMessages.navPassed(5, 1, 1));
        expect(r.warned('more than the route\'s 2 points'), isTrue);
        r.raw(ZenithProtocol.cmdNavigation, [ZenithProtocol.navStartEnd, 7, 0]);
        expect(r.warned('start/end value 7'), isTrue);
        expect(r.s.navActive, isFalse);
      });
    });

    test('a long route (more than 255 points) does not warn about the announced count', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        final route = [for (var i = 0; i < 300; i++) ZenithPoint(i % 130, i % 80)];
        r.send(ZenithMessages.navStart(route.length)); // clamped to 255 on the wire
        r.send(ZenithMessages.navRoute(route));
        expect(r.s.routePoints, hasLength(300));
        expect(r.s.warnings, isEmpty);
      });
    });

    test('text and icon checks: length mismatch, unknown icon, unknown sub-command', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.raw(ZenithProtocol.cmdNavigation, [ZenithProtocol.navRouteText, 5, 0x41]);
        expect(r.warned('route text says 5 bytes but 1 follow'), isTrue);
        expect(r.s.routeText, 'A');
        r.send(ZenithMessages.navInfo(200, 'Mystery'));
        expect(r.warned('Icon 200 is not in the page\'s icon table'), isTrue);
        expect(r.s.turnIconId, 200);
        r.raw(ZenithProtocol.cmdNavigation, [0x44]);
        expect(r.warned('Unknown navigation sub-command 0x44'), isTrue);
      });
    });
  });

  group('layout', () {
    test('set stores overrides per mode, get answers from them, reset clears them', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(
          ZenithMessages.layoutSetModules(0, const [
            ZenithModulePlacement(0x01, true, 100, 60),
            ZenithModulePlacement(0x02, false, 0, 0),
          ]),
        );
        expect(r.s.layoutOverrides[0x01]?.x, 100);
        expect(r.s.layoutOverrides[0x02]?.visible, isFalse);
        expect(r.s.layoutByMode[1], isNull);
        r.send(ZenithMessages.layoutGetModule(0, 0x01));
        var reply = r.replies.last;
        expect(reply.command, ZenithProtocol.cmdLayout);
        expect(reply.data, [ZenithProtocol.layoutGet, 0, 0x01, 1, 0, 100, 0, 60]);
        // A module with no override answers with its default placement.
        r.send(ZenithMessages.layoutGetModule(0, 0x03));
        reply = r.replies.last;
        expect(reply.data.sublist(0, 4), [ZenithProtocol.layoutGet, 0, 0x03, 1]);
        // 0xFF asks for every module.
        final before = r.replies.length;
        r.send(ZenithMessages.layoutGetModule(0, ZenithModules.all));
        expect(r.replies.length - before, ZenithModules.values.length);
        // Reset one, then all.
        r.send(ZenithMessages.layoutReset(0, 0x01));
        expect(r.s.layoutOverrides.containsKey(0x01), isFalse);
        expect(r.s.layoutOverrides.containsKey(0x02), isTrue);
        r.send(ZenithMessages.layoutReset(0, 0x02));
        expect(r.s.layoutByMode, isEmpty);
        r.send(ZenithMessages.layoutSetModules(1, const [ZenithModulePlacement(0x10, true, 1, 2)]));
        r.send(ZenithMessages.layoutReset(1, ZenithModules.all));
        expect(r.s.layoutByMode, isEmpty);
        expect(r.s.warnings, isEmpty);
      });
    });

    test('layout overrides follow the current UI mode', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.layoutSetModules(2, const [ZenithModulePlacement(0x01, true, 300, 200)]));
        expect(r.s.layoutOverrides, isEmpty); // mode 0 is current
        r.send(ZenithMessages.setUiMode(2));
        expect(r.s.layoutOverrides[0x01]?.x, 300);
        expect(ZenithVirtualLayout.placement(r.s, 0x01).y, 200);
        expect(ZenithVirtualLayout.placement(r.s, 0xEE).visible, isFalse);
      });
    });

    test('layout problems draw warnings', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(
          ZenithMessages.layoutSetModules(0, const [
            ZenithModulePlacement(0x0C, true, 100, 400), // AI 640x164 does not fit
            ZenithModulePlacement(0x55, true, 10, 10), // unknown module
          ]),
        );
        expect(r.warned('AI at 100,400 extends past'), isTrue);
        expect(r.warned('0x55 is not in the page\'s module table'), isTrue);
        r.raw(ZenithProtocol.cmdLayout, [ZenithProtocol.layoutSet, 7, 1, 0xFF, 2, 0x03, 0xE8, 0x02, 0x58, 9]);
        expect(r.warned('Layout mode 7'), isTrue);
        expect(r.warned('above 0xFE'), isTrue);
        expect(r.warned('visibility 2'), isTrue);
        expect(r.warned('off the screen'), isTrue);
        expect(r.warned('1 extra byte'), isTrue);
        r.send(ZenithMessages.layoutReset(0, 0x66));
        r.raw(ZenithProtocol.cmdLayout, [ZenithProtocol.layoutGet, 0, 0x66]);
        r.raw(ZenithProtocol.cmdLayout, [0x44]);
        expect(r.warned('Unknown layout sub-command 0x44'), isTrue);
      });
    });
  });

  group('protocol rules', () {
    test('an unsupported protocol version gets only the protected replies and a warning', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll), version: 9);
        expect(r.replies, hasLength(1));
        expect(r.replies.single.version, 4, reason: 'the unit answers in its own version');
        expect(ZenithMessages.parse(r.replies.single), isA<ZenithVersionInfo>());
        expect(r.warned('Protocol version 9 is not supported'), isTrue);
        r.send(ZenithMessages.setBrightness(99), version: 9);
        expect(r.s.brightness, 50, reason: 'ignored');
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setEnterAdfu], version: 9);
        expect(r.warned('Enter-ADFU'), isTrue);
        expect(r.replies, hasLength(1));
      });
    });

    test('version 3 is accepted and answered in version 3', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery), version: 3);
        expect(r.replies.single.version, 3);
        expect(r.s.warnings, isEmpty);
      });
    });

    test('the page example frames decode: get-all-info (version 3, CRC 0000)', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.write(Uint8List.fromList([0xE9, 0x87, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00]));
        expect(r.replies, hasLength(11));
        expect(r.s.warnings, isEmpty);
      });
    });

    test('a bad CRC is dropped with a warning and the stream recovers', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        final good = ZenithMessages.activityProgress(10).toFrame();
        final bad = Uint8List.fromList(good)..[4] ^= 0xFF;
        r.write(bad);
        expect(r.s.crcErrors, 1);
        expect(r.warned('CRC mismatch'), isTrue);
        expect(r.s.progressPercent, isNull);
        r.write(Uint8List.fromList(ZenithMessages.activityProgress(20).toFrame()));
        expect(r.s.progressPercent, 20);
      });
    });

    test('garbage before a frame is discarded with a warning', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.write(Uint8List.fromList([1, 2, 3, ...ZenithMessages.activityProgress(33).toFrame()]));
        expect(r.s.progressPercent, 33);
        expect(r.warned('3 byte(s) that are not part of a frame'), isTrue);
      });
    });

    test('commands the unit does not simulate are accepted; unknown commands warn', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.raw(ZenithProtocol.cmdAccessory, [0x01, 0x01]);
        r.raw(ZenithProtocol.cmdNotification, [0, 1, 0x41, 0, 1, 0x42]);
        r.raw(ZenithProtocol.cmdContactLookup, [0x01, 0]);
        r.raw(ZenithProtocol.cmdTest, [0x01, 0, 0, 0, 0]);
        expect(r.s.warnings, isEmpty);
        expect(r.s.log.last.summary, contains('not simulated'));
        r.raw(0x77, [1]);
        expect(r.warned('Unknown command 0x77'), isTrue);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [0x77]);
        expect(r.warned('Unknown set-device-info sub-command 0x77'), isTrue);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setVolume, 150]);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setBrightness, 0]);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setDisplayStatus, 0xE0]);
        r.raw(ZenithProtocol.cmdSetDeviceInfo, [ZenithProtocol.setUiMode, 5]);
        expect(r.warned('Volume 150'), isTrue);
        expect(r.warned('Brightness 0'), isTrue);
        expect(r.warned('reserved bits'), isTrue);
        expect(r.warned('UI mode 5'), isTrue);
      });
    });

    test('the log and the warnings are capped', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        for (var i = 0; i < 260; i++) {
          r.raw(0x77, [i & 0xFF]);
        }
        expect(r.s.log.length, 200);
        expect(r.s.warnings.length, 100);
        expect(r.s.framesReceived, 260);
        expect(r.s.bytesReceived, greaterThanOrEqualTo(260 * 9));
      });
    });
  });

  group('controls', () {
    test('clearDisplay blanks the picture but keeps settings, counters and the log', () {
      fakeAsync((async) {
        final r = Rig(async);
        r.link();
        r.send(ZenithMessages.setBrightness(70));
        r.send(ZenithMessages.switchFields(const [ZenithField('a', 'b', 'c')]));
        r.send(ZenithMessages.activityProgress(80));
        r.send(ZenithMessages.goalPopup('hello'));
        r.send(ZenithMessages.navStart(2));
        r.glasses.clearDisplay();
        expect(r.s.switchFields, isEmpty);
        expect(r.s.progressPercent, isNull);
        expect(r.s.popup, isNull);
        expect(r.s.navActive, isFalse);
        expect(r.s.brightness, 70);
        expect(r.s.framesReceived, 5);
        expect(r.s.log.last.summary, 'display cleared');
        expect(r.s.log.last.direction, ZenithVirtualDirection.note);
      });
    });

    test('pressRemote does nothing without a link', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses();
        g.pressRemote(ZenithRemoteButton.left);
        async.flushMicrotasks();
        expect(g.state.value.log, isEmpty);
      });
    });
  });

  group('UI modes on the in-process glasses', () {
    List<ZenithIncoming> parsed(Rig r) => r.replies.map(ZenithMessages.parse).toList();

    test('changeUiMode pushes the UI-mode info frame to the client and updates the state', () {
      fakeAsync((async) {
        final r = Rig(async)..link();
        r.glasses.changeUiMode(2);
        r.tick();
        expect(r.s.uiMode, 2);
        expect(parsed(r).whereType<ZenithUiModeInfo>().single.mode, 2);
      });
    });

    test('with remoteSwitchesMode a right remote press reaches client.buttons and switches the mode', () {
      fakeAsync((async) {
        final r = Rig(async)..link();
        expect(r.glasses.remoteSwitchesMode, isFalse);
        r.glasses.remoteSwitchesMode = true;
        r.glasses.pressRemote(ZenithRemoteButton.right);
        r.tick(const Duration(milliseconds: 200));
        expect(r.s.uiMode, 1);
        final frames = parsed(r);
        expect(frames.whereType<ZenithButtonEvent>(), hasLength(2));
        expect(frames.whereType<ZenithUiModeInfo>().single.mode, 1);
      });
    });

    test('the constructor option and changeUiMode after dispose', () {
      fakeAsync((async) {
        final g = ZenithVirtualGlasses(remoteSwitchesMode: true);
        expect(g.remoteSwitchesMode, isTrue);
        unawaited(g.dispose());
        async.flushMicrotasks();
        g.changeUiMode(1);
        expect(g.state.value.uiMode, 0);
      });
    });
  });

  group('state value type', () {
    test('equal states compare equal, copyWith clears and keeps nullable fields, and hashes agree', () {
      const a = ZenithVirtualState();
      final b = a.copyWith(progressPercent: 5);
      expect(a == const ZenithVirtualState(), isTrue);
      expect(a.hashCode, const ZenithVirtualState().hashCode);
      expect(a == b, isFalse);
      expect(b.copyWith().progressPercent, 5);
      expect(b.copyWith(progressPercent: null).progressPercent, isNull);
      final withMap = a.copyWith(
        layoutByMode: {
          0: {1: const ZenithModulePlacement(1, true, 2, 3)},
        },
      );
      final other = a.copyWith(
        layoutByMode: {
          0: {1: const ZenithModulePlacement(1, true, 2, 3)},
        },
      );
      expect(withMap.hashCode, other.hashCode);
      expect(withMap == other, isTrue, reason: 'nested maps compare by content');
      expect(
        withMap ==
            a.copyWith(
              layoutByMode: {
                0: {1: const ZenithModulePlacement(1, false, 2, 3)},
              },
            ),
        isFalse,
      );
      expect(
        withMap ==
            a.copyWith(
              layoutByMode: {
                0: {2: const ZenithModulePlacement(2, true, 2, 3)},
              },
            ),
        isFalse,
      );
      expect(a.copyWith(fieldValues: ['x']) == a.copyWith(fieldValues: ['y']), isFalse);
      expect(a.copyWith(fieldValues: ['x']) == a.copyWith(fieldValues: ['x', 'y']), isFalse);
      expect(withMap == a, isFalse);
      final e1 = ZenithVirtualLogEntry(
        time: DateTime.utc(2026),
        direction: ZenithVirtualDirection.toApp,
        hex: 'AA',
        summary: 's',
      );
      final e2 = ZenithVirtualLogEntry(
        time: DateTime.utc(2026),
        direction: ZenithVirtualDirection.toApp,
        hex: 'AA',
        summary: 's',
      );
      expect(e1 == e2, isTrue);
      expect(e1.hashCode, e2.hashCode);
      expect(e1.toString(), contains('toApp'));
      final p1 = ZenithVirtualPopup('t', DateTime.utc(2026));
      expect(p1 == ZenithVirtualPopup('t', DateTime.utc(2026)), isTrue);
      expect(p1.hashCode, ZenithVirtualPopup('t', DateTime.utc(2026)).hashCode);
      final r1 = ZenithVirtualReminder(name: 'n', value: 'v', status: 1, auto: false, shownAt: DateTime.utc(2026));
      expect(
        r1 == ZenithVirtualReminder(name: 'n', value: 'v', status: 1, auto: false, shownAt: DateTime.utc(2026)),
        isTrue,
      );
      expect(r1.hashCode, isNotNull);
      const d1 = ZenithVirtualDashboard(leftFieldId: 1, leftValue: 2, rightFieldId: 3, rightValue: 4);
      expect(d1 == const ZenithVirtualDashboard(leftFieldId: 1, leftValue: 2, rightFieldId: 3, rightValue: 4), isTrue);
      expect(d1.hashCode, isNotNull);
    });

    test('nav icon names resolve, and an unknown id says so', () {
      expect(zenithNavIconName(ZenithNavIcon.uturn), 'uturn');
      expect(zenithNavIconName(1), 'unknown (1)');
      expect(zenithNavIconNames.length, ZenithNavIcon.listed.length);
    });
  });
}
