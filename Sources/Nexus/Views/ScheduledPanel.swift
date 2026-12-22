import SwiftUI

/// Every scheduled task across every project — what's automated right now,
/// at a glance, without picking a project first. Shows tasks even before
/// their first fire (before they have a dedicated session at all), which
/// project-scoped views miss entirely.
struct ScheduledPanel: View {
    @EnvironmentObject private var appState: AppState

    private struct ProjectGroup: Identifiable {
        let id: UUID
        let name: String
        let tasks: [ScheduledTask]   // sorted soonest-first
        var soonest: Date { tasks.first?.nextFire ?? .distantFuture }
    }

    private var totalCount: Int { appState.scheduledTasks.count }

    /// Tasks grouped by project. Within a project, soonest next-fire on top;
    /// projects themselves ordered by whichever has the soonest upcoming task.
    private var groups: [ProjectGroup] {
        let byProject = Dictionary(grouping: appState.scheduledTasks, by: { $0.projectID })
        return byProject.map { projectID, tasks in
            ProjectGroup(
                id: projectID,
                name: appState.projects.first { $0.id == projectID }?.name ?? "?",
                tasks: tasks.sorted { $0.nextFire < $1.nextFire }
            )
        }
        .sorted { $0.soonest < $1.soonest }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if totalCount == 0 {
                        Text("no scheduled tasks")
                            .font(Theme.monoSmall).foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 20)
                    } else {
                        ForEach(groups) { group in
                            projectSection(group)
                        }
                    }
                    alertsSection
                    historySection
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
    }

    /// Agent-defined alerts across all projects: what Nexus is watching, who it
    /// pings, and the last result of each check.
    @ViewBuilder private var alertsSection: some View {
        if !appState.alerts.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "bell.badge").font(.system(size: 9)).foregroundStyle(Theme.textSecondary)
                    Text("ALERTS")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(0.8).foregroundStyle(Theme.textSecondary)
                    Text("\(appState.alerts.count)").font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
                ForEach(appState.alerts) { alert in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(alert.lastTriggered == true ? Theme.warn : Theme.running)
                                .frame(width: 6, height: 6)
                            Text(alert.name)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.textPrimary).lineLimit(1)
                            Text(appState.projects.first { $0.id == alert.projectID }?.name ?? "?")
                                .font(Theme.monoTiny).foregroundStyle(Theme.textDim).lineLimit(1)
                            Spacer(minLength: 4)
                            Text(alert.cadence).font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                        }
                        Text("→ \(appState.alertRecipientLabel(alert)) · fired \(alert.fireCount)×"
                             + (alert.lastTriggered == true ? " · condition true now" : ""))
                            .font(Theme.monoTiny).foregroundStyle(Theme.textSecondary).lineLimit(1)
                        Text(alert.check)
                            .font(Theme.monoTiny).foregroundStyle(Theme.textDim).lineLimit(2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .themedPanel(Theme.background)
                }
            }
        }
    }

    /// Recent run history across all tasks — did each fire run, succeed, or get
    /// held back by a usage limit / missing network, with a tail of what it did.
    @ViewBuilder private var historySection: some View {
        if !appState.scheduledHistory.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "clock.badge.checkmark").font(.system(size: 9)).foregroundStyle(Theme.textSecondary)
                    Text("RUN HISTORY")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .tracking(0.8).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: 0)
                }
                .padding(.top, 6)
                ForEach(appState.scheduledHistory.prefix(40)) { record in
                    ScheduledRunHistoryRow(
                        record: record,
                        projectName: appState.projects.first { $0.id == record.projectID }?.name
                    )
                }
            }
        }
    }

    private func projectSection(_ group: ProjectGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill").font(.system(size: 9)).foregroundStyle(Theme.accent.opacity(0.8))
                Text(group.name.uppercased())
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .tracking(0.8)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
                Text("\(group.tasks.count)")
                    .font(Theme.monoTiny)
                    .foregroundStyle(Theme.textDim)
                Spacer(minLength: 0)
            }
            ForEach(group.tasks) { task in
                ScheduledTaskCard(task: task)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("SCHEDULED")
                .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Text("\(totalCount)")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .themedPanel(Theme.background, radius: 3)
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 9)
    }
}

/// One scheduled task: name, agent, cadence, next run (with live countdown),
/// and the instruction it runs. Project is shown by the enclosing section.
private struct ScheduledTaskCard: View {
    @EnvironmentObject private var appState: AppState
    let task: ScheduledTask

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: task.agent.iconSystemName)
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.accent(for: task.agent))
                Text(task.name)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(task.cadence)
                    .font(Theme.monoTiny)
                    .foregroundStyle(Theme.textDim)
            }
            HStack(spacing: 5) {
                if task.nextFire > Date() {
                    // Live-updating countdown — no timer/state needed, SwiftUI
                    // ticks this itself.
                    Text(timerInterval: Date()...task.nextFire, countsDown: true)
                        .font(Theme.monoTiny)
                        .foregroundStyle(Theme.accent)
                } else {
                    Text("due now")
                        .font(Theme.monoTiny)
                        .foregroundStyle(Theme.warn)
                }
                Text("· \(Self.fmt.string(from: task.nextFire))")
                    .font(Theme.monoTiny)
                    .foregroundStyle(Theme.textDim)
            }
            // Who gets messaged when it fires (or that it's a legacy headless run).
            Text("→ \(appState.scheduleRecipientLabel(task))")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
            Text(task.prompt)
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.background)
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEE MMM d, h:mm a"
        return f
    }()
}

/// One past run: a status-colored dot, which task/project, when it fired and how
/// long it took, and a tail of what it produced (or why it was held back).
private struct ScheduledRunHistoryRow: View {
    let record: ScheduledRunRecord
    let projectName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(statusColor).frame(width: 6, height: 6)
                Text(record.taskName)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                if let projectName {
                    Text(projectName)
                        .font(Theme.monoTiny).foregroundStyle(Theme.textDim).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(record.status.label)
                    .font(Theme.monoTiny)
                    .foregroundStyle(statusColor)
            }
            HStack(spacing: 5) {
                Text(Self.fmt.string(from: record.firedAt))
                    .font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                if ranFor > 0 {
                    Text("· \(durationLabel)")
                        .font(Theme.monoTiny).foregroundStyle(Theme.textDim)
                }
            }
            if let detail = record.detail, !detail.isEmpty {
                Text(detail)
                    .font(Theme.monoTiny)
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.background, radius: 6)
    }

    private var statusColor: Color {
        switch record.status {
        case .completed: return Theme.running
        case .failed: return Theme.danger
        case .usageLimited: return Theme.warn
        case .networkDeferred: return Theme.accent
        case .queued: return Theme.textDim
        }
    }

    private var ranFor: TimeInterval { record.finishedAt.timeIntervalSince(record.firedAt) }
    private var durationLabel: String {
        let s = Int(ranFor.rounded())
        if s < 60 { return "\(s)s" }
        let m = s / 60
        return m < 60 ? "\(m)m \(s % 60)s" : "\(m / 60)h \(m % 60)m"
    }

    private static let fmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM d, h:mm a"
        return f
    }()
}
