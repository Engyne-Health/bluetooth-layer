# Virtual glasses

`ZenithVirtualGlasses` is a software stand-in for a pair of Zenith-protocol glasses, so an app can be built and
tested without hardware: on an emulator, in widget tests and in CI. `ZenithGlassesSimulatorView` draws what the
virtual unit has been told.

There is no WebSocket, browser or separate process: it is a Dart object plus a Flutter widget, in this package.

## How it works

```
 your app --> ZenithClient --> ZenithVirtualGlasses.transport (a ZenithTransport)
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
  **default positions are invented** (`ZenithVirtualLayout.defaults`), the turn icons are generic glyphs chosen from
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

- **Development:** point the app's glasses code at `glasses.transport` instead of `FlutterReactiveBleTransport`
  behind a debug-only flag (`kDebugMode`), and show `ZenithGlassesSimulatorView` in a debug panel. Nothing remotely
  controlled may be able to turn this on in a release build.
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
