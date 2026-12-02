# Changelog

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
