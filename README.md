# zenith_sdk

Pure Dart/Flutter library for the Bluetooth LE protocol spoken by Zenith-protocol smart glasses
(source: `docs/zenith-ble-protocol-v1.0.md`). No native code; the real transport uses `flutter_reactive_ble`.

## What is in it

| Layer | Pieces |
|---|---|
| Protocol | `ZenithProtocol`, `ZenithNavIcon`, `ZenithModules`, `ZenithFieldId` (constants); `ZenithCrc16`, `ZenithFrame.encode`, `ZenithFrameDecoder` (reassembles the device's 17-byte notify packets, resyncs after garbage, drops bad CRCs); `ZenithMessages` builders (host to device) and `ZenithMessages.parse` (device to host) |
| Transport | `ZenithTransport` (scan, one GATT link, notify, write); `FlutterReactiveBleTransport` (real); `FakeZenithTransport` (tests and simulators: records writes, injects notify chunks, failures, drops, and can play a scripted device) |
| Client | `ZenithClient`: connect, discover, subscribe, version handshake, time sync, device-info streams, button events, reconnect with backoff, a rate-limited coalescing outbox (`ZenithSendQueue`) and a data-shaped API (`setFields`, `setProgress`, `setActivityTime`, `sendRoute`, `setPassed`, `showTurn`, `showPopup`, `setBrightness`, `setUiMode`, `setLayout`, `sendRaw`, ...) |
| Virtual glasses | `ZenithVirtualDevice` (the behaviour, plain Dart), `ZenithVirtualGlasses` (in-process `ZenithTransport`) and `ZenithGlassesSimulatorView` (Flutter widget); and the **web simulator**: `tool/zenith_simulator/server.dart`, `ZenithSimulatorServer`, `ZenithSimulatorTransport`; see `docs/virtual-glasses.md` |
| Probe | `example/`: a developer app to scan, connect, send any command and read the raw frame log (see below) |

## Usage

```dart
import 'package:zenith_sdk/zenith_sdk.dart';

final client = ZenithClient(
  transport: FlutterReactiveBleTransport(),
  onLog: (event, data) => debugPrint('$event $data'),
);

client.connection.listen((s) => print(s)); // connecting, handshaking, ready, ...
final state = await client.connect(deviceId); // first outcome: ready, versionMismatch or failed
if (state.isReady) {
  client.setFields([const ZenithField('GAP', 's', '+12')]);   // coalesced, >= 1 s apart
  client.setActivityTime(ZenithProtocol.activityStarted, 125);
  client.showTurn(ZenithNavIcon.continueLeft, 'Turn left in 200 m');
}
client.battery.listen((b) => print('${b.percent}%'));
client.buttons.listen((e) => print('${e.button} pressed=${e.pressed}')); // handlebar remote only
await client.disconnect();
```

### Connection behaviour

- Handshake: sends get-all-info with protocol version 4; if the glasses stay silent for 3 s it retries once with
  version 3, and remembers what worked per device. A reply in a version outside `supportedVersions` gives
  `versionMismatch`, after which only get-device-info is sent.
- A link that ends within 3 s of becoming ready, or repeated connect failures, set
  `ZenithConnectionState.likelyAnotherController`: the glasses keep one primary connection, so the Cybersight app,
  a watch or a bike computer holding them is the usual cause.
- Every callback belongs to a session; a late event from a dropped or replaced link is ignored.
- `ZenithClientOptions` holds every tunable (timeouts, backoff, write chunk size, MTU request, time-sync unit,
  battery poll). Defaults follow the Engyne plan's working assumptions (section 9.1) and are meant to be changed
  once a unit disagrees.

### Finding the glasses (`ZenithScanStrategy`)

The advertisement carries only the 16-bit UUID `0x8FE4`, the name `C01` and the MAC as manufacturer data, not the
full 128-bit UUID. So there are three strategies and the probe shows which works on each platform:

1. `serviceUuid`: platform filter on the 128-bit service UUID (may miss the glasses).
2. `nameOrUuid16`: unfiltered; accept the 16-bit UUID, the 128-bit UUID or the name `C01`.
3. `macPrefix`: unfiltered; accept MAC prefix `50:C0:F0` (device id on Android; manufacturer data on both).

## Virtual glasses (no hardware)

```dart
final glasses = ZenithVirtualGlasses();
final client = ZenithClient(transport: glasses.transport);
await client.connect(glasses.deviceId);
// show ZenithGlassesSimulatorView(glasses: glasses) in a debug panel; assert on glasses.state.value in tests
```

### Web simulator (a separate browser page)

Like ActiveLook's: a local server hosts the virtual glasses and a viewer page, and the app talks to it over a
WebSocket instead of Bluetooth. Works on an emulator.

```
dart run tool/zenith_simulator/server.dart        # then open http://localhost:8788
```

```dart
// debug builds only: the Android emulator reaches the host as 10.0.2.2
final transport = ZenithSimulatorTransport(uri: ZenithSimulatorTransport.uriFor(host: '10.0.2.2'));
final client = ZenithClient(transport: transport);
```

The page shows the 640 x 480 display in the active UI mode (Default, Gauge or Minimal; click a mode name to change it on
the glasses), remote buttons, an option for a right press to also switch the mode as the firmware might, battery,
drop-link and clear controls, the spec-rule warnings and the raw TX/RX frames. The pure-Dart pieces (`ZenithVirtualDevice`, `ZenithSimulatorServer`) are in
`package:zenith_sdk/zenith_sdk_core.dart`.

The page draws the HUD as green outlines over a background photo, in the layout of the vendor's own app guide for the
main Default modules. The photo is `tool/zenith_simulator/background.png`, bundled with the tool and served at
`/background`. To use another image (png, jpg or webp), pass `--background <path>` or set `ZENITH_SIM_BACKGROUND`;
if no image can be found the page falls back to a plain dark screen. `--port <n>` changes the port.

**Refresh the page to pick up edits to `viewer.html` or the background image; restart only for changes to the Dart
server.** The server re-reads `viewer.html` on every page load, and re-reads the background when its file changes
(a cheap stat per request; the image is cached otherwise and always sent with `Cache-Control: no-cache`). If a read
fails it serves the last good copy.

```
dart run tool/zenith_simulator/server.dart --background C:/pictures/ride.jpg --port 8790
```

It proves the app uses the protocol correctly, not how the real glasses draw it. Read `docs/virtual-glasses.md`.

## The probe app (`example/`)

A throwaway developer tool for working through the open protocol questions on a real unit. Never shipped in
Engyne.

```
cd example
flutter run            # Android or iOS device (BLE does not work on an emulator)
```

**Before you start:** the glasses must NOT be connected to the Cybersight app (close it, or disconnect the glasses
there) and must NOT be paired in the phone's Bluetooth settings. They keep one primary connection, and a competing
controller causes intermittent pairing and drops.

Tabs: **Scan** (strategy picker, raw adverts with UUIDs and manufacturer data), **Device** (connect, state, device
info, per-type info requests), **Commands** (one tap sends one frame: switch fields, field values, activity,
navigation with canned routes and an icon picker, brightness/volume/UI mode/display status/time sync, layout,
virtual buttons, AI reminder, raw hex, a protocol-version-3 toggle and a time-unit toggle), **Log** (raw TX/RX hex,
decoded frames, CRC errors; copy to clipboard), **Notes** (saved on the phone) and **Simulator** (a client
against the virtual glasses, with a demo ride; works on an emulator). Work through
`docs/probe-checklist.md`.

The Android build uses compileSdk 37 and AGP 9.4.1 because `reactive_ble_mobile` requires SDK 37.

## Tests

```
flutter analyze
flutter test --coverage
```

The real `FlutterReactiveBleTransport` needs a BLE stack, so only its advertisement mapping is unit-tested;
everything else runs against `FakeZenithTransport` under `fake_async`.

## Boundary

The library knows the glasses and the protocol, and nothing about Engyne: no route types, no l10n, no Engyne
imports. The Engyne app maps its own data onto these builders.

Vendor and protocol names (Cybersight, Zenith) are internal only. They must never appear in user-facing copy; users
see "Engyne Active Glasses".
