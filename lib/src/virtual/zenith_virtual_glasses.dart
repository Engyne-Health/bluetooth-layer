import 'dart:async';

import 'package:flutter/foundation.dart';

import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import '../transport/zenith_scan_strategy.dart';
import '../transport/zenith_transport.dart';
import 'zenith_virtual_device.dart';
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

/// A software stand-in for a pair of Zenith-protocol glasses, in the same process as the app, so an app can be built
/// and tested without hardware.
///
/// It is a [ZenithTransport]: hand [transport] to a [ZenithClient] and it behaves like a unit in range. All the unit's
/// behaviour lives in [ZenithVirtualDevice] (plain Dart); this class adds the transport plumbing, a [ValueListenable]
/// of the state for Flutter widgets (`ZenithGlassesSimulatorView`), reply delay and timers. The browser-based
/// simulator (`tool/zenith_simulator`) wraps the same device over a WebSocket instead.
///
/// It proves the *protocol* is used correctly. It does not prove how the real glasses draw it, real Bluetooth timing,
/// or firmware quirks: see docs/virtual-glasses.md.
class ZenithVirtualGlasses implements ZenithTransport {
  /// Protocol versions the virtual unit accepts (the page says 0x04 but its examples use 0x03; plan 9.1 row 1).
  static const Set<int> supportedVersions = ZenithVirtualDevice.supportedVersions;

  final String deviceId;
  final String name;

  /// How long after a request the reply is sent (null = immediately). Lets a test or a demo feel Bluetooth latency.
  final Duration? replyDelay;

  final ZenithVirtualDevice _device;
  final ValueNotifier<ZenithVirtualState> _notifier = ValueNotifier<ZenithVirtualState>(const ZenithVirtualState());
  final Set<Timer> _timers = {};

  _VirtualLink? _link;
  bool _available = true;
  bool _disposed = false;

  /// [now] is the clock used for rate checks, timestamps and the simulator view (inject one in tests).
  ZenithVirtualGlasses({
    this.deviceId = 'virtual-zenith',
    this.name = 'C01 (virtual)',
    this.replyDelay,
    DateTime Function()? now,
    bool remoteSwitchesMode = false,
  }) : _device = ZenithVirtualDevice(now: now, remoteSwitchesMode: remoteSwitchesMode) {
    _device.onChanged = (s) {
      if (!_disposed) _notifier.value = s;
    };
  }

  /// The transport to give a `ZenithClient`.
  ZenithTransport get transport => this;

  /// What the unit shows and has been told. Notifies on every frame.
  ValueListenable<ZenithVirtualState> get state => _notifier;

  /// The unit's clock (the injected one, or the system clock).
  DateTime now() => _device.now();

  /// Whether a right remote press also cycles the unit's own UI mode (see `ZenithVirtualDevice.remoteSwitchesMode`).
  bool get remoteSwitchesMode => _device.remoteSwitchesMode;

  set remoteSwitchesMode(bool value) => _device.remoteSwitchesMode = value;

  // ---- Controls (what a person does to the unit) -------------------------------------------------------------------

  /// Press and release a button on the handlebar remote: sends `0x06/0x01` pressed now and released after [hold].
  /// Does nothing when no link is open.
  void pressRemote(ZenithRemoteButton button, {Duration hold = const Duration(milliseconds: 80)}) {
    if (_disposed || _link == null) return;
    _push(_device.remoteEvent(button, pressed: true));
    _later(hold, () => _push(_device.remoteEvent(button, pressed: false)));
  }

  /// Change the UI mode on the unit itself (0 Default/Standard, 1 Gauge/Dashboard, 2 Minimal/Focus), as a person or
  /// the firmware would; an open link is told with the UI-mode info frame.
  void changeUiMode(int mode) {
    if (_disposed) return;
    _push(_device.changeUiMode(mode));
  }

  /// Change the battery reading (1 to 100); an open link is told, as a real unit pushes changes unasked.
  void setBattery(int percent, {bool charging = false}) {
    if (_disposed) return;
    _push(_device.setBattery(percent, charging: charging));
  }

  /// Simulate the glasses leaving or re-entering range. `false` drops an open link (the client sees it disconnect)
  /// and makes connection attempts fail; `true` lets them succeed again (a client with reconnect on picks it up).
  void setConnected(bool connected) {
    if (_disposed) return;
    _available = connected;
    _device.setAvailable(connected);
    if (!connected) _dropLink('glasses out of range (setConnected(false))');
  }

  /// Blank the display: switch fields, values, progress, activity, route, turn prompt and popups. Settings, counters,
  /// warnings and the log stay.
  void clearDisplay() {
    if (_disposed) return;
    _device.clearDisplay();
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
      controller.add(ZenithLinkState.connecting);
      controller.add(ZenithLinkState.connected);
      _device.linkUp();
    };
    controller.onCancel = () {
      // The client cancelling its subscription is a client-side disconnect.
      if (identical(_link, link)) {
        _link = null;
        _device.linkDown('link closed by the app');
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
    final chunks = _device.receive(bytes);
    final delay = replyDelay;
    if (delay == null || delay == Duration.zero) {
      _push(chunks);
    } else {
      _later(delay, () => _push(chunks));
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

  // ---- Plumbing ----------------------------------------------------------------------------------------------------

  /// Send notify chunks down the open link (dropped when there is none).
  void _push(List<Uint8List> chunks) {
    final link = _link;
    if (_disposed || link == null || !link.open) return;
    for (final chunk in chunks) {
      if (link.notify.isClosed) return;
      link.notify.add(chunk);
    }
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
    _device.linkDown('link dropped: $why');
  }
}
