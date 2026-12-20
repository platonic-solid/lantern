import SwiftUI

struct DeviceDetailView: View {
    @EnvironmentObject var store: DeviceStore
    @Environment(\.dismiss) private var dismiss
    let deviceID: String
    @State private var scanningPorts = false

    private var device: Device? {
        store.devices.first { $0.id == deviceID }
    }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let device {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        sheetHeader(device)
                        Divider().overlay(Theme.line)
                        keyValues(device)
                        actionButtons(device)
                        openPorts(device)
                        noteSection(device)
                        if !device.isSelf {
                            Button(role: .destructive) {
                                store.forget(id: deviceID)
                                dismiss()
                            } label: {
                                Text("Forget device")
                                    .font(.system(size: 14, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .foregroundStyle(Theme.danger)
                                    .background(Theme.danger.opacity(0.08),
                                                in: RoundedRectangle(cornerRadius: 11))
                                    .overlay(RoundedRectangle(cornerRadius: 11)
                                        .strokeBorder(Theme.danger.opacity(0.35), lineWidth: 1))
                            }
                        }
                    }
                    .padding(18)
                }
            } else {
                VStack(spacing: 12) {
                    Text("This device is no longer in the list.")
                        .foregroundStyle(Theme.muted)
                    Button("Close") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func sheetHeader(_ device: Device) -> some View {
        HStack(spacing: 12) {
            Text(device.kind.icon)
                .font(.system(size: 22))
                .frame(width: 46, height: 46)
                .background(Color(hex: 0x0D141B), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line, lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(device.displayName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                Text(device.subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 32, height: 32)
                    .background(Theme.panel, in: Circle())
                    .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
            }
            .accessibilityLabel("Close")
        }
    }

    private func keyValues(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            keyValue("IP address", device.ip)
            keyValue("Hostname", device.hostname ?? "—")
            keyValue("Type", device.kind.label)
            keyValue("First seen", device.firstSeen.formatted(.relative(presentation: .named)))
            keyValue("Last seen", device.lastSeen.formatted(.relative(presentation: .named)))
            Text("iOS does not expose other devices' MAC addresses or vendor lookup.")
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.faint)
                .padding(.top, 3)
        }
    }

    private func keyValue(_ key: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(key)
                .font(.system(size: 13))
                .foregroundStyle(Theme.faint)
                .frame(width: 96, alignment: .leading)
            Text(value)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Color(hex: 0xCFDCEA))
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    private func actionButtons(_ device: Device) -> some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    scanningPorts = true
                    await store.scanPorts(id: deviceID)
                    scanningPorts = false
                }
            } label: {
                Text(scanningPorts ? "Scanning…" : "Scan ports")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .foregroundStyle(Theme.accent)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1))
            }
            .disabled(scanningPorts)

            Button {
                store.toggleFavorite(id: deviceID)
            } label: {
                Text(device.isFavorite ? "★ Favourited" : "☆ Favourite")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                    .foregroundStyle(device.isFavorite ? Theme.accent : Theme.text)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(device.isFavorite ? Theme.accent.opacity(0.45) : Theme.line,
                                      lineWidth: 1))
            }
        }
    }

    private func openPorts(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OPEN PORTS")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.faint)
            if device.openPorts.isEmpty {
                Text("not scanned yet")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.faint)
            } else {
                FlowLayout(spacing: 7) {
                    ForEach(device.openPorts) { item in
                        HStack(spacing: 4) {
                            Text("\(item.port)").fontWeight(.semibold)
                            Text(item.service).foregroundStyle(Theme.accent)
                        }
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Theme.accent.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
                    }
                }
            }
        }
    }

    private func noteSection(_ device: Device) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("NOTE")
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(Theme.faint)
            TextEditor(text: Binding(
                get: { device.note },
                set: { store.setNote(id: deviceID, note: $0) }
            ))
            .font(.system(size: 14))
            .foregroundStyle(Theme.text)
            .scrollContentBackground(.hidden)
            .padding(8)
            .frame(minHeight: 90)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line, lineWidth: 1))
        }
    }
}

/// Minimal wrapping layout for port chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            maxX = max(maxX, x + size.width)
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}
