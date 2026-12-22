import SwiftUI

/// Global coordination view (a window): every project that has AI sessions,
/// each with its live roster (who's here, what they're doing), its message
/// log, and a pause control. Grouped by project so cross-project chatter is
/// visible at a glance.
struct CommsPanel: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var comms: CommsRouter

    /// Projects that actually have AI sessions (empty ones aren't coordination).
    private var activeProjects: [Project] {
        appState.projects.filter { !appState.sessions(in: $0).filter { $0.agent.isAgent }.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.stroke)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if activeProjects.isEmpty {
                        Text("no AI sessions running")
                            .font(Theme.monoSmall).foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 20)
                    } else {
                        ForEach(activeProjects) { project in
                            CommsProjectSection(comms: comms, project: project)
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 11))
                .foregroundStyle(Theme.accent)
            Text("COMMS")
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 10)
    }
}

/// One project's coordination block: header (name + pause), roster, messages.
private struct CommsProjectSection: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var comms: CommsRouter
    let project: Project

    private var members: [TerminalSession] { appState.sessions(in: project).filter { $0.agent.isAgent } }
    private var memberIDs: Set<UUID> { Set(members.map(\.id)) }
    private var messages: [CommsMessage] { comms.log(for: memberIDs).reversed() }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            projectHeader
            roster
            messageLog
        }
    }

    private var projectHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder.fill").font(.system(size: 9)).foregroundStyle(Theme.accent.opacity(0.8))
            Text(project.name.uppercased())
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .tracking(0.8)
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)
            Spacer()
            Text("PAUSE")
                .font(Theme.monoTiny)
                .tracking(1)
                .foregroundStyle(comms.isPaused(project.id) ? Theme.warn : Theme.textDim)
            Toggle("", isOn: Binding(
                get: { comms.isPaused(project.id) },
                set: { comms.setPaused(project.id, $0) }
            ))
            .toggleStyle(ThemedToggleStyle())
            .labelsHidden()
            .help(comms.isPaused(project.id) ? "Comms paused — flip to resume" : "Pause comms for this project")
        }
    }

    private var roster: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("ROSTER")
            ForEach(members) { session in
                RosterRow(session: session, status: comms.statuses[session.id])
            }
        }
    }

    private var messageLog: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("MESSAGES")
            if messages.isEmpty {
                Text("no messages yet").font(Theme.monoSmall).foregroundStyle(Theme.textDim)
            }
            ForEach(messages) { message in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(name(message.from)).foregroundStyle(Theme.accentBright)
                        Image(systemName: "arrow.right").font(.system(size: 8)).foregroundStyle(Theme.textDim)
                        Text(name(message.to)).foregroundStyle(Theme.codex)
                        Spacer(minLength: 0)
                        Image(systemName: message.delivered ? "checkmark.circle.fill" : "clock")
                            .font(.system(size: 8))
                            .foregroundStyle(message.delivered ? Theme.running : Theme.textDim)
                    }
                    .font(Theme.monoTiny)
                    Text(message.content)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.panelRaised, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(Theme.monoTiny)
            .tracking(1)
            .foregroundStyle(Theme.textDim)
    }

    private func name(_ id: UUID) -> String {
        members.first { $0.id == id }?.title ?? "?"
    }
}

/// One roster entry: identity + self-reported state/task.
private struct RosterRow: View {
    @ObservedObject var session: TerminalSession
    let status: PeerStatus?

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: session.agent.iconSystemName)
                .font(.system(size: 10))
                .foregroundStyle(Theme.accent(for: session.agent))
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(session.title)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                    Text(stateText)
                        .font(Theme.monoTiny)
                        .foregroundStyle(stateColor)
                }
                if let task = status?.task, !task.isEmpty {
                    Text(task)
                        .font(Theme.monoTiny)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private var stateText: String {
        guard session.isRunning else { return "· offline" }
        return "· \(status?.state.rawValue ?? "—")"
    }

    private var stateColor: Color {
        switch status?.state {
        case .working: return Theme.running
        case .blocked: return Theme.warn
        case .done: return Theme.accent
        default: return Theme.textDim
        }
    }
}
