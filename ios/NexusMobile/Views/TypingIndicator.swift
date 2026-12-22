import SwiftUI

/// Three animated dots shown while the agent is working — plus, when we know it,
/// what it's actually doing. A tool call (a build, a long script) can hold the
/// agent for many minutes; bare dots make that indistinguishable from a hang.
struct TypingIndicator: View {
    var activity: String? = nil

    @State private var phase = 0.0

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Theme.textSecondary)
                        .frame(width: 7, height: 7)
                        .opacity(opacity(for: i))
                }
            }
            if let activity {
                Text(activity)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .frame(maxWidth: 240, alignment: .leading)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 14))
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: false)) { phase = 3 }
        }
    }

    private func opacity(for i: Int) -> Double {
        let p = (phase + Double(3 - i)).truncatingRemainder(dividingBy: 3)
        return 0.3 + 0.7 * (p < 1 ? p : (p < 2 ? 2 - p : 0))
    }
}
