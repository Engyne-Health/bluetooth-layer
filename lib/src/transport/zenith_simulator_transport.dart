import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../protocol/zenith_protocol.dart';
import 'zenith_scan_strategy.dart';
import 'zenith_transport.dart';

/// A [ZenithTransport] that talks to the browser-based glasses simulator (`tool/zenith_simulator`) over a WebSocket,
/// instead of to Bluetooth. Every write goes to the simulator as `{"type":"write","hex":"..."}`; every
/// `{"type":"notify","hex":"..."}` it sends back arrives as a notification. The virtual unit and the page that shows
/// it live in the simulator process, so the app needs no Bluetooth (the Android emulator has none).
///
/// Debug use only. Start the simulator first (`dart run tool/zenith_simulator/server.dart`). Scanning needs no
/// server: it reports one virtual unit; connecting fails with a clear message when the simulator is not running.
class ZenithSimulatorTransport implements ZenithTransport {
  /// The simulator's app endpoint on [host]: `ws://host:8788/ws/app`. On the Android emulator use `10.0.2.2`, which
  /// the emulator maps to the host machine; elsewhere `localhost`.
  static Uri uriFor({String host = 'localhost', int port = 8788}) =>
      Uri(scheme: 'ws', host: host, port: port, path: '/ws/app');

  /// The device id the virtual unit advertises.
  static const String virtualDeviceId = 'virtual-zenith';

  /// The name the virtual unit advertises.
  static const String virtualDeviceName = 'C01 (virtual)';

  final Uri uri;
  final String deviceId;
  final String name;

  WebSocketChannel? _channel;
  StreamController<Uint8List>? _notify;
  StreamController<ZenithLinkState>? _state;
  bool _disposed = false;

  ZenithSimulatorTransport({required this.uri, this.deviceId = virtualDeviceId, this.name = virtualDeviceName});

  @override
  Stream<ZenithScanResult> scan(ZenithScanStrategy strategy, {bool matchOnly = true}) {
    // The same advertisement the virtual unit gives: 16-bit UUID 0x8FE4, the name, the MAC as manufacturer data. So,
    // like the real unit, it does not match a filter on the full 128-bit UUID.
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
        if (controller.isClosed || _disposed) return;
        if (matchOnly && !zenithScanMatches(strategy, advert)) return;
        controller.add(advert);
      }),
    );
    return controller.stream;
  }

  @override
  Stream<ZenithLinkState> connect(String deviceId, {Duration timeout = const Duration(seconds: 12)}) {
    final state = StreamController<ZenithLinkState>();
    state.onListen = () => unawaited(_open(deviceId, state, timeout));
    state.onCancel = () => _closeLink(state, announce: false);
    return state.stream;
  }

  Future<void> _open(String requested, StreamController<ZenithLinkState> state, Duration timeout) async {
    if (_disposed || requested != deviceId) {
      state.addError(ZenithTransportException('no virtual glasses with id $requested'));
      unawaited(state.close());
      return;
    }
    _closeLink(_state, announce: false);
    state.add(ZenithLinkState.connecting);
    final WebSocketChannel channel;
    try {
      channel = WebSocketChannel.connect(uri);
      await channel.ready.timeout(timeout);
    } catch (e) {
      state.addError(
        ZenithTransportException(
          'Could not reach the Zenith glasses simulator at $uri ($e). '
          'Start it: dart run tool/zenith_simulator/server.dart',
        ),
      );
      unawaited(state.close());
      return;
    }
    if (state.isClosed) {
      unawaited(channel.sink.close());
      return;
    }
    _channel = channel;
    _state = state;
    final notify = StreamController<Uint8List>.broadcast();
    _notify = notify;
    state.add(ZenithLinkState.connected);
    channel.stream.listen(
      (message) {
        if (message is! String) return;
        try {
          final json = jsonDecode(message);
          if (json is Map && json['type'] == 'notify' && json['hex'] is String && !notify.isClosed) {
            notify.add(_fromHex(json['hex'] as String));
          }
        } on FormatException {
          // Garbage from the server: ignore.
        }
      },
      onError: (Object e) {
        if (!state.isClosed) state.addError(ZenithTransportException('simulator link error: $e'));
      },
      onDone: () {
        if (identical(_channel, channel)) _closeLink(state, announce: true);
      },
    );
  }

  void _closeLink(StreamController<ZenithLinkState>? state, {required bool announce}) {
    final channel = _channel;
    final notify = _notify;
    if (state == null || !identical(_state, state)) {
      // Not the live link (a failed attempt, or already closed): just make sure the stream ends.
      if (state != null && !state.isClosed && announce) {
        state.add(ZenithLinkState.disconnected);
        unawaited(state.close());
      }
      return;
    }
    _channel = null;
    _notify = null;
    _state = null;
    if (channel != null) unawaited(channel.sink.close());
    if (notify != null && !notify.isClosed) unawaited(notify.close());
    if (!state.isClosed) {
      if (announce) state.add(ZenithLinkState.disconnected);
      unawaited(state.close());
    }
  }

  @override
  Future<void> discoverServices(String deviceId) async {
    if (_channel == null || deviceId != this.deviceId) {
      throw const ZenithTransportException('Zenith service not found (not connected to the simulator)');
    }
  }

  @override
  Stream<Uint8List> notifications(String deviceId) {
    final notify = _notify;
    if (notify == null || deviceId != this.deviceId) throw const ZenithTransportException('not connected');
    return notify.stream;
  }

  @override
  Future<void> write(String deviceId, Uint8List bytes) async {
    final channel = _channel;
    if (channel == null || deviceId != this.deviceId) throw const ZenithTransportException('not connected');
    channel.sink.add(jsonEncode({'type': 'write', 'hex': _toHex(bytes)}));
  }

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async => mtu.clamp(23, 247);

  @override
  Future<void> disconnect(String deviceId) async {
    if (deviceId == this.deviceId) _closeLink(_state, announce: true);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _closeLink(_state, announce: false);
  }

  static String _toHex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join().toUpperCase();

  static Uint8List _fromHex(String hex) {
    final clean = hex.replaceAll(RegExp(r'\s+'), '');
    if (clean.length.isOdd) throw const FormatException('odd number of hex digits');
    final out = Uint8List(clean.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(clean.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }
}
