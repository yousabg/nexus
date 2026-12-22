import SwiftUI
import UIKit

/// Mirror of the Mac app's palette so the phone app feels like the same tool.
enum Theme {
    static let background = Color(hex: 0x0A0E16)
    static let panel = Color(hex: 0x0D121C)
    static let panelRaised = Color(hex: 0x141B29)
    static let stroke = Color(hex: 0x1E2838)
    static let accent = Color(hex: 0x2DD4BF)
    static let accentBright = Color(hex: 0x5EEAD4)
    static let codex = Color(hex: 0xA78BFA)
    static let running = Color(hex: 0x4ADE80)
    static let idle = Color(hex: 0x556071)
    static let warn = Color(hex: 0xFBBF24)
    static let danger = Color(hex: 0xF87171)
    static let textPrimary = Color(hex: 0xE6EDF6)
    static let textSecondary = Color(hex: 0x8B98AD)
    static let textDim = Color(hex: 0x566276)

    static func tint(for agent: String) -> Color {
        switch agent {
        case "codex": return codex
        case "terminal": return Color(hex: 0x94A3B8)
        default: return accent
        }
    }

    static let terminalBackground = UIColor(red: 0x0A / 255, green: 0x0E / 255, blue: 0x16 / 255, alpha: 1)
    static let terminalForeground = UIColor(red: 0xE6 / 255, green: 0xED / 255, blue: 0xF6 / 255, alpha: 1)
}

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
