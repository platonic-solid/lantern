import Foundation
import Combine

@MainActor
final class DeviceStore: ObservableObject {
    @Published var devices: [Device] = []
    @Published var isScanning = false
    @Published var progress = 0.0
    @Published var phase = "idle"
    @Published var network: String?
    @Published var interfaceName: String?
    @Published var selfIP: String?
    @Published var lastScan: Date?
    @Published var errorMessage: String?
    @Published var query = ""
    @Published var csvFileURL: URL?

    let demoMode: Bool
    private let storageURL: URL
    private let csvURL: URL

    init() {
        let env = ProcessInfo.processInfo.environment
        demoMode = ProcessInfo.processInfo.arguments.contains("--demo") ||
            env["LANTERN_DEMO"] == "1"
        let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                               in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = support.appendingPathComponent("Lantern", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        storageURL = folder.appendingPathComponent("devices.json")
        csvURL = FileManager.default.temporaryDirectory.appendingPathComponent("lantern-devices.csv")
        load()
        updateCSV()
    }

    var filteredDevices: [Device] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return devices }
        return devices.filter { d in
            [d.displayName, d.hostname ?? "", d.ip, d.kind.label, d.note]
                .joined(separator: " ").lowercased().contains(q)
        }
    }

    var favoriteCount: Int { devices.filter(\.isFavorite).count }
    var newCount: Int { devices.filter(\.isNew).count }

    var subtitle: String {
        var parts: [String] = []
        if let network { parts.append(network) }
        if let interfaceName { parts.append(interfaceName) }
        parts.append("\(devices.count) device\(devices.count == 1 ? "" : "s")")
        if isScanning { parts.append("scanning…") }
        return parts.joined(separator: " · ")
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        progress = 0.03
        phase = "starting"
        errorMessage = nil

        let outcome: ScanOutcome
        if demoMode {
            try? await Task.sleep(nanoseconds: 350_000_000)
            outcome = Scanner.demoOutcome()
        } else {
            outcome = await Scanner.scan { [weak self] phase, fraction, _ in
                Task { @MainActor in
                    self?.phase = phase
                    self?.progress = fraction
                }
            }
        }

        let existing = Dictionary(uniqueKeysWithValues: devices.map { ($0.ip, $0) })
        let now = Date()
        var merged: [Device] = []
        for var device in outcome.devices {
            if let old = existing[device.ip] {
                device.firstSeen = old.firstSeen
                device.isFavorite = old.isFavorite
                device.note = old.note
                device.customName = old.customName
                device.isNew = false
                if device.openPorts.isEmpty {
                    device.openPorts = old.openPorts
                }
            } else {
                device.isNew = true
            }
            device.lastSeen = now
            merged.append(device)
        }

        devices = merged.sorted {
            NetworkInfo.ipSortKey($0.ip) < NetworkInfo.ipSortKey($1.ip)
        }
        network = outcome.network
        interfaceName = outcome.interface?.name
        selfIP = outcome.interface?.ip
        lastScan = now
        isScanning = false
        phase = "done"
        progress = 1
        save()
        updateCSV()
    }

    func toggleFavorite(id: String) {
        mutate(id) { $0.isFavorite.toggle() }
    }

    func setNote(id: String, note: String) {
        mutate(id) { $0.note = note }
    }

    func setName(id: String, name: String) {
        mutate(id) { $0.customName = name }
    }

    func forget(id: String) {
        devices.removeAll { $0.id == id }
        save()
        updateCSV()
    }

    func scanPorts(id: String) async {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        let ip = devices[index].ip
        let ports = demoMode
            ? devices[index].openPorts
            : await Scanner.scanPorts(ip: ip)
        guard let current = devices.firstIndex(where: { $0.id == id }) else { return }
        devices[current].openPorts = ports
        devices[current].kind = Scanner.classify(hostname: devices[current].hostname ?? "",
                                                 ports: ports)
        save()
        updateCSV()
    }

    private func mutate(_ id: String, _ body: (inout Device) -> Void) {
        guard let index = devices.firstIndex(where: { $0.id == id }) else { return }
        body(&devices[index])
        save()
        updateCSV()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let saved = try? JSONDecoder().decode([Device].self, from: data) else { return }
        devices = saved
    }

    private func save() {
        if let data = try? JSONEncoder().encode(devices) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }

    private func updateCSV() {
        let formatter = ISO8601DateFormatter()
        var lines = ["ip,name,hostname,kind,first_seen,last_seen,favorite,note"]
        for d in devices {
            let fields = [
                d.ip,
                d.displayName,
                d.hostname ?? "",
                d.kind.label,
                formatter.string(from: d.firstSeen),
                formatter.string(from: d.lastSeen),
                d.isFavorite ? "1" : "0",
                d.note,
            ]
            lines.append(fields.map(csvEscape).joined(separator: ","))
        }
        let text = lines.joined(separator: "\n") + "\n"
        try? text.write(to: csvURL, atomically: true, encoding: .utf8)
        csvFileURL = csvURL
    }

    private func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }
}
