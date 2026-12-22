import SwiftUI

/// The connected view: sessions grouped by project; tap to open the terminal.
struct SessionListView: View {
    @EnvironmentObject private var client: NexusClient

    @State private var showingNewSession = false
    @State private var showingUsage = false
    @State private var newProjectName = ""
    @State private var showingNewProject = false
    @State private var renaming: RemoteSession?
    @State private var renameText = ""
    @State private var deleting: RemoteSession?
    @State private var path: [RemoteSession] = []

    /// Groups built from the authoritative project list so that empty projects
    /// still appear (a session-derived list would hide a just-created project).
    private var groups: [(project: RemoteProject, sessions: [RemoteSession])] {
        client.projects.map { project in
            (project, client.sessions.filter { $0.projectID == project.id })
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(groups, id: \.project.id) { group in
                    Section {
                        if group.sessions.isEmpty {
                            Text("No sessions yet — use + to add one")
                                .font(.system(size: 13, design: .monospaced))
                                .foregroundStyle(Theme.textDim)
                                .listRowBackground(Theme.panel)
                        }
                        ForEach(group.sessions) { session in
                            NavigationLink(value: session) { row(session) }
                            .listRowBackground(Theme.panel)
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) { deleting = session } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                                Button {
                                    renameText = session.title
                                    renaming = session
                                } label: {
                                    Label("Rename", systemImage: "pencil")
                                }
                                .tint(Theme.accent)
                            }
                        }
                    } header: {
                        Text(group.project.name.uppercased())
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background)
            .refreshable { client.requestList() }
            .navigationDestination(for: RemoteSession.self) { session in
                destination(for: session)
                    .navigationTitle(session.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
            .onChange(of: client.sessions) { _, _ in autoOpenIfRequested() }
            .onAppear { autoOpenIfRequested() }
            .navigationTitle("NEXUS")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Disconnect") { client.disconnect() }
                        .font(.system(size: 13, design: .monospaced))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingUsage = true } label: {
                        Image(systemName: "gauge.with.needle")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { showingNewSession = true } label: { Label("New Session", systemImage: "plus.rectangle") }
                            .disabled(client.projects.isEmpty)
                        Button { newProjectName = ""; showingNewProject = true } label: { Label("New Project", systemImage: "folder.badge.plus") }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingUsage) {
                NavigationStack {
                    UsageScreen(client: client)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Done") { showingUsage = false }
                            }
                        }
                }
            }
            .sheet(isPresented: $showingNewSession) {
                NewSessionSheet().environmentObject(client)
            }
            .alert("New Project", isPresented: $showingNewProject) {
                TextField("project-name", text: $newProjectName)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    let n = newProjectName.trimmingCharacters(in: .whitespaces)
                    if !n.isEmpty { client.createProject(name: n) }
                }
            } message: {
                Text("Creates a folder in ~/Documents/NexusWorkspace and adds it as a project.")
            }
            .alert("Rename Session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("name", text: $renameText)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    if let s = renaming {
                        let t = renameText.trimmingCharacters(in: .whitespaces)
                        if !t.isEmpty { client.renameSession(s.id, to: t) }
                    }
                    renaming = nil
                }
            }
            .alert("Delete Session?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Cancel", role: .cancel) { deleting = nil }
                Button("Delete", role: .destructive) {
                    if let s = deleting { client.deleteSession(s.id) }
                    deleting = nil
                }
            } message: {
                Text(deleting.map { "“\($0.title)” will be terminated and removed." } ?? "")
            }
        }
    }

    /// Debug hook (used only for Simulator testing): if `debugOpenTitle` is set in
    /// UserDefaults, auto-navigate into that session once it's available.
    private func autoOpenIfRequested() {
        guard path.isEmpty,
              let title = UserDefaults.standard.string(forKey: "debugOpenTitle"), !title.isEmpty,
              let session = client.sessions.first(where: { $0.title == title }) else { return }
        path = [session]
    }

    /// Agents (Claude/Codex) get the native chat UI; plain terminals keep the
    /// real terminal.
    @ViewBuilder
    private func destination(for session: RemoteSession) -> some View {
        if session.agent == "terminal" {
            TerminalScreen(session: session).environmentObject(client)
        } else {
            ChatScreen(session: session).environmentObject(client)
        }
    }

    private func row(_ session: RemoteSession) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 10) {
                Circle().fill(session.running ? Theme.running : Theme.idle).frame(width: 8, height: 8)
                Image(systemName: session.iconName).font(.system(size: 12)).foregroundStyle(Theme.tint(for: session.agent))
                Text(session.title).font(.system(size: 15, weight: .medium, design: .monospaced)).foregroundStyle(Theme.textPrimary)
                Spacer()
                if session.needsApproval {
                    Label("approve", systemImage: "hand.raised.fill")
                        .labelStyle(.iconOnly)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.warn)
                }
            }
            // Being told an agent is capped — and when it frees up — matters most
            // when you're away from the Mac, which is exactly when you're on here.
            if session.isLimited {
                Label(session.limit, systemImage: "hourglass")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.warn)
                    .padding(.leading, 18)
            }
        }
        .padding(.vertical, 4)
    }
}
