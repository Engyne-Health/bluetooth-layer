# Changelog

## 0.5.0

- **UI modes in the web simulator.** The viewer draws all three modes from `state.uiMode`: 0 Default / Standard (as
  before), 1 Gauge / Dashboard (Ride 1 and 2, the info bar, navigation and the Left/Right Gauge modules showing the
  `0x02/0x02` dashboard fields, or `--`), 2 Minimal / Focus (one large field, the info bar and the next turn as a
  banner). Per-mode positions are invented; a layout the app sets with `0x09` for the active mode replaces them. A mode
  badge and buttons let you change the mode on the glasses side (click a mode name).
- **`ZenithVirtualDevice.remoteSwitchesMode`** (default `false`; also a `ZenithVirtualGlasses` constructor option and
  property): when on, a RIGHT remote press also cycles the unit's own UI mode 0 -> 1 -> 2 -> 0. The app still gets the
  button event, then a UI-mode info frame (`0x00`, type `0x07`), because the page says the device proactively sends
  info when it changes. The left button never switches mode. The option survives `reset()`.
- **`changeUiMode(mode)`** on `ZenithVirtualDevice` and `ZenithVirtualGlasses`: change the mode on the unit itself;
  an open link is told. Nothing is sent when the mode does not change.
- **Viewer messages:** `{"type":"mode","mode":0|1|2}` and `{"type":"config","remoteSwitchesMode":bool}`; the state JSON
  has a new `remoteSwitchesMode` field. The viewer has a checkbox 'Right remote also switches mode on the glasses
  (firmware)'.

## 0.4.1

- **Rate-floor margin:** `ZenithSendQueue.rateMargin` (default 50 ms, `ZenithClientOptions.rateMargin`) is added to every rate
  floor. The queue stamped a send when the write started, but the glasses measure the gap between frames *arriving*, so
  switch fields could land 996-999 ms apart and trip the simulator's 'limits it to 1000 ms or more' warning. Set it to
  `Duration.zero` to get the exact spec floors.

## 0.4.0

- **Web simulator**, like ActiveLook's: `dart run tool/zenith_simulator/server.dart` serves a browser page (port 8788)
  that shows the virtual glasses (640 x 480 display, remote buttons, battery, drop link, clear, warnings, raw TX/RX
  frame log), relaying over WebSockets (`/ws/app`, `/ws/viewer`) to the app.
- `ZenithSimulatorTransport`: a `ZenithTransport` that talks to the simulator over a WebSocket (`uriFor(host:)`,
  with a clear "start the simulator" error when it is not running).
- `ZenithVirtualDevice`: the glasses behaviour extracted from `ZenithVirtualGlasses` into plain Dart (`receive`,
  `remoteEvent`, `pressRemote`, `setBattery`, `clearDisplay`, `linkUp` / `linkDown`, `reset`, `stateToJson`).
  `ZenithVirtualGlasses` now wraps it; its public API is unchanged.
- `ZenithSimulatorServer`, and a Dart-VM-only barrel `package:zenith_sdk/zenith_sdk_core.dart` with no Flutter
  imports so the server runs with `dart run`.
- Dependency: `web_socket_channel`. `ZenithVirtualState` uses `package:meta` instead of Flutter's foundation.

## 0.3.0

- `ZenithVirtualGlasses`: a software stand-in for the glasses. It is a `ZenithTransport`, so the real `ZenithClient`
  runs against it unchanged. Answers get-device-info with real CRC-checked frames in 17-byte notify chunks, decodes
  every frame written to it (reassembling split writes) into a `ZenithVirtualState`, checks the spec's rules and
  records violations as warnings, honours the protected commands on a version mismatch, and offers `pressRemote`,
  `setBattery`, `setConnected` (out of range / back) and `clearDisplay`.
- `ZenithGlassesSimulatorView`: a widget drawing the virtual unit (640 x 480, Default UI mode) with controls, the
  warnings and the frame log. Layout positions are invented; sizes are from the page.
- `ZenithVirtualLayout`, `zenithNavIconName` and `zenithNavIconNames`.
- `example/`: a Simulator tab that runs a client against the virtual unit, with a demo ride.
- `docs/virtual-glasses.md`.

## 0.2.0

- Transport seam: `ZenithTransport`, `FlutterReactiveBleTransport` (flutter_reactive_ble 5.6.0), and
  `FakeZenithTransport` (records writes, injects notify chunks, failures and drops, scripted get-info device).
- `ZenithScanStrategy` with pure matchers: 128-bit service UUID, name `C01` / 16-bit UUID `8FE4`, MAC prefix
  `50:C0:F0`.
- `ZenithSendQueue`: serialised outbox, latest-wins per key, 500 ms / 1000 ms rate floors, priority for navigation
  and popups, 20-byte write-with-response chunks.
- `ZenithClient`: connect, version handshake (4 then 3, remembered per device), time sync, battery poll, device
  info streams, remote-button events, reconnect with backoff, "likely another controller" hint, session-guarded
  callbacks, and a data-shaped sending API.
- `example/`: the protocol probe app, and `docs/probe-checklist.md`.

## 0.1.0

- Protocol constants, CRC-16/IBM, frame encoder and streaming decoder.
- Typed outgoing message builders and incoming parsers for the Zenith BLE Protocol v1.0.
