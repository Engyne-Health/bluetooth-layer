"""Text-mode BLE explorer: scan, pick a device, dump GATT, then watch notifications.

Built to inspect the Cybersight external page-switch button, but works on any BLE device.

    python tool/ble_explorer.py                 # scan, pick from a list
    python tool/ble_explorer.py --name Cyber    # scan, auto-pick first name match
    python tool/ble_explorer.py --address AA:BB:CC:DD:EE:FF
    python tool/ble_explorer.py --all           # include unnamed devices in the list
    python tool/ble_explorer.py --pair          # ask Windows to pair/bond before reading

Everything printed is also written to tool/ble_explorer_<timestamp>.log.
Press Ctrl+C to stop watching and disconnect.
"""

import argparse
import asyncio
import sys
from datetime import datetime
from pathlib import Path

from bleak import BleakClient, BleakScanner
from bleak.uuids import uuidstr_to_str

LOG = None


def out(msg=""):
    print(msg, flush=True)
    if LOG:
        LOG.write(msg + "\n")
        LOG.flush()


def hexs(data):
    return data.hex(" ") if data else "(empty)"


def ascii_hint(data):
    txt = "".join(chr(b) if 32 <= b < 127 else "." for b in data)
    return txt if any(c != "." for c in txt) else ""


async def scan(seconds, include_unnamed):
    out(f"Scanning for {seconds}s ... (put the button in pairing/advertising mode now)")
    found = await BleakScanner.discover(timeout=seconds, return_adv=True)
    rows = []
    for dev, adv in found.values():
        name = adv.local_name or dev.name or ""
        if not name and not include_unnamed:
            continue
        rows.append((adv.rssi, dev, adv, name))
    rows.sort(key=lambda r: r[0], reverse=True)
    return rows


def print_rows(rows):
    out(f"\n{'#':>3}  {'RSSI':>5}  {'Address':<19} Name / advertisement")
    for i, (rssi, dev, adv, name) in enumerate(rows):
        out(f"{i:>3}  {rssi:>5}  {dev.address:<19} {name or '(no name)'}")
        for u in adv.service_uuids:
            out(f"{'':>31}service {u}  [{uuidstr_to_str(u)}]")
        for cid, data in adv.manufacturer_data.items():
            out(f"{'':>31}manufacturer 0x{cid:04X}: {hexs(data)}")
        for u, data in adv.service_data.items():
            out(f"{'':>31}service-data {u}: {hexs(data)}")
        if adv.appearance if hasattr(adv, "appearance") else None:
            out(f"{'':>31}appearance {adv.appearance}")


async def pick(args):
    if args.address:
        return args.address
    rows = await scan(args.scan, args.all)
    if args.name:
        for _, dev, _, name in rows:
            if args.name.lower() in name.lower():
                out(f"Auto-picked {name} {dev.address}")
                return dev.address
        out(f"No device matching '{args.name}'.")
        print_rows(rows)
        return None
    if not rows:
        out("Nothing found. Try --all to include unnamed devices.")
        return None
    print_rows(rows)
    while True:
        raw = input("\nPick device number (r = rescan, q = quit): ").strip().lower()
        if raw == "q":
            return None
        if raw == "r":
            return await pick(args)
        if raw.isdigit() and int(raw) < len(rows):
            return rows[int(raw)][1].address


async def dump_gatt(client):
    out(f"\nConnected: {client.is_connected}   MTU: {getattr(client, 'mtu_size', '?')}")
    notifiable = []
    for svc in client.services:
        out(f"\nSERVICE {svc.uuid}  [{svc.description}]  handle {svc.handle}")
        for ch in svc.characteristics:
            props = ",".join(ch.properties)
            out(f"  CHAR {ch.uuid}  [{ch.description}]  handle {ch.handle}  props: {props}")
            if "read" in ch.properties:
                try:
                    val = bytes(await client.read_gatt_char(ch))
                    hint = ascii_hint(val)
                    out(f"    value: {hexs(val)}" + (f'   "{hint}"' if hint else ""))
                except Exception as e:  # noqa: BLE001
                    out(f"    read failed: {type(e).__name__}: {e}")
            for d in ch.descriptors:
                line = f"    DESC {d.uuid}  [{d.description}]"
                try:
                    line += f"  = {hexs(bytes(await client.read_gatt_descriptor(d.handle)))}"
                except Exception as e:  # noqa: BLE001
                    line += f"  (read failed: {type(e).__name__})"
                out(line)
            if "notify" in ch.properties or "indicate" in ch.properties:
                notifiable.append(ch)
    return notifiable


async def watch(client, notifiable, disconnected):
    t0 = datetime.now()

    def make_cb(ch):
        def cb(_sender, data):
            dt = (datetime.now() - t0).total_seconds()
            out(f"[{dt:8.3f}s] NOTIFY {ch.uuid} [{ch.description}] handle {ch.handle}: "
                f"{hexs(bytes(data))}")
        return cb

    out("\nSubscribing to every notify/indicate characteristic ...")
    subscribed = 0
    for ch in notifiable:
        try:
            await client.start_notify(ch, make_cb(ch))
            subscribed += 1
            out(f"  subscribed {ch.uuid} [{ch.description}]")
        except Exception as e:  # noqa: BLE001
            out(f"  FAILED {ch.uuid} [{ch.description}]: {type(e).__name__}: {e}")
    if not subscribed:
        out("\nNothing to subscribe to. (HID-over-GATT reports are often blocked by Windows;"
            " see the notes at the end of the run.)")
    out(f"\nWatching ({subscribed} subscriptions). Press the button now, try short/long/double presses."
        " Ctrl+C to stop.")
    await disconnected.wait()
    out("\nDevice disconnected.")


async def main():
    global LOG
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--address")
    ap.add_argument("--name", help="substring of the device name to auto-pick")
    ap.add_argument("--scan", type=float, default=10, help="scan seconds (default 10)")
    ap.add_argument("--all", action="store_true", help="list unnamed devices too")
    ap.add_argument("--pair", action="store_true", help="request pairing/bonding after connecting")
    args = ap.parse_args()

    log_path = Path(__file__).parent / f"ble_explorer_{datetime.now():%Y%m%d_%H%M%S}.log"
    LOG = open(log_path, "w", encoding="utf-8")
    out(f"Logging to {log_path}")

    address = await pick(args)
    if not address:
        return
    out(f"\nConnecting to {address} ...")
    disconnected = asyncio.Event()
    loop = asyncio.get_running_loop()
    async with BleakClient(
        address, timeout=30, disconnected_callback=lambda _c: loop.call_soon_threadsafe(disconnected.set)
    ) as client:
        if args.pair:
            try:
                out(f"pair() -> {await client.pair()}")
            except Exception as e:  # noqa: BLE001
                out(f"pair failed: {type(e).__name__}: {e}")
        notifiable = await dump_gatt(client)
        await watch(client, notifiable, disconnected)


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        out("\nStopped.")
    sys.exit(0)
