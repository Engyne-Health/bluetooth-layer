import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

class ViewRig {
  DateTime clock = DateTime.utc(2026, 12, 2, 10);
  late final ZenithVirtualGlasses glasses = ZenithVirtualGlasses(now: () => clock);
  final List<Uint8List> chunks = [];
  StreamSubscription<ZenithLinkState>? linkSub;

  String get id => glasses.deviceId;

  void link() {
    linkSub = glasses.connect(id).listen((_) {});
    glasses.notifications(id).listen(chunks.add);
  }

  Future<void> send(ZenithOutgoing message) => glasses.write(id, message.toFrame());

  List<ZenithFrame> get replies {
    final decoder = ZenithFrameDecoder();
    return [for (final c in chunks) ...decoder.addChunk(c)];
  }

  Future<void> pump(WidgetTester tester, {bool showLog = true}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ZenithGlassesSimulatorView(glasses: glasses, showLog: showLog),
        ),
      ),
    );
  }

  /// Remove the view (cancelling its ticker) and release the glasses.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    // Not awaited: awaiting a StreamSubscription.cancel() inside testWidgets hangs the test harness.
    unawaited(linkSub?.cancel());
    await glasses.dispose();
  }
}

void main() {
  void bigSurface(WidgetTester tester) {
    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('an idle unit shows empty slots, the caption and no ticker', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    await r.pump(tester);
    expect(find.byKey(const ValueKey('zv-ride-0')), findsOneWidget);
    expect(find.text('--'), findsNWidgets(4));
    expect(find.text('0:00:00'), findsNothing); // clock text is "■ 0:00:00"
    expect(find.textContaining('0:00:00'), findsOneWidget);
    expect(find.textContaining('--:--'), findsOneWidget);
    expect(find.textContaining('UI mode Default (0)'), findsOneWidget);
    expect(find.textContaining('link down'), findsOneWidget);
    expect(find.byKey(const ValueKey('zv-warnings')), findsNothing);
    expect(find.byKey(const ValueKey('zv-log')), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('switch fields fill Ride 1 to 4; field values fill in when there are no switch fields', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(
      ZenithMessages.switchFields(const [
        ZenithField('Dist', 'Km', '12.3'),
        ZenithField('SPD', 'km/h', '31.4'),
        ZenithField('GAP', 's', ''),
      ]),
    );
    await tester.pump();
    expect(find.text('12.3'), findsOneWidget);
    expect(find.text('31.4'), findsOneWidget);
    expect(find.text('Dist'), findsOneWidget);
    expect(find.text('km/h'), findsOneWidget);
    expect(find.text('--'), findsNWidgets(2)); // the empty GAP value and the unused fourth slot
    r.glasses.clearDisplay();
    await r.send(ZenithMessages.fieldValues(['7', null]));
    await tester.pump();
    expect(find.text('7'), findsOneWidget);
    expect(find.text('F1'), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('the activity clock ticks locally while started and freezes when paused', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.activityTime(ZenithProtocol.activityStarted, 59));
    await tester.pump();
    expect(find.textContaining('▶ 0:00:59'), findsOneWidget);
    r.clock = r.clock.add(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('▶ 0:01:02'), findsOneWidget);
    await r.send(ZenithMessages.activityTime(ZenithProtocol.activityPaused, 3725));
    await tester.pump();
    expect(find.textContaining('⏸ 1:02:05'), findsOneWidget);
    expect(find.byKey(const ValueKey('zv-paused')), findsOneWidget);
    r.clock = r.clock.add(const Duration(seconds: 30));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.textContaining('⏸ 1:02:05'), findsOneWidget);
    await r.send(ZenithMessages.activityTime(ZenithProtocol.activityEnded, 0));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-paused')), findsNothing);
    await r.finish(tester);
  });

  testWidgets('the device clock follows the time sync, in UTC', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.syncTime(DateTime.utc(2026, 12, 2, 9, 30)));
    await tester.pump();
    expect(find.textContaining('09:30Z'), findsOneWidget);
    r.clock = r.clock.add(const Duration(minutes: 5));
    await r.send(ZenithMessages.setVolume(10)); // any frame triggers a rebuild
    await tester.pump();
    expect(find.textContaining('09:35Z'), findsOneWidget);
    // A millisecond timestamp is understood too.
    await r.send(ZenithMessages.syncTime(DateTime.utc(2026, 12, 2, 11, 15), unit: ZenithTimeUnit.milliseconds));
    await tester.pump();
    expect(find.textContaining('11:15Z'), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('a goal popup shows, fades near the end and disappears after five seconds', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.goalPopup('50 km reached'));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-popup')), findsOneWidget);
    expect(find.text('50 km reached'), findsOneWidget);
    r.clock = r.clock.add(const Duration(milliseconds: 4500));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('zv-popup')), findsOneWidget); // fading
    r.clock = r.clock.add(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('zv-popup')), findsNothing);
    await r.finish(tester);
  });

  testWidgets('a notification shows its app name and title, fades near the end and goes after six seconds', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.notification('Engyne', 'Off route'));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-notification')), findsOneWidget);
    expect(find.text('Engyne'), findsOneWidget);
    expect(find.text('Off route'), findsOneWidget);
    r.clock = r.clock.add(const Duration(seconds: 5));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('zv-notification')), findsOneWidget);
    r.clock = r.clock.add(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('zv-notification')), findsNothing);
    await r.finish(tester);
  });

  testWidgets('an AI reminder shows with its direction arrow, then goes', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.aiReminder(name: 'SPD', value: '31', status: 1));
    await tester.pump();
    expect(find.text('SPD 31 ▲'), findsOneWidget);
    await r.send(ZenithMessages.aiReminder(name: 'PWR', value: '250', status: 2));
    await tester.pump();
    expect(find.text('PWR 250 ▼'), findsOneWidget);
    r.clock = r.clock.add(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const ValueKey('zv-reminder')), findsNothing);
    await r.finish(tester);
  });

  testWidgets('navigation: route map, texts and the turn icon with its id and name', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    expect(find.byKey(const ValueKey('zv-turn-icon')), findsNothing);
    const route = [ZenithPoint(0, 0), ZenithPoint(40, 20), ZenithPoint(90, 30), ZenithPoint(130, 80)];
    await r.send(ZenithMessages.navStart(route.length));
    await r.send(ZenithMessages.navRoute(route));
    await r.send(ZenithMessages.navPassed(2, 40, 20));
    await r.send(ZenithMessages.navRouteText('12.4 km left'));
    await r.send(ZenithMessages.navPositionText('Main St'));
    await r.send(ZenithMessages.navInfo(ZenithNavIcon.continueSlightLeft, 'Bear left in 200 m'));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-route')), findsOneWidget);
    expect(find.text('Bear left in 200 m'), findsOneWidget);
    expect(find.text('Main St'), findsOneWidget);
    expect(find.text('12.4 km left'), findsOneWidget);
    expect(find.text('#9\ncontinueSlightLeft'), findsOneWidget);
    // Every icon family draws without throwing.
    for (final id in [
      ZenithNavIcon.uturn,
      ZenithNavIcon.roundaboutRight,
      ZenithNavIcon.rotaryLeft,
      ZenithNavIcon.arriveLeft,
      ZenithNavIcon.flag,
      ZenithNavIcon.close,
      ZenithNavIcon.invalid,
      ZenithNavIcon.onRampSharpRight,
      ZenithNavIcon.mergeSlightRight,
      ZenithNavIcon.departRight,
      ZenithNavIcon.continueStraight,
      200,
    ]) {
      await r.send(ZenithMessages.navInfo(id, 'x'));
      await tester.pump();
      expect(find.byKey(const ValueKey('zv-turn-icon')), findsOneWidget);
    }
    expect(find.textContaining('unknown'), findsWidgets);
    await r.send(ZenithMessages.navEnd());
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-turn-icon')), findsNothing);
    await r.finish(tester);
  });

  testWidgets('progress fills the indicator bar; low battery shows a banner; gauge mode shows dashboard fields', (
    tester,
  ) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.activityProgress(50));
    await tester.pump();
    final fill = tester.widget<FractionallySizedBox>(
      find.descendant(of: find.byKey(const ValueKey('zv-progress')), matching: find.byType(FractionallySizedBox)),
    );
    expect(fill.heightFactor, 0.5);
    expect(find.byKey(const ValueKey('zv-low-battery')), findsNothing);
    r.glasses.setBattery(10);
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-low-battery')), findsOneWidget);
    r.glasses.setBattery(10, charging: true);
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-low-battery')), findsNothing);
    await r.send(ZenithMessages.setUiMode(1));
    await r.send(ZenithMessages.dashboardFields(leftFieldId: 3, leftValue: 12.5, rightFieldId: 5, rightValue: 3.25));
    await tester.pump();
    expect(find.textContaining('field 3\n12.5'), findsOneWidget);
    expect(find.textContaining('field 5\n3.3'), findsOneWidget);
    expect(find.textContaining('UI mode Gauge (1)'), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('layout overrides hide and move modules', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    expect(find.byKey(const ValueKey('zv-ride-0')), findsOneWidget);
    await r.send(ZenithMessages.layoutSetModules(0, const [ZenithModulePlacement(0x01, false, 0, 0)]));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-ride-0')), findsNothing);
    expect(find.byKey(const ValueKey('zv-ride-1')), findsOneWidget);
    await r.send(ZenithMessages.layoutReset(0, ZenithModules.all));
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-ride-0')), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('the remote buttons send a press then a release to the app', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await tester.tap(find.byKey(const ValueKey('zv-right')));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byKey(const ValueKey('zv-left')));
    await tester.pump(const Duration(milliseconds: 150));
    final events = r.replies.map(ZenithMessages.parse).whereType<ZenithButtonEvent>().toList();
    expect(events.map((e) => (e.button, e.pressed)), [
      (ZenithRemoteButton.right, true),
      (ZenithRemoteButton.right, false),
      (ZenithRemoteButton.left, true),
      (ZenithRemoteButton.left, false),
    ]);
    await r.finish(tester);
  });

  testWidgets('the battery checkbox, range switch and clear button drive the unit', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.activityProgress(70));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('zv-charging')));
    await tester.pump();
    expect(r.glasses.state.value.charging, isTrue);
    expect(find.textContaining('charging'), findsWidgets);
    final slider = find.byKey(const ValueKey('zv-battery'));
    await tester.drag(slider, const Offset(-3000, 0));
    await tester.pump();
    expect(r.glasses.state.value.battery, lessThan(10));
    await tester.tap(find.byKey(const ValueKey('zv-clear')));
    await tester.pump();
    expect(r.glasses.state.value.progressPercent, isNull);
    expect(find.text('Out of range'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('zv-available')));
    await tester.pump();
    expect(r.glasses.state.value.available, isFalse);
    expect(r.glasses.state.value.linked, isFalse);
    expect(find.text('Out of range'), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('warnings and the frame log are listed, and showLog: false hides the log', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.fieldValues(['1']));
    await r.send(ZenithMessages.fieldValues(['2'])); // too soon: a warning
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-warnings')), findsOneWidget);
    expect(find.textContaining('Field values (0x02/0x00) sent'), findsOneWidget);
    expect(find.textContaining('app → glasses'), findsWidgets);
    expect(find.textContaining('field values ×1'), findsWidgets);
    expect(find.textContaining('1 warnings'), findsOneWidget);
    await r.pump(tester, showLog: false);
    await tester.pump();
    expect(find.byKey(const ValueKey('zv-log')), findsNothing);
    expect(find.byKey(const ValueKey('zv-warnings')), findsOneWidget);
    await r.finish(tester);
  });

  testWidgets('glasses to app frames and notes appear in the log with their hex', (tester) async {
    bigSurface(tester);
    final r = ViewRig();
    r.link();
    await r.pump(tester);
    await r.send(ZenithMessages.getDeviceInfo(ZenithProtocol.infoBattery));
    await tester.pump();
    expect(find.textContaining('glasses → app'), findsWidgets);
    expect(find.textContaining('E9 87'), findsWidgets);
    r.glasses.clearDisplay();
    await tester.pump();
    expect(find.textContaining('note'), findsWidgets);
    await r.finish(tester);
  });

  testWidgets('swapping the glasses object re-binds the view', (tester) async {
    bigSurface(tester);
    final a = ViewRig();
    final b = ViewRig();
    a.link();
    b.link();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ZenithGlassesSimulatorView(glasses: a.glasses)),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: ZenithGlassesSimulatorView(glasses: b.glasses)),
      ),
    );
    await b.send(ZenithMessages.switchFields(const [ZenithField('B', '', '99')]));
    await tester.pump();
    expect(find.text('99'), findsOneWidget);
    await a.send(ZenithMessages.switchFields(const [ZenithField('A', '', '11')]));
    await tester.pump();
    expect(find.text('11'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await a.glasses.dispose();
    await b.glasses.dispose();
  });
}
