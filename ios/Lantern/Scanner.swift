import Foundation
import Darwin
import Network

struct ScanOutcome {
    let interface: LANInterface?
    let network: String
    let devices: [Device]
    let duration: TimeInterval
}

/// One Bonjour-advertised service resolved to an IPv4 address.
struct BonjourHit: Sendable, Hashable {
    let name: String
    let type: String
    let ip: String
}

enum Scanner {
    // MARK: - Ping sweep

    static func scan(progress: @escaping @Sendable (String, Double, Int) -> Void) async -> ScanOutcome {
        let started = Date()
        guard let iface = NetworkInfo.activeInterface() else {
            return ScanOutcome(interface: nil, network: "?", devices: [], duration: 0)
        }
        let plan = NetworkInfo.scanPlan(for: iface)
        // Browse while the ping sweep is running so Bonjour does not add much
        // to the scan time; its results are merged once the sweep finishes.
        async let bonjour = bonjourDiscover()
        progress("sweeping", 0.03, 0)

        var alive: [String] = []
        let batchSize = 32
        var offset = 0
        while offset < plan.hosts.count {
            let end = min(offset + batchSize, plan.hosts.count)
            let batch = Array(plan.hosts[offset..<end])
            await withTaskGroup(of: String?.self) { group in
                for host in batch {
                    group.addTask {
                        await ping(host: host) ? host : nil
                    }
                }
                for await result in group {
                    if let ip = result { alive.append(ip) }
                }
            }
            offset = end
            let fraction = plan.hosts.isEmpty ? 1 : Double(offset) / Double(plan.hosts.count)
            progress("sweeping", 0.05 + 0.62 * fraction, alive.count)
        }

        progress("discovering services", 0.68, alive.count)
        let bonjourHits = await bonjour
        var bonjourByIP: [String: BonjourHit] = [:]
        for hit in bonjourHits {
            if let current = bonjourByIP[hit.ip], bonjourRank(current.type) <= bonjourRank(hit.type) {
                continue
            }
            bonjourByIP[hit.ip] = hit
        }
        // Advertised hosts that ignored ICMP still count as present, as long
        // as they are inside the subnet this scan covers.
        let scannedHosts = Set(plan.hosts)
        for hit in bonjourHits where !alive.contains(hit.ip)
            && (hit.ip == iface.ip || scannedHosts.contains(hit.ip)) {
            alive.append(hit.ip)
        }
        if !alive.contains(iface.ip) {
            alive.append(iface.ip)
        }
        alive.sort { NetworkInfo.ipSortKey($0) < NetworkInfo.ipSortKey($1) }

        progress("resolving names", 0.72, alive.count)
        var devices: [Device] = []
        let now = Date()
        var done = 0
        for ip in alive {
            let isSelf = (ip == iface.ip)
            let bonjour = bonjourByIP[ip]
            let name: String?
            if isSelf {
                name = "This iPhone"
            } else if let bonjour {
                name = bonjour.name
            } else {
                name = await reverseDNS(ip: ip)
            }
            var kind: DeviceKind
            if isSelf {
                kind = .phone
            } else {
                kind = classify(hostname: name ?? "", ports: [])
                if kind == .unknown, let bonjour, let serviceKind = deviceKind(forServiceType: bonjour.type) {
                    kind = serviceKind
                }
            }
            devices.append(Device(
                id: ip,
                ip: ip,
                hostname: name,
                kind: kind,
                isSelf: isSelf,
                openPorts: [],
                firstSeen: now,
                lastSeen: now,
                isNew: true,
                isFavorite: false,
                note: "",
                customName: ""
            ))
            done += 1
            let fraction = alive.isEmpty ? 1 : Double(done) / Double(alive.count)
            progress("resolving names", 0.72 + 0.26 * fraction, devices.count)
        }

        progress("done", 1.0, devices.count)
        return ScanOutcome(
            interface: iface,
            network: plan.network,
            devices: devices,
            duration: Date().timeIntervalSince(started)
        )
    }

    static func ping(host: String, timeoutMs: Int = 650) async -> Bool {
        await Task.detached(priority: .utility) {
            pingSync(host: host, timeoutMs: timeoutMs)
        }.value
    }

    private static func pingSync(host: String, timeoutMs: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }

        // A fresh sequence and 8-byte payload per probe keep replies to other
        // in-flight pings from matching. (Verified against a live echo reply
        // on macOS: sequence and payload are echoed back exactly.)
        let identifier = UInt16(truncatingIfNeeded: arc4random())
        let sequence = UInt16(truncatingIfNeeded: arc4random())
        var payload = [UInt8](repeating: 0, count: 8)
        for i in payload.indices {
            payload[i] = UInt8(truncatingIfNeeded: arc4random())
        }

        var packet = [UInt8](repeating: 0, count: 16)
        packet[0] = 8 // echo request
        packet[1] = 0
        packet[4] = UInt8(identifier >> 8)
        packet[5] = UInt8(identifier & 0xFF)
        packet[6] = UInt8(sequence >> 8)
        packet[7] = UInt8(sequence & 0xFF)
        packet.replaceSubrange(8..<16, with: payload)
        let sum = ICMPEchoReply.checksum(packet[...])
        packet[2] = UInt8(sum >> 8)
        packet[3] = UInt8(sum & 0xFF)

        let sent: Int = withUnsafePointer(to: &address) { (ptr: UnsafePointer<sockaddr_in>) -> Int in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { (sa: UnsafePointer<sockaddr>) -> Int in
                packet.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Int in
                    sendto(fd, raw.baseAddress, packet.count, 0, sa,
                           socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard sent == packet.count else { return false }

        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(max(timeoutMs, 0)) * 1_000_000
        var reply = [UInt8](repeating: 0, count: 1500)

        // Keep listening until the deadline. Stray ICMP replies and errors are
        // ignored; only a matching echo reply from the target ends the wait.
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            let remaining = (deadline - now + 999_999) / 1_000_000
            let wait = Int32(min(remaining, UInt64(Int32.max)))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, wait)
            if ready < 0 {
                if errno == EINTR { continue }
                return false
            }
            if ready == 0 { return false }
            if descriptor.revents & Int16(POLLNVAL) != 0 { return false }

            var source = sockaddr_in()
            var sourceLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let received: Int = withUnsafeMutablePointer(to: &source) {
                (ptr: UnsafeMutablePointer<sockaddr_in>) -> Int in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    (sa: UnsafeMutablePointer<sockaddr>) -> Int in
                    recvfrom(fd, &reply, reply.count, 0, sa, &sourceLength)
                }
            }
            guard received > 0 else {
                // A transient receive error is not a verdict on the host:
                // ignore it and keep waiting until the deadline.
                continue
            }
            // The reply must come from the host we asked. A ping socket on
            // Darwin receives copies of other ICMP traffic too, so this check
            // (plus the ICMP header match below) is what stops a stray packet
            // from marking a host as alive.
            guard sourceLength >= socklen_t(MemoryLayout<sockaddr_in>.size),
                  source.sin_family == sa_family_t(AF_INET),
                  source.sin_addr.s_addr == address.sin_addr.s_addr else { continue }

            if ICMPEchoReply.matches(Array(reply[0..<received]),
                                     sequence: sequence, payload: payload) {
                return true
            }
        }
    }

    // MARK: - Names

    static func reverseDNS(ip: String) async -> String? {
        await Task.detached(priority: .utility) {
            reverseDNSSync(ip: ip)
        }.value
    }

    private static func reverseDNSSync(ip: String) -> String? {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else { return nil }
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let code: Int32 = withUnsafePointer(to: &address) { (ptr: UnsafePointer<sockaddr_in>) -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { (sa: UnsafePointer<sockaddr>) -> Int32 in
                getnameinfo(sa, socklen_t(MemoryLayout<sockaddr_in>.size),
                            &host, socklen_t(host.count), nil, 0, NI_NAMEREQD)
            }
        }
        guard code == 0 else { return nil }
        var name = String(cString: host)
        for suffix in [".local", ".lan"] {
            if name.hasSuffix(suffix) { name = String(name.dropLast(suffix.count)) }
        }
        if name.hasSuffix(".") { name = String(name.dropLast()) }
        return name.isEmpty ? nil : name
    }

    // MARK: - Bonjour discovery

    /// Service types browsed with `NWBrowser`. Keep in sync with
    /// `NSBonjourServices` in `ios/project.yml`: iOS only returns mDNS
    /// results for types the app declares there. The order is also the
    /// preference for choosing one friendly name when a host advertises
    /// several types (friendly instance names first, generic ones last).
    static let bonjourServiceTypes: [String] = [
        "_airplay._tcp", "_ipp._tcp", "_printer._tcp", "_smb._tcp",
        "_afpovertcp._tcp", "_device-info._tcp", "_ssh._tcp", "_http._tcp",
        "_https._tcp", "_googlecast._tcp", "_spotify-connect._tcp",
        "_raop._tcp", "_hap._tcp", "_companion-link._tcp", "_workstation._tcp",
    ]

    /// Browse common local service types with `NWBrowser`, resolve each
    /// discovered service to an IPv4 address via an `NWConnection`, and return
    /// name/type/address triples. Browsing is time-boxed by `timeout`; failures
    /// (including a denied local-network permission) just yield no results.
    static func bonjourDiscover(timeout: TimeInterval = 1.6) async -> [BonjourHit] {
        let batches = await withTaskGroup(of: [NWBrowser.Result].self) { group -> [[NWBrowser.Result]] in
            for type in bonjourServiceTypes {
                group.addTask { await browseBonjour(type: type, dwell: timeout) }
            }
            var collected: [[NWBrowser.Result]] = []
            for await batch in group { collected.append(batch) }
            return collected
        }

        var services: [String: (name: String, type: String, endpoint: NWEndpoint)] = [:]
        for result in batches.joined() {
            guard case let .service(name, rawType, _, _) = result.endpoint else { continue }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let type = rawType.hasSuffix(".") ? String(rawType.dropLast()) : rawType
            let key = "\(trimmed)\u{1F}\(type)"
            if services[key] == nil {
                services[key] = (name: trimmed, type: type, endpoint: result.endpoint)
            }
        }

        return await withTaskGroup(of: BonjourHit?.self) { group -> [BonjourHit] in
            for service in services.values {
                group.addTask {
                    guard let ip = await resolveBonjourIPv4(endpoint: service.endpoint, timeout: 0.8) else {
                        return nil
                    }
                    return BonjourHit(name: service.name, type: service.type, ip: ip)
                }
            }
            var hits: [BonjourHit] = []
            for await hit in group {
                if let hit { hits.append(hit) }
            }
            return hits
        }
    }

    private static func browseBonjour(type: String, dwell: TimeInterval) async -> [NWBrowser.Result] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[NWBrowser.Result], Never>) in
            let queue = DispatchQueue(label: "lantern.bonjour.browse")
            let state = BonjourBrowseState()
            let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
            browser.browseResultsChangedHandler = { results, _ in
                state.results = results
            }
            browser.stateUpdateHandler = { newState in
                guard case .failed = newState, !state.finished else { return }
                state.finished = true
                browser.cancel()
                continuation.resume(returning: Array(state.results))
            }
            browser.start(queue: queue)
            queue.asyncAfter(deadline: .now() + dwell) {
                guard !state.finished else { return }
                state.finished = true
                browser.cancel()
                continuation.resume(returning: Array(state.results))
            }
        }
    }

    /// Resolve one Bonjour endpoint to an IPv4 address. A UDP `NWConnection`
    /// reaches `.ready` as soon as the service's host is resolved (no TCP
    /// handshake to the advertised port); `currentPath.remoteEndpoint` then
    /// carries either the IPv4 address or the `.local` hostname to look up.
    private static func resolveBonjourIPv4(endpoint: NWEndpoint, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            let queue = DispatchQueue(label: "lantern.bonjour.resolve")
            let state = BonjourResolveState()
            let connection = NWConnection(to: endpoint, using: .udp)

            @Sendable func finish(_ ip: String?) {
                guard !state.finished else { return }
                state.finished = true
                connection.cancel()
                continuation.resume(returning: ip)
            }

            connection.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    finish(ipv4Address(of: connection.currentPath?.remoteEndpoint))
                case .failed, .cancelled:
                    finish(nil)
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private static func ipv4Address(of endpoint: NWEndpoint?) -> String? {
        guard case let .hostPort(host, _) = endpoint else { return nil }
        switch host {
        case .ipv4(let address):
            return "\(address)"
        case .name(let name, _):
            return getaddrinfoIPv4(name)
        default:
            return nil
        }
    }

    private static func getaddrinfoIPv4(_ host: String) -> String? {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &result) == 0, let first = result else { return nil }
        defer { freeaddrinfo(first) }
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let info = cursor {
            if let address = info.pointee.ai_addr,
               address.pointee.sa_family == sa_family_t(AF_INET) {
                var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(address, info.pointee.ai_addrlen,
                               &buffer, socklen_t(buffer.count), nil, 0, NI_NUMERICHOST) == 0 {
                    return String(cString: buffer)
                }
            }
            cursor = info.pointee.ai_next
        }
        return nil
    }

    private static func bonjourRank(_ type: String) -> Int {
        bonjourServiceTypes.firstIndex(of: type) ?? bonjourServiceTypes.count
    }

    private static func deviceKind(forServiceType type: String) -> DeviceKind? {
        switch type {
        case "_ipp._tcp", "_printer._tcp": return .printer
        case "_airplay._tcp", "_raop._tcp", "_googlecast._tcp", "_spotify-connect._tcp": return .media
        case "_ssh._tcp", "_smb._tcp", "_afpovertcp._tcp", "_workstation._tcp": return .computer
        case "_hap._tcp": return .iot
        default: return nil
        }
    }

    // MARK: - Ports

    static func scanPorts(ip: String) async -> [OpenPort] {
        let ports = PortCatalog.common
        return await withTaskGroup(of: OpenPort?.self) { group in
            for (port, service) in ports {
                group.addTask {
                    await tcpProbe(ip: ip, port: port, timeoutMs: 300)
                        ? OpenPort(port: port, service: service)
                        : nil
                }
            }
            var found: [OpenPort] = []
            for await item in group {
                if let item { found.append(item) }
            }
            return found.sorted { $0.port < $1.port }
        }
    }

    private static func tcpProbe(ip: String, port: Int, timeoutMs: Int) async -> Bool {
        await Task.detached(priority: .utility) {
            tcpProbeSync(ip: ip, port: port, timeoutMs: timeoutMs)
        }.value
    }

    private static func tcpProbeSync(ip: String, port: Int, timeoutMs: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else { return false }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let result: Int32 = withUnsafePointer(to: &address) { (ptr: UnsafePointer<sockaddr_in>) -> Int32 in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { (sa: UnsafePointer<sockaddr>) -> Int32 in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result == 0 { return true }
        guard errno == EINPROGRESS else { return false }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let ready = poll(&pfd, 1, Int32(timeoutMs))
        guard ready > 0 else { return false }
        var socketError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0 else {
            return false
        }
        return socketError == 0
    }

    // MARK: - Classification

    private static let nameHints: [(String, DeviceKind)] = [
        ("iphone", .phone), ("ipad", .tablet), ("android", .phone),
        ("macbook", .computer), ("desktop", .computer), ("laptop", .computer),
        ("printer", .printer), ("print", .printer),
        ("tv", .media), ("roku", .media), ("chromecast", .media), ("apple-tv", .media),
        ("camera", .camera), ("cam", .camera), ("doorbell", .camera),
        ("router", .network), ("gateway", .network), ("switch", .network), ("ap", .network),
        ("nas", .storage), ("synology", .storage), ("truenas", .storage), ("diskstation", .storage),
        ("proxmox", .vm), ("pve", .vm), ("esxi", .vm),
        ("dehumidifier", .appliance), ("thermostat", .appliance),
        ("speaker", .media), ("sonos", .media), ("lamp", .iot),
        ("pi", .computer), ("tower", .computer),
    ]

    static func classify(hostname: String, ports: [OpenPort]) -> DeviceKind {
        let h = hostname.lowercased()
        for (needle, kind) in nameHints where h.contains(needle) {
            return kind
        }
        let numbers = Set(ports.map(\.port))
        if numbers.contains(9100) || numbers.contains(631) { return .printer }
        if numbers.contains(62078) { return .phone }
        if numbers.contains(548) || numbers.contains(445) { return .computer }
        if numbers.contains(22) && !numbers.contains(23) { return .computer }
        return ports.isEmpty ? .unknown : .device
    }

    // MARK: - Demo mode

    static func demoOutcome() -> ScanOutcome {
        let now = Date()
        let rows: [(String, String, DeviceKind, [(Int, String)])] = [
            ("192.168.1.1", "home-router", .network, [(80, "http"), (443, "https")]),
            ("192.168.1.10", "studio-mac", .computer, [(22, "ssh"), (548, "afp")]),
            ("192.168.1.11", "living-room-tv", .media, [(7000, "airplay"), (8009, "cast")]),
            ("192.168.1.12", "office-printer", .printer, [(631, "ipp"), (9100, "printer")]),
            ("192.168.1.13", "alex-iphone", .phone, [(62078, "iphone-sync")]),
            ("192.168.1.14", "studio-nas", .storage, [(445, "smb"), (5000, "upnp")]),
            ("192.168.1.15", "desk-lamp", .iot, []),
            ("192.168.1.16", "bedroom-roku", .media, [(8008, "cast")]),
            ("192.168.1.17", "garage-cam", .camera, [(554, "rtsp")]),
            ("192.168.1.18", "workshop-pi", .computer, [(22, "ssh")]),
            ("192.168.1.19", "guest-laptop", .computer, []),
            ("192.168.1.20", "living-room-speaker", .media, [(1883, "mqtt")]),
        ]
        let devices = rows.map { ip, host, kind, ports in
            Device(
                id: ip,
                ip: ip,
                hostname: host,
                kind: kind,
                isSelf: ip == "192.168.1.10",
                openPorts: ports.map { OpenPort(port: $0.0, service: $0.1) },
                firstSeen: now,
                lastSeen: now,
                isNew: true,
                isFavorite: ip == "192.168.1.10",
                note: ip == "192.168.1.10" ? "Studio Mac" : "",
                customName: ""
            )
        }
        let iface = LANInterface(name: "en0", ip: "192.168.1.10",
                                 netmask: "255.255.255.0", network: "192.168.1.0/24",
                                 prefixLength: 24)
        return ScanOutcome(interface: iface, network: "192.168.1.0/24",
                           devices: devices, duration: 0.3)
    }
}

/// State for one NWBrowser run. Only touched on that browser's serial queue.
private final class BonjourBrowseState: @unchecked Sendable {
    var results: Set<NWBrowser.Result> = []
    var finished = false
}

/// State for one NWConnection resolution. Only touched on its serial queue.
private final class BonjourResolveState: @unchecked Sendable {
    var finished = false
}
