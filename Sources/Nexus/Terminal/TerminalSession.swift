import AppKit
import SwiftTerm
import SwiftUI

/// Lifecycle state of a session's process.
enum SessionStatus: Equatable {
    case dormant          // restored from disk, process not started yet
    case running
    case exited(Int32?)
}

/// One AI session (Claude or Codex) and the terminal view that renders it.
///
/// The `LocalProcessTerminalView` is created once and kept for the whole app
/// lifetime — even while dormant — so switching between sessions never tears
/// down a running process. Persistable changes (title, captured resume id,
/// activity) call `onPersistNeeded` so `AppState` can re-save.
@MainActor
final class TerminalSession: NSObject, ObservableObject, Identifiable {
    let id: UUID
    let agent: AgentKind
    let projectID: UUID
    let workingDirectory: URL
    let createdAt: Date

    @Published var title: String
    @Published private(set) var status: SessionStatus
    @Published private(set) var lastActiveAt: Date
    @Published private(set) var usageLimit: UsageLimitInfo?

    /// Backend session id used to reattach. For Claude this equals `id` (pinned
    /// at launch); for Codex it's captured from the app-server response.
    private(set) var resumeID: UUID?

    let terminalView: StreamingTerminalView

    var onPersistNeeded: (() -> Void)?

    /// Thread-safe capture/forwarding of raw process output for the remote server.
    let outputTap = OutputTap()
    var recentOutput: Data { outputTap.recent }

    private let executablePath: String
    /// CLI `--model` override; nil = that CLI's default.
    /// Mutable so an agent (or the user) can switch a session's model; applied by
    /// relaunching, which reads this at launch and resumes the same conversation.
    @Published private(set) var model: String?

    func setModel(_ newModel: String?) { model = newModel }
    /// Optional MCP servers this session launches with (ids from
    /// `OptionalMCPCatalog`). Changing it needs a relaunch, which resumes the
    /// same conversation with the new set.
    @Published private(set) var enabledMCP: Set<String>

    func setMCP(_ id: String, enabled: Bool) {
        if enabled { enabledMCP.insert(id) } else { enabledMCP.remove(id) }
    }
    private var monitorTimer: Timer?

    // Resume-miss recovery: if a resumed process dies almost immediately, the
    // backend had no such conversation (e.g. a session that was never messaged
    // before a restart). We relaunch it fresh, once.
    private var resumeStartedAt: Date?
    private var didFallBackToFresh = false
    /// Set when we're intentionally sleeping an idle session to free memory —
    /// so `processTerminated` marks it `.dormant` (resumable) rather than
    /// `.exited` (crashed).
    private var goingDormant = false
    /// Set by `terminate()` (quit / delete) so that exit is not mistaken for an
    /// outside kill and auto-restarted.
    private var intentionalStop = false
    /// When the last automatic restart after an outside kill happened — at most
    /// one per minute, so something that keeps killing a session can't spin it.
    private var lastKillRestart: Date?
    /// Set when terminating specifically to relaunch with a changed config.
    private var relaunching = false
    private var didAcceptTrust = false
    private var didRestartAfterUpdate = false
    /// Guards against a limit banner still on screen re-triggering an auto-resume loop.
    private var autoResumeCooldownUntil: Date?

    // Idle detection: the session is "idle" when its terminal output has been
    // unchanged for `idleThreshold`. Used to deliver peer messages at rest
    // rather than mid-task. `onBecameIdle` fires on each busy→idle transition.
    @Published private(set) var isIdle = false
    @Published private var codexWorkingState: Bool?
    var onBecameIdle: (() -> Void)?

    /// True while the agent is blocked on a permission/approval prompt.
    @Published private(set) var needsApproval = false
    var onApprovalChanged: (() -> Void)?
    /// When the current approval prompt was raised, so `approval.resolved` can
    /// report how long it actually sat waiting on the user.
    private var approvalRaisedAt: Date?
    private var lastOutputHash = 0
    private var lastOutputChangeAt = Date()
    private let idleThreshold: TimeInterval = 4

    var isRunning: Bool { status == .running }

    /// The real OS PID of the running process, for resource sampling
    /// (`ResourceMonitor`). `LocalProcess.shellPid` defaults to 0 before a
    /// process has been launched, so this only returns a value while running.
    var pid: pid_t? { isRunning ? terminalView.process.shellPid : nil }

    /// Whether the agent is actively generating — the "working" state for the
    /// sidebar dot and the phone's typing indicator. Claude renders an
    /// "esc to interrupt" footer only while generating, a far more precise
    /// signal than idle-timing (immediate on/off). Codex rollouts expose explicit
    /// task lifecycle events, with idle-timing only as a startup fallback.
    var isWorking: Bool {
        guard isRunning, !needsApproval, agent.isAgent else { return false }
        if agent == .codex { return codexWorkingState ?? !isIdle }
        return currentScreen().range(of: "esc to interrupt", options: .caseInsensitive) != nil
    }

    // MARK: Init

    init(
        id: UUID,
        agent: AgentKind,
        projectID: UUID,
        workingDirectory: URL,
        title: String,
        createdAt: Date,
        lastActiveAt: Date,
        resumeID: UUID?,
        status: SessionStatus,
        model: String? = nil,
        enabledMCP: Set<String> = []
    ) {
        self.id = id
        self.agent = agent
        self.projectID = projectID
        self.workingDirectory = workingDirectory
        self.title = title
        self.createdAt = createdAt
        self.lastActiveAt = lastActiveAt
        self.resumeID = resumeID
        self.status = status
        self.model = model
        self.enabledMCP = enabledMCP
        self.executablePath = ExecutableLocator.resolve(agent.executableName)
        self.terminalView = StreamingTerminalView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 500)
        )
        super.init()
        terminalView.processDelegate = self
        terminalView.onProcessData = { [tap = outputTap] slice in tap.append(slice) }
        applyAppearance()
    }

    /// Feeds bytes from a remote client into the process stdin.
    func sendInput(_ data: Data) {
        terminalView.send(data: [UInt8](data)[...])
    }

    /// Runs a command in this session (types it and submits) — used when an agent
    /// drives a plain terminal so the user can watch it execute.
    func runCommand(_ command: String) {
        inject(command)
    }

    /// Current on-screen text (for an agent to read a terminal's output).
    func currentScreen() -> String { visibleTerminalText() }

    /// Whether the child app has enabled application cursor keys (DECCKM). TUIs
    /// like Claude Code do, which means arrows must be sent as SS3 (ESC O A/B)
    /// rather than CSI (ESC [ A/B) for menu navigation to register.
    var applicationCursorMode: Bool { terminalView.getTerminal().applicationCursor }

    /// A brand-new session that has never launched.
    convenience init(agent: AgentKind, projectID: UUID, workingDirectory: URL, title: String, model: String? = nil, enabledMCP: Set<String> = []) {
        let now = Date()
        self.init(
            id: UUID(),
            agent: agent,
            projectID: projectID,
            workingDirectory: workingDirectory,
            title: title,
            createdAt: now,
            lastActiveAt: now,
            resumeID: nil,
            status: .dormant,
            model: model,
            enabledMCP: enabledMCP
        )
    }

    /// Restores a session from its persisted record.
    convenience init(persisted: PersistedSession, projectID: UUID) {
        self.init(
            id: persisted.id,
            agent: persisted.agent,
            projectID: projectID,
            workingDirectory: URL(fileURLWithPath: persisted.directory),
            title: persisted.title,
            createdAt: persisted.createdAt,
            lastActiveAt: persisted.lastActiveAt,
            resumeID: persisted.resumeID,
            status: .dormant,
            model: persisted.model,
            enabledMCP: Set(persisted.enabledMCP ?? [])
        )
    }

    func toPersisted() -> PersistedSession {
        PersistedSession(
            id: id,
            agent: agent,
            projectID: projectID,
            directory: workingDirectory.path,
            title: title,
            resumeID: resumeID,
            createdAt: createdAt,
            lastActiveAt: lastActiveAt,
            model: model,
            enabledMCP: enabledMCP.isEmpty ? nil : enabledMCP.sorted()
        )
    }

    // MARK: Lifecycle

    /// Relaunches a session whose process has exited (crash, self-update, manual
    /// kill). Without this a dead session is unrecoverable — selecting it in the
    /// sidebar won't bring the process back.
    func restart() {
        guard status != .running else { return }
        didFallBackToFresh = false
        didRestartAfterUpdate = false
        status = .dormant
        start()
    }

    /// Reconciles a session whose process died WITHOUT `processTerminated`
    /// firing — e.g. the OS jetsam-killed it under memory pressure and the exit
    /// event was missed, leaving the session wedged as `.running` (unwakeable,
    /// terminal frozen on claude's "Resume this session with…" screen). Drops it
    /// to `.dormant` so selecting/messaging it resumes cleanly.
    func markProcessDead() {
        guard status == .running else { return }
        status = .dormant
        isIdle = false
        if needsApproval { needsApproval = false; onApprovalChanged?() }
        monitorTimer?.invalidate(); monitorTimer = nil
        goingDormant = false
        onPersistNeeded?()
        if relaunching { relaunching = false; startAfterExit() }
    }

    /// Relaunches to apply a launch-config change (e.g. toggling an MCP server).
    /// A RUNNING session must be terminated first and restarted only once its
    /// process actually dies — `restart()` alone no-ops on a running session, so
    /// the new config never took effect. Resumes the same conversation.
    func relaunch() {
        guard isRunning else { restart(); return }
        relaunching = true
        stopProcess()   // → processTerminated restarts it
    }

    /// Ends the process and still hears about it. `terminalView.terminate()` can't
    /// be used for that: SwiftTerm stops watching the process, so
    /// `processTerminated` never runs and a relaunch leaves the session stopped.
    private func stopProcess() {
        guard let process = terminalView.process, process.shellPid > 0 else { return }
        let pid = process.shellPid
        kill(pid, SIGTERM)
        // If it ignores that, force it, unless it has already been replaced.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.relaunching || self.goingDormant,
                  self.terminalView.process.shellPid == pid else { return }
            kill(pid, SIGKILL)
        }
    }

    /// Starts again after an exit. Deferred a tick because SwiftTerm clears its
    /// process state after `processTerminated` returns, which would otherwise
    /// wipe out the process just started.
    private func startAfterExit() {
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    /// Starts (or resumes) the process. No-op if already running.
    func start() {
        guard status != .running else { return }

        // A plain terminal session is just an interactive login shell in the
        // project folder — no agent, no MCP, no resume.
        if agent == .terminal {
            launchShell()
            status = .running
            MetricsStore.record(MetricEvent(category: "session", type: "started", sessionID: id, projectID: projectID, agent: agent, detail: "shell"))
            return
        }

        // Keep Codex's coordination brief current and its shared remote-control
        // daemon enabled before every fresh or resumed Codex agent launch.
        if agent == .codex {
            CodexBrief.ensure(in: workingDirectory)
            RemoteControl.ensureCodexDaemonRunning()
            if resumeID == nil, let saved = CodexLaunch.threadID(for: id) {
                resumeID = saved
                onPersistNeeded?()
            }
        }

        // Don't try to resume a Claude session that was never persisted (nothing
        // to resume) — launch fresh instead of hitting "No conversation found".
        if agent == .claude, let rid = resumeID, !SessionFileLocator.claudeSessionExists(rid) {
            resumeID = nil
        }

        let mode: LaunchMode = resumeID.map { LaunchMode.resume($0) } ?? .fresh
        let invocation: String
        do {
        invocation = try agent.invocation(
            mode: mode,
            pinnedID: id,
            title: title,
            workingDirectory: workingDirectory,
            executablePath: executablePath,
            mcp: .current(sessionID: id, enabledMCP: enabledMCP),
            model: model,
            remoteControlName: RemoteControl.name(for: title)
        )
        } catch {
            terminalView.feed(text: "Nexus startup failed: \(error.localizedDescription)\r\n")
            status = .exited(1)
            MetricsStore.record(MetricEvent(category: "session", type: "startFailed", sessionID: id, detail: error.localizedDescription))
            return
        }
        launch(invocation)
        status = .running
        resumeStartedAt = { if case .resume = mode { return Date() } else { return nil } }()
        let modeLabel = { if case .resume = mode { return "resume" } else { return "fresh" } }()
        MetricsStore.record(MetricEvent(
            category: "session", type: "started", sessionID: id, projectID: projectID, agent: agent,
            detail: model.map { "\(modeLabel) · \($0)" } ?? modeLabel
        ))

        // Record the backend id so later restarts can resume this exact session.
        switch agent {
        case .claude where resumeID == nil:
            resumeID = id
            onPersistNeeded?()
        default:
            break
        }

        startMonitor()
    }

    /// Kills the underlying process. Safe to call more than once.
    func terminate() {
        monitorTimer?.invalidate()
        monitorTimer = nil
        if status == .running {
            intentionalStop = true
            terminalView.terminate()
        }
    }

    /// Sleeps an idle session to free its ~100MB: stops the process but keeps
    /// the session `.dormant` so selecting/messaging it resumes right where it
    /// left off (like a session that was never resumed after a restart). The
    /// caller must ensure the session is genuinely idle — never call this on a
    /// working session.
    func goDormant() {
        guard isRunning else { return }
        goingDormant = true
        stopProcess()   // → processTerminated, which honors goingDormant
    }

    /// Marks the session as recently used (drives auto-resume-on-relaunch).
    func markActive() {
        lastActiveAt = Date()
        onPersistNeeded?()
    }

    /// Types text into the session as if the user entered it, then submits.
    /// Used to deliver a peer's message live.
    ///
    /// The Enter is sent as a separate keystroke after a short delay: agent TUIs
    /// use paste detection, and a `\r` in the same burst as the text gets
    /// swallowed into the "pasted" block instead of submitting it.
    func inject(_ text: String) {
        guard isRunning else { return }

        // For agent CLIs (Claude/Codex TUIs), wrap the prompt in a bracketed
        // paste (DECSET 2004, which they enable) so a long multi-line prompt
        // lands ATOMICALLY as one pasted block. Sent raw instead, the CLI's
        // paste-detection coalesces the fast multi-line input and then absorbs
        // a too-soon trailing CR as just another soft newline — the prompt
        // sits in the composer UNSENT (scheduled tasks had to be submitted by
        // hand). Plain terminals get the raw text: their commands are
        // single-line and a plain shell may not have bracketed paste on.
        if agent.isAgent {
            terminalView.send(txt: "\u{1b}[200~" + text + "\u{1b}[201~")
        } else {
            terminalView.send(txt: text)
        }

        // Submit with a deliberate Enter, after a settle delay long enough to
        // clear the paste-processing window so it registers as a real submit
        // keypress rather than being swallowed into the paste.
        let submitDelay = agent.isAgent ? 0.6 : 0.25
        DispatchQueue.main.asyncAfter(deadline: .now() + submitDelay) { [weak self] in
            guard let self, self.isRunning else { return }
            self.terminalView.send(txt: "\r")
        }
    }

    // MARK: Launch

    /// Environment for launched processes (see `ChildEnvironment`), in the
    /// `key=value` form SwiftTerm's `startProcess` expects.
    private func childEnvironment() -> [String] {
        ChildEnvironment.make(agent: title, project: workingDirectory.lastPathComponent).map { "\($0.key)=\($0.value)" }
    }

    /// Runs the invocation inside a login+interactive shell so it inherits the
    /// user's real `PATH` (needed for the tools the agent shells out to).
    private func launch(_ invocation: String) {
        terminalView.startProcess(
            executable: "/bin/zsh",
            args: ["-i", "-c", "exec \(invocation)"],
            environment: childEnvironment(),
            execName: "-zsh",
            currentDirectory: workingDirectory.path
        )
    }

    /// Launches a plain interactive login shell in the project folder.
    private func launchShell() {
        terminalView.startProcess(
            executable: "/bin/zsh",
            args: ["-i"],
            environment: childEnvironment(),
            execName: "-zsh",
            currentDirectory: workingDirectory.path
        )
    }

    // MARK: Monitoring (usage-limit scan + Codex id capture)

    /// A single 5s timer drives both the usage-limit scan and (for Codex) the
    /// lazy session-id capture. These share private session state, so they live
    /// with the class rather than in a separate file.
    private func startMonitor() {
        monitorTimer?.invalidate()
        monitorTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.monitorTick() }
        }
    }

    private func monitorTick() {
        guard status == .running else { return }
        let text = visibleTerminalText()
        acceptTrustPromptIfNeeded(text)
        updateUsageLimit(from: text)
        updateApproval(from: text)
        captureCodexIDIfNeeded()
        updateCodexActivity()
        updateIdle(from: text)
    }

    /// Latch the FIRST detection of a limit episode. Re-detecting every tick would
    /// stamp a fresh `detectedAt`, which slides `resetAt` forward forever and means
    /// the reset moment never arrives.
    private func updateUsageLimit(from text: String) {
        if let found = UsageLimitDetector.detect(in: text) {
            if usageLimit == nil {
                usageLimit = found
                MetricsStore.record(MetricEvent(
                    category: "usageLimit", type: "hit", sessionID: id, projectID: projectID, agent: agent,
                    detail: found.resetText
                ))
            }
        } else {
            usageLimit = nil
        }
    }

    /// If this session is rate-limited and its reset time has passed, nudge it back
    /// to work. Returns true if it actually resumed.
    @discardableResult
    func autoResumeAfterLimit() -> Bool {
        guard let limit = usageLimit, let resetAt = limit.resetAt else { return false }
        if let until = autoResumeCooldownUntil, Date() < until { return false }
        guard Date() >= resetAt.addingTimeInterval(AutoResume.grace) else { return false }

        autoResumeCooldownUntil = Date().addingTimeInterval(AutoResume.cooldown)
        let cappedMS = Int(Date().timeIntervalSince(limit.detectedAt) * 1000)
        usageLimit = nil
        MetricsStore.record(MetricEvent(
            category: "usageLimit", type: "autoResumed", sessionID: id, projectID: projectID, agent: agent,
            durationMS: cappedMS
        ))

        // A limited session is usually still alive at its prompt; if the process died,
        // bring it back first and give the CLI time to come up before typing.
        let wasRunning = isRunning
        if !wasRunning { restart() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (wasRunning ? 0.5 : 6.0)) { [weak self] in
            self?.inject(AutoResume.nudge)
        }
        markActive()
        return true
    }

    /// Claude shows a one-time "Do you trust the files in this folder?" gate that
    /// `--dangerously-skip-permissions` does NOT bypass. A project folder may be
    /// one the user already had, and trusting it lets its own settings and hooks
    /// run, so the user answers this themselves unless they chose full autonomy.
    private func acceptTrustPromptIfNeeded(_ text: String) {
        guard agent == .claude, !didAcceptTrust, PermissionMode.current == .full else { return }
        let lower = text.lowercased()
        guard lower.contains("trust"), lower.contains("folder"), lower.contains("1.") else { return }
        didAcceptTrust = true
        MetricsStore.record(MetricEvent(category: "session", type: "trustAutoAccepted", sessionID: id, projectID: projectID, agent: agent))
        terminalView.send(txt: "\r")
    }

    private func updateApproval(from text: String) {
        let awaiting = PermissionPromptDetector.isAwaitingApproval(text)
        if awaiting != needsApproval {
            needsApproval = awaiting
            if awaiting {
                approvalRaisedAt = Date()
                MetricsStore.record(MetricEvent(category: "approval", type: "raised", sessionID: id, projectID: projectID, agent: agent))
            } else {
                recordApprovalResolved(detail: "cleared")
            }
            onApprovalChanged?()
        }
    }

    /// Records how long the current approval prompt sat waiting, if one was
    /// raised. No-op (and no event) if none was pending — keeps the log free
    /// of meaningless zero-duration entries.
    private func recordApprovalResolved(detail: String) {
        guard let raisedAt = approvalRaisedAt else { return }
        approvalRaisedAt = nil
        let durationMS = Int(Date().timeIntervalSince(raisedAt) * 1000)
        MetricsStore.record(MetricEvent(
            category: "approval", type: "resolved", sessionID: id, projectID: projectID, agent: agent,
            durationMS: durationMS, detail: detail
        ))
    }

    private func updateIdle(from text: String) {
        let hash = text.hashValue
        if hash != lastOutputHash {
            lastOutputHash = hash
            lastOutputChangeAt = Date()
        }
        var nowIdle = isRunning && Date().timeIntervalSince(lastOutputChangeAt) > idleThreshold
        // A Claude agent rendering the "esc to interrupt" footer is actively
        // generating — even if the on-screen text is momentarily static (a long
        // tool call, or awaiting the model). Never call that idle, or a queued
        // peer message would inject mid-work. Reset the quiet timer too, so idle
        // only begins counting once work actually stops.
        let explicitlyWorking = agent == .claude
            ? text.range(of: "esc to interrupt", options: .caseInsensitive) != nil
            : agent == .codex && codexWorkingState == true
        if nowIdle, explicitlyWorking {
            nowIdle = false
            lastOutputChangeAt = Date()
        }
        if nowIdle != isIdle {
            isIdle = nowIdle
            if nowIdle { onBecameIdle?() }
        }
    }

    private func captureCodexIDIfNeeded() {
        guard agent == .codex else { return }
        if let captured = CodexLaunch.threadID(for: id), captured != resumeID {
            resumeID = captured
            onPersistNeeded?()
        }
    }

    private func updateCodexActivity() {
        guard agent == .codex, let resumeID else { return }
        codexWorkingState = TranscriptStore.codexIsWorking(resumeID)
    }

    private func visibleTerminalText() -> String {
        let terminal = terminalView.getTerminal()
        var lines: [String] = []
        for row in 0..<terminal.rows {
            if let line = terminal.getLine(row: row) {
                lines.append(line.translateToString(trimRight: true))
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: Appearance

    private func applyAppearance() {
        terminalView.nativeBackgroundColor = Theme.terminalBackground
        terminalView.nativeForegroundColor = Theme.terminalForeground
        terminalView.caretColor = Theme.terminalCaret
        terminalView.font = Theme.terminalFont
    }
}

// MARK: - LocalProcessTerminalViewDelegate

extension TerminalSession: @preconcurrency LocalProcessTerminalViewDelegate {
    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        monitorTimer?.invalidate()
        monitorTimer = nil
        usageLimit = nil
        isIdle = false
        if needsApproval {
            needsApproval = false
            recordApprovalResolved(detail: "processExited")
            onApprovalChanged?()
        }

        // Intentional relaunch to apply a config change — resume immediately.
        if relaunching {
            relaunching = false
            status = .dormant
            startAfterExit()
            return
        }

        // Intentional sleep to free memory — not a crash. Keep it resumable.
        if goingDormant {
            goingDormant = false
            status = .dormant
            onPersistNeeded?()
            MetricsStore.record(MetricEvent(category: "session", type: "autoDormant", sessionID: id, projectID: projectID, agent: agent))
            return
        }

        MetricsStore.record(MetricEvent(
            category: "session", type: "exited", sessionID: id, projectID: projectID, agent: agent,
            detail: exitCode.map { "\($0)" } ?? "unknown"
        ))

        // A resume that dies almost immediately means the conversation no longer
        // exists — relaunch fresh (once) instead of leaving a dead session.
        let diedFast = resumeStartedAt.map { Date().timeIntervalSince($0) < 4 } ?? false
        if agent == .claude && diedFast && !didFallBackToFresh {
            didFallBackToFresh = true
            resumeID = nil          // force a fresh launch
            status = .dormant
            onPersistNeeded?()
            MetricsStore.record(MetricEvent(category: "session", type: "resumeMiss", sessionID: id, projectID: projectID, agent: agent))
            startAfterExit()
            return
        }

        // A CLI that self-updates at launch exits asking to be restarted (Codex
        // does exactly this, and its update prompt is interactive — so a spawned
        // agent silently updates, exits, and the session sits there dead). Relaunch
        // once; the update is already applied, so the next launch comes up clean.
        if !didRestartAfterUpdate && exitedAfterSelfUpdate {
            didRestartAfterUpdate = true
            status = .dormant
            MetricsStore.record(MetricEvent(category: "session", type: "selfUpdateRestart", sessionID: id, projectID: projectID, agent: agent))
            startAfterExit()
            return
        }

        // Killed from outside by a signal (e.g. another agent's stray `pkill`):
        // nothing is wrong with the session, so bring it straight back instead
        // of leaving it dead until the user notices.
        let wasIntentional = intentionalStop
        intentionalStop = false
        if agent.isAgent, !wasIntentional, Self.wasKilledBySignal(exitCode),
           lastKillRestart.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            lastKillRestart = Date()
            status = .dormant
            MetricsStore.record(MetricEvent(category: "session", type: "killRestart", sessionID: id, projectID: projectID, agent: agent))
            startAfterExit()
            return
        }

        status = .exited(exitCode)
    }

    /// SIGTERM/SIGKILL/SIGHUP, whether reported as a raw wait status (signal in
    /// the low 7 bits, or shell-style 128+n in the exit byte) or already decoded.
    private static func wasKilledBySignal(_ code: Int32?) -> Bool {
        guard let code else { return false }
        let signals: Set<Int32> = [1, 9, 15]
        if code > 255 { return signals.contains(((code >> 8) & 0xff) - 128) }
        return signals.contains(code & 0x7f) || signals.contains(code - 128)
    }

    /// Did the process exit because it just upgraded itself in place?
    private var exitedAfterSelfUpdate: Bool {
        let tail = String(decoding: recentOutput, as: UTF8.self)
        return tail.contains("Please restart Codex")
            || tail.contains("Update ran successfully")
    }
}
