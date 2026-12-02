import 'dart:async';
import 'dart:typed_data';

import '../protocol/zenith_frame.dart';
import '../protocol/zenith_protocol.dart';
import 'zenith_scan_strategy.dart';
import 'zenith_transport.dart';

/// What [FakeZenithTransport.connect] does when listened to.
enum FakeConnectBehaviour { succeed, fail, hang }

/// One fake GATT link, created per [FakeZenithTransport.connect] call.
class FakeZenithLink {
  final String deviceId;
  final StreamController<ZenithLinkState> _state = StreamController<ZenithLinkState>();
  final StreamController<Uint8List> _notify = StreamController<Uint8List>.broadcast();

  /// True once the client cancelled its subscription (a client-side disconnect).
  bool cancelledByClient = false;

  FakeZenithLink(this.deviceId);

  bool get isOpen => !_state.isClosed;

  /// Push a link state to the client.
  void emit(ZenithLinkState state) {
    if (!_state.isClosed) _state.add(state);
  }

  /// Report a link error and end the stream.
  void fail(String message) {
    if (_state.isClosed) return;
    _state.addError(ZenithTransportException(message));
    _close();
  }

  /// The device drops the link: `disconnected`, then the streams end.
  void drop() {
    if (_state.isClosed) return;
    _state.add(ZenithLinkState.disconnected);
    _close();
  }

  void _close() {
    _state.close();
    _notify.close();
  }

  /// Send [bytes] from the device as notify chunks of at most [chunkSize] bytes (the spec's limit is 17).
  void notify(List<int> bytes, {int chunkSize = ZenithProtocol.maxDeviceToHostChunk}) {
    if (_notify.isClosed) return;
    for (var i = 0; i < bytes.length; i += chunkSize) {
      final end = i + chunkSize > bytes.length ? bytes.length : i + chunkSize;
      _notify.add(Uint8List.fromList(bytes.sublist(i, end)));
    }
  }
}

/// In-memory [ZenithTransport] for tests and the simulator: records every write, reassembles what was written into
/// frames, lets a test inject scan results, notify chunks, failures and drops, and can play a scripted device that
/// answers get-device-info.
class FakeZenithTransport implements ZenithTransport {
  // ---- Configuration a test sets --------------------------------------------------------------------------------

  FakeConnectBehaviour connectBehaviour = FakeConnectBehaviour.succeed;

  /// Number of upcoming connect attempts to fail before [connectBehaviour] applies.
  int failNextConnects = 0;

  Duration connectDelay = Duration.zero;
  Object? discoverError;
  Object? writeError;

  /// When set, [discoverServices] waits for it (lets a test disconnect mid-handshake).
  Completer<void>? discoverGate;

  /// When set, [write] waits for it.
  Completer<void>? writeGate;

  int? mtuResult;
  bool mtuThrows = false;

  /// Play a scripted device: answer a get-all-info request with [scriptedInfo].
  bool scriptedDevice = true;

  /// Protocol versions the scripted device answers to (an unanswered request simulates a version it does not speak).
  Set<int> respondToVersions = {3, 4};

  /// Version byte used in the scripted device's replies.
  int replyVersion = ZenithProtocol.version;

  /// Data fields of the replies sent for a get-all-info request, in order (version, battery, ...).
  List<Uint8List> scriptedInfo = defaultInfo();

  /// Reply to a lone `getDeviceInfo(type)` request with this type's entry too (battery polls).
  bool answerSingleInfoRequests = true;

  /// Default scripted info: version 0.1.38 built 2025-03-28, battery 80% discharging, brightness 50, volume 40,
  /// serial `ZT123456789012`, UI mode 0, activation 1, unit system metric.
  static List<Uint8List> defaultInfo() => [
    Uint8List.fromList([0x01, 0x00, 0x01, 0x26, 0x19, 0x03, 0x1C]),
    Uint8List.fromList([0x02, 80, 0]),
    Uint8List.fromList([0x03, 50]),
    Uint8List.fromList([0x04, 40]),
    Uint8List.fromList([0x05, ...'ZT123456789012'.codeUnits]),
    Uint8List.fromList([0x07, 0]),
    Uint8List.fromList([0x09, 1]),
    Uint8List.fromList([0x0B, 0]),
  ];

  // ---- What a test inspects -------------------------------------------------------------------------------------

  final List<String> scanCalls = [];
  final List<String> connectCalls = [];
  final List<String> disconnectCalls = [];
  final List<FakeZenithLink> links = [];

  /// Every raw write, in order, as the client sent it (after chunking).
  final List<Uint8List> writes = [];

  /// Frames reassembled from [writes].
  final List<ZenithFrame> sentFrames = [];

  final ZenithFrameDecoder _writeDecoder = ZenithFrameDecoder();
  final StreamController<ZenithScanResult> _scan = StreamController<ZenithScanResult>.broadcast();

  FakeZenithLink? get lastLink => links.isEmpty ? null : links.last;

  /// Frames sent with [command] as their command byte.
  List<ZenithFrame> sentWith(int command) => sentFrames.where((f) => f.command == command).toList();

  void clearWrites() {
    writes.clear();
    sentFrames.clear();
    _writeDecoder.reset();
  }

  /// Report an advertisement to anyone scanning.
  void addScanResult(ZenithScanResult result) => _scan.add(result);

  // ---- ZenithTransport ------------------------------------------------------------------------------------------

  @override
  Stream<ZenithScanResult> scan(ZenithScanStrategy strategy, {bool matchOnly = true}) {
    scanCalls.add('${strategy.name}:${matchOnly ? 'match' : 'all'}');
    return _scan.stream.where((r) => !matchOnly || zenithScanMatches(strategy, r));
  }

  @override
  Stream<ZenithLinkState> connect(String deviceId, {Duration timeout = const Duration(seconds: 12)}) {
    connectCalls.add(deviceId);
    final link = FakeZenithLink(deviceId);
    links.add(link);
    final failThis = failNextConnects > 0;
    if (failThis) failNextConnects--;
    final behaviour = failThis ? FakeConnectBehaviour.fail : connectBehaviour;
    final controller = link._state;
    controller.onListen = () async {
      controller.add(ZenithLinkState.connecting);
      if (connectDelay > Duration.zero) await Future<void>.delayed(connectDelay);
      if (controller.isClosed) return;
      switch (behaviour) {
        case FakeConnectBehaviour.succeed:
          controller.add(ZenithLinkState.connected);
        case FakeConnectBehaviour.fail:
          link.fail('connect failed (fake)');
        case FakeConnectBehaviour.hang:
          break;
      }
    };
    controller.onCancel = () {
      link.cancelledByClient = true;
      link._notify.close();
    };
    return controller.stream;
  }

  @override
  Future<void> discoverServices(String deviceId) async {
    final gate = discoverGate;
    if (gate != null) await gate.future;
    final error = discoverError;
    if (error != null) throw error;
  }

  @override
  Stream<Uint8List> notifications(String deviceId) {
    final link = links.lastWhere((l) => l.deviceId == deviceId, orElse: () => throw StateError('no link'));
    return link._notify.stream;
  }

  @override
  Future<void> write(String deviceId, Uint8List bytes) async {
    final gate = writeGate;
    if (gate != null) await gate.future;
    final error = writeError;
    if (error != null) throw error;
    writes.add(Uint8List.fromList(bytes));
    final frames = _writeDecoder.addChunk(bytes);
    for (final frame in frames) {
      sentFrames.add(frame);
      if (scriptedDevice) _respond(deviceId, frame);
    }
  }

  void _respond(String deviceId, ZenithFrame frame) {
    if (frame.command != ZenithProtocol.cmdGetDeviceInfo || frame.data.isEmpty) return;
    if (!respondToVersions.contains(frame.version)) return;
    final link = links.lastWhere((l) => l.deviceId == deviceId);
    final type = frame.data[0];
    final replies = type == ZenithProtocol.infoAll
        ? scriptedInfo
        : answerSingleInfoRequests
        ? scriptedInfo.where((d) => d.isNotEmpty && d[0] == type).toList()
        : const <Uint8List>[];
    for (final data in replies) {
      link.notify(ZenithFrame.encode(command: ZenithProtocol.cmdGetDeviceInfo, data: data, version: replyVersion));
    }
  }

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async {
    if (mtuThrows) throw const ZenithTransportException('mtu refused');
    return mtuResult;
  }

  @override
  Future<void> disconnect(String deviceId) async => disconnectCalls.add(deviceId);

  @override
  Future<void> dispose() async {
    await _scan.close();
    for (final l in links) {
      if (l.isOpen) l._close();
    }
  }
}
