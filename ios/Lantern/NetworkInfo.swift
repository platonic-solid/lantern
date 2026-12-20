import Foundation
import Darwin

struct LANInterface: Equatable {
    let name: String
    let ip: String
    let netmask: String
    let network: String
    let prefixLength: Int
}

enum NetworkInfo {
    static func activeInterface() -> LANInterface? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(first) }

        var candidates: [LANInterface] = []
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let ifa = current.pointee
            cursor = ifa.ifa_next
            guard let addr = ifa.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: ifa.ifa_name)
            guard !name.hasPrefix("lo"), !name.hasPrefix("utun"),
                  !name.hasPrefix("tun"), !name.hasPrefix("tap") else { continue }

            let ip = numericHost(addr)
            let mask = ifa.ifa_netmask.map { numericHost(UnsafePointer($0)) } ?? "0.0.0.0"
            guard let ipNumber = ipv4Number(ip), let maskNumber = ipv4Number(mask) else { continue }
            let networkNumber = ipNumber & maskNumber
            guard let network = ipv4String(networkNumber) else { continue }
            let prefix = maskNumber.nonzeroBitCount
            let iface = LANInterface(name: name, ip: ip, netmask: mask,
                                     network: network, prefixLength: prefix)
            candidates.append(iface)
        }

        // Prefer a real Wi-Fi/Ethernet private LAN over bridges and peer links.
        return candidates.sorted { a, b in
            score(a) > score(b)
        }.first
    }

    private static func score(_ iface: LANInterface) -> Int {
        var s = 0
        if iface.name.hasPrefix("en") { s += 4 }
        if iface.ip.hasPrefix("192.168.") { s += 3 }
        else if iface.ip.hasPrefix("10.") { s += 2 }
        else if iface.ip.hasPrefix("172.") { s += 1 }
        if iface.ip.hasPrefix("169.254.") { s -= 3 }
        if iface.name.hasPrefix("bridge") || iface.name.hasPrefix("llw") { s -= 2 }
        return s
    }

    static func scanPlan(for iface: LANInterface, limit: Int = 1024) -> (network: String, hosts: [String]) {
        guard let ipNumber = ipv4Number(iface.ip) else {
            return (iface.network, [iface.ip])
        }

        // The web app scans one /24. Keep that convention if the phone is on a
        // wider subnet, and respect narrower subnets.
        let prefix = max(iface.prefixLength, 24)
        let mask: UInt32 = prefix >= 32 ? 0xFFFF_FFFF : ~UInt32(0) << UInt32(32 - prefix)
        let networkNumber = ipNumber & mask
        guard let network = ipv4String(networkNumber) else { return (iface.network, [iface.ip]) }

        if prefix >= 31 {
            return (network, [iface.ip])
        }
        let broadcast = networkNumber | ~mask
        var hosts: [String] = []
        var n = networkNumber &+ 1
        while n < broadcast && hosts.count < limit {
            if let s = ipv4String(n) {
                hosts.append(s)
            }
            n &+= 1
        }
        if hosts.isEmpty { hosts = [iface.ip] }
        return (network, hosts)
    }

    private static func numericHost(_ addr: UnsafePointer<sockaddr>) -> String {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &host, socklen_t(host.count),
                                 nil, 0, NI_NUMERICHOST)
        if result == 0 {
            return String(cString: host)
        }
        return ""
    }

    static func ipv4Number(_ string: String) -> UInt32? {
        var addr = in_addr()
        guard inet_pton(AF_INET, string, &addr) == 1 else { return nil }
        return UInt32(bigEndian: addr.s_addr)
    }

    static func ipv4String(_ number: UInt32) -> String? {
        var addr = in_addr(s_addr: number.bigEndian)
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &addr, &buffer, socklen_t(buffer.count)) != nil else { return nil }
        return String(cString: buffer)
    }

    static func ipSortKey(_ ip: String) -> UInt32 {
        ipv4Number(ip) ?? UInt32.max
    }
}
