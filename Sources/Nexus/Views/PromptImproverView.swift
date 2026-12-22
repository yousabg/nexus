import AppKit
import SwiftUI

/// Standalone helper (not tied to any project): draft a prompt, improve it, then
/// copy it or send it straight into the selected session. Opened from the
/// sidebar ✨ button or Nexus → Prompt Improver (⌘⇧I).
struct PromptImproverView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ""
    @State private var improved = ""
    @State private var improving = false
    @State private var provider = Preferences.promptImproverAgent

    private var canImprove: Bool {
        !draft.trimmingCharacters(in: .whitespaces).isEmpty && !improving
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("PROMPT IMPROVER")
                    .font(.system(size: 13, weight: .bold, design: .monospaced)).tracking(2)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .padding(6).themedPanel(Theme.panel, radius: 6)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)   // Esc
                .help("Close")
            }
            Text("Draft a prompt, improve it, then copy it or send it to the current session.")
                .font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            ThemedSegmented(
                selection: $provider,
                options: AgentKind.interactiveCases.map { ($0, $0.displayName, $0.iconSystemName, Theme.accent(for: $0)) }
            )
            .onChange(of: provider) { _, value in Preferences.promptImproverAgent = value }

            fieldLabel("DRAFT")
            TextEditor(text: $draft)
                .font(Theme.mono).foregroundStyle(Theme.textPrimary)
                .scrollContentBackground(.hidden)
                .padding(8).frame(height: 120).themedPanel(Theme.panel)

            HStack(spacing: 10) {
                Button(improving ? "Improving" : "Improve ✨") { improve() }
                    .buttonStyle(AccentButtonStyle())
                    .disabled(!canImprove)
                if improving { ProgressView().controlSize(.small) }
                Spacer()
            }

            if !improved.isEmpty {
                fieldLabel("IMPROVED")
                ScrollView {
                    Text(improved)
                        .font(Theme.mono).foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 150).themedPanel(Theme.panel)

                HStack(spacing: 10) {
                    Button("Copy") { copy(improved) }.buttonStyle(GhostButtonStyle())
                    if let session = appState.selectedSession, session.agent.isAgent {
                        Button("Send to \(session.title)") { session.inject(improved); dismiss() }
                            .buttonStyle(GhostButtonStyle())
                    }
                    Button("Use as draft") { draft = improved; improved = "" }.buttonStyle(GhostButtonStyle())
                    Spacer()
                }
            }
            Spacer()
        }
        .padding(20)
        .frame(width: 540, height: 480)
        .background(Theme.background)
    }

    private func improve() {
        improving = true
        PromptImprover.improve(draft, using: provider) { result in
            improved = result ?? draft
            improving = false
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
    }
}
