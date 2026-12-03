import 'dart:typed_data';

import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

ZenithScanResult result({
  String id = 'AA:BB:CC:DD:EE:FF',
  String name = '',
  List<String> uuids = const [],
  List<int> manufacturer = const [],
}) => ZenithScanResult(
  id: id,
  name: name,
  rssi: -60,
  serviceUuids: uuids,
  manufacturerData: Uint8List.fromList(manufacturer),
);

void main() {
  group('zenithIsServiceUuid', () {
    test('accepts the full 128-bit UUID in any case, with or without dashes', () {
      expect(zenithIsServiceUuid('8fe4e987-0824-8b2c-2e59-22c7287395c3'), isTrue);
      expect(zenithIsServiceUuid('8FE4E987-0824-8B2C-2E59-22C7287395C3'), isTrue);
      expect(zenithIsServiceUuid('{8fe4e98708248b2c2e5922c7287395c3}'), isTrue);
    });

    test('accepts the advertised 16-bit prefix only when allowed', () {
      expect(zenithIsServiceUuid('8fe4'), isTrue);
      expect(zenithIsServiceUuid('8FE4'), isTrue);
      expect(zenithIsServiceUuid('8fe4', allow16Bit: false), isFalse);
    });

    test('accepts what a real unit advertises: swapped bytes, short or expanded onto the base UUID', () {
      expect(zenithIsServiceUuid('e48f'), isTrue);
      expect(zenithIsServiceUuid('0000e48f-0000-1000-8000-00805f9b34fb'), isTrue);
      expect(zenithIsServiceUuid('00008fe4-0000-1000-8000-00805f9b34fb'), isTrue);
      expect(zenithIsServiceUuid('0000e48f-0000-1000-8000-00805f9b34fb', allow16Bit: false), isFalse);
      expect(zenithIsServiceUuid('0000fe78-0000-1000-8000-00805f9b34fb'), isFalse);
    });

    test('names: C01 or anything starting Zenith', () {
      expect(zenithIsAdvertisedName('C01'), isTrue);
      expect(zenithIsAdvertisedName('Zenith Pro'), isTrue);
      expect(zenithIsAdvertisedName('zenith'), isTrue);
      expect(zenithIsAdvertisedName('ENVY Photo 6200 series'), isFalse);
      expect(zenithIsAdvertisedName(''), isFalse);
    });

    test('rejects other UUIDs', () {
      expect(zenithIsServiceUuid('180d'), isFalse);
      expect(zenithIsServiceUuid('8fe4e988-0824-8b2c-2e59-22c7287395c3'), isFalse);
    });
  });

  group('zenithMacHasOui', () {
    test('matches 50:C0:F0 in any case and separator', () {
      expect(zenithMacHasOui('50:C0:F0:12:34:56'), isTrue);
      expect(zenithMacHasOui('50:c0:f0:12:34:56'), isTrue);
      expect(zenithMacHasOui('50-C0-F0-12-34-56'), isTrue);
      expect(zenithMacHasOui('50C0F0123456'), isTrue);
    });

    test('rejects another vendor, short strings and iOS UUIDs', () {
      expect(zenithMacHasOui('AA:BB:CC:12:34:56'), isFalse);
      expect(zenithMacHasOui('50:C0:F0'), isFalse);
      expect(zenithMacHasOui('50C0F0AA-BBCC-DDEE-FF00-112233445566'), isFalse);
    });
  });

  group('zenithManufacturerDataHasOui', () {
    test('finds the OUI after a company id, in either byte order', () {
      expect(zenithManufacturerDataHasOui(Uint8List.fromList([0xFF, 0xFF, 0x50, 0xC0, 0xF0, 1, 2, 3])), isTrue);
      expect(zenithManufacturerDataHasOui(Uint8List.fromList([3, 2, 1, 0xF0, 0xC0, 0x50])), isTrue);
    });

    test('is false for unrelated or short data', () {
      expect(zenithManufacturerDataHasOui(Uint8List.fromList([0x50, 0xC0])), isFalse);
      expect(zenithManufacturerDataHasOui(Uint8List.fromList([1, 2, 3, 4, 5])), isFalse);
      expect(zenithManufacturerDataHasOui(Uint8List(0)), isFalse);
    });
  });

  group('zenithScanMatches', () {
    test('serviceUuid needs the 128-bit UUID in the advert', () {
      expect(zenithScanMatches(ZenithScanStrategy.serviceUuid, result(uuids: [ZenithProtocol.serviceUuid])), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.serviceUuid, result(uuids: ['8fe4'])), isFalse);
      expect(zenithScanMatches(ZenithScanStrategy.serviceUuid, result(name: 'C01')), isFalse);
    });

    test('nameOrUuid16 accepts the name C01, the 16-bit UUID or the full UUID', () {
      expect(zenithScanMatches(ZenithScanStrategy.nameOrUuid16, result(name: 'C01')), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.nameOrUuid16, result(uuids: ['8fe4'])), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.nameOrUuid16, result(uuids: [ZenithProtocol.serviceUuid])), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.nameOrUuid16, result(name: 'Other', uuids: ['180d'])), isFalse);
    });

    test('macPrefix accepts the id or the manufacturer data', () {
      expect(zenithScanMatches(ZenithScanStrategy.macPrefix, result(id: '50:C0:F0:00:00:01')), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.macPrefix, result(manufacturer: [0x50, 0xC0, 0xF0, 1, 2, 3])), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.macPrefix, result()), isFalse);
    });
  });

  group('FlutterReactiveBleTransport.toScanResult', () {
    test('maps a platform advertisement', () {
      final device = DiscoveredDevice(
        id: '50:C0:F0:12:34:56',
        name: 'C01',
        serviceData: const {},
        manufacturerData: Uint8List.fromList([1, 2, 3]),
        rssi: -55,
        serviceUuids: [Uuid.parse('8fe4'), Uuid.parse(ZenithProtocol.serviceUuid)],
        connectable: Connectable.available,
      );
      final r = FlutterReactiveBleTransport.toScanResult(device);
      expect(r.id, '50:C0:F0:12:34:56');
      expect(r.name, 'C01');
      expect(r.rssi, -55);
      expect(r.manufacturerData, [1, 2, 3]);
      expect(r.connectable, isTrue);
      expect(r.serviceUuids.length, 2);
      expect(zenithScanMatches(ZenithScanStrategy.nameOrUuid16, r), isTrue);
      expect(zenithScanMatches(ZenithScanStrategy.serviceUuid, r), isTrue);
    });

    test('maps connectable unavailable and unknown', () {
      DiscoveredDevice d(Connectable c) => DiscoveredDevice(
        id: 'x',
        name: '',
        serviceData: const {},
        manufacturerData: Uint8List(0),
        rssi: 0,
        serviceUuids: const [],
        connectable: c,
      );
      expect(FlutterReactiveBleTransport.toScanResult(d(Connectable.unavailable)).connectable, isFalse);
      expect(FlutterReactiveBleTransport.toScanResult(d(Connectable.unknown)).connectable, isNull);
    });
  });

  group('FakeZenithTransport.scan', () {
    test('applies the strategy matcher unless matchOnly is false', () async {
      final t = FakeZenithTransport();
      final matched = <String>[];
      final all = <String>[];
      final a = t.scan(ZenithScanStrategy.nameOrUuid16).listen((r) => matched.add(r.id));
      final b = t.scan(ZenithScanStrategy.nameOrUuid16, matchOnly: false).listen((r) => all.add(r.id));
      t.addScanResult(result(id: 'one', name: 'C01'));
      t.addScanResult(result(id: 'two', name: 'Other'));
      await Future<void>.delayed(Duration.zero);
      expect(matched, ['one']);
      expect(all, ['one', 'two']);
      expect(t.scanCalls, ['nameOrUuid16:match', 'nameOrUuid16:all']);
      await a.cancel();
      await b.cancel();
      await t.dispose();
    });
  });
}
