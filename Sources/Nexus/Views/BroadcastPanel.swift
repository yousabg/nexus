import SwiftUI

/// Send one message to EVERY agent at once (a window off the Nexus menu). The
/// text is typed into each agent and submitted, exactly as if you'd sent it
/// yourself — useful for "everyone commit and push" / "stop what you're doing"
/// style broadcasts.
struct BroadcastPanel: View {
    @EnvironmentObject private var appState: AppState

    @State private var draft = ""
    @State private var includeDormant = false
    @State private var lastSent: (count: Int, at: Date)?

    private var targetCount: Int { appState.broadcastTargetCount(includeDormant: includeDormant) }
    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && targetCount > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Send a message to every agent at once. It's typed into each session and submitted, just as if you sent it yourself.")
                        .font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    TextEditor(text: $draft)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 120)
                        .padding(8)
                        .themedPanel(Theme.background)

                    Toggle(isOn: $includeDormant) {
                        Text("Include paused agents (wakes them)")
                            .font(Theme.monoSmall).foregroundStyle(Theme.textPrimary)
                    }
                    .toggleStyle(ThemedToggleStyle())

                    Button(action: send) {
                        Text(targetCount > 0 ? "SEND TO \(targetCount) AGENT\(targetCount == 1 ? "" : "S")" : "NO AGENTS")
                    }
                    .buttonStyle(AccentButtonStyle())
                    .disabled(!canSend)

                    if let last = lastSent {
                        Label("Sent to \(last.count) agent\(last.count == 1 ? "" : "s") at \(Self.timeFormatter.string(from: last.at))",
                              systemImage: "checkmark.circle.fill")
                            .font(Theme.monoTiny).foregroundStyle(Theme.running)
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("BROADCAST")
                .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Text("\(appState.broadcastTargetCount(includeDormant: true)) agents")
                .font(Theme.monoTiny).foregroundStyle(Theme.textDim)
        }
        .padding(.horizontal, 14).padding(.top, 26).padding(.bottom, 9)
    }

    private func send() {
        let n = appState.broadcastToAgents(draft, includeDormant: includeDormant)
        guard n > 0 else { return }
        lastSent = (n, Date())
        draft = ""
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "h:mm:ss a"; return f
    }()
}
