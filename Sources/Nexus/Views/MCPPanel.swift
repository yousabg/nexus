import SwiftUI

/// Enable/disable optional MCP servers for EXISTING agents (a window off the
/// Nexus menu). Toggling restarts that agent so the change applies — its
/// conversation is preserved. The servers come from `mcp-servers.json`.
struct MCPPanel: View {
    @EnvironmentObject private var appState: AppState
    @State private var servers: [OptionalMCPServer] = []

    private var groups: [(project: Project, agents: [TerminalSession])] {
        appState.projects.compactMap { project in
            let agents = appState.sessions(in: project).filter { $0.agent.isAgent }
            return agents.isEmpty ? nil : (project, agents)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if groups.isEmpty {
                        Text("no agents")
                            .font(Theme.monoSmall).foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .center).padding(.top, 20)
                    } else {
                        ForEach(groups, id: \.project.id) { group in
                            section(group.project, group.agents)
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
        .onAppear { servers = OptionalMCPCatalog.all() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            servers = OptionalMCPCatalog.all()   // the user may have just edited the file
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "puzzlepiece.extension.fill").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("MCP SERVERS")
                .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button("Edit servers…") { NSWorkspace.shared.open(OptionalMCPCatalog.ensureFile()) }
                .buttonStyle(GhostButtonStyle())
                .help("Opens mcp-servers.json, the list of servers you can switch on here")
        }
        .padding(.horizontal, 14).padding(.top, 26).padding(.bottom, 9)
    }

    private func section(_ project: Project, _ agents: [TerminalSession]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 9)).foregroundStyle(Theme.accent.opacity(0.8))
                Text(project.name.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(0.8)
                    .foregroundStyle(Theme.textSecondary).lineLimit(1)
                Spacer(minLength: 0)
            }
            ForEach(agents) { agent in
                AgentMCPRow(session: agent, servers: servers)
            }
        }
    }
}

/// One agent's row: name + a toggle per optional MCP server.
private struct AgentMCPRow: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession
    let servers: [OptionalMCPServer]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(session.isRunning ? Theme.running : Theme.idle).frame(width: 6, height: 6)
                Image(systemName: session.agent.iconSystemName).font(.system(size: 10)).foregroundStyle(Theme.accent(for: session.agent))
                Text(session.title)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary).lineLimit(1)
                Spacer(minLength: 0)
            }
            ForEach(servers) { server in
                HStack(spacing: 8) {
                    Text(server.id).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { session.enabledMCP.contains(server.id) },
                        set: { appState.setSessionMCP(session, id: server.id, enabled: $0) }
                    ))
                    .toggleStyle(ThemedToggleStyle()).labelsHidden()
                }
                .help(server.summary)
            }
            if session.isRunning, !servers.isEmpty {
                Text("toggling restarts this agent to apply (conversation kept)")
                    .font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.background, radius: 6)
    }
}
