import AppKit
import SwiftUI

/// Settings → Tools.
struct ToolsSettingsView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Free, open-source tools your agents can use. You don't have to do anything here: agents install what they need. Nexus keeps them in its own folder and leaves your other software alone.")
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                ToolList()
                Divider().overlay(Theme.stroke)
                ChromeConnectView()
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Theme.background)
    }
}

/// Shown once, on first launch.
struct ToolsWelcomeView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var installer = ToolInstaller.shared

    private var missing: [AgentTool] { AgentTool.allCases.filter { $0.state() == .missing } }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Set up your agents' tools").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.textPrimary)
            Text("Free and open source. Install them now, or skip this: your agents install what they need, when they need it. You can change this any time in Settings → Tools.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            ToolList()
            HStack {
                Spacer()
                Button(installer.current != nil ? "Close" : missing.isEmpty ? "Done" : "Skip") { dismiss() }
                    .buttonStyle(GhostButtonStyle())
                    .keyboardShortcut(.cancelAction)
                if installer.current == nil, missing.count > 1 {
                    Button("Install all") { installer.install(missing) }
                        .buttonStyle(GhostButtonStyle())
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22)
        .frame(width: 520)
        .background(Theme.background)
    }
}

private struct ToolList: View {
    @ObservedObject private var installer = ToolInstaller.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(AgentTool.allCases) { tool in row(tool) }
            if let problem = installer.problem { message(problem, Theme.danger) }
            if let note = installer.note { message(note, Theme.textSecondary) }
        }
    }

    private func row(_ tool: AgentTool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(tool.title).font(Theme.mono).foregroundStyle(Theme.textPrimary)
                Text(tool.summary).font(Theme.monoTiny).foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(tool.size).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            }
            Spacer(minLength: 0)
            action(tool)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.panel)
    }

    @ViewBuilder
    private func action(_ tool: AgentTool) -> some View {
        if installer.current == tool {
            VStack(alignment: .trailing, spacing: 6) {
                ProgressView().controlSize(.small)
                Text(installer.progress).font(Theme.monoTiny).foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.trailing).frame(maxWidth: 130, alignment: .trailing)
                Button("Stop") { installer.stop() }.buttonStyle(GhostButtonStyle())
            }
        } else if installer.queue.contains(tool) {
            Text("waiting").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
        } else {
            switch tool.state() {
            case .missing: Button("Install") { installer.install([tool]) }.buttonStyle(GhostButtonStyle())
            case .outdated: Button("Update") { installer.install([tool]) }.buttonStyle(GhostButtonStyle())
            case .installed:
                VStack(alignment: .trailing, spacing: 6) {
                    Label("Installed", systemImage: "checkmark").font(Theme.monoTiny).foregroundStyle(Theme.accent)
                    Button("Remove") { installer.remove(tool) }.buttonStyle(GhostButtonStyle(destructive: true))
                        .disabled(installer.current != nil)
                }
            }
        }
    }

    private func message(_ text: String, _ color: Color) -> some View {
        Text(text).font(Theme.monoSmall).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }
}

/// Walks through connecting the user's own Chrome with Microsoft's extension.
private struct ChromeConnectView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage(Preferences.browserAutomationEnabledKey) private var enabled = false
    @AppStorage(Preferences.browserUsesRealChromeKey) private var realChrome = true
    @State private var token = ""

    private static let secret = "PLAYWRIGHT_MCP_EXTENSION_TOKEN"
    static let extensionURL = URL(string: "https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm")!

    private var isConnected: Bool { enabled && realChrome && appState.secretNames.contains(Self.secret) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Use your own Chrome").font(Theme.mono).foregroundStyle(Theme.textPrimary)
            Text("Optional. Agents already have their own browser, and can ask you to sign in there. This lets them use the Chrome you use every day instead. Every agent you start can then act as you on those sites, so only do this if you're comfortable with that. Needs the web browser tool above.")
                .font(Theme.monoTiny).foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if isConnected {
                HStack {
                    Label("Connected", systemImage: "checkmark").font(Theme.monoSmall).foregroundStyle(Theme.accent)
                    Spacer()
                    Button("Disconnect") {
                        enabled = false
                        appState.deleteSecret(Self.secret)
                        appState.restartBrowserServer()
                    }
                    .buttonStyle(GhostButtonStyle(destructive: true))
                }
            } else {
                HStack {
                    step(1, "Add Microsoft's Playwright Extension to Chrome.")
                    Spacer()
                    Button("Open in Chrome") { openStore() }.buttonStyle(GhostButtonStyle())
                }
                step(2, "Click the extension's icon in Chrome and copy its token.")
                step(3, "Paste the token here.")
                HStack(spacing: 8) {
                    SecureField("token", text: $token).textFieldStyle(ThemedTextFieldStyle())
                    Button("Connect") { connect() }
                        .buttonStyle(GhostButtonStyle())
                        .disabled(Self.clean(token).isEmpty)
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Text("\(number). \(text)").font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func openStore() {
        guard let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            NSWorkspace.shared.open(Self.extensionURL)
            return
        }
        NSWorkspace.shared.open([Self.extensionURL], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
    }

    private func connect() {
        appState.addSecret(name: Self.secret, value: Self.clean(token))
        token = ""
        realChrome = true
        enabled = true
        appState.restartBrowserServer()
    }

    /// The extension may copy `NAME=token`; keep only the token.
    static func clean(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = secret + "="
        return trimmed.hasPrefix(prefix) ? String(trimmed.dropFirst(prefix.count)) : trimmed
    }
}
