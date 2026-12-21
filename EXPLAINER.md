# What is this? — Lantern

**In one sentence:** a small **local-network scanner** that finds the devices
on your Wi-Fi, shows their addresses and names, and can check a device's open
ports — in a phone-friendly web page, with a native iPhone app too.

## The idea, in everyday terms

Your home Wi-Fi is full of things: phones, laptops, the TV, a printer, smart
plugs, the router. **Lantern** is a free, local stand-in for the parts of apps
like *Fing* that people actually use — "what's connected to my network right
now?" — without an account, cloud or subscription. Everything it creates stays
in its own folder.

You run it on one computer on the Wi-Fi. It prints a link like
`http://192.168.1.20:8787`; open that on the same computer **or on your iPhone**
and you get a dark, tap-friendly list of every device it found.

## How it works

![How Lantern finds what's on your Wi-Fi](docs/diagram-how.svg)

In order: pick the active network — ping every address on the block — read the
computer's ARP table for IP → MAC — resolve names (ARP, reverse DNS, mDNS) —
look up the MAC's manufacturer in a **bundled offline vendor database** —
guess the device type — store history in SQLite. No root, no nmap, no
Homebrew packages needed.

Discovery is deliberately unprivileged: a root ARP scan would catch hosts that
ignore ping too, but it needs raw sockets — Lantern trades that for zero setup.

## The actual UI

| Phone list | Device detail | Desktop |
| --- | --- | --- |
| ![Mobile](docs/mobile.png) | ![Detail](docs/detail.png) | ![Desktop](docs/desktop.png) |

## What you get

- **Live device list** — IP, MAC, hostname, vendor, guessed device type
  (router, VM, phone, printer, IoT…), sorted by address.
- **New-device marking** — anything not seen in a previous scan gets a `NEW`
  badge, so a surprise guest is obvious.
- **History** — first/last seen per device, kept in `data/lantern.db`.
- **Favourites and notes** — star devices you care about, name them ("living
  room TV").
- **Port scan on demand** — tap a device → *Scan ports* (26 common ports).
- **Search** — filter by name, IP, MAC, vendor or note.
- **CSV export** — `/api/export.csv`, linked in the footer.
- **Phone-first UI** — dark, big tap targets, bottom-sheet detail view.

## The native iPhone app

`ios/` is a separate SwiftUI app that does the scan **on the phone itself** —
no Mac or Python server required. It keeps the same dark phone-first UI,
history, favourites, notes, search, CSV export and on-demand port scan.

**iOS limitation:** sandboxed apps can't read other devices' ARP entries, so
the iPhone app has no MAC-address or vendor lookup. Devices are keyed by IP.

Build it with XcodeGen:

```bash
cd ios
xcodegen generate
open Lantern.xcodeproj
```

## Quick start

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
./run.sh
```

Then open the URL it prints, e.g. `http://192.168.1.20:8787`, on this computer
or an iPhone on the same Wi-Fi. The first launch scans automatically.

One-shot terminal scan (no server, no browser):

```bash
.venv/bin/python app.py --once
```

Synthetic demo mode (no network probe; great for screenshots/UI testing):

```bash
./run.sh --demo
```

Options: `--port 9000`, `--iface en1`, `--demo`, `--no-scan`, `--once`.
Env: `LANTERN_PORT`, `LANTERN_DB`, `LANTERN_ARP_FILE`, `LANTERN_DEMO=1`.

## Limitations, honestly

- **Devices that ignore ICMP and aren't in the ARP cache won't appear.** Most
  phones, laptops, TVs and IoT gear answer; some hardened hosts don't.
- **MAC/vendor needs ARP.** Run from Terminal.app; inside another sandbox
  `arp` may return nothing (rows show no MAC/vendor; startup warns).
- **Randomised or locally-administered MACs** (phones, VMs) show no vendor —
  the device hiding, not a bug.
- **Port scan** is a TCP connect sweep over 26 common ports — not a full
  65,535 sweep, not stealthy.
- **One /24 per scan**, the interface you're on. No multi-subnet routing.
- **No notifications** — new devices are marked in the list, not pushed.
- **Trusted LAN only:** Flask development server, **no authentication**.
  Anyone on your network can see the device list — don't run it on public
  Wi-Fi or expose it to the internet.

See [`README.md`](README.md) for launchd setup, troubleshooting and the vendor
database refresh. [`ROADMAP.md`](ROADMAP.md) has plans.
