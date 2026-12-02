import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk_core.dart';

/// Reassembles the notify chunks the device returned into frames.
List<ZenithFrame> frames(List<Uint8List> chunks) {
  final decoder = ZenithFrameDecoder();
  return [for (final c in chunks) ...decoder.addChunk(c)];
}

void main() {
  late DateTime clock;
  late ZenithVirtualDevice device;
  late List<ZenithVirtualState> changes;

  setUp(() {
    clock = DateTime.utc(2026, 12, 2, 10);
    changes = [];
    device = ZenithVirtualDevice(now: () => clock)..onChanged = changes.add;
  });

  Uint8List frame(ZenithOutgoing m, {int version = 4}) => m.toFrame(version: version);

  test('answers get-all-info with every type, in chunks of at most 17 bytes, once a link is up', () {
    device.linkUp();
    final chunks = device.receive(frame(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll)));
    expect(chunks, isNotEmpty);
    expect(chunks.every((c) => c.length <= ZenithProtocol.maxDeviceToHostChunk), isTrue);
    final parsed = frames(chunks).map(ZenithMessages.parse).toList();
    expect(parsed.whereType<ZenithVersionInfo>().single.versionString, '0.1.38');
    expect(parsed.whereType<ZenithBatteryInfo>().single.percent, 80);
    expect(parsed.whereType<ZenithSerialNumber>().single.serial, hasLength(14));
    expect(parsed.whereType<ZenithActivationStatus>().single.activated, isTrue);
    expect(device.state.framesReceived, 1);
    expect(device.state.log.where((e) => e.direction == ZenithVirtualDirection.toApp), isNotEmpty);
  });

  test('sends nothing while no link is open, but still records what it was told', () {
    final chunks = device.receive(frame(ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery)));
    expect(chunks, isEmpty);
    expect(device.linked, isFalse);
    expect(device.state.framesReceived, 1);
  });

  test('reassembles a frame the app wrote in 20-byte pieces', () {
    device.linkUp();
    final bytes = frame(
      ZenithMessages.switchFields([const ZenithField('SPD', 'km/h', '32.4'), const ZenithField('HR', 'bpm', '151')]),
    );
    for (var i = 0; i < bytes.length; i += 20) {
      device.receive(Uint8List.sublistView(bytes, i, i + 20 > bytes.length ? bytes.length : i + 20));
    }
    expect(device.state.switchFields.map((f) => f.name), ['SPD', 'HR']);
    expect(device.state.switchFields.first.value, '32.4');
    expect(device.state.framesReceived, 1);
  });

  test('a bad CRC is dropped, counted and warned about', () {
    device.linkUp();
    final bytes = frame(ZenithMessages.activityProgress(40));
    bytes[4] ^= 0xFF;
    device.receive(bytes);
    expect(device.state.progressPercent, isNull);
    expect(device.state.crcErrors, 1);
    expect(device.state.warnings.any((w) => w.contains('CRC')), isTrue);
  });

  group('notification popup (0x05)', () {
    test('decodes the app name and title into the state and the JSON', () {
      device.linkUp();
      device.receive(frame(ZenithMessages.notification('Engyne', 'Off route - turn around')));
      final n = device.state.notification!;
      expect(n.appName, 'Engyne');
      expect(n.title, 'Off route - turn around');
      expect(n.shownAt, clock);
      expect(device.state.warnings, isEmpty);
      expect(device.state.log.last.summary, contains('notification'));
      final json = jsonDecode(device.stateToJsonString()) as Map<String, Object?>;
      expect(json['notification'], {
        'appName': 'Engyne',
        'title': 'Off route - turn around',
        'shownAtMs': clock.millisecondsSinceEpoch,
      });
    });

    test('a newer notification replaces the older one and UTF-8 survives', () {
      device.linkUp();
      device.receive(frame(ZenithMessages.notification('A', 'one')));
      clock = clock.add(const Duration(seconds: 2));
      device.receive(frame(ZenithMessages.notification('Å', 'Rute ø æ å ä ö ü')));
      expect(device.state.notification?.appName, 'Å');
      expect(device.state.notification?.title, 'Rute ø æ å ä ö ü');
      expect(device.state.notification?.shownAt, clock);
    });

    test('over-cap strings are accepted but warned about; trailing bytes are warned about', () {
      device.linkUp();
      List<int> raw(String app, String title, [List<int> extra = const []]) {
        final a = utf8.encode(app);
        final t = utf8.encode(title);
        return [0, a.length, ...a, (t.length >> 8) & 0xFF, t.length & 0xFF, ...t, ...extra];
      }

      device.receive(frame(ZenithOutgoing(ZenithProtocol.cmdNotification, Uint8List.fromList(raw('A' * 30, 'ok')))));
      expect(device.state.warnings.any((w) => w.contains('app name is 30 bytes')), isTrue);
      expect(device.state.notification?.appName, 'A' * 30);
      device.receive(
        frame(ZenithOutgoing(ZenithProtocol.cmdNotification, Uint8List.fromList(raw('App', 'T' * 90)))),
      );
      expect(device.state.warnings.any((w) => w.contains('title is 90 bytes')), isTrue);
      device.receive(
        frame(ZenithOutgoing(ZenithProtocol.cmdNotification, Uint8List.fromList(raw('App', 'ok', [1, 2])))),
      );
      expect(device.state.warnings.any((w) => w.contains('2 unexpected byte')), isTrue);
    });

    test('a truncated payload is a malformed-frame warning and changes nothing', () {
      device.linkUp();
      // Declares a 9-byte app name but carries 2.
      device.receive(frame(ZenithOutgoing(ZenithProtocol.cmdNotification, Uint8List.fromList([0, 9, 65, 66]))));
      expect(device.state.notification, isNull);
      expect(device.state.warnings.any((w) => w.contains('Malformed')), isTrue);
    });

    test('invalid UTF-8 is warned about and clearDisplay removes the notification', () {
      device.linkUp();
      device.receive(
        frame(ZenithOutgoing(ZenithProtocol.cmdNotification, Uint8List.fromList([0, 1, 0xC3, 0, 1, 0x41]))),
      );
      expect(device.state.warnings.any((w) => w.contains('not valid UTF-8')), isTrue);
      expect(device.state.notification, isNotNull);
      device.clearDisplay();
      expect(device.state.notification, isNull);
    });

    test('state equality and copyWith cover the notification', () {
      final a = ZenithVirtualNotification('Engyne', 'Off route', clock);
      expect(a, ZenithVirtualNotification('Engyne', 'Off route', clock));
      expect(a == ZenithVirtualNotification('Engyne', 'Other', clock), isFalse);
      expect(a.hashCode, ZenithVirtualNotification('Engyne', 'Off route', clock).hashCode);
      final s = const ZenithVirtualState().copyWith(notification: a);
      expect(s.notification, a);
      expect(s.copyWith(notification: null).notification, isNull);
      expect(s.copyWith(brightness: 10).notification, a);
      expect(s == s.copyWith(notification: null), isFalse);
    });
  });

  test('applies activity, navigation and popup messages to the state', () {
    device.linkUp();
    device.receive(frame(ZenithMessages.activityProgress(55)));
    device.receive(frame(ZenithMessages.activityTime(1, 3725)));
    device.receive(frame(ZenithMessages.navStart(3)));
    device.receive(frame(ZenithMessages.navRoute(const [ZenithPoint(1, 2), ZenithPoint(40, 30), ZenithPoint(90, 70)])));
    device.receive(frame(ZenithMessages.navPassed(2, 40, 30)));
    device.receive(frame(ZenithMessages.navInfo(ZenithNavIcon.continueSlightLeft, 'Bear left')));
    device.receive(frame(ZenithMessages.goalPopup('50 km')));
    final s = device.state;
    expect(s.progressPercent, 55);
    expect(s.activityState, ZenithActivityState.started);
    expect(s.elapsedSeconds, 3725);
    expect(s.routePoints, hasLength(3));
    expect(s.passedCount, 2);
    expect(s.turnText, 'Bear left');
    expect(s.popup?.text, '50 km');
    expect(s.warnings, isEmpty);
  });

  test('warns about a switch field sent faster than once a second', () {
    device.linkUp();
    final fields = ZenithMessages.switchFields([const ZenithField('SPD', 'km/h', '30')]);
    device.receive(frame(fields));
    clock = clock.add(const Duration(milliseconds: 300));
    device.receive(frame(fields));
    expect(device.state.warnings.any((w) => w.contains('1000 ms')), isTrue);
  });

  test('a protocol version it does not speak only gets the protected version reply, plus a warning', () {
    device.linkUp();
    final chunks = device.receive(frame(ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll), version: 9));
    final parsed = frames(chunks).map(ZenithMessages.parse).toList();
    expect(parsed.whereType<ZenithVersionInfo>(), hasLength(1));
    expect(device.state.warnings.any((w) => w.contains('not supported')), isTrue);
  });

  test('remote events come back as press then release chunks, and nothing without a link', () {
    expect(device.remoteEvent(ZenithRemoteButton.right, pressed: true), isEmpty);
    device.linkUp();
    final press = frames(device.remoteEvent(ZenithRemoteButton.right, pressed: true)).map(ZenithMessages.parse).single;
    expect(
      press,
      isA<ZenithButtonEvent>()
          .having((e) => e.button, 'button', ZenithRemoteButton.right)
          .having((e) => e.pressed, 'pressed', isTrue),
    );
    final both = frames(
      device.pressRemote(ZenithRemoteButton.left),
    ).map(ZenithMessages.parse).cast<ZenithButtonEvent>().toList();
    expect(both.map((e) => e.pressed), [true, false]);
    expect(both.every((e) => e.button == ZenithRemoteButton.left), isTrue);
  });

  test('setBattery clamps, updates the state and tells the app only while linked', () {
    expect(device.setBattery(150), isEmpty);
    expect(device.state.battery, 100);
    device.linkUp();
    final chunks = device.setBattery(15, charging: true);
    final info = frames(chunks).map(ZenithMessages.parse).single as ZenithBatteryInfo;
    expect(info.percent, 15);
    expect(info.charging, isTrue);
  });

  test('clearDisplay blanks the screen but keeps settings, counters and the log', () {
    device.linkUp();
    device.receive(frame(ZenithMessages.activityProgress(55)));
    device.receive(frame(ZenithMessages.setBrightness(70)));
    device.clearDisplay();
    expect(device.state.progressPercent, isNull);
    expect(device.state.brightness, 70);
    expect(device.state.framesReceived, 2);
    expect(device.state.log.last.summary, 'display cleared');
  });

  test('linkDown records why, setAvailable flips availability, reset returns to a fresh unit', () {
    device.linkUp(note: 'app connected');
    device.linkDown('link dropped from the viewer');
    expect(device.linked, isFalse);
    expect(device.state.linked, isFalse);
    expect(device.state.log.map((e) => e.summary), containsAll(['app connected', 'link dropped from the viewer']));
    device.setAvailable(false);
    expect(device.state.available, isFalse);
    device.receive(frame(ZenithMessages.activityProgress(9)));
    device.reset();
    expect(device.state, const ZenithVirtualState());
    expect(changes, isNotEmpty);
  });

  test('stateToJson is JSON-safe and carries what the viewer draws', () {
    device.linkUp();
    device.receive(frame(ZenithMessages.switchFields([const ZenithField('GAP', 's', '+12')])));
    device.receive(frame(ZenithMessages.activityTime(1, 60)));
    device.receive(frame(ZenithMessages.navRoute(const [ZenithPoint(5, 5), ZenithPoint(50, 40)])));
    device.receive(frame(ZenithMessages.navPassed(1, 5, 5)));
    device.receive(frame(ZenithMessages.navInfo(ZenithNavIcon.arriveLeft, 'Arrived')));
    device.receive(frame(ZenithMessages.goalPopup('Done')));
    device.receive(frame(ZenithMessages.aiReminder(name: 'PWR', value: '250', status: 1)));
    device.receive(
      frame(ZenithMessages.dashboardFields(leftFieldId: 3, leftValue: 31.5, rightFieldId: 5, rightValue: 150)),
    );
    device.receive(frame(ZenithMessages.layoutSetModules(0, const [ZenithModulePlacement(0x01, false, 10, 20)])));
    final json = jsonDecode(device.stateToJsonString()) as Map<String, Object?>;
    expect(json['serverNowMs'], clock.millisecondsSinceEpoch);
    expect((json['switchFields'] as List).single, {'name': 'GAP', 'unit': 's', 'value': '+12'});
    expect(json['activityState'], 'started');
    expect(json['activityReceivedAtMs'], clock.millisecondsSinceEpoch);
    expect(json['routePoints'], [
      [5, 5],
      [50, 40],
    ]);
    expect(json['lastPassed'], [5, 5]);
    expect(json['turnIconName'], 'arriveLeft');
    expect((json['popup'] as Map)['text'], 'Done');
    expect((json['aiReminder'] as Map)['name'], 'PWR');
    expect((json['dashboard'] as Map)['leftValue'], 31.5);
    expect(((json['layout'] as Map)['0'] as Map)['1'], {'visible': false, 'x': 10, 'y': 20});
    expect((json['layoutDefaults'] as Map).containsKey('15'), isTrue);
    expect(
      (json['log'] as List).first,
      isA<Map>().having((m) => m.keys, 'keys', containsAll(['timeMs', 'direction', 'hex', 'summary'])),
    );
    expect(json['linked'], isTrue);
  });

  test('stateToJson with an empty unit has nulls where there is nothing', () {
    final json = device.stateToJson();
    expect(json['popup'], isNull);
    expect(json['aiReminder'], isNull);
    expect(json['dashboard'], isNull);
    expect(json['turnIconName'], isNull);
    expect(json['lastPassed'], isNull);
  });

  test('an average-status update records when it arrived, so a viewer can hide it after a few seconds', () {
    device.linkUp();
    expect(device.stateToJson()['averageStatusAtMs'], isNull);
    device.receive(frame(ZenithMessages.averageStatus([1, 2, 0, 0, 0, 0])));
    expect(device.state.averageStatus, [1, 2, 0, 0, 0, 0]);
    expect(device.state.averageStatusAt, clock);
    expect(device.stateToJson()['averageStatusAtMs'], clock.millisecondsSinceEpoch);
    clock = clock.add(const Duration(seconds: 7));
    device.receive(frame(ZenithMessages.averageStatus([0, 0, 0, 2, 0, 0])));
    expect(device.state.averageStatusAt, clock);
  });

  test('the default layout puts the main modules where the vendor app guide shows them', () {
    final json = device.stateToJson()['layoutDefaults'] as Map;
    Map at(int id) => json['$id'] as Map;
    expect([at(0x0F)['x'], at(0x0F)['y']], [19, 42], reason: 'Navigation');
    expect([at(0x09)['x'], at(0x09)['y']], [282, 2], reason: 'Direction Prompt');
    expect([at(0x0E)['x'], at(0x0E)['y']], [490, 31], reason: 'Track');
    expect([at(0x07)['x'], at(0x07)['y']], [8, 158], reason: 'Indicator Bar');
    expect([at(0x05)['x'], at(0x05)['y']], [19, 424], reason: 'Info Bar');
    expect([for (var id = 1; id <= 4; id++) at(id)['x']], [142, 263, 385, 506]);
    expect([for (var id = 1; id <= 4; id++) at(id)['y']], [424, 424, 424, 424]);
  });

  group('UI modes and the remote', () {
    ZenithUiModeInfo? modeIn(List<ZenithFrame> fs) =>
        fs.map(ZenithMessages.parse).whereType<ZenithUiModeInfo>().firstOrNull;

    test('the app setting the UI mode (0x01/0x06) updates the state and is not echoed', () {
      device.linkUp();
      final chunks = device.receive(frame(ZenithMessages.setUiMode(1)));
      expect(chunks, isEmpty);
      expect(device.state.uiMode, 1);
      expect(changes.last.uiMode, 1);
      // The builder clamps, so write the out-of-range value by hand.
      device.receive(
        ZenithFrame.encode(
          command: ZenithProtocol.cmdSetDeviceInfo,
          data: Uint8List.fromList([ZenithProtocol.setUiMode, 9]),
        ),
      );
      expect(device.state.uiMode, 2, reason: 'clamped to the last mode');
      expect(device.state.warnings.any((w) => w.contains('outside 0 to 2')), isTrue);
    });

    test('with remoteSwitchesMode off a right press only sends the button events', () {
      device.linkUp();
      expect(device.remoteSwitchesMode, isFalse);
      final events = frames([
        ...device.remoteEvent(ZenithRemoteButton.right, pressed: true),
        ...device.remoteEvent(ZenithRemoteButton.right, pressed: false),
      ]).map(ZenithMessages.parse).toList();
      expect(events, everyElement(isA<ZenithButtonEvent>()));
      expect(device.state.uiMode, 0);
    });

    test('with remoteSwitchesMode on a right press sends the button event then the new UI mode, cycling 0-1-2-0', () {
      device.linkUp();
      device.remoteSwitchesMode = true;
      final seen = <int>[];
      for (var i = 0; i < 4; i++) {
        final press = frames(device.remoteEvent(ZenithRemoteButton.right, pressed: true)).map(ZenithMessages.parse).toList();
        expect(press, hasLength(2));
        expect(press.first, isA<ZenithButtonEvent>().having((e) => e.pressed, 'pressed', isTrue));
        seen.add((press.last as ZenithUiModeInfo).mode);
        expect(device.state.uiMode, seen.last);
        // The release never changes the mode again.
        final release = frames(device.remoteEvent(ZenithRemoteButton.right, pressed: false)).map(ZenithMessages.parse);
        expect(release.single, isA<ZenithButtonEvent>().having((e) => e.pressed, 'pressed', isFalse));
      }
      expect(seen, [1, 2, 0, 1]);
      expect(device.state.log.any((e) => e.summary.contains('UI mode changed on the glasses')), isTrue);
    });

    test('the left button never switches the mode, even with remoteSwitchesMode on', () {
      device.linkUp();
      device.remoteSwitchesMode = true;
      final events = frames(device.remoteEvent(ZenithRemoteButton.left, pressed: true)).map(ZenithMessages.parse);
      expect(events.single, isA<ZenithButtonEvent>());
      expect(device.state.uiMode, 0);
    });

    test('with no link the mode still changes on the unit but nothing is sent', () {
      device.remoteSwitchesMode = true;
      expect(device.remoteEvent(ZenithRemoteButton.right, pressed: true), isEmpty);
      expect(device.state.uiMode, 1);
    });

    test('changeUiMode pushes the info frame only when the mode changes, clamps, and needs a link to send', () {
      expect(device.changeUiMode(2), isEmpty);
      expect(device.state.uiMode, 2);
      device.linkUp();
      expect(modeIn(frames(device.changeUiMode(1)))?.mode, 1);
      expect(device.changeUiMode(1), isEmpty, reason: 'already in that mode');
      expect(modeIn(frames(device.changeUiMode(99)))?.mode, 2, reason: 'clamped');
      expect(modeIn(frames(device.changeUiMode(-4)))?.mode, 0, reason: 'clamped');
    });

    test('a UI mode pushed by the unit is what a later get-device-info answers', () {
      device.linkUp();
      device.changeUiMode(2);
      final info = frames(device.receive(frame(ZenithMessages.getDeviceInfo(ZenithProtocol.infoUiMode))));
      expect(modeIn(info)?.mode, 2);
    });

    test('remoteSwitchesMode is a unit option: it survives reset, shows in the JSON and notifies on change', () {
      expect(device.stateToJson()['remoteSwitchesMode'], isFalse);
      changes.clear();
      device.remoteSwitchesMode = true;
      expect(changes, hasLength(1));
      device.remoteSwitchesMode = true;
      expect(changes, hasLength(1), reason: 'no change, no notification');
      device.reset();
      expect(device.remoteSwitchesMode, isTrue);
      expect(device.stateToJson()['remoteSwitchesMode'], isTrue);
      expect(ZenithVirtualDevice(remoteSwitchesMode: true).remoteSwitchesMode, isTrue);
    });

    test('display status and a layout set for the active mode land in the state', () {
      device.linkUp();
      device.receive(frame(ZenithMessages.setUiMode(1)));
      device.receive(frame(ZenithMessages.setDisplayStatus(0x18)));
      expect(device.state.displayStatusBits, 0x18);
      expect(device.stateToJson()['displayStatusBits'], 0x18);
      device.receive(frame(ZenithMessages.layoutSetModules(1, [const ZenithModulePlacement(0x03, true, 200, 60)])));
      final layout = device.stateToJson()['layout'] as Map;
      expect((layout['1'] as Map)['3'], {'visible': true, 'x': 200, 'y': 60});
      expect(device.state.layoutOverrides[0x03]?.x, 200, reason: 'overrides are for the active mode');
    });
  });
}
