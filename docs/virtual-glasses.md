# Virtual glasses

A software stand-in for a pair of Zenith-protocol glasses, so an app can be built and tested without hardware: on an
emulator (which has no Bluetooth), in widget tests and in CI. There are two ways to use it, over one shared core:

| | In-process | Web simulator (like ActiveLook's) |
|---|---|---|
| Class / tool | `ZenithVirtualGlasses` + `ZenithGlassesSimulatorView` | `tool/zenith_simulator/server.dart` + `ZenithSimulatorTransport` |
| Where the picture is | A Flutter widget inside the app or the probe | **A separate browser page**, http://localhost:8788 |
| Where the virtual unit runs | In the app's process | In the simulator server process |
| Best for | Tests, the probe's Simulator tab | Developing the real app on an emulator or phone |

Both wrap `ZenithVirtualDevice`, the actual glasses behaviour, in plain Dart (no Flutter, no Bluetooth, no sockets):
bytes in, notify chunks out, a `ZenithVirtualState` kept. That is also why the rules below apply to both.

## The web simulator (separate browser page)

This is the one to use when developing Engyne itself: it works exactly like ActiveLook's simulator.

```
 app (emulator/phone)                     simulator server (dart run)                 browser tab
 ZenithClient                              ZenithVirtualDevice                          viewer.html
   -> ZenithSimulatorTransport  ws /ws/app  <-> relay  <-- state JSON --  ws /ws/viewer  -> 640x480 canvas,
      write {type:'write',hex}  ---------->   decode, answer, check rules                    controls, warnings,
      notify {type:'notify',hex} <---------                                                 raw TX/RX log
```

1. Start the server from the package root: `dart run tool/zenith_simulator/server.dart` (port **8788**, ActiveLook's
   uses 8787). It prints `Zenith glasses simulator listening on http://localhost:8788`.
2. Open http://localhost:8788: this is the glasses screen (waiting until an app connects).
3. Run the app with `ZenithSimulatorTransport(uri: ZenithSimulatorTransport.uriFor(host: ...))` as its transport,
   behind a debug-only flag. On the Android emulator use host `10.0.2.2` (the emulator's alias for the host machine);
   on Windows desktop or Chrome use `localhost`.
4. Connect and run as normal. The page shows what the app sends; its buttons act on the unit: **Left / Right remote**
   (press and release sent to the app), **battery slider and charging**, **Drop link** (the app sees the glasses leave
   range and its reconnect logic kicks in), **Clear display**. A badge shows whether an app is connected.
   The **UI mode** buttons (`0 Default / Standard`, `1 Gauge / Dashboard`, `2 Minimal / Focus`) change the mode on
   the glasses side, and the app is told with a UI-mode info frame. The checkbox **Right remote also switches mode on
   the glasses (firmware)** makes a right press cycle the mode as well as sending the button event, so you can
   develop the app against a firmware that does that (the page does not say whether the real one does: settle it
   with the probe). The viewer draws each mode: Default in the layout of the vendor's app guide, Gauge with the two
   dashboard gauges and Ride 1 and 2, Minimal with one large field and the next turn. A `0x09` layout the app sets
   for the active mode wins.

### What the page looks like

Bright green (#00FF30) outlines and text over a background photo, like the real glasses' monochrome green HUD: 2 px
outlines, bold text and a soft glow so it reads on a bright photo, with nothing filled
so the photo shows through. The Default (Standard) layout follows the vendor's own app guide, measured from the
thumbnails of its layout editor against the 640 x 480 screen (every size matches the protocol page):

| Module | Position (x, y) | Shows |
|---|---|---|
| Navigation 266 x 100 | 19, 42 | the turn icon, the short turn text (`0x05`, e.g. `358 m`) large and the position text (`0x04`, e.g. the street) below |
| Direction Prompt 74 x 36 | 282, 2 | two arrows, the next turn's side lit |
| Track 150 x 120 | 490, 31 | the route map, passed section and marker, with the route info text (`0x03`) along its bottom edge |
| Indicator Bar 24 x 272 | 8, 158 | a vertical bar filled by the activity progress (`0x02/0x04`) |
| Info Bar 100 x 45 | 19, 424 | the activity clock (ticking) and time of day / battery |
| Ride 1 to 4 114 x 46 | 142, 263, 385, 506 at y 424 | name, value, unit, and a ▲ / ▼ trend mark for a few seconds after `0x02/0x03` |

These positions are **estimates from small thumbnails** (the indicator bar's bottom edge overlaps the info bar by a
few pixels at these numbers). The positions of every other module, and the whole Gauge and Minimal layouts, are
**invented**. The font, colour and photo are stand-ins too.

### The background photo

The server serves `tool/zenith_simulator/background.png` (bundled with the tool) at `GET /background`, with
`Cache-Control: no-cache`, and tells the viewer with `hasBackground: true` in its state message. The viewer paints it
behind the 640 x 480 canvas (cover-fitted, with only a very light overlay so the photo stays bright). Override it with
`--background <path>` (or `--background=<path>`, or the `ZENITH_SIM_BACKGROUND` environment variable; the flag wins)
for any png, jpg or webp. An override that does not exist is reported and the bundled file is used instead; if the
bundled file is missing too, the page uses a plain dark screen. The server resolves the bundled file from its own
script, so `dart run tool/zenith_simulator/server.dart` works from any directory. `--port <n>` changes the port.

### Editing the page or the photo

**Refresh the page to pick up edits to `viewer.html` or the background; restart only for changes to the Dart
server.** `GET /` re-reads `viewer.html` from disk on every request (`ZenithSimulatorServer.viewerHtmlLoader`; the
standalone tool passes one), and `GET /background` re-reads the image whenever its modified time or size changes
(one cheap stat per request, cached otherwise, always `Cache-Control: no-cache`). A background that appears after
the server started is picked up too. If a read fails (a half-saved file) the last good copy is served. The page's
WebSocket reconnect behaviour is unchanged. The old `ZenithSimulatorServer(viewerHtml: ...)` constructor still serves
a fixed page, which is what the tests use.

Server details: `GET /` serves the page; `/ws/app` is the app (one at a time; a new connection replaces the old and
resets the unit to power-on state); `/ws/viewer` is any number of browser tabs, sent
`{"type":"state","appConnected":bool,"state":{...}}` after every change. The app sends
`{"type":"write","hex":"..."}` and receives `{"type":"notify","hex":"..."}` (the notify chunks, at most 17 bytes
each). The viewer sends `{"type":"remote","button":"left"|"right"}`,
`{"type":"battery","percent":n,"charging":b}`, `{"type":"clear"}`, `{"type":"drop"}`,
`{"type":"mode","mode":0|1|2}` (change the UI mode on the glasses) and
`{"type":"config","remoteSwitchesMode":bool}`. The server does no
interpretation itself: it hosts and relays, and `ZenithVirtualDevice` does the rest. If the server is not running,
`connect` fails with "Start it: dart run tool/zenith_simulator/server.dart".

`ZenithSimulatorServer` (in `package:zenith_sdk/zenith_sdk_core.dart`, a Dart-VM-only barrel with no Flutter) is the
same server as a class, for tests: `ZenithSimulatorServer(viewerHtml: ..., port: 0)`, then `start()` and `boundPort`.
Pass `backgroundImagePath:` to serve a photo (`ZenithSimulatorServer.chooseBackground(override:, env:, bundledPath:)`
picks one the way the standalone server does).

## The in-process version

`ZenithVirtualGlasses` is a software stand-in in the same process as the app. `ZenithGlassesSimulatorView` draws what
the virtual unit has been told, as a Flutter widget.

## How it works

```
 your app --> ZenithClient --> ZenithVirtualGlasses.transport (a ZenithTransport)
                                   |  wraps ZenithVirtualDevice (the same core the web simulator uses):
                                   |  decodes every frame (CRC-checked, split writes reassembled)
                                   |  answers get-device-info with real frames in <= 17-byte notify chunks
                                   |  checks the spec's rules, records violations as warnings
                                   v
                            ValueListenable<ZenithVirtualState> --> ZenithGlassesSimulatorView
```

It implements `ZenithTransport`, so the real `ZenithClient` runs unchanged: scan, connect, handshake, time sync,
battery poll, reconnect, send queue. Only the Bluetooth link underneath is replaced.

```dart
final glasses = ZenithVirtualGlasses();                       // or replyDelay: Duration(milliseconds: 150)
final client = ZenithClient(transport: glasses.transport);
await client.connect(glasses.deviceId);                       // 'virtual-zenith'
client.setFields([const ZenithField('SPD', 'km/h', '31.4')]);
// ... put ZenithGlassesSimulatorView(glasses: glasses) somewhere with a bounded height
glasses.pressRemote(ZenithRemoteButton.right);                // arrives on client.buttons
glasses.setBattery(12);                                       // pushed to the client, shows the low-battery banner
glasses.setConnected(false);                                  // out of range: the client sees a drop
await glasses.dispose();                                      // dispose widgets that listen to glasses.state first
```

Scanning: it advertises as the page describes (16-bit UUID `0x8FE4`, the name, the MAC prefix in manufacturer data),
so the `nameOrUuid16` and `macPrefix` strategies find it and the 128-bit `serviceUuid` filter does not, as with the
real unit.

## What it checks (warnings, never failures)

Everything goes into `ZenithVirtualState.warnings` (newest last, capped at 100) and the frame is still applied:

- CRC mismatches (the frame is dropped) and garbage between frames.
- Rate floors: field values closer than 500 ms, switch fields closer than 1000 ms.
- Length caps: switch field name 25, unit 10, value 10; field value 10; reminder name and value.
- Ranges: progress 0 to 100, brightness 1 to 100, volume 0 to 100, UI mode 0 to 2, display-status reserved bits,
  activity state, route point count 1 to 1024, route points inside 130 x 80, passed count not above the route
  length, layout positions on the 640 x 480 screen, module IDs and nav icon IDs in the page's tables.
- A route announced with a different count than sent (up to 255; longer routes are not compared).
- A time sync that looks like milliseconds (the page does not say the unit).
- Invalid UTF-8, malformed or truncated frames, unknown commands and sub-commands.
- An unsupported protocol version: only get-device-info and enter-ADFU are honoured, the reply is in the unit's own
  version (4), everything else is ignored, as the page says.
- Factory reset and enter-ADFU are accepted but only warn (a real unit would wipe or reboot).

Versions 3 and 4 are both accepted (the page says 4, its examples use 3); a reply echoes the request's version.

## What it does NOT prove

It proves the app speaks the protocol correctly. It does not prove:

- **How the real glasses draw it.** The picture is ours. Module sizes come from the protocol page, but their
  **default positions are estimates for the main Default-mode modules (measured from the vendor's app guide thumbnails)
  and invented for the rest** (`ZenithVirtualLayout.defaults`), the turn icons are generic glyphs chosen from
  the icon's name, and where the real unit puts the activity clock, progress, popups and reminders is a guess. Which
  Ride slot shows which switch field, whether fields rotate on a button press, how the route is fitted (whole route
  or following the rider), what each UI mode looks like and what the off-route state looks like are all unknown until
  the probe has been run on a unit (see `probe-checklist.md`).
- **Real Bluetooth timing.** Notifications arrive instantly (or after `replyDelay`), writes never fail or reorder, and
  there is no MTU or throughput limit beyond the 17-byte notify chunks. Rate trouble on a real link will not show up.
- **Firmware quirks.** Dropped or garbled frames, devices that ignore a command, the handlebar remote's own button
  handling, bonding and iOS ANCS behaviour, text the real font cannot draw (å ø æ and so on).
- **The remote.** `pressRemote` sends the documented press and release events; whether a real unit delivers them, or
  consumes some itself, is unknown.

Treat a clean virtual run as "the data is right", never as "it will look right on the glasses".

## How an app uses it

- **Development of the real app:** use the web simulator above (a separate browser page, like ActiveLook's). Point
  the app's glasses code at `ZenithSimulatorTransport` instead of `FlutterReactiveBleTransport` behind a
  debug-only flag (`kDebugMode`). Nothing remotely controlled may be able to turn this on in a release build.
  Showing `ZenithGlassesSimulatorView` inside an app is possible but not how Engyne uses it.
- **Tests:** drive the app against `ZenithVirtualGlasses(now: ...)` with an injected clock, then assert on
  `glasses.state.value` (fields, route, popups, warnings). An empty `warnings` list is a good assertion for a whole
  ride.
- **The probe:** the `example/` app has a Simulator tab that runs a client against the virtual unit with a demo ride.

## API

`ZenithVirtualGlasses({deviceId = 'virtual-zenith', name = 'C01 (virtual)', replyDelay, now})`

| Member | Purpose |
|---|---|
| `transport` | give this to `ZenithClient` (it is the glasses object itself) |
| `state` | `ValueListenable<ZenithVirtualState>`: everything shown or told, counters, warnings (<= 100), frame log (<= 200) |
| `pressRemote(button, {hold})` | remote button press now, release after `hold` (default 80 ms) |
| `setBattery(percent, {charging})` | change the battery; pushed to an open link |
| `changeUiMode(mode)` | change the UI mode on the unit (0 Default/Standard, 1 Gauge/Dashboard, 2 Minimal/Focus); pushed to an open link |
| `remoteSwitchesMode` | property (also a constructor option): a right remote press also cycles the UI mode, after the button event |
| `setConnected(bool)` | out of range / back; drops an open link, makes connects fail while false |
| `clearDisplay()` | blank the picture, keep settings, counters and log |
| `now()` | the unit's clock (the injected one, or the system clock) |
| `dispose()` | release everything (returns a `Future` because `ZenithTransport.dispose` does) |

`ZenithGlassesSimulatorView({glasses, showLog = true})`: the 640 x 480 display (scaled to fit) with Ride 1 to 4 from
the switch fields (or the plain field values when there are none), an info bar with the activity clock (ticks
locally between syncs, frozen when paused) and the time-synced device clock in UTC, the progress bar, the route map
with the passed section and a marker, the turn icon with its ID and name plus the turn, position and route texts,
goal popups that fade after about five seconds, AI reminders, a low-battery banner, a pause icon, dashboard fields in
Gauge mode, layout overrides, and brightness as opacity. Below it: remote buttons, battery slider and charging box,
an in-range switch, a clear button, the warnings and the frame log. Give it a bounded height (it scrolls inside it).
