import SwiftUI

/// Modal for starting a session inside a project: pick the AI and name it.
struct NewSessionSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let project: Project

    @State private var agent: AgentKind = .claude
    @State private var name: String = ""
    @State private var model: String = ""
    @State private var enabledMCP: Set<String> = []
    @State private var optionalServers: [OptionalMCPServer] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("NEW SESSION")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textPrimary)

            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 10))
                Text(project.name).font(Theme.monoSmall)
            }
            .foregroundStyle(Theme.textSecondary)

            field("AI") {
                ThemedSegmented(
                    selection: $agent,
                    options: AgentKind.interactiveCases.map { ($0, $0.displayName, $0.iconSystemName, Theme.accent(for: $0)) }
                )
            }

            field("Name") {
                TextField("\(agent.displayName) session", text: $name)
                    .textFieldStyle(ThemedTextFieldStyle())
            }

            field("Model (optional)") {
                TextField("CLI default", text: $model)
                    .textFieldStyle(ThemedTextFieldStyle())
            }

            // Extra MCP servers are opt-in per session, so ordinary sessions
            // don't each start every server.
            if agent.isAgent, !optionalServers.isEmpty {
                field("MCP servers") {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(optionalServers) { server in
                                VStack(alignment: .leading, spacing: 4) {
                                    Toggle(isOn: Binding(
                                        get: { enabledMCP.contains(server.id) },
                                        set: { if $0 { enabledMCP.insert(server.id) } else { enabledMCP.remove(server.id) } }
                                    )) {
                                        Text(server.id).font(Theme.monoSmall).foregroundStyle(Theme.textPrimary)
                                    }
                                    .toggleStyle(ThemedToggleStyle())
                                    if !server.summary.isEmpty {
                                        Text(server.summary).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 180)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GhostButtonStyle())
                Button("Start") { start() }.buttonStyle(AccentButtonStyle(tint: Theme.accent(for: agent)))
            }
        }
        .padding(22)
        .frame(width: 420)
        .background(Theme.panel)
        .onAppear { optionalServers = OptionalMCPCatalog.all() }
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label.uppercased()).font(Theme.monoTiny).tracking(1).foregroundStyle(Theme.textDim)
            content()
        }
    }

    private func start() {
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.startSession(agent: agent, title: name, in: project,
                              model: cleanModel.isEmpty ? nil : cleanModel,
                              enabledMCP: agent.isAgent ? enabledMCP : [])
        dismiss()
    }
}
