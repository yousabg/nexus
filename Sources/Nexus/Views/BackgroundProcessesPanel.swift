import SwiftUI

/// Every long-running background process any agent has started (dev
/// servers, watchers, ...), across all projects — the direct answer to "what
/// is running that I don't know about," with a way to stop it right here
/// instead of hunting through a terminal. Backed by `ResourceMonitor`'s
/// process-tree sampling (same 30s tick that drives the Metrics resource
/// card), filtered to processes alive long enough to not just be an
/// in-flight tool call.
struct BackgroundProcessesPanel: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var resourceMonitor: ResourceMonitor

    private var processes: [ResourceMonitor.BackgroundProcess] {
        resourceMonitor.current.backgroundProcesses.sorted { $0.aliveSeconds > $1.aliveSeconds }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Rectangle().fill(Theme.stroke).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if processes.isEmpty {
                        Text("nothing running in the background")
                            .font(Theme.monoSmall).foregroundStyle(Theme.textDim)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.top, 20)
                    } else {
                        ForEach(processes) { proc in
                            ProcessCard(
                                proc: proc, sessionTitle: sessionTitle(proc), projectName: projectName(proc),
                                onStop: { resourceMonitor.stop(pid: proc.pid) }
                            )
                        }
                    }
                }
                .padding(14)
            }
        }
        .background(Theme.panel)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "server.rack").font(.system(size: 11)).foregroundStyle(Theme.accent)
            Text("BACKGROUND")
                .font(.system(size: 11, weight: .bold, design: .monospaced)).tracking(2)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Text("\(processes.count)")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .themedPanel(Theme.background, radius: 3)
            Button { resourceMonitor.refreshNow() } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 10)).foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain).help("Refresh")
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 9)
    }

    private func sessionTitle(_ proc: ResourceMonitor.BackgroundProcess) -> String {
        appState.session(proc.sessionID)?.title ?? "?"
    }

    private func projectName(_ proc: ResourceMonitor.BackgroundProcess) -> String {
        appState.projects.first { $0.id == proc.projectID }?.name ?? "?"
    }
}

/// One background process: command, which session/project started it,
/// uptime, CPU, and a Stop button.
private struct ProcessCard: View {
    let proc: ResourceMonitor.BackgroundProcess
    let sessionTitle: String
    let projectName: String
    let onStop: () -> Void

    @State private var stopping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(Theme.running).frame(width: 6, height: 6)
                Text(displayCommand)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Button {
                    stopping = true
                    onStop()
                } label: {
                    if stopping {
                        ProgressView().controlSize(.small).frame(width: 30)
                    } else {
                        Text("STOP").font(.system(size: 10, weight: .bold, design: .monospaced))
                    }
                }
                .buttonStyle(GhostButtonStyle(destructive: true))
                .disabled(stopping)
            }
            HStack(spacing: 6) {
                Text(sessionTitle).foregroundStyle(Theme.textSecondary)
                Text("·").foregroundStyle(Theme.textDim)
                Text(projectName.uppercased()).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                Text("up \(uptime)").foregroundStyle(Theme.textDim)
                Text(String(format: "%.0f%% CPU", proc.cpu)).foregroundStyle(Theme.textDim)
            }
            .font(Theme.monoTiny)
            .lineLimit(1)
            Text("pid \(proc.pid)")
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .themedPanel(Theme.background)
    }

    /// The full command is often a long path — show just the invoked
    /// program name plus its first couple args, not the whole line.
    private var displayCommand: String {
        let parts = proc.command.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard let first = parts.first else { return proc.command }
        let name = (String(first) as NSString).lastPathComponent
        let rest = parts.dropFirst().joined(separator: " ")
        return rest.isEmpty ? name : "\(name) \(rest)"
    }

    private var uptime: String {
        let s = proc.aliveSeconds
        if s < 60 { return "\(s)s" }
        let m = s / 60
        if m < 60 { return "\(m)m" }
        let h = m / 60
        if h < 24 { return "\(h)h \(m % 60)m" }
        let d = h / 24
        return "\(d)d \(h % 24)h"
    }
}
