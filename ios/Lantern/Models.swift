import Foundation

enum DeviceKind: String, Codable, CaseIterable {
    case computer, phone, tablet, printer, network, media
    case camera, iot, appliance, storage, vm, device, unknown

    var icon: String {
        switch self {
        case .computer: return "💻"
        case .phone: return "📱"
        case .tablet: return "📲"
        case .printer: return "🖨️"
        case .network: return "🌐"
        case .media: return "📺"
        case .camera: return "📷"
        case .iot: return "🔌"
        case .appliance: return "🏠"
        case .storage: return "🗄️"
        case .vm: return "🧩"
        case .device: return "📡"
        case .unknown: return "❔"
        }
    }

    var label: String {
        switch self {
        case .computer: return "computer"
        case .phone: return "phone"
        case .tablet: return "tablet"
        case .printer: return "printer"
        case .network: return "network"
        case .media: return "media"
        case .camera: return "camera"
        case .iot: return "IoT"
        case .appliance: return "appliance"
        case .storage: return "storage"
        case .vm: return "virtual machine"
        case .device: return "device"
        case .unknown: return "unknown"
        }
    }
}

struct OpenPort: Codable, Hashable, Identifiable {
    var port: Int
    var service: String
    var id: Int { port }
}

struct Device: Identifiable, Codable, Hashable {
    var id: String
    var ip: String
    var hostname: String?
    var kind: DeviceKind
    var isSelf: Bool
    var openPorts: [OpenPort]
    var firstSeen: Date
    var lastSeen: Date
    var isNew: Bool
    var isFavorite: Bool
    var note: String
    var customName: String

    var displayName: String {
        if !customName.isEmpty { return customName }
        if let hostname, !hostname.isEmpty { return hostname }
        return ip
    }

    var subtitle: String {
        if kind == .unknown { return "unknown device" }
        return kind.label
    }
}

enum PortCatalog {
    static let common: [(Int, String)] = [
        (22, "ssh"), (23, "telnet"), (80, "http"), (443, "https"), (445, "smb"),
        (548, "afp"), (554, "rtsp"), (631, "ipp"), (1883, "mqtt"), (2049, "nfs"),
        (3000, "dev"), (3389, "rdp"), (5000, "upnp"), (5001, "upnp-tls"), (5060, "sip"),
        (5900, "vnc"), (7000, "airplay"), (8008, "cast"), (8009, "cast"),
        (8080, "http-alt"), (8081, "http-alt"), (8443, "https-alt"),
        (9100, "printer"), (9090, "cockpit"), (32400, "plex"),
        (62078, "iphone-sync"),
    ]

    static let byPort: [Int: String] = Dictionary(uniqueKeysWithValues: common)
}
