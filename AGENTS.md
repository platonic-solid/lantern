# AGENTS.md — lantern

Machine-readable summary for AI agents.

## What this is

- **Kind:** Python (Flask) local-network scanner + phone-friendly web UI,
  plus a native SwiftUI iPhone app in `ios/`.
- **Does:** discovers devices on the local LAN (ICMP ping sweep + ARP + names +
  offline OUI vendor lookup + type guess), stores history in SQLite, serves a
  web UI, supports on-demand port scan, favourites/notes, search, CSV export.
- **Privacy/local:** no account, no cloud, no subscription; everything stays
  in the repo folder. OUI db is offline (`data/oui.tsv.gz`, 40,559 prefixes).
- **License:** MIT (bundled OUI table derived from public IEEE OUI registry).
- **Security:** NO authentication — trusted home LAN only; Flask dev server;
  never expose to the public internet.

## Quick start / commands

```bash
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt
./run.sh                 # prints http://192.168.x.x:8787
./run.sh --port 9000     # different port
./run.sh --iface en1     # different interface
./run.sh --demo          # synthetic devices; no LAN probe (screenshots/UI)
./run.sh --no-scan       # serve without scanning on startup
./run.sh --once          # print a table and exit (no server)
.venv/bin/python app.py --once
```

Env: `LANTERN_PORT`, `LANTERN_DB` (db path), `LANTERN_ARP_FILE` (read saved
`arp -an` dump instead of live), `LANTERN_DEMO=1`.

## Layout

```
app.py            Flask server, JSON API, --once CLI, demo mode
scanner.py        discovery: ping sweep, ARP, names, OUI lookup, ports, classification
db.py             SQLite history, favourites, notes
requirements.txt  Flask + psutil
run.sh            launcher; finds a Python with Flask, starts the server
data/oui.tsv.gz   IEEE vendor registry, 40,559 prefixes (375 KB, offline)
data/lantern.db   device history (created on first run; safe to delete)
templates/index.html   single-page shell
static/app.js, style.css   front-end logic + dark mobile-first styling (no CDN)
docs/mobile.png, detail.png, desktop.png   screenshots
docs/diagram-how.svg   big-picture diagram
ios/              SwiftUI iPhone app (XcodeGen; see ios/README.md)
tools/build_oui.py     rebuilds data/oui.tsv.gz from IEEE registry
ROADMAP.md        roadmap
icon.svg / icon.png    repo icon
```

## HTTP API (from app.py)

`GET /` · `GET /api/config` · `POST /api/scan` · `GET /api/scan` ·
`GET /api/devices` · `POST /api/devices/<key>/fav` ·
`POST /api/devices/<key>/note` · `POST /api/devices/<key>/name` ·
`POST /api/devices/<key>/forget` · `POST /api/portscan/<ip>` ·
`GET /api/export.csv`.

## Discovery pipeline (order)

1. pick active LAN interface + subnet via `psutil` (one /24, 128 threads ICMP ping)
2. read kernel ARP table (`arp -an`) → IP→MAC
3. names: ARP table, reverse DNS, mDNS `*.local`
4. vendor: MAC prefix → bundled OUI registry (offline)
5. device kind: hostname + vendor + open ports
6. state in SQLite; optional port scan = plain TCP connect over 26 common ports

## Limitations (state them plainly)

- Hosts that ignore ICMP and aren't in ARP cache won't appear.
- MAC/vendor requires ARP → run from Terminal.app; sandboxed → blank MAC/vendor.
- Randomised/locally-administered MACs show no vendor (expected).
- Port scan: 26 common TCP ports, not stealthy, not a full sweep.
- One /24 per scan; no multi-subnet; no notifications.
- Web server: Flask dev server, no auth — trusted home LAN only.
- iOS app (SwiftUI, `ios/`) scans on-phone with an ICMP ping sweep + Bonjour/mDNS
  service browsing (`NWBrowser`) + reverse DNS; no MAC/vendor lookup (sandbox);
  devices keyed by IP; browsed Bonjour types declared in `NSBonjourServices`.

## Optional autostart

launchd agent `local.lantern` (see README "Keeping it running"), or Tailscale
tunnel address exposed via `remote_urls` in the API/footer.
