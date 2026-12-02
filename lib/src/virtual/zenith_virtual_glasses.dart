import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../protocol/zenith_frame.dart';
import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import '../transport/zenith_scan_strategy.dart';
import '../transport/zenith_transport.dart';
import 'zenith_nav_icon_names.dart';
import 'zenith_virtual_layout.dart';
import 'zenith_virtual_state.dart';

/// One open virtual GATT link: the state stream the client listens to and the notify stream.
class _VirtualLink {
  final StreamController<ZenithLinkState> state = StreamController<ZenithLinkState>();
  final StreamController<Uint8List> notify = StreamController<Uint8List>.broadcast();

  bool get open => !state.isClosed;

  void close({bool announce = true}) {
    if (!state.isClosed) {
      if (announce) state.add(ZenithLinkState.disconnected);
      state.close();
    }
    if (!notify.isClosed) notify.close();
  }
}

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

/// A software stand-in for a pair of Zenith-protocol glasses, so an app can be built and tested without hardware.
///
/// It is a [ZenithTransport]: hand [transport] to a [ZenithClient] and it behaves like a unit in range. It answers
/// get-device-info with real, CRC-checked frames split into notify chunks of at most 17 bytes, decodes every frame
/// written to it (reassembling the client's split writes) and keeps what it was told in [state]. It checks the spec's
/// rules as a unit would and records each violation in `ZenithVirtualState.warnings` instead of failing.
///
/// It proves the *protocol* is used correctly. It does not prove how the real glasses draw it, real Bluetooth timing,
/// or firmware quirks: see docs/virtual-glasses.md.
class ZenithVirtualGlasses implements ZenithTransport {
  /// Protocol versions the virtual unit accepts (the page says 0x04 but its examples use 0x03; plan 9.1 row 1).
  static const Set<int> supportedVersions = {3, 4};

  static const int _maxWarnings = 100;
  static const int _maxLog = 200;
  static const Duration _fieldValueFloor = Duration(milliseconds: 500);
  static const Duration _switchFieldFloor = Duration(milliseconds: 1000);
  static const String _serial = 'ZV000000000001'; // 14 ASCII characters, as the spec says

  final String deviceId;
  final String name;

  /// How long after a request the reply is sent (null = immediately). Lets a test or a demo feel Bluetooth latency.
  final Duration? replyDelay;

  final DateTime Function() _now;
  final ValueNotifier<ZenithVirtualState> _notifier = ValueNotifier<ZenithVirtualState>(const ZenithVirtualState());
  final ZenithFrameDecoder _decoder = ZenithFrameDecoder();
  final Set<Timer> _timers = {};

  _VirtualLink? _link;
  bool _available = true;
  bool _disposed = false;
  int _lastVersion = ZenithProtocol.version;
  int _seenCrcErrors = 0;
  int _seenDroppedBytes = 0;
  DateTime? _lastFieldValueAt;
  DateTime? _lastSwitchFieldAt;

  // Working state while one frame is handled (see [_handleFrame]).
  ZenithVirtualState _s = const ZenithVirtualState();
  List<String> _pending = [];
  List<Uint8List> _replies = [];
  String _summary = '';

  /// [now] is the clock used for rate checks, timestamps and the simulator view (inject one in tests).
  ZenithVirtualGlasses({
    this.deviceId = 'virtual-zenith',
    this.name = 'C01 (virtual)',
    this.replyDelay,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The transport to give a `ZenithClient`.
  ZenithTransport get transport => this;

  /// What the unit shows and has been told. Notifies on every frame.
  ValueListenable<ZenithVirtualState> get state => _notifier;

  /// The unit's clock (the injected one, or the system clock).
  DateTime now() => _now();

  // ---- Controls (what a person does to the unit) -------------------------------------------------------------------

  /// Press and release a button on the handlebar remote: sends `0x06/0x01` pressed now and released after [hold].
  /// Does nothing when no link is open.
  void pressRemote(ZenithRemoteButton button, {Duration hold = const Duration(milliseconds: 80)}) {
    if (_disposed || _link == null) return;
    final pressed = button == ZenithRemoteButton.left
        ? ZenithProtocol.deviceLeftPressed
        : ZenithProtocol.deviceRightPressed;
    _deliver(_frame(ZenithProtocol.cmdVirtualButton, [ZenithProtocol.buttonFromDevice, pressed]));
    _later(
      hold,
      () => _deliver(_frame(ZenithProtocol.cmdVirtualButton, [ZenithProtocol.buttonFromDevice, pressed + 1])),
    );
  }

  /// Change the battery reading (1 to 100); an open link is told, as a real unit pushes changes unasked.
  void setBattery(int percent, {bool charging = false}) {
    if (_disposed) return;
    final p = percent.clamp(1, 100);
    _update((s) => s.copyWith(battery: p, charging: charging));
    _deliver(_frame(ZenithProtocol.cmdGetDeviceInfo, [ZenithProtocol.infoBattery, p, charging ? 1 : 0]));
  }

  /// Simulate the glasses leaving or re-entering range. `false` drops an open link (the client sees it disconnect)
  /// and makes connection attempts fail; `true` lets them succeed again (a client with reconnect on picks it up).
  void setConnected(bool connected) {
    if (_disposed) return;
    _available = connected;
    _update((s) => s.copyWith(available: connected));
    if (!connected) _dropLink('glasses out of range (setConnected(false))');
  }

  /// Blank the display: switch fields, values, progress, activity, route, turn prompt and popups. Settings, counters,
  /// warnings and the log stay.
  void clearDisplay() {
    if (_disposed) return;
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
          aiReminder: null,
          dashboard: null,
        ),
        ZenithVirtualDirection.note,
        '',
        'display cleared',
      ),
    );
  }

  // ---- ZenithTransport ---------------------------------------------------------------------------------------------

  @override
  Stream<ZenithScanResult> scan(ZenithScanStrategy strategy, {bool matchOnly = true}) {
    // Advertised as the page describes it: the 16-bit UUID 0x8FE4, the name, and the MAC as manufacturer data. Like
    // the real unit it therefore does not match a filter on the full 128-bit UUID (strategy serviceUuid).
    final advert = ZenithScanResult(
      id: deviceId,
      name: name,
      rssi: -48,
      serviceUuids: [ZenithProtocol.advertisedUuid16.toRadixString(16)],
      manufacturerData: Uint8List.fromList([...ZenithProtocol.macOui, 0x12, 0x34, 0x56]),
      connectable: true,
    );
    late final StreamController<ZenithScanResult> controller;
    controller = StreamController<ZenithScanResult>(
      onListen: () => scheduleMicrotask(() {
        if (controller.isClosed || _disposed || !_available) return;
        if (matchOnly && !zenithScanMatches(strategy, advert)) return;
        controller.add(advert);
      }),
    );
    return controller.stream;
  }

  @override
  Stream<ZenithLinkState> connect(String deviceId, {Duration timeout = const Duration(seconds: 12)}) {
    final link = _VirtualLink();
    final controller = link.state;
    controller.onListen = () {
      if (_disposed || !_available || deviceId != this.deviceId) {
        final why = _disposed
            ? 'virtual glasses disposed'
            : !_available
            ? 'glasses not available (setConnected(false))'
            : 'no virtual glasses with id $deviceId';
        controller.addError(ZenithTransportException(why));
        link.close(announce: false);
        return;
      }
      _link?.close();
      _link = link;
      _decoder.reset();
      _lastFieldValueAt = null;
      _lastSwitchFieldAt = null;
      controller.add(ZenithLinkState.connecting);
      controller.add(ZenithLinkState.connected);
      _update((s) => _withLog(s.copyWith(linked: true), ZenithVirtualDirection.note, '', 'link up'));
    };
    controller.onCancel = () {
      // The client cancelling its subscription is a client-side disconnect.
      if (identical(_link, link)) {
        _link = null;
        _update((s) => _withLog(s.copyWith(linked: false), ZenithVirtualDirection.note, '', 'link closed by the app'));
      }
      if (!link.notify.isClosed) link.notify.close();
    };
    return controller.stream;
  }

  @override
  Future<void> discoverServices(String deviceId) async {
    if (_link == null || deviceId != this.deviceId) {
      throw const ZenithTransportException('Zenith service not found (virtual glasses not connected)');
    }
  }

  @override
  Stream<Uint8List> notifications(String deviceId) {
    final link = _link;
    if (link == null || deviceId != this.deviceId) throw const ZenithTransportException('not connected');
    return link.notify.stream;
  }

  @override
  Future<void> write(String deviceId, Uint8List bytes) async {
    if (_link == null || deviceId != this.deviceId) throw const ZenithTransportException('not connected');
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
  }

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async => mtu.clamp(23, 247);

  @override
  Future<void> disconnect(String deviceId) async {
    if (deviceId == this.deviceId) _dropLink('disconnect requested by the app');
  }

  /// Release everything. Dispose widgets that listen to [state] first. (Returns a Future only because
  /// [ZenithTransport.dispose] does.)
  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    for (final t in _timers.toList()) {
      t.cancel();
    }
    _timers.clear();
    _link?.close(announce: false);
    _link = null;
    _notifier.dispose();
  }

  // ---- Frame handling ----------------------------------------------------------------------------------------------

  void _handleFrame(ZenithFrame f) {
    if (_disposed) return;
    final now = _now();
    _s = _notifier.value.copyWith(framesReceived: _notifier.value.framesReceived + 1, lastFrameAt: now);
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
    _notifier.value = next;
    for (final reply in replies) {
      _reply(reply);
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
      case ZenithProtocol.cmdAccessory:
      case ZenithProtocol.cmdNotification:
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
    final s = _notifier.value;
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
        _s = _s.copyWith(averageStatus: statuses);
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

  void _update(ZenithVirtualState Function(ZenithVirtualState) change) {
    if (_disposed) return;
    _notifier.value = change(_notifier.value);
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

  /// Send a reply to a request: after [replyDelay] if one is set.
  void _reply(Uint8List frame) {
    final delay = replyDelay;
    if (delay == null || delay == Duration.zero) {
      _deliver(frame);
    } else {
      _later(delay, () => _deliver(frame));
    }
  }

  /// Log a device-to-app frame and send it as notify chunks of at most 17 bytes.
  void _deliver(Uint8List frame) {
    final link = _link;
    if (_disposed || link == null || !link.open) return;
    final decoded = ZenithFrameDecoder().addChunk(frame);
    final summary = decoded.isEmpty ? 'frame' : _describe(decoded.first);
    _update((s) => _withLog(s, ZenithVirtualDirection.toApp, _hexOf(frame), summary));
    for (var i = 0; i < frame.length; i += ZenithProtocol.maxDeviceToHostChunk) {
      final end = i + ZenithProtocol.maxDeviceToHostChunk > frame.length
          ? frame.length
          : i + ZenithProtocol.maxDeviceToHostChunk;
      if (link.notify.isClosed) return;
      link.notify.add(Uint8List.fromList(frame.sublist(i, end)));
    }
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

  void _later(Duration delay, void Function() action) {
    late final Timer timer;
    timer = Timer(delay, () {
      _timers.remove(timer);
      if (!_disposed) action();
    });
    _timers.add(timer);
  }

  void _dropLink(String why) {
    final link = _link;
    if (link == null) return;
    _link = null;
    link.close();
    _update((s) => _withLog(s.copyWith(linked: false), ZenithVirtualDirection.note, '', 'link dropped: $why'));
  }
}
