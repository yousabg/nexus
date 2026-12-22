import AppKit
import SwiftUI

/// Central palette + type styles so the whole app reads as one dark, techy
/// terminal-inspired surface.
enum Theme {
    // Surfaces
    static let background = Color(hex: 0x0A0E16)
    static let panel = Color(hex: 0x0D121C)
    static let panelRaised = Color(hex: 0x141B29)
    static let stroke = Color(hex: 0x1E2838)

    // Accents
    static let accent = Color(hex: 0x2DD4BF) // teal (app + Claude)
    static let accentBright = Color(hex: 0x5EEAD4)
    static let codex = Color(hex: 0xA78BFA) // violet (Codex)
    static let running = Color(hex: 0x4ADE80) // green
    static let working = Color(hex: 0xFACC15) // yellow — agent actively generating
    static let needsAttention = Color(hex: 0x60A5FA) // blue — agent blocked on you
    static let idle = Color(hex: 0x556071)
    static let warn = Color(hex: 0xF59E0B) // usage-limit badge
    static let danger = Color(hex: 0xF87171) // destructive actions

    // Geometry
    static let radius: CGFloat = 5
    static let hairline: CGFloat = 1

    static let terminalTint = Color(hex: 0x94A3B8) // slate (plain terminal)

    /// Brand color for a given session kind.
    static func accent(for agent: AgentKind) -> Color {
        switch agent {
        case .claude: return accent
        case .codex: return codex
        case .terminal: return terminalTint
        }
    }

    // Text
    static let textPrimary = Color(hex: 0xE6EDF6)
    static let textSecondary = Color(hex: 0x8B98AD)
    static let textDim = Color(hex: 0x566276)

    // Type
    static let mono = Font.system(size: 13, design: .monospaced)
    static let monoSmall = Font.system(size: 11, design: .monospaced)
    static let monoTiny = Font.system(size: 10, design: .monospaced)

    // Terminal (AppKit) styling
    static let terminalBackground = NSColor(srgbRed: 0x0A / 255, green: 0x0E / 255, blue: 0x16 / 255, alpha: 1)
    static let terminalForeground = NSColor(srgbRed: 0xE6 / 255, green: 0xED / 255, blue: 0xF6 / 255, alpha: 1)
    static let terminalCaret = NSColor(srgbRed: 0x2D / 255, green: 0xD4 / 255, blue: 0xBF / 255, alpha: 1)

    static var terminalFont: NSFont {
        NSFont(name: "SF Mono", size: 13)
            ?? NSFont(name: "Menlo", size: 13)
            ?? NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
    }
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
