# Changelog

## 0.7.1

- **Scan matcher fixed from the first real unit (probe, 2026-12-03):** the glasses advertise the name `Zenith Pro`
  (not `C01`) and the 16-bit UUID as `0xE48F`, the page's `0x8FE4` with the bytes the other way round. Android also
  reports a short UUID expanded onto the Bluetooth base UUID (`0000e48f-0000-1000-8000-00805f9b34fb`), which the old
  `8fe4` string compare could never match. `zenithIsServiceUuid` now accepts the short and expanded forms in both
  byte orders; new `zenithIsAdvertisedName` accepts `C01` or any name starting `Zenith`. Before this, strategy b (what
  Engyne uses) found nothing; only the MAC-prefix strategy found the unit (`50:C0:F0:EC:D3:94`, manufacturer data
  `50 C0 F0 EC D3 94 43 32 31`, connectable).
- **Probe: Ride demo (Commands tab):** one tap starts an activity and feeds the glasses what Engyne sends at the start of
  a ride (activity started, four ride fields, navigation start, route, route text, position text, a turn), then one
  frame a second (field values, route progress, turns, a time resync every 15 s) until Stop. Spaced to respect the
  500 ms field floor.


## 0.7.0

- **Simulator redrawn like the vendor's own app:** green outlines and text over a background photo, in the Default
  layout measured from the vendor's app-guide thumbnails (Navigation 19,42; Direction Prompt 282,2; Track 490,31;
  Indicator Bar 8,158; Info Bar 19,424; Ride 1-4 at y 424). Navigation shows the turn icon, the short `0x05` text
  large and the `0x04` position text below; the Track box carries the `0x03` route info text; the indicator bar is
  filled by the activity progress; the ride fields show a ▲ / ▼ trend mark for a few seconds after `0x02/0x03`
  (`averageStatusAtMs` in the state JSON, `ZenithVirtualState.averageStatusAt`). Gauge and Minimal are restyled, with
  invented positions.
- **Bright HUD:** one strong green (#00FF30) for all text, icons, outlines, the route and the bars; 2 px full-opacity
  outlines, bold larger text and a soft green glow; secondary states (labels, the inactive turn arrow, the unpassed
  route) are lighter-opacity versions of the same green; the photo gets only a very light overlay. The canvas keeps its
  true 640 x 480 (4:3) aspect on narrow windows.
- **Background photo:** `tool/zenith_simulator/background.png` is bundled and served at `GET /background`; override
  with `--background <path>` or `ZENITH_SIM_BACKGROUND` (png, jpg, webp); missing files fall back with a warning,
  and finally to a plain dark screen. The state message carries `hasBackground`. New:
  `ZenithSimulatorServer(backgroundImagePath:)`, `chooseBackground(...)`, `backgroundContentType(path)`,
  `hasBackground`, and `server.dart --port <n>`. The server finds its files from its own script, so it runs from any
  directory.
- **Refresh to pick up edits:** `ZenithSimulatorServer(viewerHtmlLoader:)` re-reads the page on every `GET /` (the
  standalone tool passes one that reads `viewer.html`), and `/background` re-reads the image when its modified time
  or size changes (cached otherwise, always `no-cache`); a failing read serves the last good copy, and a background
  that appears later is picked up. Restart only for Dart server changes.
- `ZenithVirtualLayout.defaults` for Default mode follow the measured positions; the popups, radar, phone, AI, pause,
  low-battery and gauge defaults moved so they do not sit under the new layout.

## 0.6.0

- **Notification popup (command 0x05):** `ZenithMessages.notification(appName, title)` (UTF-8, 2-byte big-endian
  lengths, truncated on a character boundary to `ZenithProtocol.notificationAppNameMax` 24 / `notificationTitleMax` 64
  bytes, both guesses as the page gives no limits) and `ZenithClient.showNotification(appName, title, {minInterval})`
  (high priority, one per second by default). The page says it is Android only; iOS uses ANCS.
- The virtual device decodes it into `ZenithVirtualState.notification` (`ZenithVirtualNotification`) with warnings for
  over-cap and trailing bytes; the web viewer and the Flutter view draw it in the Message module (app name small,
  title larger, about six seconds).
- Probe: Commands > Notification popup, and checklist case E5.

## 0.5.1

- **Probe app: Gauges tab** for finding the dashboard field-ID mapping on real glasses (the page's `0x02/0x02`
  "field mapping table" is not published). Switch to Gauge mode / back to Default, show both gauges, send chosen IDs and
  float values to the left and right gauge (decimal or `0x..` IDs, speed/power, HR/cadence and distance/altitude
  presets), a **sweep** that steps one gauge through a range of IDs (default `0x00`-`0x14`, every 3 s, minimum 0.5 s,
  pause/resume/stop and prev/next) with the current ID shown large and each step noted in the frame log, and a result
  grid ("what did ID n show on the left / right gauge") saved on the phone with a Copy button.
- `GaugeSweep` (probe app helper, with tests): the sweep sequencing as a pure class driven by `Timer.periodic`.
- Simulator viewer labels each gauge with the activity-field name for its ID (speed, power, ...) as a *guessed*
  mapping, noted in the page footer.
- `docs/probe-checklist.md` section H: exact gauge steps and a blank results table.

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
