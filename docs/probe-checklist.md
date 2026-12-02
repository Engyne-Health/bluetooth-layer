# Probe checklist

Work through this with the `example/` probe app and a real pair of glasses. Each item maps to an open question in
the Engyne plan (`docs/plan-engyne-active-glasses-zenith.md` §9 and §9.1), says exactly what to do, and has a blank
for the result. When an item is settled, copy the answer back into the plan's §9.1 table (replacing the working
assumption) and, if it changes a default, into `ZenithClientOptions`.

**Setup, every session**

1. Close the Cybersight app and disconnect the glasses there. Remove the glasses from the phone's Bluetooth settings
   (Android and iOS). The glasses keep one primary connection.
2. Charge the glasses, switch them on, start the probe (`cd example && flutter run`), grant Bluetooth and location.
3. After each experiment, use **Log > Copy** and paste the relevant lines under the item's result. Use the **Notes**
   tab for what you see on the lens (which slot, what text, timing).

Device and phone under test: ____________________  Firmware (Device tab): ____________  Date: ____________

---

## A. Finding and connecting

### A1. Which scan strategy finds the glasses (plan §2, "Finding the glasses")
- **Steps:** Scan tab, glasses on and idle. For each strategy a, b, c: tick "Show every advertisement" off, Start
  scan for 15 s, note whether the glasses appear. Then tick it on, Start, find the glasses and read the row: name,
  `uuids:` (16-bit `8fe4` or the full 128-bit?), `mfr:` hex, and the `matches:` line.
- Do this on Android **and** iOS.
- **Result:** Android a ☐ b ☐ c ☐ · iOS a ☐ b ☐ c ☐ · advert as seen: ______________________________
- **Decision:** default strategy = ______

### A2. Connect and discover (plan §3.2)
- **Steps:** Use the glasses row, Device tab, Connect. Watch the state go connecting, handshaking, ready.
- **Result:** reaches ready? ☐ · time to ready: ____ s · notes: ______________________________

### A3. Bonding and pairing prompt (plan §9.1 row 9)
- **Steps:** From a clean phone (glasses removed from Bluetooth settings), Connect. Note whether a system pairing
  dialog appears (Android and iOS). Disconnect, Connect again. Force-stop the probe, reopen, Connect.
- iOS: after pairing, close the probe fully; does the phone still hold the connection (ANCS)? Does the probe connect
  cleanly next time?
- **Result:** Android prompt? ☐ bond needed? ☐ · iOS prompt? ☐ stays connected after app closed? ☐ ·
  notes: ______________________________

### A4. One controller only (plan §9.2)
- **Steps:** Connect with the probe. Open the Cybersight app and try to connect. Then the reverse: connect with the
  Cybersight app, then try the probe 3 times.
- **Result:** what happens to each side: ______________________________ · does the probe show
  "likely another controller" after 3 failures? ☐

### A5. Activation on first pairing (plan §9.2)
- **Steps:** On a pair never used with the Cybersight app, Connect, Get all info, read "Activated".
- **Result:** activated = ______ · does it work (data frames accepted) while not activated? ______

---

## B. Handshake and protocol version

### B1. Which version byte (plan §9 q1, §9.1 row 1)
- **Steps:** Device tab, Connect with default options. Read the log: which version did the glasses answer, and did
  the 3 s fallback happen? Then on the Commands tab tick "Send with protocol version 3", send Get all info (Device
  tab) and a brightness command; repeat without it.
- **Result:** answers version 4? ☐ version 3? ☐ both? ☐ · reply frame version byte = ____ ·
  notes: ______________________________
- **Decision:** `preferredVersion` = ____

### B2. Device info and push (plan §9 q7, §9.1 row 7)
- **Steps:** Get all info; then change brightness with the glasses' own power button (double press) and watch the
  log for an unsolicited brightness frame. Plug in the charger and watch for an unsolicited battery frame. Wait 2
  minutes with the probe idle and watch for pushes.
- **Result:** battery pushed? ☐ brightness pushed? ☐ display status pushed? ☐ · need polling? ☐

### B3. Unit system (plan §9 q10, §9.1 row 10)
- **Steps:** Read "Unit system" on the Device tab. In the Cybersight app change metric/imperial, then Get units again
  in the probe. Look for any command that sets it (none documented).
- **Result:** reads ______ · changes with the app? ☐ · any set command works? ______

---

## C. Time, text and encoding

### C1. Time-sync unit (plan §9 q4, §9.1 row 4)
- **Steps:** Commands > Device settings > "Sync time now" with the unit set to seconds; look at the glasses'
  clock. Switch the unit to ms (the client rebuilds) and sync again.
- **Result:** seconds correct? ☐ ms correct? ☐ · time zone shown (UTC or local?) ______

### C2. Text encoding (plan §9 q4, §9.1 row 4)
- **Steps:** Commands > Switch fields > "Special characters" (å ø æ / ä ö / ü é ñ). Then Goal popup with
  "Ånge Øst Çå 日本" and Turn text with "Dreh links, Ålesund". Look at the lens.
- **Result:** å ø æ ☐ ä ö ☐ ü é ñ ☐ · popup encoding ☐ · what shows for unsupported characters: __________
- **Decision:** sanitiser needed? ☐ (which characters)

---

## D. Data screens

### D1. Switch field display and Ride slots (plan §9 q2, q13; §9.1 rows 2 and 11)
- **Steps:** Commands > Switch fields: "Send first only", then "Send (all four)". Note which Ride slot shows which
  entry and how name / unit / value are laid out. Change the values and resend after 1 s. Send an empty value.
  Send a value longer than 10 bytes and a name longer than 25.
- **Result:** slots used: ______ layout: ______ truncation: ______ rate that works: ______

### D2. Field values with no field ID (plan §9 q2)
- **Steps:** Commands > Field values: send `12.3,25,-,140`, then one value, then two. Compare with D1.
- **Result:** which field(s) change: ______ does it need a prior switch field? ______
- **Decision:** worth using for faster updates? ☐

### D3. "Switching" with a remote and pinning (plan §9 q13)
- **Steps:** With a handlebar remote paired in the Cybersight app, press its buttons while connected to the probe.
  Watch the Log for button frames (cmd 0x6) and for any data frames the glasses send. Does the lens switch
  fields? Does the app have to send the new field's data?
- **Result:** frames seen: ______ lens reaction: ______ can we pin fields? ______

### D4. Activity time, progress, average arrows, goal popup
- **Steps:** Send activity time (started, 125 s), wait 30 s, send paused, then ended. Send progress 0, 50, 100.
  Send average status `120120`. Send a goal popup; time how long it stays.
- **Result:** clock ticks by itself? ☐ pause shown? ☐ progress bar where? ______ popup duration: ______

### D5. Dashboard fields and the field ID table (plan §9 q3, §9.1 row 3)
- **Steps:** Switch UI mode to 1 (Gauge / Dashboard). Send dashboard fields with ids 2..12 on each side, one id at a
  time.
- **Result:** id to field mapping: ______________________________ (record every id that shows something)

### D6. UI modes (plan §9 q5, §9.1 row 5)
- **Steps:** Send UI mode 0, 1, 2. Read the mode back (Device tab > UI mode). Photograph or describe each.
- **Result:** mode 0 ______ · mode 1 ______ · mode 2 ______ · read value matches the set value? ☐ ·
  best mode for riding: ____

---

## E. Navigation

### E1. Route fit or follow (plan §9 q11, §9 q6, §9.1 row 6)
- **Steps:** Commands > Navigation: Start + route with each canned shape (square, circle, zigzag, diagonal) and 40
  points. Then 255 and 1024 points. Then Step along shape several times (passed count and x/y advance).
- **Result:** whole route fitted to the area? ☐ or follows the rider? ☐ · rotates? ☐ · marker drawn? ☐ ·
  passed part drawn differently? ☐ · 255 points ok? ☐ · 1024 ok? ☐ · what is the start count byte for
  more than 255 points? ______

### E2. Turn icons (plan §4.1)
- **Steps:** Send turn with each icon id in the picker (all 57). Note ids that show nothing or a wrong picture.
  Also try ids not in the list (1, 6, 13, 27-33, 37-39, 42-44, 52, 74-86).
- **Result:** wrong or blank ids: ______ extra ids that work: ______ icon 45 (typo) shows: ______

### E3. Text lines and off-route (plan §9 q14)
- **Steps:** Send position text and route info text. Send a turn with the "invalid" icon (26) and "Off route".
  Look for any off-route state in the Cybersight app navigation to compare.
- **Result:** where each text appears: ______ off-route treatment that reads best: ______

### E4. Ending navigation
- **Steps:** Start + route, then End. Then End without a route.
- **Result:** clears the map? ☐ clears the prompt? ☐

### E5. Notification popup, command 0x05 (plan §4 off-route, §9 q14)
- **Why:** a candidate way to flag an off-route alert more loudly than nav text: a popup with an app name and a
  title in the Message module. The page says it is **Android only**; iOS shows notifications through ANCS instead.
- **Steps:** Commands > Notification popup: app name `Engyne`, title `Off route - turn around`, Send. Repeat with
  `å ø æ ä ö ü é` in the title, with a 70+ character title, with an empty app name, and twice within one second.
  Run it on an Android phone first, then an iPhone.
- **Result:** shows? ☐ · how long it stays: ______ · where on the lens / over what: ______ · text encoding ok for
  å ø æ ä ö ü é? ☐ · long title wraps / is cut at ____ characters · app name shown or ignored? ______ · second popup
  replaces or queues? ______ · stays in front of navigation? ☐
- **iPhone:** does the same Send do nothing (expected)? ☐ · does a normal iOS notification (for example a local
  notification from the Engyne app, or any other app) show on the lens through ANCS instead? ☐ · does iOS need
  notification access granted to the glasses in Bluetooth settings? ______

---

## F. Buttons and layout

### F1. Remote buttons (plan §9 q17, §5 item 6)
- **Steps:** Press each button on the handlebar remote (short, long, double). Watch the Log for frames. Press the
  glasses' own power button too. Then Commands > Virtual button: Left, Right, Power.
- **Result:** remote left pressed/released frames ☐ · right ☐ · long press? ______ · glasses power button
  visible to the app? ☐ · does the firmware also act on the presses? ______ · what the virtual buttons do on the
  lens: ______

### F2. Layout get/set/reset (plan §9.2 "Display")
- **Steps:** Commands > Layout: for mode 0, Get module Ride 1; then Set it to x=0, y=0 and visible off/on; Reset
  it; Reset All. Try the get request with module 255.
- **Result:** get reply shape: ______ set works? ☐ persists after power cycle? ☐ overwrites Cybersight-app layout? ☐

### F3. Display status bits
- **Steps:** Commands > Device settings: toggle display elements and Send display status; read back Display status.
- **Result:** which bits change the lens: ______

---

## G. Link behaviour

### G1. MTU, write size and rate (plan §9 q8, §9.1 row 8)
- **Steps:** Read the `mtu` event in the Log after connecting (Android). Send a 1024-point route (a ~2 KB frame):
  does the lens draw it? Try fewer points. Use Raw hex to send frames of different sizes. Send 10 switch-field
  frames in a burst and see what the lens shows. (Chunk size and write mode are `ZenithClientOptions`; change them
  in code and rebuild to compare 20-byte chunks, one big write, and larger MTU.)
- **Result:** negotiated MTU: ____ · largest frame that works: ____ · chunking needed? ☐ · fastest reliable
  update rate: ____ ms · write errors seen: ______

### G2. Drops and reconnect
- **Steps:** Connect, walk out of range or switch the glasses off, then on. Watch the state and the log.
- **Result:** drop detected in ____ s · reconnect works? ☐ · does the OS hold the link (iOS)? ☐

### G3. Sleep timeout and screen off
- **Steps:** Read sleep timeout. Let the glasses sleep; does the link survive? Do commands wake the screen?
- **Result:** ______________________________

---

## H. Dashboard field IDs / gauge mode (Gauges tab)

The `0x02/0x02` command sends two (field ID, float) pairs to the left and right gauges, and the page says the IDs
"refer to the field mapping table", which is not published. Until this is settled the app does not use Gauge mode.

- **Steps:**
  1. Connect (Device tab), open the **Gauges** tab. Tap **Switch to Gauge mode (1)**. Do the two gauges appear? If not,
     tap **Show both gauges (0x01/0x04)**. Note what you see with no data sent.
  2. Section 2: send the presets (speed / power, HR / cadence, distance / altitude). Note which gauge moved, what label
     it shows (if any) and the number it displays.
  3. Section 3: **sweep** the LEFT gauge from `0x00` to `0x14` (the default), value 25.0, every 3 s. The big number
     is the ID currently on the lens. For each ID type what the gauge showed in section 4 ("nothing", "speed", "no
     gauge but the label changed" ...). Then sweep the RIGHT gauge and repeat; the two may use different tables.
  4. Pause on an ID that shows something and send 25.0 then 90.0 (section 2). Which unit and scale does it read (km/h,
     m/s, W, %, mph)? What range does the gauge dial cover? Does a value above the range clamp?
  5. Try IDs above `0x14` (set the range to `0x15` - `0x40`) if the first sweep found nothing.
  6. Does the gauge need a field name sent anywhere, or does the ID alone label it? Does the unit system setting
     (Device tab, Unit system) change the displayed unit?
  7. **Copy results** (section 4) and paste the table below.
- **Result:** Gauge mode shows gauges without data? ☐ · need display-status bits? ☐ · IDs that did something (left):
  ______________ (right): ______________ · float scale: ______________ · gauge range: ______________ ·
  unit follows unit-system setting? ☐ · notes: ______________________________

| ID (hex) | Left gauge showed | Right gauge showed |
|---|---|---|
| | | |
| | | |

- **Decision:** the app sends speed to the ____ gauge with ID ____ and power to the ____ gauge with ID ____; unit
  conversion needed: ______________

---

## Summary of decisions to carry back to the plan

| Item | Decision |
|---|---|
| Scan strategy | |
| Version byte | |
| Field value path (switch field vs 0x02/0x00) | |
| Time unit | |
| Text sanitiser | |
| Default UI mode | |
| Route fit and downsample count | |
| Write chunk size / MTU | |
| Button events available | |
| Off-route treatment | |
| Notification popup (0x05): Android works? iOS ANCS? | |
| Activation needed in the Cybersight app first? | |
| Gauge field IDs and float scale (section H) | |
