import SwiftUI

@main
struct NexusApp: App {
    @StateObject private var appState = AppState()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(appState)
                .frame(minWidth: 900, minHeight: 560)
        }
        .windowStyle(.hiddenTitleBar)

        // Singleton dashboard windows (not WindowGroups) — each reused, never
        // duplicated, same as Settings. Opened from the Nexus app menu. Several
        // can be open at once, unlike the old single-slot side panels.
        Window("Metrics", id: "metrics") {
            MetricsPanel(resourceMonitor: appState.resourceMonitor)
                .environmentObject(appState)
                .frame(minWidth: 380, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 460, height: 720)

        Window("Scheduled", id: "scheduled") {
            ScheduledPanel()
                .environmentObject(appState)
                .frame(minWidth: 340, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 460, height: 680)

        Window("Comms", id: "comms") {
            CommsPanel(comms: appState.comms)
                .environmentObject(appState)
                .frame(minWidth: 320, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 420, height: 680)

        Window("Background", id: "background") {
            BackgroundProcessesPanel(resourceMonitor: appState.resourceMonitor)
                .environmentObject(appState)
                .frame(minWidth: 340, minHeight: 400)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 460, height: 680)

        Window("Broadcast", id: "broadcast") {
            BroadcastPanel()
                .environmentObject(appState)
                .frame(minWidth: 320, minHeight: 360)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 420, height: 480)

        Window("MCP Servers", id: "mcp") {
            MCPPanel()
                .environmentObject(appState)
                .frame(minWidth: 320, minHeight: 360)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 440, height: 620)

        Settings {
            SettingsView()
                .environmentObject(appState)
        }
        .commands {
            // Replace the default "New" menu item with "New Session".
            CommandGroup(replacing: .newItem) {
                Button("New Project") { appState.isPresentingNewProject = true }
                    .keyboardShortcut("n", modifiers: .command)
                Button("New Session") { appState.startNewSessionInCurrentProject() }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(appState.projects.isEmpty)
            }
            // The dashboard windows, grouped in the Nexus app menu after Settings.
            CommandGroup(after: .appSettings) {
                Button("Metrics") { openWindow(id: "metrics") }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Scheduled") { openWindow(id: "scheduled") }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Comms") { openWindow(id: "comms") }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Button("Background") { openWindow(id: "background") }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                Button("Broadcast") { openWindow(id: "broadcast") }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Button("MCP Servers") { openWindow(id: "mcp") }
                Divider()
            }
            CommandGroup(after: .textEditing) {
                Button("Prompt Improver") { appState.isShowingImprover = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
            }
        }
    }
}
