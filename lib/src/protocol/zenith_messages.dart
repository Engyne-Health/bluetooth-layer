import 'dart:convert';
import 'dart:typed_data';

import 'zenith_frame.dart';
import 'zenith_protocol.dart';

/// A host-to-device message: a command byte and its data field. Wrap it in a frame with [toFrame].
class ZenithOutgoing {
  final int command;
  final Uint8List data;

  const ZenithOutgoing(this.command, this.data);

  Uint8List toFrame({int version = ZenithProtocol.version}) =>
      ZenithFrame.encode(command: command, data: data, version: version);

  @override
  String toString() => 'ZenithOutgoing(cmd 0x${command.toRadixString(16)} ${data.length}B)';
}

/// One entry of a switch-field update: name (<= 25 bytes), unit (<= 10) and value (<= 10), UTF-8.
class ZenithField {
  final String name;
  final String unit;
  final String value;

  const ZenithField(this.name, this.unit, this.value);
}

/// A point in the 130 x 80 navigation area.
class ZenithPoint {
  final int x;
  final int y;

  const ZenithPoint(this.x, this.y);
}

/// Position and visibility of one layout module (screen is 640 x 480).
class ZenithModulePlacement {
  final int moduleId;
  final bool visible;
  final int x;
  final int y;

  const ZenithModulePlacement(this.moduleId, this.visible, this.x, this.y);
}

/// Unit of the time-sync timestamp. The page does not say; seconds is the working assumption (plan 9.1 row 4).
enum ZenithTimeUnit { seconds, milliseconds }

/// UTF-8 bytes of [text], cut so that no more than [maxBytes] are used and never in the middle of a character.
Uint8List zenithUtf8Truncated(String text, int maxBytes) {
  final out = BytesBuilder(copy: false);
  var used = 0;
  for (final rune in text.runes) {
    final bytes = utf8.encode(String.fromCharCode(rune));
    if (used + bytes.length > maxBytes) break;
    out.add(bytes);
    used += bytes.length;
  }
  return out.toBytes();
}

/// Builders for host-to-device messages and a parser for device-to-host frames.
abstract final class ZenithMessages {
  // ---- Get / set device info -------------------------------------------------------------------------------------

  /// Ask for one kind of device info (`ZenithProtocol.infoAll` for everything).
  static ZenithOutgoing getDeviceInfo(int type) =>
      ZenithOutgoing(ZenithProtocol.cmdGetDeviceInfo, Uint8List.fromList([type & 0xFF]));

  static ZenithOutgoing setVolume(int percent) => _set(ZenithProtocol.setVolume, [percent.clamp(0, 100)]);

  static ZenithOutgoing setBrightness(int percent) => _set(ZenithProtocol.setBrightness, [percent.clamp(1, 100)]);

  /// 8-byte big-endian Unix timestamp. Seconds by default; the unit is parameterised until confirmed on a unit.
  static ZenithOutgoing syncTime(DateTime time, {ZenithTimeUnit unit = ZenithTimeUnit.seconds}) {
    final value = unit == ZenithTimeUnit.seconds ? time.millisecondsSinceEpoch ~/ 1000 : time.millisecondsSinceEpoch;
    final bytes = ByteData(8)..setInt64(0, value, Endian.big);
    return _set(ZenithProtocol.setTime, bytes.buffer.asUint8List());
  }

  /// [mode] is `ZenithProtocol.uiMode1` / `uiMode2` / `uiMode3` (0-2).
  static ZenithOutgoing setUiMode(int mode) => _set(ZenithProtocol.setUiMode, [mode.clamp(0, 2)]);

  /// [mask] is an OR of the `ZenithProtocol.display*` bits (reserved bits are cleared).
  static ZenithOutgoing setDisplayStatus(int mask) => _set(ZenithProtocol.setDisplayStatus, [mask & 0x1F]);

  static ZenithOutgoing _set(int sub, List<int> args) =>
      ZenithOutgoing(ZenithProtocol.cmdSetDeviceInfo, Uint8List.fromList([sub, ...args]));

  // ---- Activity data ---------------------------------------------------------------------------------------------

  /// 0x02/0x06 switch fields, one entry per field. Empty strings are sent with length 0 (not displayed).
  static ZenithOutgoing switchFields(List<ZenithField> fields) {
    final out = BytesBuilder(copy: false)..addByte(ZenithProtocol.activitySwitchField);
    for (final f in fields) {
      for (final part in [
        zenithUtf8Truncated(f.name, ZenithProtocol.switchFieldNameMax),
        zenithUtf8Truncated(f.unit, ZenithProtocol.switchFieldUnitMax),
        zenithUtf8Truncated(f.value, ZenithProtocol.switchFieldValueMax),
      ]) {
        out.addByte(part.length);
        out.add(part);
      }
    }
    return ZenithOutgoing(ZenithProtocol.cmdActivityData, out.toBytes());
  }

  /// 0x02/0x00 field values, in field order. A null value is sent as length 0xFF (not displayed). The page gives
  /// no field ID in this sub-command, so v1 of Engyne does not use it (plan 9.1 row 2).
  static ZenithOutgoing fieldValues(List<String?> values) {
    final out = BytesBuilder(copy: false)..addByte(ZenithProtocol.activityFieldValue);
    for (final v in values) {
      if (v == null) {
        out.addByte(ZenithProtocol.lengthNotDisplayed);
        continue;
      }
      final bytes = zenithUtf8Truncated(v, ZenithProtocol.fieldValueMax);
      out.addByte(bytes.length);
      out.add(bytes);
    }
    return ZenithOutgoing(ZenithProtocol.cmdActivityData, out.toBytes());
  }

  /// 0x02/0x01 goal-achieved popup (text up to 255 UTF-8 bytes; encoding is unstated on the page).
  static ZenithOutgoing goalPopup(String text) {
    final bytes = zenithUtf8Truncated(text, 255);
    return ZenithOutgoing(
      ZenithProtocol.cmdActivityData,
      Uint8List.fromList([ZenithProtocol.activityGoalPopup, bytes.length, ...bytes]),
    );
  }

  /// 0x05 notification popup: 2-byte big-endian app-name length, the app name, a 2-byte title length and the
  /// title (UTF-8; the page does not state the encoding). The page says this is only used on Android; iOS shows
  /// notifications through ANCS instead. Both strings are truncated to
  /// [ZenithProtocol.notificationAppNameMax] / [ZenithProtocol.notificationTitleMax] bytes (guesses) on a
  /// character boundary.
  static ZenithOutgoing notification(String appName, String title) {
    final app = zenithUtf8Truncated(appName, ZenithProtocol.notificationAppNameMax);
    final text = zenithUtf8Truncated(title, ZenithProtocol.notificationTitleMax);
    return ZenithOutgoing(
      ZenithProtocol.cmdNotification,
      Uint8List.fromList([
        (app.length >> 8) & 0xFF,
        app.length & 0xFF,
        ...app,
        (text.length >> 8) & 0xFF,
        text.length & 0xFF,
        ...text,
      ]),
    );
  }

  /// 0x02/0x02 dashboard fields: field ID plus IEEE 754 float for left and right (the field table is not in the page).
  static ZenithOutgoing dashboardFields({
    required int leftFieldId,
    required double leftValue,
    required int rightFieldId,
    required double rightValue,
  }) {
    final bytes = ByteData(11)
      ..setUint8(0, ZenithProtocol.activityDashboardFields)
      ..setUint8(1, leftFieldId & 0xFF)
      ..setFloat32(2, leftValue, Endian.big)
      ..setUint8(6, rightFieldId & 0xFF)
      ..setFloat32(7, rightValue, Endian.big);
    return ZenithOutgoing(ZenithProtocol.cmdActivityData, bytes.buffer.asUint8List());
  }

  /// 0x02/0x03 average-change indicators: six values, each 0 = no change, 1 = up, 2 = down (variable fields 1-4,
  /// then dashboard fields 1-2).
  static ZenithOutgoing averageStatus(List<int> six) {
    if (six.length != 6) throw ArgumentError.value(six.length, 'six', 'expected 6 statuses');
    return ZenithOutgoing(
      ZenithProtocol.cmdActivityData,
      Uint8List.fromList([ZenithProtocol.activityAverageUpdate, ...six.map((s) => s.clamp(0, 2))]),
    );
  }

  static ZenithOutgoing activityProgress(int percent) => ZenithOutgoing(
    ZenithProtocol.cmdActivityData,
    Uint8List.fromList([ZenithProtocol.activityProgress, percent.clamp(0, 100)]),
  );

  /// 0x02/0x05 activity state (`ZenithProtocol.activityEnded` / `Started` / `Paused`) and elapsed seconds.
  static ZenithOutgoing activityTime(int state, int elapsedSeconds) {
    final bytes = ByteData(6)
      ..setUint8(0, ZenithProtocol.activityTime)
      ..setUint8(1, state.clamp(0, 2))
      ..setUint32(2, elapsedSeconds.clamp(0, 0xFFFFFFFF), Endian.big);
    return ZenithOutgoing(ZenithProtocol.cmdActivityData, bytes.buffer.asUint8List());
  }

  // ---- AI ----------------------------------------------------------------------------------------------------------

  /// 0x03/0x0A (button) or 0x0B (auto) reminder: name (<= 25 bytes), value (<= 10), status 0/1/2. A null name or
  /// value is sent as length 0xFF.
  static ZenithOutgoing aiReminder({String? name, String? value, int status = 0, bool auto = false}) {
    final out = BytesBuilder(copy: false)
      ..addByte(auto ? ZenithProtocol.aiReminderAuto : ZenithProtocol.aiReminderButton);
    void part(String? s, int max) {
      if (s == null) {
        out.addByte(ZenithProtocol.lengthNotDisplayed);
        return;
      }
      final bytes = zenithUtf8Truncated(s, max);
      out.addByte(bytes.length);
      out.add(bytes);
    }

    part(name, ZenithProtocol.switchFieldNameMax);
    part(value, ZenithProtocol.switchFieldValueMax);
    out.addByte(status.clamp(0, 2));
    return ZenithOutgoing(ZenithProtocol.cmdAiData, out.toBytes());
  }

  // ---- Virtual button ----------------------------------------------------------------------------------------------

  /// A press sent from the app to the glasses: `ZenithProtocol.appButtonLeft` / `Right` / `Power`.
  static ZenithOutgoing virtualButtonFromApp(int button) => ZenithOutgoing(
    ZenithProtocol.cmdVirtualButton,
    Uint8List.fromList([ZenithProtocol.buttonFromApp, button.clamp(1, 3)]),
  );

  // ---- Navigation --------------------------------------------------------------------------------------------------

  /// 0x08/0x00 start. [totalCoordinates] is one byte on the wire (clamped to 255; see plan 9.1 row 6).
  static ZenithOutgoing navStart(int totalCoordinates) => ZenithOutgoing(
    ZenithProtocol.cmdNavigation,
    Uint8List.fromList([ZenithProtocol.navStartEnd, 0x01, totalCoordinates.clamp(0, 255)]),
  );

  static ZenithOutgoing navEnd() =>
      ZenithOutgoing(ZenithProtocol.cmdNavigation, Uint8List.fromList([ZenithProtocol.navStartEnd, 0x00, 0x00]));

  /// 0x08/0x01 full route: 1 to 1024 points; coordinates are clamped into 0..130 x 0..80.
  static ZenithOutgoing navRoute(List<ZenithPoint> points) {
    if (points.isEmpty || points.length > ZenithProtocol.navMaxPoints) {
      throw ArgumentError.value(points.length, 'points', 'must be 1..${ZenithProtocol.navMaxPoints}');
    }
    final bytes = Uint8List(3 + points.length * 2);
    bytes[0] = ZenithProtocol.navFullRoute;
    bytes[1] = (points.length >> 8) & 0xFF;
    bytes[2] = points.length & 0xFF;
    for (var i = 0; i < points.length; i++) {
      bytes[3 + i * 2] = points[i].x.clamp(0, ZenithProtocol.navWidth);
      bytes[4 + i * 2] = points[i].y.clamp(0, ZenithProtocol.navHeight);
    }
    return ZenithOutgoing(ZenithProtocol.cmdNavigation, bytes);
  }

  /// 0x08/0x02 passed route: how many points are behind the rider and the last passed point.
  static ZenithOutgoing navPassed(int passedCount, int x, int y) {
    final count = passedCount.clamp(1, ZenithProtocol.navMaxPoints);
    return ZenithOutgoing(
      ZenithProtocol.cmdNavigation,
      Uint8List.fromList([
        ZenithProtocol.navPassedRoute,
        (count >> 8) & 0xFF,
        count & 0xFF,
        x.clamp(0, ZenithProtocol.navWidth),
        y.clamp(0, ZenithProtocol.navHeight),
      ]),
    );
  }

  static ZenithOutgoing navRouteText(String text) => _navText(ZenithProtocol.navRouteText, text);

  static ZenithOutgoing navPositionText(String text) => _navText(ZenithProtocol.navPositionText, text);

  static ZenithOutgoing _navText(int sub, String text) {
    final bytes = zenithUtf8Truncated(text, 255);
    return ZenithOutgoing(ZenithProtocol.cmdNavigation, Uint8List.fromList([sub, bytes.length, ...bytes]));
  }

  /// 0x08/0x05 turn prompt: an icon ID (see [ZenithNavIcon]) and instruction text.
  static ZenithOutgoing navInfo(int iconId, String text) {
    final bytes = zenithUtf8Truncated(text, 255);
    return ZenithOutgoing(
      ZenithProtocol.cmdNavigation,
      Uint8List.fromList([ZenithProtocol.navInfo, iconId.clamp(0, 255), bytes.length, ...bytes]),
    );
  }

  // ---- Layout ------------------------------------------------------------------------------------------------------

  /// 0x09/0x00 set position and visibility of up to 255 modules for a UI [mode] (0-2).
  static ZenithOutgoing layoutSetModules(int mode, List<ZenithModulePlacement> modules) {
    if (modules.length > 255) throw ArgumentError.value(modules.length, 'modules', 'more than 255');
    final bytes = Uint8List(3 + modules.length * 6);
    bytes[0] = ZenithProtocol.layoutSet;
    bytes[1] = mode.clamp(0, 2);
    bytes[2] = modules.length;
    final view = ByteData.view(bytes.buffer);
    for (var i = 0; i < modules.length; i++) {
      final m = modules[i];
      if (m.moduleId < 0 || m.moduleId > 0xFE) throw ArgumentError.value(m.moduleId, 'moduleId', 'must be 0..0xFE');
      final o = 3 + i * 6;
      bytes[o] = m.moduleId;
      bytes[o + 1] = m.visible ? 1 : 0;
      view.setUint16(o + 2, m.x.clamp(0, ZenithProtocol.screenWidth), Endian.big);
      view.setUint16(o + 4, m.y.clamp(0, ZenithProtocol.screenHeight), Endian.big);
    }
    return ZenithOutgoing(ZenithProtocol.cmdLayout, bytes);
  }

  /// 0x09/0x01 get a module's placement (the request shape is inferred; the page only shows the reply).
  static ZenithOutgoing layoutGetModule(int mode, int moduleId) => ZenithOutgoing(
    ZenithProtocol.cmdLayout,
    Uint8List.fromList([ZenithProtocol.layoutGet, mode.clamp(0, 2), moduleId & 0xFF]),
  );

  /// 0x09/0x02 reset one module (0..0xFE) or, with `ZenithModules.all`, every module to the mode's default.
  static ZenithOutgoing layoutReset(int mode, int moduleId) => ZenithOutgoing(
    ZenithProtocol.cmdLayout,
    Uint8List.fromList([ZenithProtocol.layoutReset, mode.clamp(0, 2), moduleId & 0xFF]),
  );

  // ---- Parsing -----------------------------------------------------------------------------------------------------

  /// Turn a device-to-host frame into a typed value. Anything not understood (or too short) comes back as
  /// [ZenithUnknownFrame] with the raw frame kept.
  static ZenithIncoming parse(ZenithFrame frame) {
    final d = frame.data;
    if (frame.command == ZenithProtocol.cmdGetDeviceInfo && d.isNotEmpty) {
      final parsed = _parseInfo(d);
      if (parsed != null) return parsed;
    } else if (frame.command == ZenithProtocol.cmdVirtualButton &&
        d.length >= 2 &&
        d[0] == ZenithProtocol.buttonFromDevice &&
        d[1] >= ZenithProtocol.deviceLeftPressed &&
        d[1] <= ZenithProtocol.deviceRightReleased) {
      return ZenithButtonEvent(
        button: d[1] <= ZenithProtocol.deviceLeftReleased ? ZenithRemoteButton.left : ZenithRemoteButton.right,
        pressed: d[1] == ZenithProtocol.deviceLeftPressed || d[1] == ZenithProtocol.deviceRightPressed,
      );
    }
    return ZenithUnknownFrame(frame);
  }

  static ZenithIncoming? _parseInfo(Uint8List d) {
    switch (d[0]) {
      case ZenithProtocol.infoVersion when d.length >= 7:
        return ZenithVersionInfo(
          major: d[1],
          minor: d[2],
          patch: d[3],
          compileDate: DateTime(2000 + d[4], d[5].clamp(1, 12), d[6].clamp(1, 31)),
        );
      case ZenithProtocol.infoBattery when d.length >= 3:
        return ZenithBatteryInfo(percent: d[1], charging: d[2] == 1);
      case ZenithProtocol.infoBrightness when d.length >= 2:
        return ZenithBrightnessInfo(d[1]);
      case ZenithProtocol.infoVolume when d.length >= 2:
        return ZenithVolumeInfo(d[1]);
      case ZenithProtocol.infoSerial when d.length >= 2:
        return ZenithSerialNumber(String.fromCharCodes(d.sublist(1, d.length < 15 ? d.length : 15)));
      case ZenithProtocol.infoDisplayStatus when d.length >= 2:
        return ZenithDisplayStatus(d[1]);
      case ZenithProtocol.infoUiMode when d.length >= 2:
        return ZenithUiModeInfo(d[1]);
      case ZenithProtocol.infoSleepTimeout when d.length >= 3:
        return ZenithSleepTimeout((d[1] << 8) | d[2]);
      case ZenithProtocol.infoActivation when d.length >= 2:
        return ZenithActivationStatus(activated: d[1] == 1);
      case ZenithProtocol.infoAccessoryBinding when d.length >= 6:
        return ZenithAccessoryBinding(deviceType: d[1], groupId: (d[2] << 24) | (d[3] << 16) | (d[4] << 8) | d[5]);
      case ZenithProtocol.infoUnitSystem when d.length >= 2:
        return ZenithUnitSystem(imperial: d[1] == 1);
    }
    return null;
  }
}

/// A parsed device-to-host frame.
sealed class ZenithIncoming {
  const ZenithIncoming();
}

class ZenithVersionInfo extends ZenithIncoming {
  final int major;
  final int minor;
  final int patch;
  final DateTime compileDate;

  const ZenithVersionInfo({required this.major, required this.minor, required this.patch, required this.compileDate});

  String get versionString => '$major.$minor.$patch';
}

class ZenithBatteryInfo extends ZenithIncoming {
  final int percent;
  final bool charging;

  const ZenithBatteryInfo({required this.percent, required this.charging});
}

class ZenithBrightnessInfo extends ZenithIncoming {
  final int percent;

  const ZenithBrightnessInfo(this.percent);
}

class ZenithVolumeInfo extends ZenithIncoming {
  final int percent;

  const ZenithVolumeInfo(this.percent);
}

class ZenithSerialNumber extends ZenithIncoming {
  final String serial;

  const ZenithSerialNumber(this.serial);
}

/// Which UI elements are showing; bits are LSB first (music, call, message, left, right).
class ZenithDisplayStatus extends ZenithIncoming {
  final int bits;

  const ZenithDisplayStatus(this.bits);

  bool get music => bits & ZenithProtocol.displayMusic != 0;
  bool get call => bits & ZenithProtocol.displayCall != 0;
  bool get message => bits & ZenithProtocol.displayMessage != 0;
  bool get leftGauge => bits & ZenithProtocol.displayLeftGauge != 0;
  bool get rightGauge => bits & ZenithProtocol.displayRightGauge != 0;
}

class ZenithUiModeInfo extends ZenithIncoming {
  /// 0, 1 or 2 (read names: Standard, Dashboard, Focus).
  final int mode;

  const ZenithUiModeInfo(this.mode);
}

class ZenithSleepTimeout extends ZenithIncoming {
  final int seconds;

  const ZenithSleepTimeout(this.seconds);

  /// The page treats 5 seconds or less as "always on".
  bool get alwaysOn => seconds <= 5;
}

class ZenithActivationStatus extends ZenithIncoming {
  final bool activated;

  const ZenithActivationStatus({required this.activated});
}

class ZenithAccessoryBinding extends ZenithIncoming {
  final int deviceType;
  final int groupId;

  const ZenithAccessoryBinding({required this.deviceType, required this.groupId});

  bool get bound => groupId != 0;
}

class ZenithUnitSystem extends ZenithIncoming {
  final bool imperial;

  const ZenithUnitSystem({required this.imperial});
}

enum ZenithRemoteButton { left, right }

/// A press or release of the handlebar remote's left or right button (device to host 0x06/0x01).
class ZenithButtonEvent extends ZenithIncoming {
  final ZenithRemoteButton button;
  final bool pressed;

  const ZenithButtonEvent({required this.button, required this.pressed});
}

/// A frame this library does not interpret; the raw frame is kept.
class ZenithUnknownFrame extends ZenithIncoming {
  final ZenithFrame frame;

  const ZenithUnknownFrame(this.frame);
}
