import SwiftUI

/// Sheet to create a session remotely: choose the project, the AI (or a plain
/// terminal), and an optional name. Mirrors the desktop New Session flow.
struct NewSessionSheet: View {
    @EnvironmentObject private var client: NexusClient
    @Environment(\.dismiss) private var dismiss

    @State private var projectID: String = ""
    @State private var agent: String = "claude"
    @State private var name: String = ""
    @State private var model: String = ""
    @State private var enabledMCP: Set<String> = []

    private let agents: [(id: String, label: String)] = [
        ("claude", "Claude"), ("codex", "Codex"), ("terminal", "Terminal"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Project") {
                    if client.projects.isEmpty {
                        Text("No projects yet — create one first.")
                            .font(.system(size: 13, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    } else {
                        Picker("Project", selection: $projectID) {
                            ForEach(client.projects) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                    }
                }
                Section("Type") {
                    Picker("Type", selection: $agent) {
                        ForEach(agents, id: \.id) { Text($0.label).tag($0.id) }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Name (optional)") {
                    TextField("e.g. codex-reviewer", text: $name)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                if agent != "terminal" {
                    Section("Model (optional)") {
                        TextField("CLI default", text: $model)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                    if !client.mcpServers.isEmpty {
                        Section("MCP servers") {
                            ForEach(client.mcpServers, id: \.self) { id in
                                Toggle(id, isOn: Binding(
                                    get: { enabledMCP.contains(id) },
                                    set: { if $0 { enabledMCP.insert(id) } else { enabledMCP.remove(id) } }
                                ))
                            }
                        }
                    }
                }
            }
            .navigationTitle("New Session")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") { create() }
                        .disabled(projectID.isEmpty)
                }
            }
            .onAppear { if projectID.isEmpty { projectID = client.projects.first?.id ?? "" } }
        }
    }

    private func create() {
        guard !projectID.isEmpty else { return }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAgent = agent != "terminal"
        client.createSession(projectID: projectID, agent: agent,
                             title: name.trimmingCharacters(in: .whitespaces),
                             model: isAgent && !cleanModel.isEmpty ? cleanModel : nil,
                             mcp: isAgent ? enabledMCP.sorted() : [])
        dismiss()
    }
}
