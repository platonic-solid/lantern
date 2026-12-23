# Lantern for iPhone

A native SwiftUI companion to the web app. It scans the local `/24` with an
unprivileged ICMP ping sweep, browses local Bonjour/mDNS services with
`NWBrowser`, resolves hostnames with reverse DNS, classifies devices, keeps
favourites/notes/history on the phone, and can run the same 26-port TCP connect
scan on demand.

## What carries over — and what iOS cannot do

| Web app | iPhone app |
|---|---|
| Ping sweep + ARP table | ICMP ping sweep + Bonjour/mDNS + reverse DNS |
| MAC address + vendor lookup | **Not available** — iOS does not expose other devices' ARP entries or MAC addresses to sandboxed apps |
| Hostname, kind guess | Bonjour service name + reverse DNS; kind guess from name, Bonjour service type and open ports |
| New-device badges, history | Same, stored as JSON in Application Support |
| Favourites, notes, search | Same |
| Port scan | Same 26 common ports |
| CSV export | Same, via the share sheet |

Because devices are keyed by IP on iOS, a DHCP lease change looks like a new
device. This is a platform limitation, not a setting that can be enabled.

## Discovery

- **ICMP sweep** — one echo request per address in the `/24`. Only an ICMP
  echo reply from the target address, with type 0, code 0, a valid checksum
  and our identifier + sequence number, counts as "alive"; stray or unrelated
  packets are ignored while we keep waiting until the deadline.
- **Bonjour/mDNS** — while the sweep runs, `NWBrowser` browses a set of common
  service types (`_http._tcp`, `_ssh._tcp`, `_smb._tcp`, `_airplay._tcp`,
  `_raop._tcp`, `_ipp._tcp`, `_printer._tcp`, `_workstation._tcp`,
  `_device-info._tcp`, `_googlecast._tcp`, `_spotify-connect._tcp`,
  `_hap._tcp`, `_afpovertcp._tcp`, `_companion-link._tcp`, `_https._tcp`).
  Each result is resolved to an IPv4 address through an `NWConnection` path.
  The advertised name becomes the device's friendly name (preferred over
  reverse DNS), and an advertised host inside the scanned subnet is included
  even if it ignored ICMP. Every browsed type is declared in
  `NSBonjourServices` in `project.yml` / `Lantern/Info.plist`.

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
- `Lantern/ICMPEchoReply.swift` — ICMP echo reply parser/validator (pure functions)
- `Lantern/Scanner.swift` — ICMP ping, Bonjour discovery, reverse DNS, TCP port probe, demo data
- `Lantern/DeviceStore.swift` — observable state, persistent history, CSV export
- `Lantern/ContentView.swift` — list, search, stats, rescan
- `Lantern/DeviceDetailView.swift` — detail sheet, port scan, favourites, notes
- `Lantern/Theme.swift` — shared palette

## Limitations

- ICMP may be blocked by clients; a host that also doesn't advertise one of the
  browsed Bonjour service types will not appear (and neither will devices that
  ignore both).
- Bonjour names and hosts depend on what devices advertise — an iPhone's own
  names are often not advertised, and resolving a service can fail if its TXT
  or host records are incomplete.
- No MAC/vendor lookup, as noted above.
- One `/24` per scan; no multi-subnet routing.
- The port scan is a plain TCP connect sweep, not stealthy.
- No authentication or server component: everything stays on the phone.

## License

MIT — see the repository root [`LICENSE`](../LICENSE).
