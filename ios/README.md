# Lantern for iPhone

A native SwiftUI companion to the web app. It scans the local `/24` with an
unprivileged ICMP ping sweep, resolves hostnames with reverse DNS, classifies
devices, keeps favourites/notes/history on the phone, and can run the same
26-port TCP connect scan on demand.

## What carries over — and what iOS cannot do

| Web app | iPhone app |
|---|---|
| Ping sweep + ARP table | ICMP ping sweep + reverse DNS |
| MAC address + vendor lookup | **Not available** — iOS does not expose other devices' ARP entries or MAC addresses to sandboxed apps |
| Hostname, kind guess | Hostname, kind guess (from name + open ports) |
| New-device badges, history | Same, stored as JSON in Application Support |
| Favourites, notes, search | Same |
| Port scan | Same 26 common ports |
| CSV export | Same, via the share sheet |

Because devices are keyed by IP on iOS, a DHCP lease change looks like a new
device. This is a platform limitation, not a setting that can be enabled.

## Build

The project is generated with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
cd ios
xcodegen generate
open Lantern.xcodeproj
```

Or build for the simulator from the command line:

```sh
xcodegen generate
xcodebuild -project Lantern.xcodeproj -scheme Lantern \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  CODE_SIGNING_ALLOWED=NO build
```

The first scan prompts for Local Network access; allow it.

## Demo mode

For simulator screenshots and UI review without touching a real network:

```sh
xcrun simctl launch booted io.github.platonic-solid.lantern --demo
```

or set `LANTERN_DEMO=1` in the scheme environment.

## Project layout

- `Lantern/LanternApp.swift` — app entry
- `Lantern/Models.swift` — device model, kinds, port catalogue
- `Lantern/NetworkInfo.swift` — IPv4 interface + subnet discovery (`getifaddrs`)
- `Lantern/Scanner.swift` — ICMP ping, reverse DNS, TCP port probe, demo data
- `Lantern/DeviceStore.swift` — observable state, persistent history, CSV export
- `Lantern/ContentView.swift` — list, search, stats, rescan
- `Lantern/DeviceDetailView.swift` — detail sheet, port scan, favourites, notes
- `Lantern/Theme.swift` — shared palette

## Limitations

- ICMP may be blocked by clients; those hosts will not appear unless a later
  release adds a TCP discovery fallback.
- No MAC/vendor lookup, as noted above.
- One `/24` per scan; no multi-subnet routing.
- The port scan is a plain TCP connect sweep, not stealthy.
- No authentication or server component: everything stays on the phone.

## License

MIT — see the repository root [`LICENSE`](../LICENSE).
