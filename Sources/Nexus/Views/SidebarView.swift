import AppKit
import SwiftUI

/// Projects and their sessions — a custom, dense HUD list (no macOS source-list
/// chrome), with a "New Project" action pinned to the top.
struct SidebarView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            header
            newProjectButton
            if appState.projects.isEmpty {
                emptyState
            } else {
                list
            }
        }
        .background(Theme.panel)
        .sheet(isPresented: $appState.isPresentingNewProject) {
            NewProjectSheet().environmentObject(appState)
        }
        .sheet(item: $appState.newSessionProject) { project in
            NewSessionSheet(project: project).environmentObject(appState)
        }
    }

    // MARK: Header (inset below the traffic lights)

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "diamond.fill")
                .font(.system(size: 10))
                .foregroundStyle(Theme.accent)
                .shadow(color: Theme.accent.opacity(0.6), radius: 4)
            Text("NEXUS")
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .tracking(4)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Button { appState.isShowingImprover = true } label: {
                Image(systemName: "wand.and.stars").font(.system(size: 12)).foregroundStyle(Theme.accent)
            }
            .buttonStyle(.plain)
            .help("Prompt Improver (⌘⇧I)")
            Text(String(format: "%02d", appState.projects.count))
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .themedPanel(Theme.background, radius: 3)
        }
        .padding(.horizontal, 16)
        .padding(.top, 30)
        .padding(.bottom, 12)
    }

    private var newProjectButton: some View {
        Button { appState.isPresentingNewProject = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                Text("NEW PROJECT")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .tracking(1)
                Spacer()
            }
            .foregroundStyle(Theme.accentBright)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(RoundedRectangle(cornerRadius: Theme.radius).fill(Theme.accent.opacity(0.10)))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius).strokeBorder(Theme.accent.opacity(0.35), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(appState.projects) { project in
                    ProjectSection(project: project)
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 12)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "folder").font(.system(size: 30)).foregroundStyle(Theme.textDim)
            Text("no projects yet").font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
            Text("↑ create one above").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A project header plus its session rows.
private struct ProjectSection: View {
    @EnvironmentObject private var appState: AppState
    let project: Project

    @State private var isExpanded = true

    private var scheduledCount: Int {
        appState.scheduledTasks.filter { $0.projectID == project.id }.count
    }

    /// Plain terminals live in the Terminals panel now, not the sidebar.
    private var chatSessions: [TerminalSession] {
        appState.sessions(in: project).filter { $0.agent != .terminal }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            if isExpanded {
                ForEach(chatSessions) { session in
                    SidebarSessionRow(session: session)
                }
            }
        }
        .padding(.top, 6)
        .onAppear { isExpanded = !Preferences.collapsedProjectIDs.contains(project.id.uuidString) }
    }

    private func toggleExpanded() {
        isExpanded.toggle()
        var collapsed = Preferences.collapsedProjectIDs
        if isExpanded { collapsed.remove(project.id.uuidString) } else { collapsed.insert(project.id.uuidString) }
        Preferences.collapsedProjectIDs = collapsed
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: toggleExpanded) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Theme.textDim)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .frame(width: 10, alignment: .center)
            }
            .buttonStyle(.plain)
            .animation(.easeInOut(duration: 0.15), value: isExpanded)
            .help(isExpanded ? "Collapse \(project.name)" : "Expand \(project.name)")

            Image(systemName: "folder.fill").font(.system(size: 9)).foregroundStyle(Theme.accent.opacity(0.8))
            Text(project.name.uppercased())
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Text("\(chatSessions.count)")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
            if scheduledCount > 0 {
                HStack(spacing: 2) {
                    Image(systemName: "clock.arrow.circlepath").font(.system(size: 8))
                    Text("\(scheduledCount)").font(Theme.monoTiny)
                }
                .foregroundStyle(Theme.accent)
                .help("\(scheduledCount) scheduled task\(scheduledCount == 1 ? "" : "s") in \(project.name)")
            }
            Spacer(minLength: 0)
            Button { appState.newSessionProject = project } label: {
                Image(systemName: "plus").font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.textDim)
            .help("New session in \(project.name)")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .themedContextMenu([
            ThemedMenuItem(title: "New Session", systemImage: "plus") { appState.newSessionProject = project },
            ThemedMenuItem(title: "Rename", systemImage: "pencil") { appState.activeModal = .renameProject(project) },
            ThemedMenuItem(title: "Reveal in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([project.directoryURL])
            },
            .divider,
            ThemedMenuItem(title: "Delete Project", systemImage: "trash", destructive: true) {
                appState.activeModal = .deleteProject(project)
            },
        ])
    }
}

/// A selectable session row with hover, selection chrome, and a themed menu.
private struct SidebarSessionRow: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession
    @State private var hovering = false

    private var isSelected: Bool { appState.selectedID == session.id }

    var body: some View {
        Button { appState.selectedID = session.id } label: {
            HStack(spacing: 0) {
                Rectangle()
                    .fill(isSelected ? Theme.accent : .clear)
                    .frame(width: 2)
                SessionRow(session: session)
                    .padding(.leading, 8)
            }
            .background(background)
            .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .themedContextMenu(menuItems)
    }

    /// "Start Session" only appears when the process is actually dead — a running
    /// agent must not be killable by a stray context-menu click.
    private var menuItems: [ThemedMenuItem] {
        var items: [ThemedMenuItem] = [
            ThemedMenuItem(title: "Open in Split", systemImage: "rectangle.split.2x1") {
                appState.openInSplit(session)
            },
        ]
        if !session.isRunning {
            items.append(ThemedMenuItem(title: "Start Session", systemImage: "arrow.clockwise") {
                session.restart()
            })
        }
        items += [
            ThemedMenuItem(title: "Rename", systemImage: "pencil") { appState.activeModal = .renameSession(session) },
            .divider,
            ThemedMenuItem(title: "Delete Session", systemImage: "trash", destructive: true) {
                appState.activeModal = .deleteSession(session)
            },
        ]
        return items
    }

    private var background: Color {
        if isSelected { return Theme.accent.opacity(0.12) }
        return hovering ? Theme.panelRaised.opacity(0.7) : .clear
    }
}
