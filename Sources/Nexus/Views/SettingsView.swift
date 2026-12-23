import SwiftUI

/// The app's Settings window (Nexus → Settings…, ⌘,). Tabbed so more sections
/// can be added over time; today it hosts the API keys / secrets manager.
struct SettingsView: View {
    var body: some View {
        TabView {
            PermissionSettingsView()
                .tabItem { Label("Permissions", systemImage: "hand.raised.fill") }
            KeysSettingsView()
                .tabItem { Label("Keys", systemImage: "key.fill") }
            TerminalSettingsView()
                .tabItem { Label("Terminal", systemImage: "terminal.fill") }
            RemoteSettingsView()
                .tabItem { Label("Remote", systemImage: "iphone") }
            BrowserSettingsView()
                .tabItem { Label("Browser", systemImage: "globe") }
            UsageSettingsView()
                .tabItem { Label("Usage", systemImage: "gauge.with.needle") }
        }
        .frame(width: 560, height: 560)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
    }
}

/// What agents may do without asking. Asking is the default.
private struct PermissionSettingsView: View {
    @AppStorage(PermissionMode.defaultsKey) private var mode = PermissionMode.full.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("WHAT AGENTS MAY DO WITHOUT ASKING").font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            Picker("", selection: $mode) {
                ForEach(PermissionMode.allCases) { Text($0.title).font(Theme.mono).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            let selected = PermissionMode(rawValue: mode) ?? .full
            Text(selected.summary)
                .font(Theme.monoSmall)
                .foregroundStyle(selected == .full ? Theme.danger : Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Applies to agents started after the change. Scheduled tasks that run in the background have nobody to ask, so anything that needs approval is refused.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }
}

/// The iPhone companion's switch, address and pairing token.
private struct PhoneAccessSection: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage(RemoteAccess.enabledKey) private var enabled = false
    @State private var token = ""
    @State private var showToken = false
    @State private var address: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle(isOn: $enabled) {
                Text("Allow the Nexus iPhone app")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)
            .onChange(of: enabled) { _, _ in
                appState.restartRemoteServer()
                refresh()
            }

            Text("Anyone with the pairing token can control your agents and terminals. Nexus only accepts connections from this Mac and over Tailscale, which encrypts them. It is never opened to your Wi-Fi network.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if enabled {
                row("ADDRESS", address ?? "Tailscale is not connected")
                row("PORT", String(RemoteAccess.port))
                row("TOKEN", showToken ? token : String(repeating: "•", count: 16))
                HStack(spacing: 10) {
                    Button(showToken ? "Hide" : "Show") { showToken.toggle() }
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(token, forType: .string)
                    }
                    Button("New token") {
                        RemoteAccess.regenerateToken()
                        appState.restartRemoteServer()
                        refresh()
                    }
                    .help("Disconnects every paired phone")
                }
                .buttonStyle(GhostButtonStyle())
            }
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        token = enabled ? RemoteAccess.token() : ""
        address = RemoteAccess.tailscaleAddress()
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Text(label).font(Theme.monoTiny).foregroundStyle(Theme.textDim).frame(width: 60, alignment: .leading)
            Text(value).font(Theme.monoSmall).foregroundStyle(Theme.textPrimary).textSelection(.enabled)
        }
    }
}

/// Auto-resume + auto-dormant: resource behaviors that keep long-running
/// multi-agent use from either stalling (capped) or crashing the Mac (memory).
private struct UsageSettingsView: View {
    @AppStorage(AutoResume.defaultsKey) private var autoResume = true
    @AppStorage(MemoryGuard.warnKey) private var memoryWarns = true
    @AppStorage(MemoryGuard.stopKey) private var memoryStops = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: $autoResume) {
                Text("Auto-resume after a usage limit")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)

            Text("When an agent hits its usage limit, Nexus reads the reset time the CLI prints (e.g. \"resets 8:50 PM\") and nudges that agent to carry on the moment the limit lifts — so a session that caps out while you're away doesn't just sit there until you notice.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(Theme.stroke)

            Text("LOW MEMORY").font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            Toggle("Tell the heaviest agents to free memory", isOn: $memoryWarns)
            Toggle("Before the Mac freezes, stop the largest process an agent started", isOn: $memoryStops)
            Text("The second one is off by default because the process may lose unsaved work. It never stops an agent itself, Chrome, or anything you opened.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            Divider().overlay(Theme.stroke)

            Text("SLEEPING AGENTS").font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            Text("Nexus never sleeps agents automatically, and agents can't sleep each other or themselves — you are the only one who controls idle state. Hover an agent's pane and use the moon button to sleep it (or the power button to wake it). A slept agent keeps its conversation and resumes when you wake it or select it. Each running agent holds ~100–300MB, so on a 16GB Mac watch the agent count when memory gets tight — nothing will shed on its own.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }
}

/// Enables each provider's official remote-control path for new agent launches.
private struct RemoteSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage(RemoteControl.defaultsKey) private var enabled = false
    @AppStorage(RemoteControl.statusKey) private var codexStatus = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PhoneAccessSection()

            Divider().overlay(Theme.stroke)

            Toggle(isOn: $enabled) {
                Text("Remote Control for agent sessions")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)
            .onChange(of: enabled) { _, value in
                if value { RemoteControl.ensureCodexDaemonRunning() }
            }

            Text("Launches every Claude session with `--remote-control`, named after the session, and connects every Codex agent to Codex's shared remote-control app-server. Nexus remains the manager for spawning, the sidebar, comms, and scheduled tasks.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Text("Claude sessions appear in the Claude app and at claude.ai/code. Codex sessions appear in ChatGPT Remote. Codex remote control is experimental, process-wide, and may require device pairing plus ChatGPT workspace permission.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            Text("After first-time Codex setup, quit and reopen ChatGPT so it shares Nexus's running agents. This connection is restored when you sign in to your Mac. Turning this off affects future agent launches; it does not disconnect existing sessions or remove the shared desktop connection.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            if !codexStatus.isEmpty {
                Text(codexStatus)
                    .font(Theme.monoTiny)
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
            }

            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }
}

/// Browser automation: agents get a "browser" MCP tool backed by the user's
/// real, logged-in Chrome (a synced copy of just its cookies/local storage —
/// never saved passwords, payment info, history, or extensions), so blocked
/// or login-gated pages actually work. One shared browser server, not one
/// per agent.
private struct BrowserSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage(Preferences.browserAutomationEnabledKey) private var enabled = false
    @AppStorage(Preferences.browserAutomationHeadlessKey) private var headless = false
    @AppStorage(Preferences.browserUsesRealChromeKey) private var realChrome = true
    @State private var refreshedAt: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: $enabled) {
                Text("Browser tool for agents")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)
            .onChange(of: enabled) { _, _ in appState.restartBrowserServer() }

            Text("Gives every Claude/Codex session a \"browser\" tool backed by your real, logged-in Chrome — for pages that block bots, or need a login/paywall you're already signed into. Agents are instructed to treat it as read-only.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $realChrome) {
                Text("Use my normal Chrome")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)
            .disabled(!enabled)
            .onChange(of: realChrome) { _, _ in appState.restartBrowserServer() }

            Text("On: agents open their own tabs in your everyday Chrome using the playwright-cli command — no separate window and no browser tool loaded into every session. Requires the Playwright Extension installed in that Chrome and its token saved as the secret PLAYWRIGHT_MCP_EXTENSION_TOKEN. Off: the old separate automation Chrome. Applies to sessions started after the change.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            Toggle(isOn: $headless) {
                Text("Run invisibly (headless)")
                    .font(Theme.mono).foregroundStyle(Theme.textPrimary)
            }
            .toggleStyle(.switch)
            .disabled(!enabled || realChrome)
            .onChange(of: headless) { _, _ in appState.restartBrowserServer() }

            Text("Off by default — a visible Chrome window is a deliberate trust signal, since this browser carries your real cookies. Only cookies and local/session storage are synced, never saved passwords, payment info, history, or extensions.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Button("Refresh Chrome Session") {
                    appState.refreshChromeProfile()
                    refreshedAt = Date()
                }
                .buttonStyle(GhostButtonStyle())
                .disabled(!enabled)
                if let refreshedAt {
                    Text("synced \(Self.timeFormatter.string(from: refreshedAt))")
                        .font(Theme.monoTiny)
                        .foregroundStyle(Theme.textDim)
                }
            }

            Text("Cookies rotate and expire. Refresh after logging into something new in your real Chrome so agents pick it up without restarting Nexus.")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .fixedSize(horizontal: false, vertical: true)

            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm:ss a"
        return f
    }()
}

/// Terminal behavior knobs. Today: trackpad scroll sensitivity, read live by
/// the terminal scroll overlay (`Preferences.scrollPointsPerNotch`).
private struct TerminalSettingsView: View {
    @AppStorage(Preferences.scrollSensitivityKey) private var sensitivity = Preferences.defaultScrollSensitivity

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("How reactive trackpad scrolling feels inside terminal sessions. Lower is calmer; higher scrolls further per swipe. Takes effect immediately.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            fieldLabel("SCROLL SENSITIVITY")
            HStack(spacing: 12) {
                Image(systemName: "tortoise.fill").font(.system(size: 12)).foregroundStyle(Theme.textDim)
                Slider(value: $sensitivity, in: 0...1)
                Image(systemName: "hare.fill").font(.system(size: 12)).foregroundStyle(Theme.textDim)
            }
            HStack {
                Text("calm").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                Spacer()
                Button("Reset") { sensitivity = Preferences.defaultScrollSensitivity }
                    .buttonStyle(GhostButtonStyle())
                Spacer()
                Text("twitchy").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            }

            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
    }
}

/// API keys / secrets — stored in an owner-only file, injected into sessions as
/// environment variables so agents use them by name without seeing the value.
private struct KeysSettingsView: View {
    @EnvironmentObject private var appState: AppState

    @State private var newName = ""
    @State private var newValue = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("API keys are stored in an owner-only file and injected into every session as environment variables. Agents reference them by name (e.g. $OPENAI_API_KEY) — the raw value never enters the chat.")
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            fieldLabel("STORED KEYS")
            keyList

            fieldLabel("ADD KEY")
            addForm

            Spacer()
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background)
    }

    private var keyList: some View {
        Group {
            if appState.secretNames.isEmpty {
                Text("none yet").font(Theme.monoSmall).foregroundStyle(Theme.textDim)
            } else {
                VStack(spacing: 6) {
                    ForEach(appState.secretNames, id: \.self) { name in
                        HStack {
                            Image(systemName: "key.fill").font(.system(size: 10)).foregroundStyle(Theme.accent)
                            Text(name).font(Theme.mono).foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Button { appState.deleteSecret(name) } label: {
                                Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(Theme.danger)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .themedPanel(Theme.panel)
                    }
                }
            }
        }
    }

    private var addForm: some View {
        HStack(spacing: 8) {
            TextField("NAME (e.g. OPENAI_API_KEY)", text: $newName)
                .textFieldStyle(ThemedTextFieldStyle())
                .frame(width: 200)
            SecureField("value", text: $newValue)
                .textFieldStyle(ThemedTextFieldStyle())
            Button("Add") { add() }
                .buttonStyle(GhostButtonStyle())
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty || newValue.isEmpty)
        }
    }

    private func fieldLabel(_ text: String) -> some View {
        Text(text).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
    }

    private func add() {
        appState.addSecret(name: newName, value: newValue)
        newName = ""
        newValue = ""
    }
}
