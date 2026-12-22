import AppKit
import SwiftUI

/// The center area: one session, or two sessions side-by-side (split view).
struct DetailView: View {
    @EnvironmentObject private var appState: AppState
    @State private var splitFraction: CGFloat = 0.5
    @State private var dragStart: CGFloat?

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let primary = appState.selectedSession {
                content(primary)
            } else {
                placeholder
            }
        }
    }

    /// The primary pane stays in a fixed position in the view tree (so its
    /// terminal is never torn down); only the secondary pane is added/removed.
    private func content(_ primary: TerminalSession) -> some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                SessionPane(session: primary, isSecondary: false)
                    .frame(width: appState.secondarySession != nil ? max(240, geo.size.width * splitFraction) : geo.size.width)
                if let secondary = appState.secondarySession {
                    divider(totalWidth: geo.size.width)
                    SessionPane(session: secondary, isSecondary: true)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// A real-width draggable gutter (occupies layout space between the panes, so
    /// its whole width is draggable — a thin overlay's edges get stolen by the
    /// terminal panes' event overlays, leaving almost nothing to grab).
    private func divider(totalWidth: CGFloat) -> some View {
        ZStack {
            Theme.panel
            Rectangle().fill(Theme.stroke).frame(width: 1)
        }
        .frame(width: 6)
        .contentShape(Rectangle())
        .onHover { $0 ? NSCursor.resizeLeftRight.push() : NSCursor.pop() }
        .gesture(
            DragGesture()
                .onChanged { value in
                    if dragStart == nil { dragStart = splitFraction }
                    let base = dragStart ?? splitFraction
                    splitFraction = min(0.8, max(0.2, base + value.translation.width / totalWidth))
                }
                .onEnded { _ in dragStart = nil }
        )
    }

    private var placeholder: some View {
        VStack(spacing: 12) {
            Image(systemName: "terminal").font(.system(size: 46)).foregroundStyle(Theme.textDim)
            Text("select a session").font(Theme.mono).foregroundStyle(Theme.textSecondary)
        }
    }
}

/// One pane: HUD status bar + terminal.
private struct SessionPane: View {
    @EnvironmentObject private var appState: AppState
    let session: TerminalSession
    let isSecondary: Bool

    var body: some View {
        VStack(spacing: 0) {
            SessionStatusBar(
                session: session,
                activePanel: isSecondary ? nil : appState.activePanel,
                setPanel: isSecondary ? nil : { panel in
                    appState.activePanel = appState.activePanel == panel ? nil : panel
                },
                projectPanelsEnabled: appState.selectedProject != nil,
                closeIcon: isSecondary ? "rectangle.righthalf.inset.filled" : "xmark",
                closeTint: isSecondary ? Theme.textSecondary : Theme.danger,
                closeHelp: isSecondary ? "Close split" : "Delete session",
                onClose: {
                    if isSecondary { appState.closeSplit() }
                    else { appState.activeModal = .deleteSession(session) }
                }
            )
            Rectangle().fill(Theme.stroke).frame(height: 1)
            TerminalHostView(terminal: session.terminalView)
                .id(session.id)
        }
    }
}

/// HUD bar above a terminal: identity, status, panel switcher, close. The
/// panel buttons drive the single shared `SidePanel` slot in `AppState` —
/// clicking the active one closes it, clicking another swaps it in.
private struct SessionStatusBar: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var session: TerminalSession
    /// nil for the secondary split pane — it has no panel controls.
    let activePanel: SidePanel?
    let setPanel: ((SidePanel) -> Void)?
    let projectPanelsEnabled: Bool
    let closeIcon: String
    let closeTint: Color
    let closeHelp: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(session.isRunning ? Theme.running : Theme.idle)
                .frame(width: 7, height: 7)
                .shadow(color: session.isRunning ? Theme.running.opacity(0.8) : .clear, radius: 4)

            Image(systemName: session.agent.iconSystemName)
                .font(.system(size: 10))
                .foregroundStyle(Theme.accent(for: session.agent))

            Text(session.title)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)

            Text(statusLabel)
                .font(Theme.monoTiny)
                .foregroundStyle(session.isRunning ? Theme.running : Theme.textDim)

            if session.needsApproval { badge("waiting for approval", icon: "hand.raised.fill") }
            if let limit = session.usageLimit { badge(limit.badgeText, icon: "hourglass") }

            Spacer()

            Text(session.workingDirectory.path)
                .font(Theme.monoTiny)
                .foregroundStyle(Theme.textDim)
                .lineLimit(1)
                .truncationMode(.head)

            if let setPanel {
                panelButton(.files, icon: "folder", help: "Project files", enabled: projectPanelsEnabled, setPanel: setPanel)
                panelButton(.terminals, icon: "terminal", help: "Terminals", enabled: projectPanelsEnabled, setPanel: setPanel)
            }
            if session.agent.isAgent {
                if session.isRunning {
                    iconButton("moon.fill", active: false, tint: Theme.idle, action: { appState.sleepSession(session) })
                        .help("Sleep this agent — frees its memory; resumes (conversation kept) when you click or message it")
                    iconButton("arrow.clockwise", active: false, tint: Theme.accent, action: { session.relaunch() })
                        .help("Restart this agent — resumes the same conversation, applies MCP/secret changes")
                } else if session.status == .dormant {
                    iconButton("power", active: false, tint: Theme.running, action: { session.start() })
                        .help("Wake this agent")
                }
            }
            iconButton(closeIcon, active: false, tint: closeTint, action: onClose).help(closeHelp)
        }
        .padding(.horizontal, 14)
        .padding(.top, 26)
        .padding(.bottom, 9)
        .background(Theme.panel)
    }

    private func badge(_ text: String, icon: String) -> some View {
        Label(text, systemImage: icon)
            .font(Theme.monoTiny)
            .foregroundStyle(Theme.warn)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Theme.warn.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
    }

    private func panelButton(
        _ panel: SidePanel, icon: String, help: String, enabled: Bool, setPanel: @escaping (SidePanel) -> Void
    ) -> some View {
        iconButton(icon, active: activePanel == panel, tint: Theme.accent, action: { setPanel(panel) })
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.4)
            .help(help)
    }

    private func iconButton(_ icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(active ? tint : Theme.textSecondary)
                .padding(5)
                .background(active ? tint.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
    }

    private var statusLabel: String {
        switch session.status {
        case .running: return "● running"
        case .dormant: return "paused"
        case .exited(let code?): return "exited (\(code))"
        case .exited(nil): return "exited"
        }
    }
}
