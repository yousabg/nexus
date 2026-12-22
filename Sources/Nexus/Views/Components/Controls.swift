import SwiftUI

// Reusable themed controls so the whole app reads as one bespoke surface
// instead of stock macOS widgets.

/// Filled accent button for primary actions (uppercase monospace).
struct AccentButtonStyle: ButtonStyle {
    var tint: Color = Theme.accent
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .tracking(1)
            .foregroundStyle(Theme.background)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(tint.opacity(configuration.isPressed ? 0.75 : 1), in: RoundedRectangle(cornerRadius: Theme.radius))
            .shadow(color: tint.opacity(0.35), radius: configuration.isPressed ? 2 : 6)
    }
}

/// Outlined "ghost" button for secondary actions. Red when `destructive`.
struct GhostButtonStyle: ButtonStyle {
    var destructive = false
    func makeBody(configuration: Configuration) -> some View {
        let color = destructive ? Theme.danger : Theme.textSecondary
        return configuration.label
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(color)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(color.opacity(configuration.isPressed ? 0.14 : 0.06), in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

/// Custom pill toggle — accent + glow when on.
struct ThemedToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.accent.opacity(0.9) : Theme.panelRaised)
                    .overlay(Capsule().strokeBorder(configuration.isOn ? Theme.accent : Theme.stroke, lineWidth: 1))
                    .frame(width: 34, height: 18)
                    .shadow(color: configuration.isOn ? Theme.accent.opacity(0.5) : .clear, radius: 5)
                Circle()
                    .fill(configuration.isOn ? Theme.background : Theme.textDim)
                    .frame(width: 12, height: 12)
                    .padding(.horizontal, 3)
            }
        }
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.15), value: configuration.isOn)
    }
}

/// Dark bordered text field.
struct ThemedTextFieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(Theme.mono)
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Theme.background, in: RoundedRectangle(cornerRadius: Theme.radius))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.stroke, lineWidth: 1))
    }
}

extension View {
    /// A bordered dark panel container.
    func themedPanel(_ fill: Color = Theme.panel, radius: CGFloat = Theme.radius) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Theme.stroke, lineWidth: 1))
    }
}
