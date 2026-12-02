import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../protocol/zenith_protocol.dart';
import 'zenith_scan_strategy.dart';
import 'zenith_transport.dart';

/// [ZenithTransport] over `flutter_reactive_ble`. One instance can scan and hold one link at a time per device id.
class FlutterReactiveBleTransport implements ZenithTransport {
  final FlutterReactiveBle _ble;

  static final Uuid _service = Uuid.parse(ZenithProtocol.serviceUuid);
  static final Uuid _writeChar = Uuid.parse(ZenithProtocol.writeCharacteristicUuid);
  static final Uuid _notifyChar = Uuid.parse(ZenithProtocol.notifyCharacteristicUuid);

  FlutterReactiveBleTransport({FlutterReactiveBle? ble}) : _ble = ble ?? FlutterReactiveBle();

  QualifiedCharacteristic _qualified(String deviceId, Uuid characteristic) =>
      QualifiedCharacteristic(characteristicId: characteristic, serviceId: _service, deviceId: deviceId);

  @override
  Stream<ZenithScanResult> scan(ZenithScanStrategy strategy, {bool matchOnly = true}) {
    final filter = strategy == ZenithScanStrategy.serviceUuid ? [_service] : <Uuid>[];
    return _ble.scanForDevices(withServices: filter, scanMode: ScanMode.lowLatency).map(toScanResult).where((r) {
      // With the platform filter on, the device is already a match (the advert may list the UUID in a form our
      // matcher does not recognise), so only apply the matcher to the unfiltered strategies.
      if (!matchOnly || strategy == ZenithScanStrategy.serviceUuid) return true;
      return zenithScanMatches(strategy, r);
    });
  }

  /// Map a platform advertisement to a [ZenithScanResult] (public for tests).
  @visibleForTesting
  static ZenithScanResult toScanResult(DiscoveredDevice d) => ZenithScanResult(
    id: d.id,
    name: d.name,
    rssi: d.rssi,
    serviceUuids: [for (final u in d.serviceUuids) u.toString()],
    manufacturerData: d.manufacturerData,
    connectable: switch (d.connectable) {
      Connectable.available => true,
      Connectable.unavailable => false,
      Connectable.unknown => null,
    },
  );

  @override
  Stream<ZenithLinkState> connect(String deviceId, {Duration timeout = const Duration(seconds: 12)}) {
    return _ble.connectToDevice(id: deviceId, connectionTimeout: timeout).map((update) {
      if (update.failure != null) {
        throw ZenithTransportException('Connection failed: ${update.failure!.message}');
      }
      return switch (update.connectionState) {
        DeviceConnectionState.connecting => ZenithLinkState.connecting,
        DeviceConnectionState.connected => ZenithLinkState.connected,
        DeviceConnectionState.disconnecting => ZenithLinkState.disconnecting,
        DeviceConnectionState.disconnected => ZenithLinkState.disconnected,
      };
    });
  }

  @override
  Future<void> discoverServices(String deviceId) async {
    await _ble.discoverAllServices(deviceId);
    final services = await _ble.getDiscoveredServices(deviceId);
    final zenith = services.where((s) => s.id == _service);
    if (zenith.isEmpty) {
      throw ZenithTransportException('Zenith service ${ZenithProtocol.serviceUuid} not found on $deviceId');
    }
    final chars = zenith.first.characteristics.map((c) => c.id).toSet();
    if (!chars.contains(_writeChar) || !chars.contains(_notifyChar)) {
      throw ZenithTransportException('Zenith write/notify characteristics not found on $deviceId');
    }
  }

  @override
  Stream<Uint8List> notifications(String deviceId) =>
      _ble.subscribeToCharacteristic(_qualified(deviceId, _notifyChar)).map(Uint8List.fromList);

  @override
  Future<void> write(String deviceId, Uint8List bytes) =>
      _ble.writeCharacteristicWithResponse(_qualified(deviceId, _writeChar), value: bytes);

  @override
  Future<int?> requestMtu(String deviceId, int mtu) async {
    try {
      return await _ble.requestMtu(deviceId: deviceId, mtu: mtu);
    } catch (_) {
      return null; // iOS negotiates on its own; some Android stacks refuse
    }
  }

  /// The link is owned by the stream returned from [connect]; cancelling that subscription (done by the client)
  /// disconnects. Nothing further to do here.
  @override
  Future<void> disconnect(String deviceId) async {}

  @override
  Future<void> dispose() async {}
}
