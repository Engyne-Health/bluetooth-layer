import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

void main() {
  test('transport value types print readably', () {
    final r = ZenithScanResult(id: 'x', name: 'C01', rssi: -50, manufacturerData: Uint8List(0));
    expect(r.toString(), contains('C01'));
    expect(const ZenithTransportException('nope').toString(), contains('nope'));
    expect(const ZenithConnectionState(phase: ZenithConnectionPhase.ready).toString(), contains('ready'));
    expect(
      const ZenithConnectionState(phase: ZenithConnectionPhase.failed, reason: 'r', likelyAnotherController: true)
          .toString(),
      allOf(contains('"r"'), contains('likelyAnotherController')),
    );
  });

  test('the fake transport scripts a get-info reply and splits notifications', () async {
    final t = FakeZenithTransport();
    final events = <ZenithLinkState>[];
    final sub = t.connect('d').listen(events.add);
    await Future<void>.delayed(Duration.zero);
    expect(events, [ZenithLinkState.connecting, ZenithLinkState.connected]);
    final chunks = <Uint8List>[];
    final n = t.notifications('d').listen(chunks.add);
    await t.write('d', ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery).toFrame());
    await Future<void>.delayed(Duration.zero);
    expect(t.sentFrames.length, 1);
    expect(chunks.expand((c) => c).length, greaterThan(8));
    expect(chunks.every((c) => c.length <= 17), isTrue);
    await n.cancel();
    await sub.cancel();
    expect(t.lastLink!.cancelledByClient, isTrue);
    await t.dispose();
  });
}
