import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

enum Theme {
    static let bg = Color(hex: 0x0A0E13)
    static let panel = Color(hex: 0x111821)
    static let panel2 = Color(hex: 0x16202B)
    static let line = Color(hex: 0x22303F)
    static let text = Color(hex: 0xE9EFF7)
    static let muted = Color(hex: 0x8EA2B8)
    static let faint = Color(hex: 0x61748A)
    static let accent = Color(hex: 0x45D6AB)
    static let accentDim = Color(hex: 0x1D6B56)
    static let amber = Color(hex: 0xFFB454)
    static let danger = Color(hex: 0xFF6B6B)
    static let ip = Color(hex: 0xB9CADE)
}
