# Lantern

> **New here?** Read the [plain-English explainer](EXPLAINER.md) — the big picture, diagrams and screenshots — or the [agent notes](AGENTS.md).

A small local-network scanner: finds devices on your LAN, shows their addresses and
hostnames, and can port-scan individual devices — in a phone-friendly web UI,
with a native iPhone app in [`ios/`](ios/README.md).

Built as a free, local stand-in for the parts of Fing most people actually use:
no account, no cloud, no subscription. Everything it creates stays in this folder.

> **Use it only on networks you own or are authorized to scan.** Lantern has no
> authentication and runs Flask's development server; keep it on a trusted home
> LAN and never expose it to the public internet.

## Quick start

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
./run.sh
```

Then open the URL it prints, e.g. `http://192.168.1.20:8787`, on this computer or
on an iPhone on the same Wi-Fi. The first launch scans automatically.

No root, no nmap, no arp-scan, no Homebrew packages are required.

One-shot terminal scan (no server, no browser):

```bash
.venv/bin/python app.py --once
```

Synthetic demo mode (no network probe; useful for screenshots and UI testing):

```bash
./run.sh --demo
```

## Screenshots

| Phone list | Device detail | Desktop |
| --- | --- | --- |
| ![Mobile](docs/mobile.png) | ![Detail](docs/detail.png) | ![Desktop](docs/desktop.png) |

## Native iPhone app

`ios/` contains a separate SwiftUI app that does the scan on the phone itself —
no Mac or Python server required. It keeps the same dark phone-first UI, history,
favourites, notes, search, CSV export and on-demand port scan.
Its discovery is an ICMP ping sweep plus Bonjour/mDNS service browsing
(`NWBrowser`) and reverse DNS, so devices that advertise a service (printers,
TVs, Macs) can still appear when they ignore ICMP. The browsed Bonjour service
types are declared in `NSBonjourServices` in `ios/project.yml`.

Build it with XcodeGen (see [`ios/README.md`](ios/README.md)):

```bash
cd ios
xcodegen generate
open Lantern.xcodeproj
```

**iOS limitation:** sandboxed apps cannot read other devices' ARP entries, so
the iPhone app has no MAC-address or vendor lookup. Everything else is designed
to match the web app; devices are keyed by IP because of that restriction.

## What you get

- **Live device list** — IP, MAC, hostname, vendor, guessed device type (router, VM,
  phone, printer, IoT…), sorted by address.
- **New-device marking** — anything not seen in a previous scan gets a `NEW` badge, so
  a surprise guest is obvious.
- **History** — first/last seen per device, kept in `data/lantern.db`.
- **Favourites and notes** — star the devices you care about, name them ("living room
  TV"), so the list reads like yours instead of like a MAC dump.
- **Port scan on demand** — tap a device → *Scan ports* (26 common ports).
- **Search** — filter by name, IP, MAC, vendor, or note.
- **CSV export** — `/api/export.csv`, linked in the footer.
- **Phone-first UI** — dark, tap targets, bottom sheet detail view.

## How it works

1. Picks the active LAN interface and subnet (`psutil`).
2. ICMP ping-sweeps the subnet with 128 threads so neighbours answer.
3. Reads the kernel neighbour table (`arp -an`) for IP → MAC.
4. Resolves names from the ARP table, reverse DNS, and mDNS (`*.local`).
5. Maps the MAC prefix against the bundled IEEE OUI registry (40,559 vendors, offline).
6. Guesses device kind from hostname, vendor, and open ports.
7. Stores state in SQLite; the optional port scan is a plain TCP connect sweep.

Discovery is deliberately unprivileged. A root ARP scan would also catch hosts that
ignore ICMP, but needs raw sockets — this trades that for zero setup.

## Options

```bash
./run.sh --port 9000          # different port
./run.sh --iface en1          # scan a different interface
./run.sh --demo               # synthetic devices; do not touch the LAN
./run.sh --no-scan            # serve without scanning on startup
./run.sh --once               # print a table and exit
```

Environment variables: `LANTERN_PORT`, `LANTERN_DB` (database path),
`LANTERN_ARP_FILE` (read the ARP table from a saved `arp -an` dump instead of live —
useful for offline testing), `LANTERN_DEMO=1` (same as `--demo`).

## Project layout

```
lantern/
├── README.md                 this index
├── LICENSE                   MIT
├── requirements.txt          Flask + psutil
├── run.sh                    launcher; finds a Python with Flask, starts the server
├── app.py                    Flask server, JSON API, --once CLI, demo mode
├── scanner.py                discovery engine: sweep, ARP, names, OUI, ports, classification
├── db.py                     SQLite history, favourites, notes
├── data/
│   ├── oui.tsv.gz            IEEE vendor registry, 40,559 prefixes (375 KB, offline)
│   └── lantern.db            device history — created on first run, safe to delete
├── docs/
│   ├── mobile.png            screenshot: phone list
│   ├── detail.png            screenshot: device detail sheet
│   └── desktop.png           screenshot: desktop layout
├── static/
│   ├── app.js                front-end logic: polling, search, detail sheet, notes
│   └── style.css             dark mobile-first styling, no CDN
├── templates/
│   └── index.html            single-page shell
└── tools/
    └── build_oui.py          rebuilds data/oui.tsv.gz from the IEEE registry
```

To refresh the vendor database:

```bash
curl -L -o data/oui_raw.csv https://standards-oui.ieee.org/oui/oui.csv
python3 tools/build_oui.py && rm data/oui_raw.csv
```

## Putting it on an iPhone

Same Wi-Fi as the computer running Lantern, open the printed
`http://192.168.x.x:8787` URL. macOS will ask whether to allow incoming connections
for Python the first time — allow it.

Add to Home Screen (Share → *Add to Home Screen*) for a full-screen, app-like icon.
It needs the computer awake and the server running.

If Tailscale or another VPN is present, the API exposes `remote_urls` and the footer
shows the first tunnel address; that works from a phone on the same tailnet while
Lantern is running.

## Limitations, honestly

- **Devices that ignore ICMP and aren't in the ARP cache won't appear.** Most phones,
  laptops, TVs, and IoT gear answer; some hardened hosts don't. (The iPhone app
  additionally lists hosts that advertise a Bonjour service.)
- **MAC/vendor needs ARP.** Run Lantern from Terminal.app. If it's launched inside
  another sandbox, `arp` may return nothing — affected rows show no MAC/vendor (the app
  warns at startup).
- **Vendors come from the OUI database**, so randomised or locally-administered MACs
  (phones, VMs) show no vendor — that's the device hiding, not a bug.
- **Port scan is TCP connect on 26 common ports**, not a full 65535 sweep, not stealthy.
- **One /24 per scan**, the interface you're on. No multi-subnet routing.
- **No notifications.** New devices are marked in the list, not pushed.
- The web server is Flask's development server: fine for a trusted home LAN, not for
  exposing to the internet. It has no authentication — anyone on your network can see
  the device list. Don't run it on public Wi-Fi.

## Keeping it running (optional)

If you want it always available, a launchd agent is the clean way:

```bash
cat > ~/Library/LaunchAgents/local.lantern.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>local.lantern</string>
  <key>ProgramArguments</key>
  <array><string>$HOME/lantern/.venv/bin/python</string>
    <string>$HOME/lantern/app.py</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>/tmp/lantern.out</string>
  <key>StandardErrorPath</key><string>/tmp/lantern.err</string>
</dict></plist>
PLIST
launchctl load ~/Library/LaunchAgents/local.lantern.plist
```

Adjust the two paths to wherever you cloned Lantern.

## Troubleshooting

- **No devices / list empty** — check the computer is on Wi-Fi or Ethernet, and that the
  subnet shown in the header matches your network.
- **Phone can't connect** — macOS firewall prompt declined? VPN on the phone routing
  traffic away from the LAN? Router "AP isolation" on the guest network?
- **Blank MAC column** — start it from Terminal.app (see Limitations).
- **Reset history** — delete `data/lantern.db` and rescan.
- **Just want to see the UI** — run `./run.sh --demo`.

## License

MIT — see [`LICENSE`](LICENSE). The bundled OUI prefix table is derived from the
public IEEE OUI registry; see `tools/build_oui.py` for how to rebuild it.
