import 'dart:typed_data';

import 'zenith_scan_strategy.dart';

/// One advertisement seen while scanning, as the platform reported it. UUIDs are lower-case strings exactly as
/// advertised: either 4 hex digits (16-bit) or the dashed 128-bit form.
class ZenithScanResult {
  /// Platform device id: the MAC address on Android, a per-phone UUID on iOS.
  final String id;
  final String name;
  final int rssi;
  final List<String> serviceUuids;
  final Uint8List manufacturerData;
  final bool? connectable;

  const ZenithScanResult({
    required this.id,
    required this.name,
    required this.rssi,
    this.serviceUuids = const [],
    required this.manufacturerData,
    this.connectable,
  });

  @override
  String toString() => 'ZenithScanResult($id "$name" rssi $rssi uuids $serviceUuids)';
}

/// What the platform link is doing. Errors on the stream carry the failure.
enum ZenithLinkState { connecting, connected, disconnecting, disconnected }

/// The platform seam: scanning, one GATT link, the notify characteristic and the write characteristic. Knows nothing
/// about frames or the protocol. [FlutterReactiveBleTransport] is the real one; [FakeZenithTransport] is for tests.
abstract class ZenithTransport {
  /// Scan for glasses. With [matchOnly] false every advertisement is reported (the probe uses this to show raw
  /// adverts); with it true only those the [strategy] accepts are.
  Stream<ZenithScanResult> scan(ZenithScanStrategy strategy, {bool matchOnly = true});

  /// Connect to [deviceId]. The stream reports link states and ends when the link is gone; **cancelling the
  /// subscription disconnects** (the flutter_reactive_ble convention), so the owner must keep it until done.
  Stream<ZenithLinkState> connect(String deviceId, {Duration timeout = const Duration(seconds: 12)});

  /// Find the Zenith service and its write and notify characteristics. Throws if they are not there.
  Future<void> discoverServices(String deviceId);

  /// Notify chunks from the device (at most 17 bytes each per the spec). Ends when the link ends.
  Stream<Uint8List> notifications(String deviceId);

  /// Write [bytes] to the write characteristic, with response, completing when the device has acknowledged.
  Future<void> write(String deviceId, Uint8List bytes);

  /// Ask for a larger ATT MTU where the platform allows it. Returns the negotiated MTU, or null when unsupported.
  Future<int?> requestMtu(String deviceId, int mtu);

  /// Drop the link to [deviceId].
  Future<void> disconnect(String deviceId);

  /// Release everything.
  Future<void> dispose();
}

/// A transport-level failure (no service, connect error, write error, ...).
class ZenithTransportException implements Exception {
  final String message;
  const ZenithTransportException(this.message);

  @override
  String toString() => 'ZenithTransportException: $message';
}
