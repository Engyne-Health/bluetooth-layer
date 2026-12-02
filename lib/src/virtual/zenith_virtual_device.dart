import 'dart:convert';
import 'dart:typed_data';

import '../protocol/zenith_frame.dart';
import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import 'zenith_nav_icon_names.dart';
import 'zenith_virtual_layout.dart';
import 'zenith_virtual_state.dart';

/// Reads a frame's data field, throwing [FormatException] when it ends early (reported as a warning).
class _Reader {
  final Uint8List data;
  int pos = 0;

  _Reader(this.data);

  int get remaining => data.length - pos;
  bool get done => pos >= data.length;

  int u8() {
    if (pos >= data.length) throw const FormatException('data ends early');
    return data[pos++];
  }

  int u16() {
    final hi = u8();
    return (hi << 8) | u8();
  }

  int u32() {
    final hi = u16();
    return (hi << 16) | u16();
  }

  Uint8List bytes(int n) {
    if (remaining < n) throw FormatException('expected $n more bytes, only $remaining left');
    final out = Uint8List.sublistView(data, pos, pos + n);
    pos += n;
    return out;
  }
}

/// The behaviour of a Zenith-protocol glasses unit, in plain Dart (no Flutter, no Bluetooth, no sockets).
///
/// Bytes the app writes go in through [receive]; the notify chunks the unit would send back come out as the return
/// value (each at most 17 bytes, as the spec says). It answers get-device-info with real CRC-checked frames, decodes
/// every frame (reassembling the app's split writes), keeps what it was told in [state], and checks the spec's rules
/// as a unit would, recording each violation in `ZenithVirtualState.warnings` instead of failing.
///
/// Two things wrap it: `ZenithVirtualGlasses` (an in-process `ZenithTransport`, used by tests and the probe) and the
/// web simulator server (`ZenithSimulatorServer`, relaying over WebSockets to a browser page). It proves the
/// *protocol* is used correctly, not how the real glasses draw it: see docs/virtual-glasses.md.
class ZenithVirtualDevice {
  /// Protocol versions the virtual unit accepts (the page says 0x04 but its examples use 0x03; plan 9.1 row 1).
  static const Set<int> supportedVersions = {3, 4};

  static const int _maxWarnings = 100;
  static const int _maxLog = 200;
  static const Duration _fieldValueFloor = Duration(milliseconds: 500);
  static const Duration _switchFieldFloor = Duration(milliseconds: 1000);
  static const String _serial = 'ZV000000000001'; // 14 ASCII characters, as the spec says

  final DateTime Function() _now;
  final ZenithFrameDecoder _decoder = ZenithFrameDecoder();

  ZenithVirtualState _state = const ZenithVirtualState();
  bool _linked = false;
  int _lastVersion = ZenithProtocol.version;
  int _seenCrcErrors = 0;
  int _seenDroppedBytes = 0;
  DateTime? _lastFieldValueAt;
  DateTime? _lastSwitchFieldAt;

  /// Called with the new state after every change.
  void Function(ZenithVirtualState state)? onChanged;

  bool _remoteSwitchesMode;

  /// Whether a RIGHT remote press also cycles the unit's own UI mode (0 -> 1 -> 2 -> 0), as the firmware might: the
  /// app still gets the button event, and the unit pushes the new UI mode (`0x00` info type `0x07`) because the page
  /// says the device proactively sends info when it changes. Off by default (the page does not say what the remote's
  /// buttons do on the glasses; settle it on a unit with the probe). It is a unit option, not display state, so
  /// [reset] keeps it.
  bool get remoteSwitchesMode => _remoteSwitchesMode;

  set remoteSwitchesMode(bool value) {
    if (_remoteSwitchesMode == value) return;
    _remoteSwitchesMode = value;
    onChanged?.call(_state);
  }

  // Working state while one frame is handled (see [_handleFrame]) and the chunks produced meanwhile.
  ZenithVirtualState _s = const ZenithVirtualState();
  List<String> _pending = [];
  List<Uint8List> _replies = [];
  List<Uint8List> _out = [];
  String _summary = '';

  /// [now] is the clock used for rate checks, timestamps and the viewer (inject one in tests).
  ZenithVirtualDevice({DateTime Function()? now, bool remoteSwitchesMode = false})
    : _now = now ?? DateTime.now,
      _remoteSwitchesMode = remoteSwitchesMode;

  /// What the unit shows and has been told.
  ZenithVirtualState get state => _state;

  /// Whether a link is open: only then are frames sent to the app (and logged as sent).
  bool get linked => _linked;

  /// The unit's clock (the injected one, or the system clock).
  DateTime now() => _now();

  // ---- Link ----------------------------------------------------------------------------------------------------------

  /// An app connected: forget any half-received frame and the rate history, and mark the link open.
  void linkUp({String note = 'link up'}) {
    _decoder.reset();
    _lastFieldValueAt = null;
    _lastSwitchFieldAt = null;
    _linked = true;
    _update((s) => _withLog(s.copyWith(linked: true), ZenithVirtualDirection.note, '', note));
  }

  /// The link is gone (the app disconnected, or it dropped): [note] goes in the log.
  void linkDown(String note) {
    _linked = false;
    _update((s) => _withLog(s.copyWith(linked: false), ZenithVirtualDirection.note, '', note));
  }

  /// Whether the unit accepts connections (false = out of range or switched off). The owner drops any open link.
  void setAvailable(bool available) => _update((s) => s.copyWith(available: available));

  /// Back to a freshly powered-on unit: the display, settings, counters, warnings and log are all reset.
  void reset() {
    _decoder.reset();
    _seenCrcErrors = 0;
    _seenDroppedBytes = 0;
    _lastFieldValueAt = null;
    _lastSwitchFieldAt = null;
    _lastVersion = ZenithProtocol.version;
    _linked = false;
    _set(const ZenithVirtualState());
  }

  // ---- Bytes in, chunks out ------------------------------------------------------------------------------------------

  /// The app wrote [bytes] (any split of one or more frames). Returns the notify chunks to send back, in order.
  List<Uint8List> receive(Uint8List bytes) {
    _out = [];
    _update((s) => s.copyWith(bytesReceived: s.bytesReceived + bytes.length));
    final frames = _decoder.addChunk(bytes);
    final newCrc = _decoder.crcErrors - _seenCrcErrors;
    final newDropped = _decoder.droppedBytes - _seenDroppedBytes;
    _seenCrcErrors = _decoder.crcErrors;
    _seenDroppedBytes = _decoder.droppedBytes;
    if (newCrc > 0 || newDropped > 0) {
      _update(
        (s) => _withWarnings(s.copyWith(crcErrors: s.crcErrors + newCrc), [
          if (newCrc > 0) 'CRC mismatch on $newCrc frame(s) from the app: dropped, as a real unit would',
          if (newDropped > 0) '$newDropped byte(s) that are not part of a frame were discarded',
        ]),
      );
    }
    for (final frame in frames) {
      _handleFrame(frame);
    }
    return _takeOut();
  }

  // ---- Controls (what a person does to the unit) ------------------------------------------------------------------

  /// One event of the handlebar remote: `0x06/0x01` pressed or released. Returns the chunks to push to the app
  /// (empty when no link is open).
  List<Uint8List> remoteEvent(ZenithRemoteButton button, {required bool pressed}) {
    _out = [];
    final base = button == ZenithRemoteButton.left
        ? ZenithProtocol.deviceLeftPressed
        : ZenithProtocol.deviceRightPressed;
    _deliver(_frame(ZenithProtocol.cmdVirtualButton, [ZenithProtocol.buttonFromDevice, pressed ? base : base + 1]));
    if (_remoteSwitchesMode && pressed && button == ZenithRemoteButton.right) {
      _changeUiMode((_state.uiMode + 1) % 3, 'right remote button');
    }
    return _takeOut();
  }

  /// The UI mode is changed on the unit itself (0 Default/Standard, 1 Gauge/Dashboard, 2 Minimal/Focus), not by the
  /// app: the state changes and an open link is told with the `0x00` info reply for type `0x07`. Returns the chunks
  /// to push to the app (empty when no link is open or the mode is already [mode]).
  List<Uint8List> changeUiMode(int mode) {
    _out = [];
    _changeUiMode(mode.clamp(0, 2), 'the viewer');
    return _takeOut();
  }

  void _changeUiMode(int mode, String cause) {
    if (_state.uiMode == mode) return;
    _update((s) => _withLog(s.copyWith(uiMode: mode), ZenithVirtualDirection.note, '', 'UI mode changed on the glasses to $mode ($cause)'));
    _deliver(_frame(ZenithProtocol.cmdGetDeviceInfo, [ZenithProtocol.infoUiMode, mode]));
  }

  /// A full press and release in one go (the two events back to back).
  List<Uint8List> pressRemote(ZenithRemoteButton button) => [
    ...remoteEvent(button, pressed: true),
    ...remoteEvent(button, pressed: false),
  ];

  /// Change the battery reading (1 to 100). An open link is told, as a real unit pushes changes unasked.
  List<Uint8List> setBattery(int percent, {bool charging = false}) {
    _out = [];
    final p = percent.clamp(1, 100);
    _update((s) => s.copyWith(battery: p, charging: charging));
    _deliver(_frame(ZenithProtocol.cmdGetDeviceInfo, [ZenithProtocol.infoBattery, p, charging ? 1 : 0]));
    return _takeOut();
  }

  /// Blank the display: switch fields, values, progress, activity, route, turn prompt and popups. Settings, counters,
  /// warnings and the log stay.
  void clearDisplay() {
    _update(
      (s) => _withLog(
        s.copyWith(
          switchFields: const [],
          fieldValues: const [],
          progressPercent: null,
          activityState: ZenithActivityState.ended,
          elapsedSeconds: 0,
          activityReceivedAt: null,
          navActive: false,
          navExpectedPoints: 0,
          routePoints: const [],
          passedCount: 0,
          lastPassed: null,
          routeText: null,
          positionText: null,
          turnIconId: null,
          turnText: null,
          popup: null,
          notification: null,
          aiReminder: null,
          dashboard: null,
        ),
        ZenithVirtualDirection.note,
        '',
        'display cleared',
      ),
    );
  }

  List<Uint8List> _takeOut() {
    final out = _out;
    _out = [];
    return out;
  }

  /// Log a device-to-app frame and queue it as notify chunks of at most 17 bytes. Only while a link is open.
  void _deliver(Uint8List frame) {
    if (!_linked) return;
    final decoded = ZenithFrameDecoder().addChunk(frame);
    final summary = decoded.isEmpty ? 'frame' : _describe(decoded.first);
    _update((s) => _withLog(s, ZenithVirtualDirection.toApp, _hexOf(frame), summary));
    for (var i = 0; i < frame.length; i += ZenithProtocol.maxDeviceToHostChunk) {
      final end = i + ZenithProtocol.maxDeviceToHostChunk > frame.length
          ? frame.length
          : i + ZenithProtocol.maxDeviceToHostChunk;
      _out.add(Uint8List.fromList(frame.sublist(i, end)));
    }
  }

  // ---- Frame handling ----------------------------------------------------------------------------------------------

  void _handleFrame(ZenithFrame f) {
    final now = _now();
    _s = _state.copyWith(framesReceived: _state.framesReceived + 1, lastFrameAt: now);
    _pending = [];
    _replies = [];
    _summary = 'command 0x${f.command.toRadixString(16)}';
    final hex = _hexOf(ZenithFrame.encode(command: f.command, data: f.data, version: f.version));
    try {
      if (!supportedVersions.contains(f.version)) {
        _unsupportedVersion(f);
      } else {
        _lastVersion = f.version;
        _dispatch(f, now);
      }
    } on FormatException catch (e) {
      _warn('Malformed frame ($_summary): ${e.message}');
    }
    var next = _withWarnings(_s, _pending);
    next = _withLog(next, ZenithVirtualDirection.fromApp, hex, _summary);
    final replies = _replies;
    _replies = [];
    _set(next);
    for (final reply in replies) {
      _deliver(reply);
    }
  }

  void _dispatch(ZenithFrame f, DateTime now) {
    final r = _Reader(f.data);
    switch (f.command) {
      case ZenithProtocol.cmdGetDeviceInfo:
        _getInfo(r);
      case ZenithProtocol.cmdSetDeviceInfo:
        _setInfo(r, now);
      case ZenithProtocol.cmdActivityData:
        _activity(r, now);
      case ZenithProtocol.cmdAiData:
        _ai(r, now);
      case ZenithProtocol.cmdVirtualButton:
        _appButton(r, now);
      case ZenithProtocol.cmdNavigation:
        _nav(r);
      case ZenithProtocol.cmdLayout:
        _layout(r);
      case ZenithProtocol.cmdNotification:
        _notification(r, now);
      case ZenithProtocol.cmdAccessory:
      case ZenithProtocol.cmdContactLookup:
      case ZenithProtocol.cmdTest:
        _summary = 'command 0x${f.command.toRadixString(16)} (accepted, not simulated)';
      default:
        _summary = 'unknown command 0x${f.command.toRadixString(16)}';
        _warn('Unknown command 0x${f.command.toRadixString(16)}: not in the protocol page');
    }
  }

  /// A version the unit does not speak: only the two protected commands work (get device info, enter ADFU) so the
  /// app can prompt a firmware update; everything else is ignored. The reply is always in the unit's own version.
  void _unsupportedVersion(ZenithFrame f) {
    final isInfo = f.command == ZenithProtocol.cmdGetDeviceInfo;
    final isAdfu =
        f.command == ZenithProtocol.cmdSetDeviceInfo && f.data.isNotEmpty && f.data[0] == ZenithProtocol.setEnterAdfu;
    _summary = 'protocol version ${f.version} (command 0x${f.command.toRadixString(16)})';
    _warn(
      'Protocol version ${f.version} is not supported (unit speaks ${supportedVersions.join(' or ')}); only '
      'get-device-info and enter-ADFU are accepted',
    );
    if (isInfo) {
      _replies.add(
        _frame(
          ZenithProtocol.cmdGetDeviceInfo,
          _infoData(ZenithProtocol.infoVersion).first,
          version: ZenithProtocol.version,
        ),
      );
    } else if (isAdfu) {
      _warn('Enter-ADFU received: a real unit would drop into firmware-upgrade mode');
    }
  }

  // ---- 0x00 get device info ------------------------------------------------------------------------------------------

  void _getInfo(_Reader r) {
    final type = r.u8();
    _summary = 'get device info ${type == ZenithProtocol.infoAll ? 'all' : '0x${type.toRadixString(16)}'}';
    final data = _infoData(type);
    if (data.isEmpty) _warn('Unknown device-info type 0x${type.toRadixString(16)}');
    for (final d in data) {
      _replies.add(_frame(ZenithProtocol.cmdGetDeviceInfo, d));
    }
  }

  /// Reply data fields for an info request. "All" sends every type (the page lists six; the extra five are the
  /// documented get-only types, included so a client can read them from one request).
  List<Uint8List> _infoData(int type) {
    final s = _state;
    Uint8List d(List<int> b) => Uint8List.fromList(b);
    final byType = <int, Uint8List>{
      ZenithProtocol.infoVersion: d([ZenithProtocol.infoVersion, 0, 1, 38, 25, 3, 28]),
      ZenithProtocol.infoBattery: d([ZenithProtocol.infoBattery, s.battery, s.charging ? 1 : 0]),
      ZenithProtocol.infoBrightness: d([ZenithProtocol.infoBrightness, s.brightness]),
      ZenithProtocol.infoVolume: d([ZenithProtocol.infoVolume, s.volume]),
      ZenithProtocol.infoSerial: d([ZenithProtocol.infoSerial, ..._serial.codeUnits]),
      ZenithProtocol.infoDisplayStatus: d([ZenithProtocol.infoDisplayStatus, s.displayStatusBits]),
      ZenithProtocol.infoUiMode: d([ZenithProtocol.infoUiMode, s.uiMode]),
      ZenithProtocol.infoSleepTimeout: d([ZenithProtocol.infoSleepTimeout, 0, 30]),
      ZenithProtocol.infoActivation: d([ZenithProtocol.infoActivation, 1]),
      ZenithProtocol.infoAccessoryBinding: d([ZenithProtocol.infoAccessoryBinding, 0x01, 0, 0, 0, 0]),
      ZenithProtocol.infoUnitSystem: d([ZenithProtocol.infoUnitSystem, 0]),
    };
    if (type == ZenithProtocol.infoAll) return byType.values.toList();
    final one = byType[type];
    return one == null ? const [] : [one];
  }

  // ---- 0x01 set device info ------------------------------------------------------------------------------------------

  void _setInfo(_Reader r, DateTime now) {
    final sub = r.u8();
    switch (sub) {
      case ZenithProtocol.setVolume:
        final v = r.u8();
        _summary = 'set volume $v';
        if (v > 100) _warn('Volume $v is above 100');
        _s = _s.copyWith(volume: v.clamp(0, 100));
      case ZenithProtocol.setBrightness:
        final b = r.u8();
        _summary = 'set brightness $b';
        if (b < 1 || b > 100) _warn('Brightness $b is outside 1 to 100');
        _s = _s.copyWith(brightness: b.clamp(1, 100));
      case ZenithProtocol.setTime:
        final ts = ByteData.sublistView(r.bytes(8)).getInt64(0, Endian.big);
        _summary = 'sync time $ts';
        if (ts <= 0) _warn('Time sync value $ts is not a plausible Unix timestamp');
        if (ts > 100000000000) {
          _warn('Time sync value $ts looks like milliseconds; the page does not say the unit (plan 9.1 row 4)');
        }
        _s = _s.copyWith(syncedUnixTime: ts, timeSyncedAt: now);
      case ZenithProtocol.setFactoryReset:
        _summary = 'factory reset';
        _warn('Factory reset received: a real unit would wipe its settings and layout');
        _s = ZenithVirtualState(
          available: _s.available,
          linked: _s.linked,
          framesReceived: _s.framesReceived,
          bytesReceived: _s.bytesReceived,
          crcErrors: _s.crcErrors,
          lastFrameAt: _s.lastFrameAt,
          warnings: _s.warnings,
          log: _s.log,
        );
      case ZenithProtocol.setDisplayStatus:
        final bits = r.u8();
        _summary = 'set display status 0x${bits.toRadixString(16)}';
        if (bits & 0xE0 != 0) _warn('Display status 0x${bits.toRadixString(16)} sets reserved bits');
        _s = _s.copyWith(displayStatusBits: bits & 0x1F);
      case ZenithProtocol.setEnterAdfu:
        _summary = 'enter ADFU';
        _warn('Enter-ADFU received: a real unit would drop into firmware-upgrade mode');
      case ZenithProtocol.setUiMode:
        final m = r.u8();
        _summary = 'set UI mode $m';
        if (m > 2) _warn('UI mode $m is outside 0 to 2');
        _s = _s.copyWith(uiMode: m.clamp(0, 2));
      default:
        _summary = 'set device info 0x${sub.toRadixString(16)}';
        _warn('Unknown set-device-info sub-command 0x${sub.toRadixString(16)}');
    }
  }

  // ---- 0x02 activity data ----------------------------------------------------------------------------------------------

  void _activity(_Reader r, DateTime now) {
    final sub = r.u8();
    switch (sub) {
      case ZenithProtocol.activityFieldValue:
        final values = <String?>[];
        while (!r.done) {
          final len = r.u8();
          if (len == ZenithProtocol.lengthNotDisplayed) {
            values.add(null);
            continue;
          }
          if (len > ZenithProtocol.fieldValueMax) {
            _warn('Field value length $len exceeds ${ZenithProtocol.fieldValueMax}');
          }
          values.add(_text(r.bytes(len), 'field value'));
        }
        _summary = 'field values ×${values.length}';
        _checkRate(now, _lastFieldValueAt, _fieldValueFloor, 'Field values (0x02/0x00)');
        _lastFieldValueAt = now;
        _s = _s.copyWith(fieldValues: values);
      case ZenithProtocol.activitySwitchField:
        final fields = <ZenithField>[];
        String part(int max, String what) {
          final len = r.u8();
          if (len == ZenithProtocol.lengthNotDisplayed) return '';
          if (len > max) _warn('Switch field $what length $len exceeds $max');
          return _text(r.bytes(len), 'switch field $what');
        }

        while (!r.done) {
          final fieldName = part(ZenithProtocol.switchFieldNameMax, 'name');
          final unit = part(ZenithProtocol.switchFieldUnitMax, 'unit');
          final value = part(ZenithProtocol.switchFieldValueMax, 'value');
          fields.add(ZenithField(fieldName, unit, value));
        }
        _summary = 'switch fields ×${fields.length}';
        _checkRate(now, _lastSwitchFieldAt, _switchFieldFloor, 'Switch field (0x02/0x06)');
        _lastSwitchFieldAt = now;
        _s = _s.copyWith(switchFields: fields);
      case ZenithProtocol.activityGoalPopup:
        final len = r.u8();
        final text = _text(r.bytes(len), 'goal popup');
        _summary = 'goal popup "$text"';
        _s = _s.copyWith(popup: ZenithVirtualPopup(text, now));
      case ZenithProtocol.activityDashboardFields:
        final leftId = r.u8();
        final left = ByteData.sublistView(r.bytes(4)).getFloat32(0, Endian.big);
        final rightId = r.u8();
        final right = ByteData.sublistView(r.bytes(4)).getFloat32(0, Endian.big);
        _summary = 'dashboard fields $leftId=$left, $rightId=$right';
        _s = _s.copyWith(
          dashboard: ZenithVirtualDashboard(
            leftFieldId: leftId,
            leftValue: left,
            rightFieldId: rightId,
            rightValue: right,
          ),
        );
      case ZenithProtocol.activityAverageUpdate:
        if (r.remaining != 6) _warn('Average update carries ${r.remaining} status bytes; the page says 6');
        final statuses = <int>[];
        for (var i = 0; i < 6 && !r.done; i++) {
          final v = r.u8();
          if (v > 2) _warn('Average status $v is outside 0 to 2');
          statuses.add(v.clamp(0, 2));
        }
        while (statuses.length < 6) {
          statuses.add(0);
        }
        _summary = 'average update ${statuses.join(',')}';
        _s = _s.copyWith(averageStatus: statuses, averageStatusAt: _now());
      case ZenithProtocol.activityProgress:
        final p = r.u8();
        _summary = 'progress $p%';
        if (p > 100) _warn('Progress $p is above 100');
        _s = _s.copyWith(progressPercent: p.clamp(0, 100));
      case ZenithProtocol.activityTime:
        final state = r.u8();
        final seconds = r.u32();
        if (state > 2) _warn('Activity state $state is outside 0 to 2');
        final parsed = ZenithActivityState.values[state.clamp(0, 2)];
        _summary = 'activity ${parsed.name} ${seconds}s';
        _s = _s.copyWith(activityState: parsed, elapsedSeconds: seconds, activityReceivedAt: now);
      default:
        _summary = 'activity data 0x${sub.toRadixString(16)}';
        _warn('Unknown activity sub-command 0x${sub.toRadixString(16)}');
    }
  }

  void _checkRate(DateTime now, DateTime? last, Duration floor, String what) {
    if (last == null) return;
    final gap = now.difference(last);
    if (gap < floor) {
      _warn(
        '$what sent ${gap.inMilliseconds} ms after the last one; the page limits it to ${floor.inMilliseconds} ms or more',
      );
    }
  }

  // ---- 0x03 AI data ------------------------------------------------------------------------------------------------------

  void _ai(_Reader r, DateTime now) {
    final status = r.u8();
    if (status == ZenithProtocol.aiReminderButton || status == ZenithProtocol.aiReminderAuto) {
      String? part(int max, String what) {
        final len = r.u8();
        if (len == ZenithProtocol.lengthNotDisplayed) return null;
        if (len > max) _warn('Reminder $what length $len exceeds $max');
        return _text(r.bytes(len), 'reminder $what');
      }

      final reminderName = part(ZenithProtocol.switchFieldNameMax, 'name');
      final value = part(ZenithProtocol.switchFieldValueMax, 'value');
      final change = r.u8();
      if (change > 2) _warn('Reminder status $change is outside 0 to 2');
      _summary = 'AI reminder ${reminderName ?? '-'} ${value ?? '-'}';
      _s = _s.copyWith(
        aiReminder: ZenithVirtualReminder(
          name: reminderName,
          value: value,
          status: change.clamp(0, 2),
          auto: status == ZenithProtocol.aiReminderAuto,
          shownAt: now,
        ),
      );
    } else {
      _summary = 'AI status 0x${status.toRadixString(16)} (accepted, not simulated)';
    }
  }

  // ---- 0x06 virtual button from the app ------------------------------------------------------------------------------

  void _appButton(_Reader r, DateTime now) {
    final source = r.u8();
    if (source != ZenithProtocol.buttonFromApp) {
      _summary = 'virtual button source $source';
      _warn('Virtual button with source $source sent by the app; the app should send source 0 (device events are 1)');
      return;
    }
    final button = r.u8();
    final label = switch (button) {
      ZenithProtocol.appButtonLeft => 'left',
      ZenithProtocol.appButtonRight => 'right',
      ZenithProtocol.appButtonPower => 'power',
      _ => null,
    };
    if (label == null) {
      _summary = 'virtual button $button';
      _warn('Virtual button $button is not left (1), right (2) or power (3)');
      return;
    }
    _summary = 'app pressed $label button';
    _s = _s.copyWith(lastAppButton: label, lastAppButtonAt: now);
  }

  // ---- 0x08 navigation -----------------------------------------------------------------------------------------------------

  void _nav(_Reader r) {
    final sub = r.u8();
    switch (sub) {
      case ZenithProtocol.navStartEnd:
        final start = r.u8();
        final total = r.u8();
        if (start == 1) {
          _summary = 'navigation start ($total points)';
          _s = _s.copyWith(navActive: true, navExpectedPoints: total, passedCount: 0, lastPassed: null);
        } else {
          _summary = 'navigation end';
          if (start != 0) _warn('Navigation start/end value $start is not 0 or 1');
          _s = _s.copyWith(
            navActive: false,
            navExpectedPoints: 0,
            routePoints: const [],
            passedCount: 0,
            lastPassed: null,
            routeText: null,
            positionText: null,
            turnIconId: null,
            turnText: null,
          );
        }
      case ZenithProtocol.navFullRoute:
        final n = r.u16();
        if (n < 1 || n > ZenithProtocol.navMaxPoints) {
          _warn('Route has $n points; the page allows 1 to ${ZenithProtocol.navMaxPoints}');
        }
        final points = <ZenithPoint>[];
        var outOfArea = 0;
        for (var i = 0; i < n; i++) {
          final x = r.u8();
          final y = r.u8();
          if (x > ZenithProtocol.navWidth || y > ZenithProtocol.navHeight) outOfArea++;
          points.add(ZenithPoint(x, y));
        }
        if (!r.done) _warn('Route frame has ${r.remaining} extra byte(s) after $n points');
        if (outOfArea > 0) {
          _warn(
            '$outOfArea route point(s) lie outside the ${ZenithProtocol.navWidth} x ${ZenithProtocol.navHeight} area',
          );
        }
        final expected = _s.navExpectedPoints;
        if (expected > 0 && n <= 255 && n != expected) {
          _warn('Route has $n points but navigation start announced $expected');
        }
        _summary = 'route ×$n points';
        _s = _s.copyWith(routePoints: points, passedCount: 0, lastPassed: null);
      case ZenithProtocol.navPassedRoute:
        final count = r.u16();
        final x = r.u8();
        final y = r.u8();
        final total = _s.routePoints.length;
        if (total == 0) {
          _warn('Passed-route update before any route was sent');
        } else if (count > total) {
          _warn('Passed count $count is more than the route\'s $total points (the page says it never exceeds it)');
        }
        if (count < 1 || count > ZenithProtocol.navMaxPoints) {
          _warn('Passed count $count is outside 1 to ${ZenithProtocol.navMaxPoints}');
        }
        _summary = 'passed $count points at $x,$y';
        _s = _s.copyWith(passedCount: count, lastPassed: ZenithPoint(x, y));
      case ZenithProtocol.navRouteText:
        final text = _navText(r, 'route text');
        _summary = 'route text "$text"';
        _s = _s.copyWith(routeText: text);
      case ZenithProtocol.navPositionText:
        final text = _navText(r, 'position text');
        _summary = 'position text "$text"';
        _s = _s.copyWith(positionText: text);
      case ZenithProtocol.navInfo:
        final icon = r.u8();
        final text = _navText(r, 'turn text');
        if (!zenithNavIconNames.containsKey(icon)) {
          _warn('Icon $icon is not in the page\'s icon table (the page lists 57 of 87); a real unit may show nothing');
        }
        _summary = 'turn ${zenithNavIconName(icon)} "$text"';
        _s = _s.copyWith(turnIconId: icon, turnText: text);
      default:
        _summary = 'navigation 0x${sub.toRadixString(16)}';
        _warn('Unknown navigation sub-command 0x${sub.toRadixString(16)}');
    }
  }

  String _navText(_Reader r, String what) {
    final len = r.u8();
    if (r.remaining != len) _warn('The $what says $len bytes but ${r.remaining} follow');
    return _text(r.bytes(len > r.remaining ? r.remaining : len), what);
  }

  // ---- 0x09 layout ---------------------------------------------------------------------------------------------------------

  void _layout(_Reader r) {
    final sub = r.u8();
    switch (sub) {
      case ZenithProtocol.layoutSet:
        final mode = r.u8();
        final count = r.u8();
        if (mode > 2) _warn('Layout mode $mode is outside 0 to 2');
        final byMode = {..._s.layoutByMode};
        final modeMap = {...?byMode[mode]};
        for (var i = 0; i < count; i++) {
          final id = r.u8();
          final visible = r.u8();
          final x = r.u16();
          final y = r.u16();
          if (id > 0xFE) _warn('Module ID 0x${id.toRadixString(16)} is above 0xFE');
          final module = ZenithVirtualLayout.module(id);
          if (module == null) {
            _warn('Module ID 0x${id.toRadixString(16)} is not in the page\'s module table');
          } else if (x + module.width > ZenithProtocol.screenWidth || y + module.height > ZenithProtocol.screenHeight) {
            _warn(
              '${module.name} at $x,$y extends past the ${ZenithProtocol.screenWidth} x ${ZenithProtocol.screenHeight} screen',
            );
          }
          if (x > ZenithProtocol.screenWidth || y > ZenithProtocol.screenHeight) {
            _warn('Module position $x,$y is off the screen');
          }
          if (visible > 1) _warn('Module visibility $visible is not 0 or 1');
          modeMap[id] = ZenithModulePlacement(id, visible == 1, x, y);
        }
        if (!r.done) _warn('Layout frame has ${r.remaining} extra byte(s) after $count modules');
        byMode[mode] = modeMap;
        _summary = 'layout set mode $mode ×$count modules';
        _s = _s.copyWith(layoutByMode: byMode);
      case ZenithProtocol.layoutGet:
        final mode = r.u8();
        final id = r.u8();
        _summary = 'layout get mode $mode module 0x${id.toRadixString(16)}';
        final ids = id == ZenithModules.all ? ZenithVirtualLayout.defaults.keys.toList() : [id];
        for (final one in ids) {
          if (!ZenithVirtualLayout.isKnownModule(one)) {
            _warn('Module ID 0x${one.toRadixString(16)} is not in the page\'s module table');
          }
          final p = ZenithVirtualLayout.placement(_s.copyWith(uiMode: mode.clamp(0, 2)), one);
          _replies.add(
            _frame(ZenithProtocol.cmdLayout, [
              ZenithProtocol.layoutGet,
              mode,
              one,
              p.visible ? 1 : 0,
              (p.x >> 8) & 0xFF,
              p.x & 0xFF,
              (p.y >> 8) & 0xFF,
              p.y & 0xFF,
            ]),
          );
        }
      case ZenithProtocol.layoutReset:
        final mode = r.u8();
        final id = r.u8();
        _summary = 'layout reset mode $mode module 0x${id.toRadixString(16)}';
        final byMode = {..._s.layoutByMode};
        if (id == ZenithModules.all) {
          byMode.remove(mode);
        } else {
          if (!ZenithVirtualLayout.isKnownModule(id)) {
            _warn('Module ID 0x${id.toRadixString(16)} is not in the page\'s module table');
          }
          final modeMap = {...?byMode[mode]}..remove(id);
          if (modeMap.isEmpty) {
            byMode.remove(mode);
          } else {
            byMode[mode] = modeMap;
          }
        }
        _s = _s.copyWith(layoutByMode: byMode);
      default:
        _summary = 'layout 0x${sub.toRadixString(16)}';
        _warn('Unknown layout sub-command 0x${sub.toRadixString(16)}');
    }
  }

  // ---- Helpers -------------------------------------------------------------------------------------------------------------------

  void _warn(String message) => _pending.add(message);

  /// 0x05 notification popup: 2-byte app-name length, the name, a 2-byte title length, the title.
  void _notification(_Reader r, DateTime now) {
    final appLen = r.u16();
    if (appLen > ZenithProtocol.notificationAppNameMax) {
      _warn(
        'Notification app name is $appLen bytes; the page gives no limit, the library sends at most '
        '${ZenithProtocol.notificationAppNameMax}',
      );
    }
    final app = _text(r.bytes(appLen), 'notification app name');
    final titleLen = r.u16();
    if (titleLen > ZenithProtocol.notificationTitleMax) {
      _warn(
        'Notification title is $titleLen bytes; the page gives no limit, the library sends at most '
        '${ZenithProtocol.notificationTitleMax}',
      );
    }
    final title = _text(r.bytes(titleLen), 'notification title');
    if (!r.done) _warn('Notification has ${r.remaining} unexpected byte(s) after the title');
    _summary = 'notification "$app": "$title"';
    _s = _s.copyWith(notification: ZenithVirtualNotification(app, title, now));
  }

  String _text(Uint8List bytes, String what) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      _warn('The $what is not valid UTF-8');
      return utf8.decode(bytes, allowMalformed: true);
    }
  }

  Uint8List _frame(int command, List<int> data, {int? version}) =>
      ZenithFrame.encode(command: command, data: Uint8List.fromList(data), version: version ?? _lastVersion);

  static String _hexOf(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ').toUpperCase();

  void _update(ZenithVirtualState Function(ZenithVirtualState) change) => _set(change(_state));

  void _set(ZenithVirtualState next) {
    _state = next;
    onChanged?.call(next);
  }

  ZenithVirtualState _withWarnings(ZenithVirtualState s, List<String> warnings) {
    if (warnings.isEmpty) return s;
    final all = [...s.warnings, ...warnings];
    return s.copyWith(warnings: all.length > _maxWarnings ? all.sublist(all.length - _maxWarnings) : all);
  }

  ZenithVirtualState _withLog(ZenithVirtualState s, ZenithVirtualDirection direction, String hex, String summary) {
    final all = [...s.log, ZenithVirtualLogEntry(time: _now(), direction: direction, hex: hex, summary: summary)];
    return s.copyWith(log: all.length > _maxLog ? all.sublist(all.length - _maxLog) : all);
  }

  String _describe(ZenithFrame f) {
    final p = ZenithMessages.parse(f);
    return switch (p) {
      ZenithVersionInfo v =>
        'version ${v.versionString} (built ${v.compileDate.year}-${v.compileDate.month}-${v.compileDate.day})',
      ZenithBatteryInfo b => 'battery ${b.percent}%${b.charging ? ' charging' : ''}',
      ZenithBrightnessInfo b => 'brightness ${b.percent}',
      ZenithVolumeInfo v => 'volume ${v.percent}',
      ZenithSerialNumber s => 'serial ${s.serial}',
      ZenithDisplayStatus d => 'display status 0x${d.bits.toRadixString(16)}',
      ZenithUiModeInfo m => 'UI mode ${m.mode}',
      ZenithSleepTimeout t => 'sleep timeout ${t.seconds}s',
      ZenithActivationStatus a => a.activated ? 'activated' : 'not activated',
      ZenithAccessoryBinding b => 'accessory binding ${b.groupId}',
      ZenithUnitSystem u => u.imperial ? 'imperial' : 'metric',
      ZenithButtonEvent e => '${e.button.name} remote ${e.pressed ? 'pressed' : 'released'}',
      ZenithUnknownFrame u => 'layout/other reply (command 0x${u.frame.command.toRadixString(16)})',
    };
  }

  // ---- JSON for the web viewer -----------------------------------------------------------------------------------

  /// The state as JSON-safe data for the browser viewer. Times are milliseconds since the Unix epoch;
  /// `serverNowMs` is the unit's clock now, so a viewer can tick the activity clock without trusting its own.
  Map<String, Object?> stateToJson() {
    final s = _state;
    int? ms(DateTime? t) => t?.millisecondsSinceEpoch;
    return {
      'serverNowMs': _now().millisecondsSinceEpoch,
      'available': s.available,
      'linked': s.linked,
      'switchFields': [
        for (final f in s.switchFields) {'name': f.name, 'unit': f.unit, 'value': f.value},
      ],
      'fieldValues': s.fieldValues,
      'progressPercent': s.progressPercent,
      'activityState': s.activityState.name,
      'elapsedSeconds': s.elapsedSeconds,
      'activityReceivedAtMs': ms(s.activityReceivedAt),
      'navActive': s.navActive,
      'navExpectedPoints': s.navExpectedPoints,
      'routePoints': [
        for (final p in s.routePoints) [p.x, p.y],
      ],
      'passedCount': s.passedCount,
      'lastPassed': s.lastPassed == null ? null : [s.lastPassed!.x, s.lastPassed!.y],
      'routeText': s.routeText,
      'positionText': s.positionText,
      'turnIconId': s.turnIconId,
      'turnIconName': s.turnIconId == null ? null : zenithNavIconName(s.turnIconId!),
      'turnText': s.turnText,
      'popup': s.popup == null ? null : {'text': s.popup!.text, 'shownAtMs': ms(s.popup!.shownAt)},
      'notification': s.notification == null
          ? null
          : {
              'appName': s.notification!.appName,
              'title': s.notification!.title,
              'shownAtMs': ms(s.notification!.shownAt),
            },
      'aiReminder': s.aiReminder == null
          ? null
          : {
              'name': s.aiReminder!.name,
              'value': s.aiReminder!.value,
              'status': s.aiReminder!.status,
              'auto': s.aiReminder!.auto,
              'shownAtMs': ms(s.aiReminder!.shownAt),
            },
      'dashboard': s.dashboard == null
          ? null
          : {
              'leftFieldId': s.dashboard!.leftFieldId,
              'leftValue': s.dashboard!.leftValue,
              'rightFieldId': s.dashboard!.rightFieldId,
              'rightValue': s.dashboard!.rightValue,
            },
      'averageStatus': s.averageStatus,
      'averageStatusAtMs': ms(s.averageStatusAt),
      'brightness': s.brightness,
      'volume': s.volume,
      'uiMode': s.uiMode,
      'remoteSwitchesMode': _remoteSwitchesMode,
      'displayStatusBits': s.displayStatusBits,
      'battery': s.battery,
      'charging': s.charging,
      'syncedUnixTime': s.syncedUnixTime,
      'timeSyncedAtMs': ms(s.timeSyncedAt),
      'layout': {
        for (final mode in s.layoutByMode.entries)
          '${mode.key}': {
            for (final p in mode.value.entries)
              '${p.key}': {'visible': p.value.visible, 'x': p.value.x, 'y': p.value.y},
          },
      },
      'layoutDefaults': {
        for (final p in ZenithVirtualLayout.defaults.entries)
          '${p.key}': {'visible': p.value.visible, 'x': p.value.x, 'y': p.value.y},
      },
      'lastAppButton': s.lastAppButton,
      'lastAppButtonAtMs': ms(s.lastAppButtonAt),
      'framesReceived': s.framesReceived,
      'bytesReceived': s.bytesReceived,
      'crcErrors': s.crcErrors,
      'lastFrameAtMs': ms(s.lastFrameAt),
      'warnings': s.warnings,
      'log': [
        for (final e in s.log)
          {'timeMs': ms(e.time), 'direction': e.direction.name, 'hex': e.hex, 'summary': e.summary},
      ],
    };
  }

  /// [stateToJson] encoded.
  String stateToJsonString() => jsonEncode(stateToJson());
}
