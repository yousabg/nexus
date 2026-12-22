import SwiftUI

/// Renders an agent's interactive selection prompt as tappable option buttons,
/// with manual arrow/enter/esc controls for anything the buttons don't cover.
struct PromptCard: View {
    let prompt: NexusClient.SelectPrompt
    let onChoose: (Int) -> Void
    let onKey: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !prompt.question.isEmpty {
                Text(prompt.question)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
            }
            ForEach(Array(prompt.options.enumerated()), id: \.offset) { index, option in
                Button { onChoose(index) } label: {
                    HStack(spacing: 8) {
                        Text("\(index + 1).").foregroundStyle(Theme.accent).monospacedDigit()
                        Text(option).foregroundStyle(Theme.textPrimary).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 14))
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                keyButton("chevron.up", "up")
                keyButton("chevron.down", "down")
                keyButton("return", "enter")
                keyButton("escape", "esc")
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(12)
        .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.4), lineWidth: 1))
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    private func keyButton(_ icon: String, _ key: String) -> some View {
        Button { onKey(key) } label: {
            Image(systemName: icon)
                .font(.system(size: 13))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 36, height: 30)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}
