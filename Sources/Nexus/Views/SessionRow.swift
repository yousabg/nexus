import SwiftUI

/// One row in the sidebar. Observes its session so status, title, and the
/// usage-limit badge update live.
struct SessionRow: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession

    /// The soonest scheduled task delivered to this agent (or, for legacy
    /// tasks, its old dedicated session), showing when it next recurs.
    private var scheduledTask: ScheduledTask? {
        appState.scheduledTasks
            .filter { $0.targetSessionID == session.id || $0.sessionID == session.id }
            .min { $0.nextFire < $1.nextFire }
    }

    var body: some View {
        HStack(spacing: 9) {
            statusDot

            Image(systemName: session.agent.iconSystemName)
                .font(.system(size: 10))
                .foregroundStyle(Theme.accent(for: session.agent))
                .frame(width: 14)

            Text(session.title)
                .font(.system(size: 13, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(1)

            Spacer(minLength: 4)

            if session.needsApproval {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.needsAttention)
                    .help("Waiting for your approval")
            }

            if session.usageLimit != nil {
                Image(systemName: "hourglass")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.warn)
            }

            if let task = scheduledTask {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 9))
                    .foregroundStyle(Theme.accent)
                    .help("Scheduled \(task.cadence) — next \(Self.scheduleFormatter.string(from: task.nextFire))")
            }

            Text(Self.timeFormatter.string(from: session.createdAt))
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let scheduleFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE h:mm a"
        return formatter
    }()

    private var statusDot: some View {
        Circle()
            .fill(dotColor)
            .frame(width: 7, height: 7)
            .shadow(color: session.isRunning ? dotColor.opacity(0.8) : .clear, radius: 4)
            .help(dotHelp)
    }

    /// Agent sessions (Claude/Codex) get a three-state color: blue = blocked on
    /// you, yellow = actively working, green = running but idle. Plain terminal
    /// sessions and non-running sessions keep the simpler running/dormant/exited
    /// coloring — "working vs. idle" isn't a meaningful distinction for a shell.
    private var dotColor: Color {
        if session.isRunning, session.agent.isAgent {
            if session.needsApproval { return Theme.needsAttention }
            if session.isWorking { return Theme.working }
            return Theme.running
        }
        switch session.status {
        case .running: return Theme.running
        case .dormant: return Theme.idle
        case .exited: return Theme.textDim
        }
    }

    private var dotHelp: String {
        if session.isRunning, session.agent.isAgent {
            if session.needsApproval { return "needs you — waiting on approval" }
            if session.isWorking { return "working" }
            return "idle"
        }
        switch session.status {
        case .running: return "running"
        case .dormant: return "paused"
        case .exited: return "exited"
        }
    }
}
