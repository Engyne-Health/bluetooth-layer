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
}
