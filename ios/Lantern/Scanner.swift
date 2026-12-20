import Foundation
import Darwin

struct ScanOutcome {
    let interface: LANInterface?
    let network: String
    let devices: [Device]
    let duration: TimeInterval
}

enum Scanner {
    // MARK: - Ping sweep

    static func scan(progress: @escaping @Sendable (String, Double, Int) -> Void) async -> ScanOutcome {
        let started = Date()
        guard let iface = NetworkInfo.activeInterface() else {
            return ScanOutcome(interface: nil, network: "?", devices: [], duration: 0)
        }
        let plan = NetworkInfo.scanPlan(for: iface)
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
            let name = isSelf ? "This iPhone" : await reverseDNS(ip: ip)
            let kind = isSelf ? .phone : classify(hostname: name ?? "", ports: [])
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

        var timeout = timeval(tv_sec: 0, tv_usec: Int32(timeoutMs) * 1000)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, size)

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { return false }

        var packet = [UInt8](repeating: 0, count: 16)
        packet[0] = 8 // echo request
        packet[1] = 0
        packet[4] = UInt8(getpid() & 0xFF)
        packet[5] = UInt8((getpid() >> 8) & 0xFF)
        packet[6] = 0
        packet[7] = 1
        for (i, byte) in "lantern".utf8.enumerated() {
            packet[8 + i] = byte
        }
        let sum = checksum(packet)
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
        guard sent > 0 else { return false }

        var reply = [UInt8](repeating: 0, count: 256)
        let received = recvfrom(fd, &reply, reply.count, 0, nil, nil)
        return received > 0
    }

    private static func checksum(_ data: [UInt8]) -> UInt16 {
        var sum: UInt32 = 0
        var i = 0
        while i + 1 < data.count {
            sum += (UInt32(data[i]) << 8) | UInt32(data[i + 1])
            i += 2
        }
        if i < data.count {
            sum += UInt32(data[i]) << 8
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return UInt16(~sum & 0xFFFF)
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
