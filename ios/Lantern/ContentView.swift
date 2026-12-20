import SwiftUI

struct ContentView: View {
    @StateObject private var store = DeviceStore()
    @State private var selectedID: String?
    @State private var didStart = false

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if store.isScanning {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Color.clear
                            Theme.accent.frame(width: max(2, geo.size.width * store.progress))
                        }
                    }
                    .frame(height: 2)
                    .animation(.easeInOut(duration: 0.25), value: store.progress)
                }
                Divider().overlay(Theme.line)
                ScrollView {
                    VStack(spacing: 0) {
                        stats
                        searchField
                        LazyVStack(spacing: 7) {
                            ForEach(store.filteredDevices) { device in
                                Button {
                                    selectedID = device.id
                                } label: {
                                    DeviceRow(device: device)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 8)
                        if store.filteredDevices.isEmpty {
                            emptyState
                        }
                        footer
                    }
                    .padding(.horizontal, 16)
                }
                .refreshable { await store.scan() }
            }
        }
        .task {
            guard !didStart else { return }
            didStart = true
            if store.devices.isEmpty {
                await store.scan()
            }
        }
        .sheet(isPresented: Binding(
            get: { selectedID != nil },
            set: { if !$0 { selectedID = nil } }
        )) {
            if let id = selectedID {
                DeviceDetailView(deviceID: id)
                    .environmentObject(store)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(LinearGradient(colors: [Color(hex: 0x1B3B33), Color(hex: 0x12251F)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Theme.accentDim, lineWidth: 1)
                Image(systemName: "wifi")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            .frame(width: 42, height: 42)

            VStack(alignment: .leading, spacing: 2) {
                Text("Lantern")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(Theme.text)
                Text(store.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Button {
                Task { await store.scan() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 42, height: 42)
                    .background(
                        LinearGradient(colors: [Color(hex: 0x1B3B33), Color(hex: 0x12251F)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: Circle()
                    )
                    .overlay(Circle().strokeBorder(Theme.accentDim, lineWidth: 1))
            }
            .disabled(store.isScanning)
            .opacity(store.isScanning ? 0.55 : 1)
            .accessibilityLabel("Rescan network")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    private var stats: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                statChip("\(store.devices.count)", "device\(store.devices.count == 1 ? "" : "s")")
                if store.newCount > 0 {
                    statChip("\(store.newCount)", "new", color: Theme.amber)
                }
                if store.favoriteCount > 0 {
                    statChip("\(store.favoriteCount)", "favourite\(store.favoriteCount == 1 ? "" : "s")",
                             color: Theme.accent)
                }
                statChip("iOS", "on-device scan", color: Theme.muted)
            }
            .padding(.vertical, 14)
        }
    }

    private func statChip(_ value: String, _ label: String, color: Color = Theme.muted) -> some View {
        HStack(spacing: 5) {
            Text(value).fontWeight(.semibold).foregroundStyle(color)
            Text(label).foregroundStyle(Theme.muted)
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Theme.panel, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 1))
    }

    private var searchField: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.faint)
            TextField("Search name, IP, kind, note…", text: $store.query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .foregroundStyle(Theme.text)
            if !store.query.isEmpty {
                Button {
                    store.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.faint)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 15))
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Text(store.filteredDevices.isEmpty && !store.query.isEmpty ? "🔍" : "📡")
                .font(.system(size: 36))
            Text(store.isScanning ? "Scanning the network…" :
                    (store.query.isEmpty ? "No devices yet" : "No matches"))
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(store.isScanning ? "Devices appear when the sweep finishes." :
                    (store.query.isEmpty ? "Tap refresh to scan." : "Nothing matches that search."))
                .font(.system(size: 13))
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 56)
    }

    private var footer: some View {
        HStack(spacing: 5) {
            Text("Lantern v1.0.0")
            Text("·")
            if let url = store.csvFileURL {
                ShareLink(item: url) {
                    Text("export CSV").foregroundStyle(Theme.accent)
                }
            } else {
                Text("export CSV").foregroundStyle(Theme.muted)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.muted)
        .padding(.top, 14)
        .padding(.bottom, 28)
    }
}

struct DeviceRow: View {
    let device: Device

    var body: some View {
        HStack(spacing: 12) {
            Text(device.kind.icon)
                .font(.system(size: 20))
                .frame(width: 40, height: 40)
                .background(Color(hex: 0x0D141B), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.line, lineWidth: 1))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(device.displayName)
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    if device.isFavorite {
                        Text("★")
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.accent)
                    }
                }
                Text(device.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 4) {
                Text(device.ip)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(Theme.ip)
                if device.isSelf {
                    badge("YOU", color: Theme.accent)
                } else if device.isNew {
                    badge("NEW", color: Theme.amber)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(device.isSelf ? Color(hex: 0x2B5C4C) : Theme.line,
                              lineWidth: 1)
        )
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .bold))
            .tracking(0.4)
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
    }
}
