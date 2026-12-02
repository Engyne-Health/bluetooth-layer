import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../protocol/zenith_frame.dart';
import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import '../transport/zenith_transport.dart';
import 'zenith_send_queue.dart';

/// Where a [ZenithClient] is in its life.
enum ZenithConnectionPhase {
  /// No link, nothing wanted (the start state, and after [ZenithClient.disconnect]); also a dropped link while
  /// waiting to reconnect (the state's [ZenithConnectionState.reason] says why).
  disconnected,

  /// Opening the link, discovering services and subscribing.
  connecting,

  /// Link is up; waiting for the glasses to answer the get-device-info request.
  handshaking,

  /// Handshake done; safe to send data.
  ready,

  /// The glasses answered with a protocol version we do not speak. Only get-device-info is sent; the app should
  /// tell the rider to update the glasses' firmware.
  versionMismatch,

  /// A connect attempt failed; see [ZenithConnectionState.reason].
  failed,
}

/// A snapshot of the connection, published on [ZenithClient.connection].
class ZenithConnectionState {
  final ZenithConnectionPhase phase;
  final String? deviceId;

  /// Why the link is not ready (failure or drop), in plain words for logs and the probe.
  final String? reason;

  /// True after repeated connect failures or immediate drops: the glasses are probably held by another controller
  /// (the Cybersight app, a watch or a bike computer; the glasses keep one primary connection).
  final bool likelyAnotherController;

  /// The protocol version in use once the handshake has answered.
  final int? protocolVersion;

  /// Connect attempt number for this request (1-based).
  final int attempt;

  const ZenithConnectionState({
    required this.phase,
    this.deviceId,
    this.reason,
    this.likelyAnotherController = false,
    this.protocolVersion,
    this.attempt = 0,
  });

  bool get isReady => phase == ZenithConnectionPhase.ready;

  @override
  String toString() =>
      'ZenithConnectionState(${phase.name}${reason == null ? '' : ' "$reason"'}'
      '${likelyAnotherController ? ' likelyAnotherController' : ''} v$protocolVersion attempt $attempt)';
}

/// Tunables. The defaults follow the plan's working assumptions (section 9.1); change one when a unit disagrees.
class ZenithClientOptions {
  final Duration connectTimeout;
  final Duration handshakeTimeout;
  final Duration batteryPollInterval;

  /// Delays between reconnect attempts; the last one repeats.
  final List<Duration> reconnectDelays;

  /// Reconnect after a link that had reached ready (or version mismatch) drops.
  final bool autoReconnect;

  /// Keep retrying when the connect attempt itself fails. Off for a pairing wizard, on for a ride that should find
  /// glasses switched on later.
  final bool retryFailedConnect;

  /// Failures (or quick drops) in a row before [ZenithConnectionState.likelyAnotherController] is set.
  final int likelyAnotherControllerAfter;

  /// A link that ends within this long of becoming ready counts as a failure rather than a normal drop.
  final Duration quickDropThreshold;

  /// Bytes per host write (see [ZenithSendQueue.writeChunkSize]).
  final int writeChunkSize;

  /// Extra gap on top of the spec's rate floors (see [ZenithSendQueue.rateMargin]).
  final Duration rateMargin;

  /// ATT MTU to ask for after connecting; null skips the request.
  final int? requestMtu;

  final bool syncTimeOnConnect;
  final ZenithTimeUnit timeUnit;

  /// Version tried first when nothing is remembered for the device; the other of 3/4 is tried if it is silent.
  final int preferredVersion;

  /// Versions we are willing to speak. A reply in any other version gives [ZenithConnectionPhase.versionMismatch].
  final Set<int> supportedVersions;

  /// Ask for the battery level every [batteryPollInterval] while ready, in case the device does not push it.
  final bool pollBattery;

  const ZenithClientOptions({
    this.connectTimeout = const Duration(seconds: 12),
    this.handshakeTimeout = const Duration(seconds: 3),
    this.batteryPollInterval = const Duration(seconds: 60),
    this.reconnectDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 2),
      Duration(seconds: 4),
      Duration(seconds: 8),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ],
    this.autoReconnect = true,
    this.retryFailedConnect = false,
    this.likelyAnotherControllerAfter = 3,
    this.quickDropThreshold = const Duration(seconds: 3),
    this.writeChunkSize = 20,
    this.rateMargin = ZenithSendQueue.defaultRateMargin,
    this.requestMtu = 185,
    this.syncTimeOnConnect = true,
    this.timeUnit = ZenithTimeUnit.seconds,
    this.preferredVersion = 4,
    this.supportedVersions = const {3, 4},
    this.pollBattery = true,
  });
}

/// The latest value of each kind of device info the glasses have told us. Immutable; [ZenithClient.infoChanges]
/// publishes a new one each time something changes.
class ZenithDeviceInfo {
  final ZenithVersionInfo? version;
  final ZenithBatteryInfo? battery;
  final ZenithBrightnessInfo? brightness;
  final ZenithVolumeInfo? volume;
  final ZenithSerialNumber? serial;
  final ZenithDisplayStatus? displayStatus;
  final ZenithUiModeInfo? uiMode;
  final ZenithSleepTimeout? sleepTimeout;
  final ZenithActivationStatus? activation;
  final ZenithAccessoryBinding? accessoryBinding;
  final ZenithUnitSystem? unitSystem;

  const ZenithDeviceInfo({
    this.version,
    this.battery,
    this.brightness,
    this.volume,
    this.serial,
    this.displayStatus,
    this.uiMode,
    this.sleepTimeout,
    this.activation,
    this.accessoryBinding,
    this.unitSystem,
  });

  static const ZenithDeviceInfo empty = ZenithDeviceInfo();

  /// A copy with [value] applied, or this if it is not device info.
  ZenithDeviceInfo apply(ZenithIncoming value) => switch (value) {
    ZenithVersionInfo() => _copy(version: value),
    ZenithBatteryInfo() => _copy(battery: value),
    ZenithBrightnessInfo() => _copy(brightness: value),
    ZenithVolumeInfo() => _copy(volume: value),
    ZenithSerialNumber() => _copy(serial: value),
    ZenithDisplayStatus() => _copy(displayStatus: value),
    ZenithUiModeInfo() => _copy(uiMode: value),
    ZenithSleepTimeout() => _copy(sleepTimeout: value),
    ZenithActivationStatus() => _copy(activation: value),
    ZenithAccessoryBinding() => _copy(accessoryBinding: value),
    ZenithUnitSystem() => _copy(unitSystem: value),
    _ => this,
  };

  ZenithDeviceInfo _copy({
    ZenithVersionInfo? version,
    ZenithBatteryInfo? battery,
    ZenithBrightnessInfo? brightness,
    ZenithVolumeInfo? volume,
    ZenithSerialNumber? serial,
    ZenithDisplayStatus? displayStatus,
    ZenithUiModeInfo? uiMode,
    ZenithSleepTimeout? sleepTimeout,
    ZenithActivationStatus? activation,
    ZenithAccessoryBinding? accessoryBinding,
    ZenithUnitSystem? unitSystem,
  }) => ZenithDeviceInfo(
    version: version ?? this.version,
    battery: battery ?? this.battery,
    brightness: brightness ?? this.brightness,
    volume: volume ?? this.volume,
    serial: serial ?? this.serial,
    displayStatus: displayStatus ?? this.displayStatus,
    uiMode: uiMode ?? this.uiMode,
    sleepTimeout: sleepTimeout ?? this.sleepTimeout,
    activation: activation ?? this.activation,
    accessoryBinding: accessoryBinding ?? this.accessoryBinding,
    unitSystem: unitSystem ?? this.unitSystem,
  );
}

class _Session {
  final int id;
  final String deviceId;
  final ZenithFrameDecoder decoder = ZenithFrameDecoder();
  StreamSubscription<ZenithLinkState>? link;
  StreamSubscription<Uint8List>? notify;
  Timer? connectTimer;
  Timer? handshakeTimer;
  Timer? pollTimer;
  Timer? stableTimer;
  Completer<ZenithFrame?>? handshakeWaiter;
  bool dead = false;
  DateTime? establishedAt;

  _Session(this.id, this.deviceId);

  bool get established => establishedAt != null;
}

/// Drives one pair of Zenith-protocol glasses: connect, handshake, device info, a rate-limited outbox for data, and
/// reconnect. Pure Dart over a [ZenithTransport]; knows nothing about Engyne.
///
/// Each connect attempt is a session with its own id; every callback checks that its session is still current, so a
/// late event from a dropped or forgotten link cannot revive it.
class ZenithClient {
  final ZenithTransport transport;
  final ZenithClientOptions options;

  /// Diagnostics: `connect`, `link`, `handshake`, `ready`, `drop`, `rx` (hex), `tx` (hex), `frame`, `crcError`,
  /// `writeError`, `dropped`, `info`, `reconnect`.
  final void Function(String event, Map<String, Object?> data)? onLog;

  final DateTime Function() _now;
  late final ZenithSendQueue _queue;

  final StreamController<ZenithConnectionState> _connection = StreamController<ZenithConnectionState>.broadcast();
  final StreamController<ZenithIncoming> _incoming = StreamController<ZenithIncoming>.broadcast();
  final StreamController<ZenithFrame> _frames = StreamController<ZenithFrame>.broadcast();
  final StreamController<ZenithDeviceInfo> _infoChanges = StreamController<ZenithDeviceInfo>.broadcast();

  ZenithConnectionState _state = const ZenithConnectionState(phase: ZenithConnectionPhase.disconnected);
  ZenithDeviceInfo _info = ZenithDeviceInfo.empty;
  _Session? _session;
  int _sessionCounter = 0;
  String? _wanted;
  bool _userDisconnected = true;
  bool _reconnecting = false;
  int _attempt = 0;
  int _consecutiveFailures = 0;
  int _reconnectIndex = 0;
  Timer? _reconnectTimer;
  Completer<ZenithConnectionState>? _outcome;
  bool _disposed = false;
  int _negotiatedVersion = ZenithProtocol.version;
  final Map<String, int> _rememberedVersions = {};

  ZenithClient({
    required this.transport,
    this.options = const ZenithClientOptions(),
    this.onLog,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _negotiatedVersion = options.preferredVersion;
    _queue = ZenithSendQueue(
      write: _writeToCurrent,
      currentVersion: () => _negotiatedVersion,
      onWriteError: (error, message) => _log('writeError', {'error': '$error', 'message': '$message'}),
      onSend: (frame, message) => _log('tx', {'hex': _hex(frame), 'message': '$message'}),
      now: _now,
      writeChunkSize: options.writeChunkSize,
      rateMargin: options.rateMargin,
    );
  }

  // ---- State and streams -----------------------------------------------------------------------------------------

  ZenithConnectionState get state => _state;
  Stream<ZenithConnectionState> get connection => _connection.stream;

  /// The latest device info and a stream of changes.
  ZenithDeviceInfo get info => _info;
  Stream<ZenithDeviceInfo> get infoChanges => _infoChanges.stream;

  /// Every parsed frame from the glasses (device info, button events, unknown frames).
  Stream<ZenithIncoming> get incoming => _incoming.stream;

  /// Every raw decoded frame from the glasses.
  Stream<ZenithFrame> get frames => _frames.stream;

  Stream<T> _of<T extends ZenithIncoming>() => _incoming.stream.where((e) => e is T).cast<T>();
  Stream<ZenithBatteryInfo> get battery => _of<ZenithBatteryInfo>();
  Stream<ZenithBrightnessInfo> get brightness => _of<ZenithBrightnessInfo>();
  Stream<ZenithVolumeInfo> get volume => _of<ZenithVolumeInfo>();
  Stream<ZenithVersionInfo> get version => _of<ZenithVersionInfo>();
  Stream<ZenithSerialNumber> get serial => _of<ZenithSerialNumber>();
  Stream<ZenithActivationStatus> get activation => _of<ZenithActivationStatus>();
  Stream<ZenithUnitSystem> get unitSystem => _of<ZenithUnitSystem>();
  Stream<ZenithUiModeInfo> get uiMode => _of<ZenithUiModeInfo>();
  Stream<ZenithDisplayStatus> get displayStatus => _of<ZenithDisplayStatus>();

  /// Handlebar-remote button presses and releases (not the glasses' own power button, which the app never sees).
  Stream<ZenithButtonEvent> get buttons => _of<ZenithButtonEvent>();

  /// The protocol version in use (the preferred one until the handshake answers).
  int get protocolVersion => _negotiatedVersion;

  /// Versions remembered per device id after a successful handshake.
  Map<String, int> get rememberedVersions => Map.unmodifiable(_rememberedVersions);

  /// Messages waiting in the outbox.
  int get pendingCount => _queue.pendingCount;

  /// Completes when the outbox is empty (tests and the probe).
  Future<void> flush() => _queue.flush();

  // ---- Connecting ------------------------------------------------------------------------------------------------

  /// Connect to [deviceId] and run the handshake. Completes with the first outcome: `ready`, `versionMismatch` or
  /// `failed` (it does not throw). Later drops reconnect in the background per [ZenithClientOptions].
  Future<ZenithConnectionState> connect(String deviceId) {
    if (_disposed) throw StateError('ZenithClient is disposed');
    final current = _session;
    if (current != null && !current.dead && current.deviceId == deviceId && current.established) {
      return Future.value(_state); // already up (also covers a link the OS already held)
    }
    _teardown(emit: false);
    _wanted = deviceId;
    _userDisconnected = false;
    _reconnecting = false;
    _attempt = 0;
    final outcome = Completer<ZenithConnectionState>();
    _outcome = outcome;
    _startAttempt();
    return outcome.future;
  }

  /// Drop the link and stop reconnecting. State is cleared immediately, before the platform confirms.
  Future<void> disconnect() async {
    final deviceId = _session?.deviceId ?? _wanted;
    _userDisconnected = true;
    _wanted = null;
    _teardown(emit: true);
    if (deviceId != null) {
      try {
        await transport.disconnect(deviceId);
      } catch (_) {}
    }
  }

  /// Disconnect and close every stream. The transport is released only with [disposeTransport].
  Future<void> dispose({bool disposeTransport = false}) async {
    if (_disposed) return;
    await disconnect();
    _disposed = true;
    _queue.dispose();
    await _connection.close();
    await _incoming.close();
    await _frames.close();
    await _infoChanges.close();
    if (disposeTransport) await transport.dispose();
  }

  bool _isCurrent(_Session s) => identical(_session, s) && !s.dead;

  void _startAttempt() {
    final deviceId = _wanted;
    if (deviceId == null || _userDisconnected || _disposed) return;
    final s = _Session(++_sessionCounter, deviceId);
    _session = s;
    _attempt++;
    _emit(
      ZenithConnectionState(
        phase: ZenithConnectionPhase.connecting,
        deviceId: deviceId,
        attempt: _attempt,
        likelyAnotherController: _likelyAnotherController,
      ),
    );
    _log('connect', {'deviceId': deviceId, 'attempt': _attempt, 'session': s.id});
    s.connectTimer = Timer(options.connectTimeout, () {
      if (_isCurrent(s)) _linkLost(s, 'Connect timed out');
    });
    s.link = transport
        .connect(deviceId, timeout: options.connectTimeout)
        .listen(
          (link) => _onLink(s, link),
          onError: (Object e) {
            if (_isCurrent(s)) _linkLost(s, 'Link error: $e');
          },
          onDone: () {
            if (_isCurrent(s)) _linkLost(s, 'Link ended');
          },
        );
  }

  bool get _likelyAnotherController => _consecutiveFailures >= options.likelyAnotherControllerAfter;

  void _onLink(_Session s, ZenithLinkState link) {
    if (!_isCurrent(s)) return;
    _log('link', {'state': link.name, 'session': s.id});
    switch (link) {
      case ZenithLinkState.connected:
        s.connectTimer?.cancel();
        unawaited(_afterConnected(s));
      case ZenithLinkState.disconnected:
        _linkLost(s, 'Link disconnected');
      case ZenithLinkState.connecting:
      case ZenithLinkState.disconnecting:
        break;
    }
  }

  Future<void> _afterConnected(_Session s) async {
    try {
      await transport.discoverServices(s.deviceId);
      if (!_isCurrent(s)) return;
      s.notify = transport
          .notifications(s.deviceId)
          .listen(
            (chunk) => _onChunk(s, chunk),
            onError: (Object e) => _log('notifyError', {'error': '$e'}),
          );
      final mtu = options.requestMtu;
      if (mtu != null) {
        try {
          final negotiated = await transport.requestMtu(s.deviceId, mtu);
          _log('mtu', {'requested': mtu, 'negotiated': negotiated});
        } catch (e) {
          _log('mtu', {'requested': mtu, 'error': '$e'});
        }
        if (!_isCurrent(s)) return;
      }
      _emit(
        ZenithConnectionState(
          phase: ZenithConnectionPhase.handshaking,
          deviceId: s.deviceId,
          attempt: _attempt,
          protocolVersion: _negotiatedVersion,
        ),
      );
      final reply = await _handshake(s);
      if (!_isCurrent(s)) return;
      if (reply == null) {
        _linkLost(s, 'No reply to get-device-info (tried protocol versions ${_candidateVersions(s).join(', ')})');
        return;
      }
      _established(s, reply);
    } catch (e) {
      if (_isCurrent(s)) _linkLost(s, 'Setup failed: $e');
    }
  }

  List<int> _candidateVersions(_Session s) {
    final first = _rememberedVersions[s.deviceId] ?? options.preferredVersion;
    return [first, first == 4 ? 3 : 4];
  }

  /// Send get-all-info with the preferred version; if the device stays silent try the other of 3/4 once.
  Future<ZenithFrame?> _handshake(_Session s) async {
    for (final version in _candidateVersions(s)) {
      final waiter = Completer<ZenithFrame?>();
      s.handshakeWaiter = waiter;
      s.handshakeTimer?.cancel();
      s.handshakeTimer = Timer(options.handshakeTimeout, () {
        if (!waiter.isCompleted) waiter.complete(null);
      });
      _log('handshake', {'version': version});
      final frame = ZenithMessages.getDeviceInfo(ZenithProtocol.infoAll).toFrame(version: version);
      _log('tx', {'hex': _hex(frame), 'message': 'handshake get-all-info v$version'});
      try {
        await _writeChunked(s.deviceId, frame);
      } catch (e) {
        _log('writeError', {'error': '$e', 'message': 'handshake'});
      }
      final reply = await waiter.future;
      s.handshakeTimer?.cancel();
      if (!_isCurrent(s)) return null;
      if (reply != null) return reply;
    }
    return null;
  }

  void _established(_Session s, ZenithFrame reply) {
    s.establishedAt = _now();
    _reconnecting = false;
    final supported = options.supportedVersions.contains(reply.version);
    _negotiatedVersion = supported ? reply.version : _negotiatedVersion;
    if (supported) _rememberedVersions[s.deviceId] = reply.version;
    _log('ready', {'replyVersion': reply.version, 'supported': supported});
    final outcomeState = ZenithConnectionState(
      phase: supported ? ZenithConnectionPhase.ready : ZenithConnectionPhase.versionMismatch,
      deviceId: s.deviceId,
      attempt: _attempt,
      protocolVersion: reply.version,
      reason: supported ? null : 'The glasses speak protocol version ${reply.version}; update their firmware.',
    );
    // A link that stays up past the quick-drop window is healthy: forget earlier failures.
    s.stableTimer = Timer(options.quickDropThreshold, () {
      if (_isCurrent(s)) {
        _consecutiveFailures = 0;
        _reconnectIndex = 0;
      }
    });
    _emit(outcomeState);
    if (supported) {
      if (options.syncTimeOnConnect) syncTime();
      if (options.pollBattery) {
        s.pollTimer = Timer.periodic(options.batteryPollInterval, (_) {
          if (_isCurrent(s)) requestInfo(ZenithProtocol.infoBattery);
        });
      }
    }
    _completeOutcome(outcomeState);
  }

  /// The link of [s] ended or never came up. Clears the session synchronously, then decides about a retry.
  void _linkLost(_Session s, String reason) {
    if (!_isCurrent(s)) return;
    final wasEstablished = s.established;
    final quick = wasEstablished && _now().difference(s.establishedAt!) < options.quickDropThreshold;
    _endSession(s);
    _resetInfo();
    if (!wasEstablished || quick) {
      _consecutiveFailures++;
    } else {
      _consecutiveFailures = 0;
      _reconnectIndex = 0;
    }
    _log('drop', {'reason': reason, 'established': wasEstablished, 'failures': _consecutiveFailures});
    final likely = _likelyAnotherController;
    if (!wasEstablished) {
      final failed = ZenithConnectionState(
        phase: ZenithConnectionPhase.failed,
        deviceId: s.deviceId,
        reason: reason,
        attempt: _attempt,
        likelyAnotherController: likely,
      );
      _emit(failed);
      _completeOutcome(failed);
      // Keep trying when asked to, and always while a reconnect after a drop is under way.
      if ((options.retryFailedConnect || _reconnecting) && !_userDisconnected) _scheduleReconnect();
      return;
    }
    _emit(
      ZenithConnectionState(
        phase: ZenithConnectionPhase.disconnected,
        deviceId: s.deviceId,
        reason: reason,
        attempt: _attempt,
        likelyAnotherController: likely,
      ),
    );
    if (options.autoReconnect && !_userDisconnected) {
      _reconnecting = true;
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delays = options.reconnectDelays;
    final delay = delays.isEmpty ? Duration.zero : delays[math.min(_reconnectIndex, delays.length - 1)];
    _reconnectIndex++;
    _log('reconnect', {'inMs': delay.inMilliseconds, 'index': _reconnectIndex});
    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      if (_userDisconnected || _wanted == null || _session != null) return;
      _startAttempt();
    });
  }

  /// End [s] synchronously: cancel its subscriptions and timers, empty the outbox, and let go of the link.
  void _endSession(_Session s) {
    if (s.dead) return;
    s.dead = true;
    s.connectTimer?.cancel();
    s.handshakeTimer?.cancel();
    s.pollTimer?.cancel();
    s.stableTimer?.cancel();
    final waiter = s.handshakeWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete(null);
    unawaited(s.notify?.cancel());
    unawaited(s.link?.cancel()); // cancelling the link subscription disconnects (flutter_reactive_ble)
    s.decoder.reset();
    _queue.reset();
    if (identical(_session, s)) _session = null;
  }

  /// Tear down whatever is going on and reset device state. [emit] publishes the disconnected state.
  void _teardown({required bool emit}) {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    final s = _session;
    if (s != null) _endSession(s);
    _resetInfo();
    if (emit) {
      _emit(const ZenithConnectionState(phase: ZenithConnectionPhase.disconnected));
    }
    _completeOutcome(const ZenithConnectionState(phase: ZenithConnectionPhase.disconnected));
  }

  /// Forget everything the glasses told us: it describes a link that no longer exists.
  void _resetInfo() {
    if (identical(_info, ZenithDeviceInfo.empty)) return;
    _info = ZenithDeviceInfo.empty;
    if (!_infoChanges.isClosed) _infoChanges.add(_info);
  }

  void _completeOutcome(ZenithConnectionState state) {
    final c = _outcome;
    _outcome = null;
    if (c != null && !c.isCompleted) c.complete(state);
  }

  void _emit(ZenithConnectionState state) {
    _state = state;
    if (!_connection.isClosed) _connection.add(state);
  }

  // ---- Receiving -------------------------------------------------------------------------------------------------

  void _onChunk(_Session s, Uint8List chunk) {
    if (!_isCurrent(s)) return;
    _log('rx', {'hex': _hex(chunk)});
    final errorsBefore = s.decoder.crcErrors;
    final frames = s.decoder.addChunk(chunk);
    if (s.decoder.crcErrors > errorsBefore) _log('crcError', {'total': s.decoder.crcErrors});
    for (final frame in frames) {
      _onFrame(s, frame);
    }
  }

  void _onFrame(_Session s, ZenithFrame frame) {
    final waiter = s.handshakeWaiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete(frame);
    final parsed = ZenithMessages.parse(frame);
    _log('frame', {'version': frame.version, 'command': frame.command, 'bytes': frame.data.length, 'type': '${parsed.runtimeType}'});
    if (!_frames.isClosed) _frames.add(frame);
    final updated = _info.apply(parsed);
    if (!identical(updated, _info)) {
      _info = updated;
      _log('info', {'type': '${parsed.runtimeType}'});
      if (!_infoChanges.isClosed) _infoChanges.add(updated);
    }
    if (!_incoming.isClosed) _incoming.add(parsed);
  }

  // ---- Sending ---------------------------------------------------------------------------------------------------

  Future<void> _writeToCurrent(Uint8List bytes) {
    final s = _session;
    if (s == null) return Future.error(const ZenithTransportException('not connected'));
    return transport.write(s.deviceId, bytes);
  }

  Future<void> _writeChunked(String deviceId, Uint8List frame) async {
    final step = options.writeChunkSize > 0 ? options.writeChunkSize : frame.length;
    for (var i = 0; i < frame.length; i += step) {
      await transport.write(deviceId, Uint8List.sublistView(frame, i, math.min(i + step, frame.length)));
    }
  }

  bool _canSend(ZenithOutgoing message) {
    final phase = _state.phase;
    if (phase == ZenithConnectionPhase.ready) return true;
    // On a version mismatch only the protected get-device-info command may be used.
    return phase == ZenithConnectionPhase.versionMismatch && message.command == ZenithProtocol.cmdGetDeviceInfo;
  }

  /// Queue any message. Returns false (and logs `dropped`) when the state does not allow sending it.
  bool send(
    ZenithOutgoing message, {
    String? key,
    Duration minInterval = Duration.zero,
    ZenithSendPriority priority = ZenithSendPriority.normal,
    int? version,
  }) {
    if (!_canSend(message)) {
      _log('dropped', {'message': '$message', 'phase': _state.phase.name});
      return false;
    }
    _queue.enqueue(message, key: key, minInterval: minInterval, priority: priority, version: version);
    return true;
  }

  /// Queue an arbitrary command (the probe). [version] overrides the negotiated version for this one frame.
  bool sendRaw(int command, List<int> data, {int? version}) =>
      send(ZenithOutgoing(command, Uint8List.fromList(data)), version: version);

  /// The glasses' own data fields as switch-field entries (name, unit, value), 1 s floor, latest wins.
  void setFields(List<ZenithField> fields) => send(
    ZenithMessages.switchFields(fields),
    key: 'switchField',
    minInterval: ZenithSendQueue.switchFieldInterval,
  );

  /// Plain `0x02/0x00` field values (not used by Engyne v1), 500 ms floor, latest wins.
  void setFieldValues(List<String?> values) =>
      send(ZenithMessages.fieldValues(values), key: 'fieldValue', minInterval: ZenithSendQueue.fieldValueInterval);

  void setProgress(int percent) => send(ZenithMessages.activityProgress(percent), key: 'progress');

  void setActivityTime(int state, int elapsedSeconds) =>
      send(ZenithMessages.activityTime(state, elapsedSeconds), key: 'activityTime');

  /// A goal-achieved popup.
  void showPopup(String text) =>
      send(ZenithMessages.goalPopup(text), key: 'popup', priority: ZenithSendPriority.high);

  /// A notification popup (command 0x05: [appName] small, [title] larger) shown in the glasses' Message module.
  /// The page says this is Android only (iOS forwards notifications over ANCS instead), so on iOS it may do
  /// nothing; check on a unit. Held to one per [minInterval] (default 1 s) so a popup cannot be spammed; a newer
  /// one replaces a waiting one.
  void showNotification(String appName, String title, {Duration? minInterval}) => send(
    ZenithMessages.notification(appName, title),
    key: 'notification',
    minInterval: minInterval ?? const Duration(seconds: 1),
    priority: ZenithSendPriority.high,
  );

  /// Start navigation with [points] (already in the 130 x 80 area) and draw the route. Replaces any earlier route.
  void sendRoute(List<ZenithPoint> points) {
    _queue.cancelKey('navPassed');
    send(ZenithMessages.navStart(points.length), key: 'navStart', priority: ZenithSendPriority.high);
    send(ZenithMessages.navRoute(points), key: 'navRoute', priority: ZenithSendPriority.high);
  }

  /// The rider has passed [count] of the route's points; the last one is at ([x], [y]).
  void setPassed(int count, int x, int y) => send(ZenithMessages.navPassed(count, x, y), key: 'navPassed');

  /// Show a turn prompt: an icon (see `ZenithNavIcon`) and text.
  void showTurn(int iconId, String text) =>
      send(ZenithMessages.navInfo(iconId, text), key: 'navInfo', priority: ZenithSendPriority.high);

  void setNavPositionText(String text) => send(ZenithMessages.navPositionText(text), key: 'navPosition');

  void setNavRouteText(String text) => send(ZenithMessages.navRouteText(text), key: 'navRouteText');

  void endNavigation() {
    _queue.cancelKey('navRoute');
    _queue.cancelKey('navPassed');
    _queue.cancelKey('navInfo');
    send(ZenithMessages.navEnd(), key: 'navStart', priority: ZenithSendPriority.high);
  }

  void setBrightness(int percent) => send(ZenithMessages.setBrightness(percent), key: 'brightness');

  void setVolume(int percent) => send(ZenithMessages.setVolume(percent), key: 'volume');

  /// UI mode 0, 1 or 2 (see `ZenithProtocol.uiMode1..3`).
  void setUiMode(int mode) => send(ZenithMessages.setUiMode(mode), key: 'uiMode');

  /// Show or hide UI elements (an OR of `ZenithProtocol.display*` bits).
  void setDisplayStatus(int mask) => send(ZenithMessages.setDisplayStatus(mask), key: 'displayStatus');

  void setLayout(int mode, List<ZenithModulePlacement> modules) =>
      send(ZenithMessages.layoutSetModules(mode, modules), key: 'layout:$mode');

  void getLayoutModule(int mode, int moduleId) => send(ZenithMessages.layoutGetModule(mode, moduleId));

  void resetLayout(int mode, int moduleId) => send(ZenithMessages.layoutReset(mode, moduleId));

  /// Ask for a kind of device info (`ZenithProtocol.infoAll` for everything).
  void requestInfo([int type = ZenithProtocol.infoAll]) => send(ZenithMessages.getDeviceInfo(type), key: 'info:$type');

  /// Tell the glasses the app pressed a button (`ZenithProtocol.appButtonLeft` / `Right` / `Power`).
  void pressButton(int appButton) => send(ZenithMessages.virtualButtonFromApp(appButton));

  void showReminder({String? name, String? value, int status = 0, bool auto = false}) =>
      send(ZenithMessages.aiReminder(name: name, value: value, status: status, auto: auto), key: 'reminder');

  /// Sync the glasses' clock to now, in the unit set by [ZenithClientOptions.timeUnit].
  void syncTime() => send(ZenithMessages.syncTime(_now(), unit: options.timeUnit), key: 'time');

  // ---- Helpers ---------------------------------------------------------------------------------------------------

  void _log(String event, Map<String, Object?> data) => onLog?.call(event, data);

  static String _hex(List<int> bytes) =>
      bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ').toUpperCase();
}
