import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

ZenithFrame _frame(int command, List<int> data, {int version = 4}) =>
    ZenithFrame(version: version, command: command, data: Uint8List.fromList(data));

void main() {
  group('zenithUtf8Truncated', () {
    test('keeps short text and cuts ASCII at the limit', () {
      expect(zenithUtf8Truncated('Dist', 25), 'Dist'.codeUnits);
      expect(zenithUtf8Truncated('ABCDEFGHIJKL', 10), 'ABCDEFGHIJ'.codeUnits);
      expect(zenithUtf8Truncated('', 10), isEmpty);
    });

    test('never splits a multi-byte character', () {
      // 'å' is 2 bytes, '€' 3 bytes, a rocket emoji 4 bytes.
      expect(zenithUtf8Truncated('ååååå', 5), [0xC3, 0xA5, 0xC3, 0xA5]);
      expect(zenithUtf8Truncated('a€', 3), [0x61]); // 1 + 3 > 3
      expect(zenithUtf8Truncated('a€', 4), [0x61, 0xE2, 0x82, 0xAC]);
      expect(zenithUtf8Truncated('\u{1F680}', 3), isEmpty);
      expect(zenithUtf8Truncated('\u{1F680}x', 5), [0xF0, 0x9F, 0x9A, 0x80, 0x78]);
    });
  });

  group('device info and settings', () {
    test('getDeviceInfo builds the documented request', () {
      final m = ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll);
      expect(m.toFrame(version: 3), [0xE9, 0x87, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00]);
      expect(m.toString(), contains('ZenithOutgoing'));
    });

    test('brightness and volume are clamped', () {
      expect(ZenithMessages.setBrightness(0).data, [0x01, 1]);
      expect(ZenithMessages.setBrightness(500).data, [0x01, 100]);
      expect(ZenithMessages.setBrightness(60).data, [0x01, 60]);
      expect(ZenithMessages.setVolume(-5).data, [0x00, 0]);
      expect(ZenithMessages.setVolume(101).data, [0x00, 100]);
      expect(ZenithMessages.setVolume(40).command, ZenithProtocol.cmdSetDeviceInfo);
    });

    test('syncTime is 8-byte big-endian, seconds by default, milliseconds on request', () {
      final t = DateTime.fromMillisecondsSinceEpoch(1700000000123, isUtc: true);
      final s = ZenithMessages.syncTime(t).data;
      expect(s[0], ZenithProtocol.setTime);
      expect(s.length, 9);
      expect(ByteData.sublistView(s, 1).getInt64(0, Endian.big), 1700000000);
      final ms = ZenithMessages.syncTime(t, unit: ZenithTimeUnit.milliseconds).data;
      expect(ByteData.sublistView(ms, 1).getInt64(0, Endian.big), 1700000000123);
    });

    test('ui mode clamps, display status clears reserved bits', () {
      expect(ZenithMessages.setUiMode(1).data, [ZenithProtocol.setUiMode, 1]);
      expect(ZenithMessages.setUiMode(9).data, [ZenithProtocol.setUiMode, 2]);
      expect(ZenithMessages.setUiMode(-1).data, [ZenithProtocol.setUiMode, 0]);
      final mask = ZenithProtocol.displayMusic | ZenithProtocol.displayRightGauge | 0xE0;
      expect(ZenithMessages.setDisplayStatus(mask).data, [ZenithProtocol.setDisplayStatus, 0x11]);
    });
  });

  group('activity data', () {
    test('switchFields reproduces the page example data', () {
      final m = ZenithMessages.switchFields(const [
        ZenithField('Dist', 'Km', ''),
        ZenithField('SPD', 'km/h', ''),
        ZenithField('GRAD', '%', ''),
        ZenithField('LAP AVG SPD', 'km/h', ''),
      ]);
      expect(m.command, ZenithProtocol.cmdActivityData);
      expect(m.data.length, 46);
      expect(ZenithCrc16.compute(m.data), 0xE0E0);
      expect(m.toFrame(version: 3).sublist(0, 8), [0xE9, 0x87, 0x03, 0x02, 0xE0, 0xE0, 0x00, 0x2E]);
    });

    test('switchFields applies the 25/10/10 byte caps on character boundaries', () {
      final m = ZenithMessages.switchFields([ZenithField('N' * 40, 'u' * 20, 'ååååååååå')]);
      final d = m.data;
      expect(d[1], 25);
      expect(d[1 + 1 + 25], 10); // unit length
      final valueLenIndex = 1 + 1 + 25 + 1 + 10;
      expect(d[valueLenIndex], 10); // nine 'å' = 18 bytes, cut to five (10 bytes) on a character boundary
    });

    test('fieldValues: null means not displayed (0xFF), strings are capped at 10 bytes', () {
      final m = ZenithMessages.fieldValues(['12.3', null, '', '123456789012']);
      expect(m.data, [0x00, 4, ...'12.3'.codeUnits, 0xFF, 0, 10, ...'1234567890'.codeUnits]);
    });

    test('goalPopup is length-prefixed and capped at 255 bytes', () {
      final m = ZenithMessages.goalPopup('50 km');
      expect(m.data, [0x01, 5, ...'50 km'.codeUnits]);
      expect(ZenithMessages.goalPopup('x' * 400).data[1], 255);
    });

    test('notification is two big-endian length-prefixed UTF-8 strings under command 0x05', () {
      final m = ZenithMessages.notification('Engyne', 'Off route');
      expect(m.command, ZenithProtocol.cmdNotification);
      expect(m.data, [0, 6, ...'Engyne'.codeUnits, 0, 9, ...'Off route'.codeUnits]);
    });

    test('notification truncates to the caps on a character boundary and keeps UTF-8 intact', () {
      final long = ZenithMessages.notification('A' * 40, 'T' * 100);
      final d = ByteData.sublistView(long.data);
      expect(d.getUint16(0, Endian.big), ZenithProtocol.notificationAppNameMax);
      final titleAt = 2 + ZenithProtocol.notificationAppNameMax;
      expect(d.getUint16(titleAt, Endian.big), ZenithProtocol.notificationTitleMax);
      expect(long.data.length, 2 + 24 + 2 + 64);
      // 'å' is two bytes: 13 of them (26 bytes) must not be cut to 24 mid-character, nor split the 25th byte.
      final accents = ZenithMessages.notification('å' * 13, 'ø' * 40);
      final a = ByteData.sublistView(accents.data);
      expect(a.getUint16(0, Endian.big), 24); // 12 whole characters
      expect(utf8.decode(accents.data.sublist(2, 26)), 'å' * 12);
      expect(a.getUint16(26, Endian.big), 64); // 32 whole characters
      expect(utf8.decode(accents.data.sublist(28)), 'ø' * 32);
    });

    test('notification with empty strings is four zero length bytes', () {
      expect(ZenithMessages.notification('', '').data, [0, 0, 0, 0]);
    });

    test('an incoming 0x05 frame is parsed as an unknown frame, not a notification', () {
      final frame = ZenithFrame(version: 4, command: ZenithProtocol.cmdNotification, data: Uint8List.fromList([0, 0, 0, 0]));
      expect(ZenithMessages.parse(frame), isA<ZenithUnknownFrame>());
    });

    test('dashboardFields packs big-endian floats', () {
      final m = ZenithMessages.dashboardFields(leftFieldId: 3, leftValue: 25.5, rightFieldId: 5, rightValue: 142);
      final d = ByteData.sublistView(m.data);
      expect(m.data.length, 11);
      expect(d.getUint8(0), ZenithProtocol.activityDashboardFields);
      expect(d.getUint8(1), 3);
      expect(d.getFloat32(2, Endian.big), 25.5);
      expect(d.getUint8(6), 5);
      expect(d.getFloat32(7, Endian.big), 142);
    });

    test('averageStatus needs six values and clamps them', () {
      expect(ZenithMessages.averageStatus([0, 1, 2, 0, 1, 9]).data, [0x03, 0, 1, 2, 0, 1, 2]);
      expect(() => ZenithMessages.averageStatus([0, 1]), throwsArgumentError);
    });

    test('activityProgress and activityTime', () {
      expect(ZenithMessages.activityProgress(150).data, [0x04, 100]);
      expect(ZenithMessages.activityProgress(-1).data, [0x04, 0]);
      final t = ZenithMessages.activityTime(ZenithProtocol.activityPaused, 3661).data;
      expect(t.sublist(0, 2), [0x05, 0x02]);
      expect(ByteData.sublistView(t, 2).getUint32(0, Endian.big), 3661);
      expect(ZenithMessages.activityTime(7, -4).data, [0x05, 2, 0, 0, 0, 0]);
    });

    test('aiReminder: button vs auto, nulls become 0xFF, status clamped', () {
      final a = ZenithMessages.aiReminder(name: 'GAP', value: '+12', status: 1);
      expect(a.command, ZenithProtocol.cmdAiData);
      expect(a.data, [0x0A, 3, ...'GAP'.codeUnits, 3, ...'+12'.codeUnits, 1]);
      final b = ZenithMessages.aiReminder(auto: true, status: 5);
      expect(b.data, [0x0B, 0xFF, 0xFF, 2]);
    });

    test('virtualButtonFromApp', () {
      expect(ZenithMessages.virtualButtonFromApp(ZenithProtocol.appButtonRight).data, [0x00, 0x02]);
      expect(ZenithMessages.virtualButtonFromApp(0).data, [0x00, 1]);
      expect(ZenithMessages.virtualButtonFromApp(9).data, [0x00, 3]);
    });
  });

  group('navigation', () {
    test('start and end', () {
      expect(ZenithMessages.navStart(120).data, [0x00, 0x01, 120]);
      expect(ZenithMessages.navStart(900).data, [0x00, 0x01, 255]);
      expect(ZenithMessages.navEnd().data, [0x00, 0x00, 0x00]);
      expect(ZenithMessages.navEnd().command, ZenithProtocol.cmdNavigation);
    });

    test('route: count, coordinates clamped, bounds enforced', () {
      final m = ZenithMessages.navRoute(const [ZenithPoint(0, 0), ZenithPoint(130, 80), ZenithPoint(999, -3)]);
      expect(m.data, [0x01, 0x00, 0x03, 0, 0, 130, 80, 130, 0]);
      expect(() => ZenithMessages.navRoute(const []), throwsArgumentError);
      expect(
        () => ZenithMessages.navRoute([for (var i = 0; i < 1025; i++) const ZenithPoint(1, 1)]),
        throwsArgumentError,
      );
      final max = ZenithMessages.navRoute([for (var i = 0; i < 1024; i++) const ZenithPoint(1, 1)]);
      expect(max.data.sublist(0, 3), [0x01, 0x04, 0x00]);
    });

    test('passed route clamps count and coordinates', () {
      expect(ZenithMessages.navPassed(300, 10, 20).data, [0x02, 0x01, 0x2C, 10, 20]);
      expect(ZenithMessages.navPassed(0, 500, 500).data, [0x02, 0x00, 0x01, 130, 80]);
      expect(ZenithMessages.navPassed(5000, 1, 1).data.sublist(1, 3), [0x04, 0x00]);
    });

    test('texts and turn info', () {
      expect(ZenithMessages.navRouteText('Hills').data, [0x03, 5, ...'Hills'.codeUnits]);
      expect(ZenithMessages.navPositionText('Off route').data, [0x04, 9, ...'Off route'.codeUnits]);
      final info = ZenithMessages.navInfo(ZenithNavIcon.continueLeft, 'Left in 200 m');
      expect(info.data, [0x05, 7, 13, ...'Left in 200 m'.codeUnits]);
      expect(ZenithMessages.navInfo(999, 'x' * 400).data.sublist(0, 3), [0x05, 255, 255]);
    });
  });

  group('layout', () {
    test('set modules packs six bytes per module and clamps positions', () {
      final m = ZenithMessages.layoutSetModules(1, const [
        ZenithModulePlacement(0x01, true, 10, 20),
        ZenithModulePlacement(0x0F, false, 9999, 9999),
      ]);
      expect(m.command, ZenithProtocol.cmdLayout);
      expect(m.data, [
        0x00, 1, 2, //
        0x01, 1, 0, 10, 0, 20,
        0x0F, 0, 0x02, 0x80, 0x01, 0xE0,
      ]);
    });

    test('set modules validates ids and count', () {
      expect(
        () => ZenithMessages.layoutSetModules(0, const [ZenithModulePlacement(0xFF, true, 0, 0)]),
        throwsArgumentError,
      );
      expect(
        () => ZenithMessages.layoutSetModules(0, [
          for (var i = 0; i < 256; i++) const ZenithModulePlacement(1, true, 0, 0),
        ]),
        throwsArgumentError,
      );
      expect(ZenithMessages.layoutSetModules(7, const []).data, [0x00, 2, 0]);
    });

    test('get and reset', () {
      expect(ZenithMessages.layoutGetModule(2, ZenithModules.navigation.id).data, [0x01, 2, 0x0F]);
      expect(ZenithMessages.layoutReset(0, ZenithModules.all).data, [0x02, 0, 0xFF]);
    });
  });

  group('parse', () {
    test('version reply decodes 0.1.38 built 2025-03-28', () {
      final p = ZenithMessages.parse(_frame(0, [1, 0, 1, 0x26, 0x19, 3, 0x1C], version: 3));
      expect(p, isA<ZenithVersionInfo>());
      final v = p as ZenithVersionInfo;
      expect(v.versionString, '0.1.38');
      expect(v.compileDate, DateTime(2025, 3, 28));
    });

    test('battery, brightness, volume, serial', () {
      final b = ZenithMessages.parse(_frame(0, [2, 87, 1])) as ZenithBatteryInfo;
      expect((b.percent, b.charging), (87, true));
      expect((ZenithMessages.parse(_frame(0, [2, 10, 0])) as ZenithBatteryInfo).charging, isFalse);
      expect((ZenithMessages.parse(_frame(0, [3, 60])) as ZenithBrightnessInfo).percent, 60);
      expect((ZenithMessages.parse(_frame(0, [4, 35])) as ZenithVolumeInfo).percent, 35);
      final sn = ZenithMessages.parse(_frame(0, [5, ...'12345678901234'.codeUnits])) as ZenithSerialNumber;
      expect(sn.serial, '12345678901234');
      final short = ZenithMessages.parse(_frame(0, [5, ...'ABC'.codeUnits, ...'D'.codeUnits])) as ZenithSerialNumber;
      expect(short.serial, 'ABCD');
      final long = ZenithMessages.parse(_frame(0, [5, ...'1234567890123456789'.codeUnits])) as ZenithSerialNumber;
      expect(long.serial.length, 14);
    });

    test('display status bits', () {
      final s = ZenithMessages.parse(_frame(0, [6, 0x15])) as ZenithDisplayStatus;
      expect((s.music, s.call, s.message, s.leftGauge, s.rightGauge), (true, false, true, false, true));
      final t = ZenithMessages.parse(_frame(0, [6, 0x0A])) as ZenithDisplayStatus;
      expect((t.music, t.call, t.message, t.leftGauge, t.rightGauge), (false, true, false, true, false));
    });

    test('ui mode, sleep timeout, activation, binding, unit system', () {
      expect((ZenithMessages.parse(_frame(0, [7, 2])) as ZenithUiModeInfo).mode, 2);
      final timeout = ZenithMessages.parse(_frame(0, [8, 0x01, 0x2C])) as ZenithSleepTimeout;
      expect((timeout.seconds, timeout.alwaysOn), (300, false));
      expect((ZenithMessages.parse(_frame(0, [8, 0, 5])) as ZenithSleepTimeout).alwaysOn, isTrue);
      expect((ZenithMessages.parse(_frame(0, [9, 1])) as ZenithActivationStatus).activated, isTrue);
      expect((ZenithMessages.parse(_frame(0, [9, 0])) as ZenithActivationStatus).activated, isFalse);
      final bind = ZenithMessages.parse(_frame(0, [0x0A, 1, 0xDE, 0xAD, 0xBE, 0xEF])) as ZenithAccessoryBinding;
      expect((bind.deviceType, bind.groupId, bind.bound), (1, 0xDEADBEEF, true));
      expect((ZenithMessages.parse(_frame(0, [0x0A, 1, 0, 0, 0, 0])) as ZenithAccessoryBinding).bound, isFalse);
      expect((ZenithMessages.parse(_frame(0, [0x0B, 1])) as ZenithUnitSystem).imperial, isTrue);
      expect((ZenithMessages.parse(_frame(0, [0x0B, 0])) as ZenithUnitSystem).imperial, isFalse);
    });

    test('handlebar remote button events', () {
      ZenithButtonEvent ev(int code) => ZenithMessages.parse(_frame(6, [1, code])) as ZenithButtonEvent;
      expect((ev(1).button, ev(1).pressed), (ZenithRemoteButton.left, true));
      expect((ev(2).button, ev(2).pressed), (ZenithRemoteButton.left, false));
      expect((ev(3).button, ev(3).pressed), (ZenithRemoteButton.right, true));
      expect((ev(4).button, ev(4).pressed), (ZenithRemoteButton.right, false));
    });

    test('unknown and truncated frames are kept raw', () {
      expect(ZenithMessages.parse(_frame(0, [])), isA<ZenithUnknownFrame>());
      expect(ZenithMessages.parse(_frame(0, [0x7F, 1])), isA<ZenithUnknownFrame>());
      for (final data in [
        [1, 0, 1],
        [2, 5],
        [3],
        [4],
        [5],
        [6],
        [7],
        [8, 1],
        [9],
        [0x0A, 1, 0, 0],
        [0x0B],
      ]) {
        expect(ZenithMessages.parse(_frame(0, data)), isA<ZenithUnknownFrame>(), reason: '$data');
      }
      expect(ZenithMessages.parse(_frame(6, [1, 9])), isA<ZenithUnknownFrame>());
      expect(ZenithMessages.parse(_frame(6, [0, 1])), isA<ZenithUnknownFrame>());
      expect(ZenithMessages.parse(_frame(6, [1])), isA<ZenithUnknownFrame>());
      final raw = _frame(0x08, [1, 2, 3]);
      expect((ZenithMessages.parse(raw) as ZenithUnknownFrame).frame, same(raw));
    });
  });

  group('protocol constants', () {
    test('icon table lists 57 distinct IDs', () {
      expect(ZenithNavIcon.listed, hasLength(57));
      expect(ZenithNavIcon.listed.toSet(), hasLength(57));
      expect(ZenithNavIcon.listed.first, 2);
      expect(ZenithNavIcon.listed.last, 87);
    });

    test('modules and header constants', () {
      expect(ZenithModules.values, hasLength(18));
      expect(ZenithModules.values.map((m) => m.id), [for (var i = 0; i <= 0x11; i++) i]);
      expect(ZenithModules.track.width, 150);
      expect(ZenithProtocol.protocolId, 0xE987);
      expect(ZenithProtocol.headerSize, 8);
      expect(ZenithProtocol.version, 4);
    });
  });
}
