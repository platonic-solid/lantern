# Lantern roadmap

## Shipped — 1.0.0

- Local web app: Flask API + vanilla JS phone-first UI.
- Unprivileged ping sweep, ARP/MAC lookup, reverse DNS, OUI vendor lookup, kind
  guessing, SQLite history, favourites, notes, search, CSV export, TCP port scan.
- Synthetic `--demo` mode for screenshots and UI testing.
- Native SwiftUI iPhone app in `ios/`:
  - ICMP ping sweep, reverse DNS, kind classification.
  - Local JSON history, favourites, notes, search, CSV share sheet.
  - 26-port TCP connect scan.
  - Permission string for iOS Local Network access.

## Next

- **Test on a physical iPhone** with Local Network permission granted and denied,
  and verify the ICMP socket behaviour on cellular/VPN transitions.
- **TCP discovery fallback** for hosts that ignore ICMP.
- **Bonjour/mDNS browsing** to enrich names and service types on iOS (needs
  `NSBonjourServices` declarations for the browsed types).
- **Device naming on iOS** — add an edit control for `customName` (the model and
  store already support it).
- **App Store/TestFlight packaging** once signing credentials and a privacy
  policy are ready.
- **Web app:** optional packaging as a proper WSGI service, and test coverage for
  scanner/decorate helpers.

## Not planned

- MAC/vendor lookup on iOS: not exposed by public APIs for other devices.
- Multi-subnet routing or stealth scanning.
- Cloud accounts, telemetry, or remote access.
