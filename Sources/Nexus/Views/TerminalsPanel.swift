import SwiftUI

/// Plain terminal sessions for one project, as tabs in a single panel instead
/// of separate sidebar rows. Switching tabs re-parents which session's
/// `LocalProcessTerminalView` is hosted (`TerminalHostView`) — the same
/// mechanism that already lets switching sidebar sessions never tear down a
/// running process, so every tab keeps running whether it's visible or not.
struct TerminalsPanel: View {
    @EnvironmentObject private var appState: AppState
    let project: Project

    @State private var activeID: TerminalSession.ID?

    private var terminals: [TerminalSession] {
        appState.sessions(in: project).filter { $0.agent == .terminal }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            tabStrip
            Rectangle().fill(Theme.stroke).frame(height: 1)
            content
        }
        .background(Theme.panel)
        .onAppear { syncActiveID() }
        .onChange(of: terminals.map(\.id)) { _, _ in syncActiveID() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("TERMINALS · \(project.name)")
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer()
            Button { appState.activePanel = nil } label: {
                Image(systemName: "xmark").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain).help("Close")
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 10)
    }

    // MARK: Tabs

    private var tabStrip: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(terminals) { session in
                        tab(session)
                    }
                }
            }
            Button { newTerminal() } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textDim)
            .help("New terminal in \(project.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func tab(_ session: TerminalSession) -> some View {
        let isActive = activeID == session.id
        return HStack(spacing: 5) {
            Circle()
                .fill(session.isRunning ? Theme.running : Theme.idle)
                .frame(width: 6, height: 6)
            Text(session.title)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: Theme.radius)
                .fill(isActive ? Theme.accent.opacity(0.15) : Theme.panelRaised)
        )
        .contentShape(Rectangle())
        .onTapGesture { activate(session) }
        .themedContextMenu([
            ThemedMenuItem(title: "Rename", systemImage: "pencil") { appState.activeModal = .renameSession(session) },
            .divider,
            ThemedMenuItem(title: "Delete Terminal", systemImage: "trash", destructive: true) {
                appState.activeModal = .deleteSession(session)
            },
        ])
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let activeID, let session = terminals.first(where: { $0.id == activeID }) {
            TerminalHostView(terminal: session.terminalView)
                .id(session.id)
        } else {
            emptyState
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "terminal").font(.system(size: 30)).foregroundStyle(Theme.textDim)
            Text("no terminals yet").font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
            Text("↑ + to start one").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Actions

    private func activate(_ session: TerminalSession) {
        activeID = session.id
        if session.status == .dormant { session.start() }
        session.markActive()
    }

    private func newTerminal() {
        let n = terminals.count + 1
        let session = appState.startSession(agent: .terminal, title: "Terminal \(n)", in: project, select: false)
        activeID = session.id
    }

    /// Keeps `activeID` pointing at a real terminal in this project — picks
    /// the first one when nothing's selected yet, or when the previously
    /// active one was deleted.
    private func syncActiveID() {
        if let activeID, terminals.contains(where: { $0.id == activeID }) { return }
        activeID = terminals.first?.id
    }
}
