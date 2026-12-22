import AppKit
import Network
import SwiftUI

/// The app's single source of truth: projects, their sessions, and selection.
/// Owns persistence, restore-on-launch, and clean shutdown.
@MainActor
final class AppState: ObservableObject {
    @Published private(set) var projects: [Project] = []
    @Published private(set) var sessions: [TerminalSession] = []
    @Published var selectedID: TerminalSession.ID? {
        didSet { handleSelectionChange() }
    }
    /// Optional second session shown side-by-side with the selected one.
    @Published var secondaryID: TerminalSession.ID?

    /// Drives the sheets from buttons and menu commands.
    @Published var isPresentingNewProject = false
    @Published var isShowingImprover = false
    @Published var newSessionProject: Project?
    /// Which inspector panel is open (single-slot — see `SidePanel`).
    @Published var activePanel: SidePanel?
    /// The rename/delete modal currently presented, if any.
    @Published var activeModal: AppModal?
    /// Secret (API key) names, shown in Settings.
    @Published private(set) var secretNames: [String] = SecretsStore.names()

    /// On relaunch, a session counts as "active" (and is auto-resumed) if it was
    /// used within this window of the most recently used session.
    private let activeWindow: TimeInterval = 30 * 60

    /// Inter-session message bus + roster.
    let comms = CommsRouter()
    private let socketServer = UnixSocketServer(path: CommsPaths.socketPath)

    /// Remote-control server for the iOS companion (over Tailscale).
    private var remoteServer: NexusServer?

    /// Shared browser-automation MCP server every agent session's "browser"
    /// tool connects to (real Chrome, via a synced copy of the user's cookies).
    private let browserServer = BrowserServer()

    /// CPU/memory tracking for Nexus's whole process tree — see `Views/
    /// MetricsPanel.swift`'s "RESOURCE USAGE" card.
    let resourceMonitor = ResourceMonitor()

    private let projectStore = JSONStore<[Project]>("projects.json")
    private let sessionStore = JSONStore<[PersistedSession]>("sessions.json")
    private let scheduledStore = JSONStore<[ScheduledTask]>("scheduled.json")
    private let historyStore = JSONStore<[ScheduledRunRecord]>("scheduled-history.json")

    /// Recurring agent-created tasks (e.g. "post a blog daily").
    @Published private(set) var scheduledTasks: [ScheduledTask] = []
    /// Run history behind those tasks (newest first), capped on write.
    @Published private(set) var scheduledHistory: [ScheduledRunRecord] = []
    private var scheduleTimer: Timer?

    /// Agent-defined alerts: a cheap shell check Nexus polls, pinging the agent
    /// only when it succeeds (see `AgentAlert`).
    private let alertStore = JSONStore<[AgentAlert]>("alerts.json")
    @Published private(set) var alerts: [AgentAlert] = []
    private var runningAlerts: Set<UUID> = []

    /// Network reachability, watched so scheduled runs that were held back with
    /// no wifi re-fire the moment connectivity returns. Optimistic default —
    /// `NWPathMonitor` corrects it on the first update.
    private var pathMonitor: NWPathMonitor?
    private var networkAvailable = true

    private let launchedAt = Date()

    init() {
        restore()
        scheduledTasks = scheduledStore.load() ?? []
        scheduledHistory = historyStore.load() ?? []
        alerts = alertStore.load() ?? []
        startComms()
        restartRemoteServer()
        startScheduler()
        startNetworkMonitor()
        // Synchronous: a bounded local copy of a few small profile files, and
        // must finish before the browser server starts against the same dir.
        if Preferences.browserMCPEnabled { ChromeProfileSync.refresh() }
        browserServer.start()
        startResourceMonitor()
        startMemoryPressureGuard()
        startMemoryGuard()
        DispatchQueue.global(qos: .utility).async { MetricsStore.performMaintenance() }
        MetricsStore.record(MetricEvent(category: "app", type: "launched"))
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    var selectedSession: TerminalSession? {
        guard let selectedID else { return nil }
        return sessions.first { $0.id == selectedID }
    }

    var secondarySession: TerminalSession? {
        guard let secondaryID else { return nil }
        return sessions.first { $0.id == secondaryID }
    }

    /// Shows a session in the side-by-side second pane (resuming it if dormant).
    func openInSplit(_ session: TerminalSession) {
        guard session.id != selectedID else { return }
        if !session.isRunning { session.restart() }   // dormant OR exited
        session.markActive()
        secondaryID = session.id
    }

    func closeSplit() { secondaryID = nil }

    // MARK: Secrets (injected as env vars at session launch)

    func addSecret(name: String, value: String) {
        SecretsStore.set(name, value: value)
        secretNames = SecretsStore.names()
    }

    func deleteSecret(_ name: String) {
        SecretsStore.delete(name)
        secretNames = SecretsStore.names()
    }

    func sessions(in project: Project) -> [TerminalSession] {
        sessions.filter { $0.projectID == project.id }
    }

    /// The project of the currently selected session (for the comms panel).
    var selectedProject: Project? {
        guard let projectID = selectedSession?.projectID else { return nil }
        return projects.first { $0.id == projectID }
    }

    // MARK: Projects

    /// Creates `<parentDirectory>/<name>/` on disk and registers the project.
    @discardableResult
    func createProject(name: String, parentDirectory: URL) -> Project? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let folder = parentDirectory.appendingPathComponent(clean, isDirectory: true)
        // Don't create a duplicate for a directory we already track (e.g. a
        // double-tapped "Create" from the phone). Return the existing project.
        if let existing = projects.first(where: {
            $0.directoryURL.standardizedFileURL.path.caseInsensitiveCompare(folder.standardizedFileURL.path) == .orderedSame
        }) { return existing }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
        let project = Project(name: clean, directory: folder.path, createdAt: Date())
        projects.append(project)
        saveProjects()
        MetricsStore.record(MetricEvent(category: "project", type: "created", projectID: project.id))
        return project
    }

    /// Renames a project (display name only — the folder on disk is unchanged,
    /// so running sessions keep their working directory).
    func renameProject(_ project: Project, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, let idx = projects.firstIndex(where: { $0.id == project.id }) else { return }
        projects[idx].name = clean
        saveProjects()
    }

    /// Removes a project and all its sessions from the app. Does NOT delete the
    /// folder on disk — the user's files are left untouched.
    func deleteProject(_ project: Project) {
        for session in sessions(in: project) { closeSession(session) }
        projects.removeAll { $0.id == project.id }
        saveProjects()
        MetricsStore.record(MetricEvent(category: "project", type: "deleted", projectID: project.id))
    }

    // MARK: Sessions

    /// Switches an optional MCP server on or off for an existing agent. Applied by
    /// relaunching, which resumes the same conversation.
    func setSessionMCP(_ session: TerminalSession, id: String, enabled: Bool) {
        guard session.agent.isAgent, session.enabledMCP.contains(id) != enabled else { return }
        session.setMCP(id, enabled: enabled)
        saveSessions()
        if session.isRunning { session.relaunch() }
    }

    /// Manually put a running agent to sleep — the on-demand counterpart to the
    /// pressure guard. Frees ~100–300MB; it resumes (same conversation) when
    /// next selected or messaged. Wake is just `session.start()`.
    func sleepSession(_ session: TerminalSession) {
        guard session.agent.isAgent, session.isRunning else { return }
        session.goDormant()
        MetricsStore.record(MetricEvent(category: "session", type: "manualSleep", sessionID: session.id, projectID: session.projectID, agent: session.agent))
    }

    /// Wakes a dormant agent on a peer's request (the agent-facing counterpart
    /// to a UI wake). Idempotent — a running agent is left as-is. Any messages
    /// already queued for it flush automatically once it boots to idle
    /// (`flushPending`). Returns a status line for the calling agent.
    func wakeSessionByID(_ id: UUID) -> String {
        guard let s = sessions.first(where: { $0.id == id }) else { return "error: unknown agent" }
        guard s.agent.isAgent else { return "error: '\(s.title)' is not an agent" }
        guard !s.isRunning else { return "\(s.title) is already awake." }
        s.restart(); s.markActive()   // dormant OR exited
        return "woke \(s.title) — it's resuming now; any message you've queued for it will be delivered once it's up."
    }

    func renameSession(_ session: TerminalSession, to newName: String) {
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        session.title = clean
        saveSessions()
    }

    @discardableResult
    func startSession(agent: AgentKind, title: String, in project: Project, select: Bool = true, model: String? = nil, enabledMCP: Set<String> = []) -> TerminalSession {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = TerminalSession(
            agent: agent,
            projectID: project.id,
            workingDirectory: project.directoryURL,
            title: name.isEmpty ? "\(agent.displayName) session" : name,
            model: model,
            enabledMCP: enabledMCP
        )
        // Codex learns about peers + comms tools via AGENTS.md (no system-prompt flag).
        if agent == .codex { CodexBrief.ensure(in: project.directoryURL) }
        attach(session)
        session.start()
        sessions.append(session)
        MetricsStore.record(MetricEvent(category: "session", type: "created", sessionID: session.id, projectID: project.id, agent: agent))
        if select { selectedID = session.id }   // triggers markActive + save
        else { saveSessions() }
        return session
    }

    /// Creates a new agent in the caller's project (used by the `create_agent`
    /// tool so agents can spawn helpers). Doesn't steal the user's selection.
    private func spawnAgent(from callerID: UUID, kind: String, name: String, model: String?, mcp: [String]) -> UUID? {
        guard let caller = sessions.first(where: { $0.id == callerID }),
              let project = projects.first(where: { $0.id == caller.projectID }),
              let agentKind = AgentKind(rawValue: kind), agentKind.isAgent else { return nil }
        // `mcp` arrives already validated/canonicalized by CommsRouter.
        return startSession(agent: agentKind, title: name, in: project, select: false, model: model,
                            enabledMCP: Set(mcp)).id
    }

    /// Switches a session's `--model` and relaunches it to apply — resuming the
    /// same conversation, so context is preserved (like the MCP toggles).
    /// The relaunch is deferred a tick so a caller changing its OWN model still
    /// gets the tool reply out before its process restarts.
    func setSessionModel(_ session: TerminalSession, to model: String?) {
        guard session.agent.isAgent else { return }
        session.setModel(model)
        saveSessions()
        if session.isRunning {
            DispatchQueue.main.async { session.relaunch() }
        }
    }

    /// Opens the New Session sheet for the selected session's project, or the
    /// first project if nothing is selected. Used by the ⌘T menu command.
    func startNewSessionInCurrentProject() {
        let projectID = selectedSession?.projectID
        newSessionProject = projects.first { $0.id == projectID } ?? projects.first
    }

    func closeSession(_ session: TerminalSession) {
        MetricsStore.record(MetricEvent(category: "session", type: "deleted", sessionID: session.id, projectID: session.projectID, agent: session.agent))
        session.terminate()
        comms.clearStatus(for: session.id)
        if secondaryID == session.id { secondaryID = nil }
        let wasSelected = selectedID == session.id
        sessions.removeAll { $0.id == session.id }
        if wasSelected { selectedID = sessions.last?.id }
        saveSessions()
    }

    // MARK: Restore / persist

    private func restore() {
        projects = projectStore.load() ?? []
        let records = sessionStore.load() ?? []

        sessions = records.map { record in
            let projectID = resolveProjectID(for: record)
            let session = TerminalSession(persisted: record, projectID: projectID)
            attach(session)
            return session
        }

        // Resume the recently-active cluster; leave long-idle sessions dormant.
        // We deliberately do NOT wake every agent — on a 16GB Mac the full set
        // can't stay resident, so forcing them all up just spikes memory and
        // they'd be shed straight back. The active set stays hot (no timer sleep
        // now); old ones wake on demand or when memory frees, and the pressure
        // guard sleeps the longest-idle first if needed. The resumes are
        // STAGGERED (see `staggeredResume`) so a big cluster doesn't cold-start
        // all its MCP servers at once — that starved heavy ones and
        // spiked memory. Most-recently-used first.
        if let newest = records.map(\.lastActiveAt).max() {
            let cutoff = newest.addingTimeInterval(-activeWindow)
            let toResume = sessions
                .filter { $0.lastActiveAt >= cutoff }
                .sorted { $0.lastActiveAt > $1.lastActiveAt }
            // Select the most-recent one now — selecting auto-starts it, so the
            // session you're looking at never waits on the stagger.
            selectedID = toResume.first?.id ?? sessions.first?.id
            staggeredResume(toResume)
        } else {
            selectedID = sessions.first?.id
        }
    }

    /// Ensures every restored session has a project, migrating pre-Projects data
    /// by wrapping each orphan's directory into an auto-created project.
    private func resolveProjectID(for record: PersistedSession) -> UUID {
        if let existing = record.projectID, projects.contains(where: { $0.id == existing }) {
            return existing
        }
        if let byDir = projects.first(where: { $0.directory == record.directory }) {
            return byDir.id
        }
        let migrated = Project(
            name: URL(fileURLWithPath: record.directory).lastPathComponent,
            directory: record.directory,
            createdAt: record.createdAt
        )
        projects.append(migrated)
        saveProjects()
        return migrated.id
    }

    private func attach(_ session: TerminalSession) {
        session.onPersistNeeded = { [weak self] in self?.saveSessions() }
        session.onBecameIdle = { [weak self] in
            self?.sessionBecameIdle(session)
            self?.remoteServer?.broadcastSessions()   // running dot updates on the phone
        }
        session.onApprovalChanged = { [weak self] in
            self?.updateApprovalAlerts(triggeredBy: session)
            self?.remoteServer?.broadcastSessions()    // surface "needs approval" on the phone
        }
        session.outputTap.onData = { [weak self] data in
            DispatchQueue.main.async { self?.remoteServer?.distribute(sessionID: session.id, data: data) }
        }
    }

    // MARK: Remote server (iOS companion)

    /// Applies Settings → Remote: stops any running server, then starts one only
    /// if the user has phone access switched on. Also disconnects paired phones,
    /// so a new token takes effect at once.
    func restartRemoteServer() {
        remoteServer?.stop()
        remoteServer = nil
        guard RemoteAccess.isEnabled else { return }
        let server = NexusServer(port: RemoteAccess.port, token: RemoteAccess.token(), appState: self)
        remoteServer = server
        server.start()
    }

    // MARK: Browser automation (Settings → Browser)

    /// Re-syncs cookies from the real Chrome profile. Cookies rotate/expire,
    /// so the user can pull a fresh login in without restarting Nexus.
    func refreshChromeProfile() {
        DispatchQueue.global(qos: .utility).async { ChromeProfileSync.refresh() }
    }

    /// Applies an enabled/headless toggle change by restarting the shared
    /// browser server.
    func restartBrowserServer() {
        browserServer.restart()
    }

    private func startResourceMonitor() {
        resourceMonitor.sessionsProvider = { [weak self] in
            (self?.sessions ?? []).compactMap { session in
                guard let pid = session.pid else { return nil }
                return ResourceMonitor.SessionRef(id: session.id, projectID: session.projectID, agent: session.agent, pid: pid)
            }
        }
        resourceMonitor.start()
    }

    /// Session lookup for the remote server.
    func session(_ id: UUID) -> TerminalSession? { sessions.first { $0.id == id } }

    /// Project list for the remote client (so the phone can create sessions in a
    /// chosen project, including empty ones with no sessions yet).
    func remoteProjects() -> [[String: Any]] {
        projects.map { ["id": $0.id.uuidString, "name": $0.name] }
    }

    /// Create a session remotely (from the iOS app). Doesn't steal the desktop's
    /// current selection. Returns false if the project/agent is unknown.
    @discardableResult
    func remoteCreateSession(projectID: String, agent: String, title: String, model: String? = nil, mcp: [String] = []) -> Bool {
        guard let pid = UUID(uuidString: projectID),
              let project = projects.first(where: { $0.id == pid }),
              let kind = AgentKind(rawValue: agent) else { return false }
        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalog = OptionalMCPCatalog.all()
        let servers = Set(mcp.compactMap { OptionalMCPCatalog.resolve($0, in: catalog) })
        startSession(agent: kind, title: title, in: project, select: false,
                     model: kind.isAgent && cleanModel?.isEmpty == false ? cleanModel : nil,
                     enabledMCP: kind.isAgent ? servers : [])
        return true
    }

    /// Create a project remotely, in the default workspace folder.
    @discardableResult
    func remoteCreateProject(name: String) -> Bool {
        createProject(name: name, parentDirectory: Preferences.defaultWorkspaceURL) != nil
    }

    func remoteRenameSession(id: String, title: String) {
        guard let sid = UUID(uuidString: id), let s = sessions.first(where: { $0.id == sid }) else { return }
        renameSession(s, to: title)
    }

    func remoteDeleteSession(id: String) {
        guard let sid = UUID(uuidString: id), let s = sessions.first(where: { $0.id == sid }) else { return }
        closeSession(s)
    }

    /// Read an agent session's transcript (for the mobile chat UI) starting at a
    /// byte offset. Returns the parsed messages and the advanced offset, or nil
    /// if the session isn't an agent / has no transcript yet.
    func remoteChatRead(sessionID: String, from offset: UInt64) -> (messages: [[String: Any]], offset: UInt64)? {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }),
              let url = transcriptURL(for: s) else { return nil }
        let result = TranscriptStore.read(url: url, agent: s.agent, projectDir: s.workingDirectory, from: offset)
        return (result.messages.map { $0.dict }, result.newOffset)
    }

    /// Save an image sent from the phone into the session's project and tell the
    /// agent to look at it. Returns false if the session/data is invalid.
    @discardableResult
    func remoteSaveImage(sessionID: String, base64: String, ext: String, caption: String) -> Bool {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }),
              let data = Data(base64Encoded: base64) else { return false }
        let dir = s.workingDirectory.appendingPathComponent(".nexus-uploads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safeExt = RemoteAccess.safeImageExtension(ext)
        let file = dir.appendingPathComponent("img-\(Int(Date().timeIntervalSince1970))-\(Int.random(in: 1000...9999)).\(safeExt)")
        do { try data.write(to: file) } catch { return false }
        let cap = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        let msg = cap.isEmpty
            ? "Please look at this image I attached: \(file.path)"
            : "\(cap)\n\n(Attached image: \(file.path))"
        remoteSay(sessionID: sessionID, text: msg)
        return true
    }

    /// Return an image's bytes for the phone, but only if it lives inside a known
    /// project directory (prevents arbitrary file reads).
    func remoteImageData(path: String) -> String? {
        // Symlinks are resolved first, so one inside a project can't point out of it.
        let url = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL
        let allowed = projects.contains {
            url.path.hasPrefix($0.directoryURL.resolvingSymlinksInPath().standardizedFileURL.path + "/")
        }
        guard allowed, RemoteAccess.imageExtensions.contains(url.pathExtension.lowercased()),
              let data = try? Data(contentsOf: url) else { return nil }
        return data.base64EncodedString()
    }

    /// Wake a dormant session so the phone can drive it. Sessions outside the
    /// recent-active window start dormant; opening or messaging one from the phone
    /// must resume it (the desktop does the same on selection).
    /// Bring a session back from the phone. Covers **dormant and exited** — an
    /// exited session (crashed, or a CLI that self-updated and quit) was previously
    /// ignored here, so it was unrevivable from mobile.
    func remoteWake(sessionID: String) {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }), !s.isRunning else { return }
        s.restart()
        s.markActive()
    }

    /// Send a typed message from the phone into an agent session (types the text
    /// and presses Enter). Wakes a dormant session first, allowing it a moment to
    /// come up before the message is typed.
    func remoteSay(sessionID: String, text: String) {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }) else { return }
        let wasDormant = !s.isRunning   // dormant OR exited
        if wasDormant { s.restart(); s.markActive() }
        let delay = wasDormant ? 4.0 : 0.0   // let a just-resumed session boot
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            s.sendInput(Data(text.utf8))
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { s.sendInput(Data([13])) }
        }
    }

    // MARK: Broadcast (user → every agent)

    /// Number of agent sessions a broadcast would reach right now.
    func broadcastTargetCount(includeDormant: Bool) -> Int {
        sessions.filter { $0.agent.isAgent && (includeDormant || $0.isRunning) }.count
    }

    /// Sends one message from the USER into every agent at once — typed in and
    /// submitted via `inject` (the bracketed-paste path, so multi-line messages
    /// actually send). Running agents get it immediately; dormant ones are woken
    /// first (with a boot delay) only if `includeDormant`. Returns how many it
    /// reached. It's the user's own input, so no peer-message framing.
    @discardableResult
    func broadcastToAgents(_ text: String, includeDormant: Bool) -> Int {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return 0 }
        var count = 0
        for session in sessions where session.agent.isAgent {
            if session.isRunning {
                session.inject(clean)
                count += 1
            } else if includeDormant {
                session.start(); session.markActive()
                let s = session
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.0) { s.inject(clean) }
                count += 1
            }
        }
        if count > 0 {
            MetricsStore.record(MetricEvent(category: "comms", type: "userBroadcast", detail: "\(count) agents"))
        }
        return count
    }

    /// A pending interactive selection prompt for the phone. Prefers a structured
    /// AskUserQuestion from the transcript; falls back to parsing a numbered menu
    /// off the live screen (e.g. permission prompts).
    func remotePrompt(sessionID: String) -> [String: Any]? {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }), s.agent.isAgent else { return nil }
        if let url = transcriptURL(for: s), let q = TranscriptStore.pendingQuestion(url: url) {
            return ["question": q.question, "options": q.options]
        }
        guard let p = PromptParser.parse(s.currentScreen()) else { return nil }
        return ["question": p.question, "options": p.options]
    }

    /// Arrow-key byte sequences appropriate for the session's cursor-keys mode.
    /// TUIs like Claude Code use application cursor keys (SS3), so CSI arrows are
    /// silently ignored — sending the wrong form is why a choice landed one option
    /// off (no move registered).
    private func arrowKeys(for s: TerminalSession) -> (up: [UInt8], down: [UInt8]) {
        s.applicationCursorMode
            ? (up: [0x1b, 0x4f, 0x41], down: [0x1b, 0x4f, 0x42])   // SS3 (application)
            : (up: [0x1b, 0x5b, 0x41], down: [0x1b, 0x5b, 0x42])   // CSI (normal)
    }

    /// Answer a selection prompt. Both Claude permission prompts and the
    /// AskUserQuestion menu accept the option NUMBER as a shortcut — verified far
    /// more reliable than arrow-key navigation (arrows are ignored by the
    /// AskUserQuestion menu). Enter is sent after a short delay to submit.
    func remoteChoose(sessionID: String, index: Int) {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }), index >= 0, index < 9 else { return }

        let optionCount: Int
        if let url = transcriptURL(for: s), let q = TranscriptStore.pendingQuestion(url: url) {
            optionCount = q.options.count
        } else if let p = PromptParser.parse(s.currentScreen()) {
            optionCount = p.options.count
        } else { return }
        guard index < optionCount else { return }

        let digit = UInt8(0x31 + index)   // '1'…'9'
        s.sendInput(Data([digit]))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { s.sendInput(Data([0x0d])) }
    }

    /// The transcript file for an agent session, if locatable.
    private func transcriptURL(for s: TerminalSession) -> URL? {
        guard let rid = s.resumeID else { return nil }
        switch s.agent {
        case .claude: return TranscriptStore.claudeURL(rid)
        case .codex:  return TranscriptStore.codexURL(rid)
        case .terminal: return nil
        }
    }

    /// Manual key controls for driving a prompt from the phone.
    func remoteSendKey(sessionID: String, key: String) {
        guard let sid = UUID(uuidString: sessionID),
              let s = sessions.first(where: { $0.id == sid }) else { return }
        let keys = arrowKeys(for: s)
        let bytes: [UInt8]
        switch key {
        case "up":    bytes = keys.up
        case "down":  bytes = keys.down
        case "enter": bytes = [0x0d]
        case "esc":   bytes = [0x1b]
        default: return
        }
        s.sendInput(Data(bytes))
    }

    /// Improve a draft prompt (standalone helper, not tied to a session/project).
    /// Falls back to the original text on failure. Completion runs on the main queue.
    func remoteImprove(text: String, completion: @escaping (String) -> Void) {
        PromptImprover.improve(text) { improved in completion(improved ?? text) }
    }

    /// Whether the agent is actively working (drives the phone's typing indicator).
    func remoteBusy(sessionID: String) -> Bool {
        guard let sid = UUID(uuidString: sessionID), let s = sessions.first(where: { $0.id == sid }) else { return false }
        return s.isWorking
    }

    /// Flat session list for the remote client.
    func remoteSessions() -> [[String: Any]] {
        sessions.map { session in
            [
                "id": session.id.uuidString,
                "title": session.title,
                "agent": session.agent.rawValue,
                "projectID": session.projectID.uuidString,
                "projectName": projects.first { $0.id == session.projectID }?.name ?? "",
                "running": session.isRunning,
                "needsApproval": session.needsApproval,
                // Surfaced on the phone: being told an agent is capped (and when it
                // frees up) matters most precisely when you're away from the Mac.
                "limit": session.usageLimit?.badgeText ?? "",
            ]
        }
    }

    /// Token usage for the phone's Usage screen. Requested on demand (not pushed
    /// with every sessions update) so we don't touch transcripts on every refresh.
    func remoteUsage() -> [String: Any] {
        let rows = sessions.filter { $0.agent.isAgent }
            .map { (target: UsageTarget($0), usage: UsageReader.usage(for: UsageTarget($0))) }
            .filter { !$0.usage.isEmpty }
            .sorted { $0.usage.weightedTokens > $1.usage.weightedTokens }
        let total = rows.reduce(SessionUsage()) { $0 + $1.usage }
        return [
            "total": encodeUsage(total),
            "sessions": rows.map { row in
                var d = encodeUsage(row.usage)
                d["id"] = row.target.id.uuidString
                d["title"] = row.target.title
                d["agent"] = row.target.agent.rawValue
                return d
            },
        ]
    }

    private func encodeUsage(_ u: SessionUsage) -> [String: Any] {
        [
            "weighted": u.weightedTokens,
            "total": u.totalTokens,
            "output": u.outputTokens,
            "freshInput": u.freshInputTokens,
            "cacheRead": u.cacheReadTokens,
            "models": u.models,
        ]
    }

    /// Number of sessions currently blocked on a permission prompt.
    var sessionsNeedingApproval: [TerminalSession] { sessions.filter { $0.needsApproval } }

    /// Surfaces "needs approval" via the Dock (badge count + attention bounce)
    /// so the user knows even when the app isn't focused. In-app, the sidebar
    /// flags the specific session.
    private func updateApprovalAlerts(triggeredBy session: TerminalSession) {
        let count = sessionsNeedingApproval.count
        NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        if session.needsApproval {
            NSApp.requestUserAttention(.criticalRequest)
        }
    }

    // MARK: Comms

    private func startComms() {
        comms.sessionsProvider = { [weak self] in self?.descriptors() ?? [] }
        comms.projectNames = { [weak self] in
            Dictionary(uniqueKeysWithValues: (self?.projects ?? []).map { ($0.id, $0.name) })
        }
        comms.deliver = { [weak self] message in self?.deliver(message) }
        comms.runInTerminal = { [weak self] id, command in self?.runInTerminal(id, command: command) }
        comms.terminalScreen = { [weak self] id in self?.terminalScreen(id) ?? "" }
        comms.spawnAgent = { [weak self] caller, kind, name, model, mcp in self?.spawnAgent(from: caller, kind: kind, name: name, model: model, mcp: mcp) }
        comms.setAgentModel = { [weak self] id, model in
            guard let self, let session = self.sessions.first(where: { $0.id == id }) else { return }
            self.setSessionModel(session, to: model)
        }
        comms.renameAgent = { [weak self] id, newName in
            guard let self, let session = self.sessions.first(where: { $0.id == id }) else { return }
            self.renameSession(session, to: newName)
        }
        comms.deleteAgent = { [weak self] id in
            guard let self, let session = self.sessions.first(where: { $0.id == id }) else { return }
            self.closeSession(session)
        }
        comms.wakeAgent = { [weak self] id in self?.wakeSessionByID(id) ?? "error: unavailable" }
        comms.scheduleTask = { [weak self] caller, recipient, name, prompt, every, at in
            self?.scheduleTask(from: caller, recipientID: recipient, name: name, prompt: prompt, every: every, at: at) ?? "error: unavailable"
        }
        comms.listScheduled = { [weak self] caller in self?.listScheduled(from: caller) ?? [] }
        comms.cancelScheduled = { [weak self] caller, name in self?.cancelScheduled(from: caller, name: name) ?? "error: unavailable" }
        comms.createAlert = { [weak self] caller, recipient, name, check, every, instructions, repeatEvery in
            self?.createAlert(from: caller, recipientID: recipient, name: name, check: check, every: every, instructions: instructions, repeatEvery: repeatEvery) ?? "error: unavailable"
        }
        comms.listAlerts = { [weak self] caller in self?.listAlerts(from: caller) ?? [] }
        comms.deleteAlert = { [weak self] caller, name in self?.deleteAlert(from: caller, name: name) ?? "error: unavailable" }
        comms.setScheduledAgent = { [weak self] caller, name, recipient in
            self?.setScheduledAgent(from: caller, name: name, recipientID: recipient) ?? "error: unavailable"
        }
        socketServer.onConnect = { [weak self] connection, sessionIDString in
            guard let sessionID = UUID(uuidString: sessionIDString) else { return }
            Task { @MainActor in self?.comms.register(connection, sessionID: sessionID) }
        }
        socketServer.start()
    }

    /// All sessions (agents + terminals). The router filters per tool: peers/
    /// messaging see only agents; the terminal tools see only terminals.
    private func descriptors() -> [SessionDescriptor] {
        sessions.map {
            SessionDescriptor(id: $0.id, name: $0.title, agent: $0.agent, projectID: $0.projectID, isRunning: $0.isRunning)
        }
    }

    /// Runs a command in a plain terminal session (agent-driven, user-visible).
    private func runInTerminal(_ id: UUID, command: String) {
        sessions.first { $0.id == id }?.runCommand(command)
    }

    /// Current on-screen text of a session (for an agent to read terminal output).
    private func terminalScreen(_ id: UUID) -> String {
        sessions.first { $0.id == id }?.currentScreen() ?? ""
    }

    /// Delivers a message live if the recipient is running and idle; otherwise it
    /// waits in the inbox and is flushed when the session next goes idle (always
    /// readable via `read_inbox`). A message NEVER wakes a slept agent — sleeping
    /// is a deliberate, user-only action now, so a peer can't un-idle it; the
    /// message just queues until you wake it.
    private func deliver(_ message: CommsMessage) {
        guard let recipient = sessions.first(where: { $0.id == message.to }) else { return }
        if recipient.isRunning, recipient.isIdle {
            inject(message, into: recipient)
        }
        // Running-but-busy OR asleep → stays queued; flushed when the recipient
        // is next idle (busy) or when you wake it (asleep).
    }

    /// Injects the oldest pending message when a session becomes idle. One per
    /// idle transition, so the agent processes each before the next arrives.
    @discardableResult
    private func flushPending(to session: TerminalSession) -> Bool {
        guard let message = comms.pendingMessages(for: session.id).first else { return false }
        inject(message, into: session)
        return true
    }

    /// A session just went busy→idle: close out a scheduled task it was running,
    /// then hand it ONE next thing — a waiting peer message first, otherwise a
    /// waiting scheduled task (never both at once; the other goes next idle).
    private func sessionBecameIdle(_ session: TerminalSession) {
        finishMessageRun(for: session)
        if !flushPending(to: session) { pumpMessageRuns(for: session) }
    }

    private func inject(_ message: CommsMessage, into session: TerminalSession) {
        // Frame it clearly as a PEER message with reply instructions, so the
        // recipient replies via send_message instead of answering in its terminal.
        let framed = "[Nexus] Peer agent \"\(message.fromName)\" sent you a message. "
            + "If a reply is needed, respond to THEM with the send_message tool (to: \"\(message.fromName)\") — "
            + "do not answer here in your terminal. Their message: \(message.content)"
        session.inject(framed)
        comms.markDelivered(message.id, for: session.id)
    }

    // MARK: Scheduled tasks

    /// How many sessions to bring up per batch, and the gap between batches, when
    /// resuming a cluster on launch. Small batches with a gap let each wave's MCP
    /// servers (nexus, browser, …) finish initializing before the next
    /// wave — a big simultaneous cold-start was losing Claude's 30s MCP handshake
    /// race for heavy servers, and spiking memory all at once.
    private let resumeBatchSize = 3
    private let resumeBatchInterval: TimeInterval = 5

    /// Starts `sessions` in small batches spaced by `resumeBatchInterval`. The
    /// first batch starts immediately; later batches are scheduled on the main
    /// queue. `start()` is idempotent, so a session woken meanwhile (e.g. by
    /// selection) is simply skipped when its batch fires.
    private func staggeredResume(_ sessions: [TerminalSession]) {
        guard !sessions.isEmpty else { return }
        var batchIndex = 0
        var i = 0
        while i < sessions.count {
            let batch = Array(sessions[i..<min(i + resumeBatchSize, sessions.count)])
            let delay = Double(batchIndex) * resumeBatchInterval
            if delay == 0 {
                batch.forEach { $0.start() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard self != nil else { return }
                    batch.forEach { $0.start() }
                }
            }
            i += resumeBatchSize
            batchIndex += 1
        }
    }

    /// Samples total cost-weighted tokens across all agent sessions on a cadence,
    /// logging a `usage.totalSample` event. The Metrics chart diffs consecutive
    /// samples into a per-interval rate — a dormant session's transcript doesn't
    /// grow, so the delta cleanly reflects tokens actually consumed. Cheap:
    /// UsageReader caches by transcript file size, so unchanged sessions cost a
    /// `stat` and nothing more.
    private var tokenSampleTick = 0
    private let tokenSampleEveryNTicks = 20   // ~10 min at 30s ticks

    private func maybeSampleTokenUsage() {
        tokenSampleTick += 1
        guard tokenSampleTick == 1 || tokenSampleTick % tokenSampleEveryNTicks == 0 else { return }
        let targets = sessions.filter { $0.agent.isAgent }.map(UsageTarget.init)
        guard !targets.isEmpty else { return }
        Task.detached(priority: .utility) {
            let total = targets.reduce(0) { $0 + UsageReader.usage(for: $1).weightedTokens }
            await MainActor.run {
                MetricsStore.record(MetricEvent(category: "usage", type: "totalSample", weightedTokens: total))
            }
        }
    }

    private func startScheduler() {
        scheduleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkSchedules()
                self?.checkAlerts()
                self?.checkUsageLimits()
                self?.reconcileDeadSessions()
                self?.maybeSampleTokenUsage()
            }
        }
    }

    /// Watches network reachability. When connectivity returns after being down,
    /// re-fires any scheduled runs that were held back for lack of it.
    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in
                guard let self else { return }
                let cameBack = available && !self.networkAvailable
                self.networkAvailable = available
                if cameBack { self.fireNetworkPending() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "nexus.network-monitor"))
        pathMonitor = monitor
    }

    /// Fires every task waiting on the network now that it's back.
    private func fireNetworkPending() {
        let pending = scheduledTasks.filter { $0.enabled && $0.awaitsNetwork }
        guard !pending.isEmpty else { return }
        MetricsStore.record(MetricEvent(category: "schedule", type: "networkResumed", detail: "\(pending.count) task(s)"))
        for task in pending { fireSchedule(task.id) }
    }

    /// Appends a run/deferral to the history log (newest first), capped so the
    /// file stays small.
    private func recordHistory(_ record: ScheduledRunRecord) {
        scheduledHistory.insert(record, at: 0)
        if scheduledHistory.count > 300 {
            scheduledHistory.removeLast(scheduledHistory.count - 300)
        }
        historyStore.save(scheduledHistory)
    }

    // MARK: Memory management (fully manual — no auto-dormant)
    //
    // Nexus never sleeps an agent on its own, and agents cannot sleep each other
    // or themselves — the user is the only one who sleeps an agent, via the HUD
    // sleep button (`sleepSession`). We still watch macOS memory pressure, but
    // ONLY to record it for visibility (Metrics). Trade-off: without an auto-shed
    // safety net, sustained pressure can let jetsam kill a session, so keep an
    // eye on the count when it's tight.
    private var memoryPressureSource: DispatchSourceMemoryPressure?

    private func startMemoryPressureGuard() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.recordMemoryPressure() }
        }
        source.resume()
        memoryPressureSource = source
    }

    // MARK: Memory guard (see `MemoryGuard`)

    private var memoryTimer: Timer?
    private var memoryWarnedAt: [UUID: Date] = [:]
    private var memoryStoppedAt = Date.distantPast

    private func startMemoryGuard() {
        memoryTimer = Timer.scheduledTimer(withTimeInterval: MemoryGuard.checkInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMemory() }
        }
    }

    private func checkMemory() {
        guard MemoryGuard.warns || MemoryGuard.stops, let reading = MemoryGuard.read() else { return }
        switch MemoryGuard.severity(reading) {
        case .ok: return
        case .critical where MemoryGuard.stops: stopLargestAgentProcess()
        case .warning, .critical: if MemoryGuard.warns { warnHeaviestAgents(reading) }
        }
    }

    private func warnHeaviestAgents(_ reading: MemoryGuard.Reading) {
        let now = Date()
        let heavy = resourceMonitor.current.perSession
            .filter { $0.value.memoryMB >= MemoryGuard.heavyAgentMB }
            .sorted { $0.value.memoryMB > $1.value.memoryMB }.prefix(3)
        for (id, usage) in heavy where now.timeIntervalSince(memoryWarnedAt[id] ?? .distantPast) >= MemoryGuard.warnCooldown {
            guard let session = sessions.first(where: { $0.id == id }), session.agent.isAgent, session.isRunning else { continue }
            memoryWarnedAt[id] = now
            sendNotice(to: session, name: "Low memory", text: "[Nexus] This Mac is low on memory (\(reading.freePercent)% free, \(String(format: "%.1f", reading.swapGB)) GB swapped) and your session is using about \(Int(usage.memoryMB)) MB. This is automated, not the user. Shut down anything you started and no longer need: dev servers, emulators, browsers, watchers. No reply needed.")
        }
    }

    private func stopLargestAgentProcess() {
        let now = Date()
        guard now.timeIntervalSince(memoryStoppedAt) >= MemoryGuard.stopCooldown else { return }
        let processes = resourceMonitor.current.backgroundProcesses
        guard let pid = MemoryGuard.victim(among: processes.map { (id: $0.pid, command: $0.command, memoryMB: $0.memoryMB) }),
              let process = processes.first(where: { $0.pid == pid }) else { return }
        memoryStoppedAt = now
        // The list can be 30s old; make sure the number still means this process.
        ResourceMonitor.stillRunning(process) { [weak self] same in
            guard same, let self else { return }
            kill(process.pid, SIGTERM)
            self.resourceMonitor.refreshNow()
            MetricsStore.record(MetricEvent(category: "resource", type: "memoryStop", sessionID: process.sessionID, detail: "\(Int(process.memoryMB)) MB"))
            guard let session = self.sessions.first(where: { $0.id == process.sessionID }) else { return }
            self.sendNotice(to: session, name: "Process stopped", text: "[Nexus] This Mac was about to run out of memory, so Nexus stopped the largest process you had started: \(process.command.prefix(200)) (PID \(process.pid), \(Int(process.memoryMB)) MB). This is automated, not the user. Don't restart it unless you need it. No reply needed.")
        }
    }

    /// Queues an automated note the way an alert is delivered: when the agent is
    /// next free, never on top of what it is doing.
    private func sendNotice(to session: TerminalSession, name: String, text: String) {
        messageRuns.append(MessageRun(taskID: UUID(), taskName: name, projectID: session.projectID,
                                      agent: session.agent, sessionID: session.id, firedAt: Date(), alertText: text))
        pumpMessageRuns(for: session)
    }

    /// Records a memory-pressure event (for the Metrics view). Does NOT sleep any
    /// agent — sleeping is manual now.
    private func recordMemoryPressure() {
        let running = sessions.filter { $0.agent.isAgent && $0.isRunning }.count
        MetricsStore.record(MetricEvent(category: "resource", type: "memoryPressure", detail: "\(running) agents running"))
    }

    /// Wake any rate-limited agent whose limit has reset. Without this a session that
    /// hits the cap while you're away just sits there until you notice it by hand.
    private func checkUsageLimits() {
        guard AutoResume.isEnabled else { return }
        for session in sessions where session.agent.isAgent {
            session.autoResumeAfterLimit()
        }
    }

    /// Catches sessions Nexus still thinks are `.running` but whose process is
    /// actually dead (jetsam-killed with the exit event missed) — otherwise they
    /// wedge forever, unwakeable, frozen on claude's resume screen. One `ps`
    /// call; a dead-or-zombie pid drops the session to `.dormant` so it revives
    /// on the next select/message.
    private func reconcileDeadSessions() {
        let running = sessions.filter { $0.isRunning }
        let pidToSession: [pid_t: TerminalSession] = Dictionary(
            uniqueKeysWithValues: running.compactMap { s in s.pid.map { ($0, s) } }
        )
        guard !pidToSession.isEmpty else { return }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-axo", "pid,state"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        guard (try? proc.run()) != nil else { return }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()

        var state: [pid_t: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n").dropFirst() {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            if f.count >= 2, let pid = pid_t(f[0]) { state[pid] = String(f[1]) }
        }
        for (pid, session) in pidToSession {
            let s = state[pid]
            let dead = s == nil || s!.hasPrefix("Z")   // gone or zombie
            if dead {
                session.markProcessDead()
                MetricsStore.record(MetricEvent(category: "session", type: "deadReconciled", sessionID: session.id, projectID: session.projectID, agent: session.agent))
            }
        }
    }

    private func checkSchedules() {
        maintainMessageRuns()
        let now = Date()
        for task in scheduledTasks where task.enabled {
            // Regular cadence, OR a one-off catch-up after a usage limit reset.
            let regularDue = task.nextFire <= now
            let retryDue = task.retryAt.map { $0 <= now } ?? false
            if regularDue || retryDue { fireSchedule(task.id) }
        }
    }

    /// Tasks with a run currently in flight — prevents a slow run from
    /// overlapping its own next fire (which could pin two conversations).
    private var runningTasks: Set<UUID> = []

    /// Run a due task HEADLESSLY: spawn `claude -p` / `codex exec` with the
    /// prompt as an argument (guaranteed delivery — no keystroke injection).
    /// Claude runs pin/resume a stable conversation so context accumulates.
    private func fireSchedule(_ taskID: UUID) {
        guard let idx = scheduledTasks.firstIndex(where: { $0.id == taskID }),
              let project = projects.first(where: { $0.id == scheduledTasks[idx].projectID }) else { return }

        // Skip if the previous run of this task is still going.
        guard !runningTasks.contains(taskID) else { return }

        var task = scheduledTasks[idx]
        let now = Date()
        // A regular (cadence) fire advances nextFire; a retry-only fire (nextFire
        // still in the future, retryAt due) does NOT, so the cadence stays put.
        let isRegularFire = task.nextFire <= now
        if isRegularFire {
            var next = task.nextFire
            while next <= now { next = next.addingTimeInterval(task.intervalSeconds) }
            task.nextFire = next
        }
        task.retryAt = nil   // this fire consumes any pending retry

        // No network — don't spawn a doomed run; hold it and let the path
        // monitor re-fire it when connectivity returns. Record the deferral once
        // (on the false→true transition) so history isn't spammed while offline.
        if !networkAvailable {
            let firstDefer = !task.awaitsNetwork
            task.awaitsNetwork = true
            scheduledTasks[idx] = task
            saveScheduled()
            if firstDefer {
                recordHistory(ScheduledRunRecord(
                    taskID: task.id, taskName: task.name, projectID: project.id, agent: task.agent,
                    firedAt: now, finishedAt: now, status: .networkDeferred,
                    detail: "no network — will run when connectivity is back"))
                MetricsStore.record(MetricEvent(category: "schedule", type: "networkDeferred", projectID: project.id, agent: task.agent, detail: task.name))
            }
            return
        }
        task.awaitsNetwork = false   // this fire consumes any pending network-wait
        scheduledTasks[idx] = task
        saveScheduled()

        MetricsStore.record(MetricEvent(
            category: "schedule", type: isRegularFire ? "fired" : "retried", projectID: project.id, agent: task.agent, detail: task.name
        ))

        let firedAt = now
        runningTasks.insert(taskID)

        // Message delivery: hand the prompt to the task's recipient agent in its
        // live Nexus session. Only legacy tasks (no recipient) — or one whose
        // recipient has since been deleted — fall through to the headless runner.
        if let targetID = task.targetSessionID {
            if let target = sessions.first(where: { $0.id == targetID }), target.agent.isAgent {
                messageRuns.append(MessageRun(taskID: task.id, taskName: task.name, projectID: project.id,
                                              agent: target.agent, sessionID: target.id, firedAt: firedAt))
                pumpMessageRuns(for: target)
                return
            }
            MetricsStore.record(MetricEvent(category: "schedule", type: "recipientMissing", projectID: project.id, agent: task.agent, detail: task.name))
        }

        ScheduledRunner.run(task: task, projectDir: project.directoryURL) { [weak self] result in
            guard let self, let i = self.scheduledTasks.firstIndex(where: { $0.id == taskID }) else {
                self?.runningTasks.remove(taskID); return
            }
            self.runningTasks.remove(taskID)
            // Persist the pinned conversation id (first run) so later fires resume it.
            if let cid = result.conversationID, self.scheduledTasks[i].conversationID != cid {
                self.scheduledTasks[i].conversationID = cid
            }
            let finishedAt = Date()
            let summary = result.summary.isEmpty ? nil : result.summary
            switch result.outcome {
            case .completed:
                MetricsStore.record(MetricEvent(category: "schedule", type: "completed", projectID: project.id, agent: task.agent, detail: task.name))
                self.recordHistory(ScheduledRunRecord(
                    taskID: task.id, taskName: task.name, projectID: project.id, agent: task.agent,
                    firedAt: firedAt, finishedAt: finishedAt, status: .completed, detail: summary))
            case .failed:
                MetricsStore.record(MetricEvent(category: "schedule", type: "failed", projectID: project.id, agent: task.agent, detail: task.name))
                self.recordHistory(ScheduledRunRecord(
                    taskID: task.id, taskName: task.name, projectID: project.id, agent: task.agent,
                    firedAt: firedAt, finishedAt: finishedAt, status: .failed, detail: summary))
            case .usageLimited(let resetAt):
                // Hit the cap — retry right after it lifts (or in ~30 min if the
                // CLI printed no reset time). Doesn't disturb the regular cadence.
                let retry = (resetAt ?? Date().addingTimeInterval(1800)).addingTimeInterval(30)
                self.scheduledTasks[i].retryAt = retry
                let fmt = DateFormatter(); fmt.dateFormat = "EEE h:mm a"
                MetricsStore.record(MetricEvent(category: "schedule", type: "usageLimited", projectID: project.id, agent: task.agent, detail: "\(task.name) · retry \(fmt.string(from: retry))"))
                self.recordHistory(ScheduledRunRecord(
                    taskID: task.id, taskName: task.name, projectID: project.id, agent: task.agent,
                    firedAt: firedAt, finishedAt: finishedAt, status: .usageLimited,
                    detail: "hit the cap · retry \(fmt.string(from: retry))"))
            case .networkUnavailable:
                // Lost the network mid-run — hold it for the path monitor to
                // re-fire, same as a pre-fire offline check.
                self.scheduledTasks[i].awaitsNetwork = true
                MetricsStore.record(MetricEvent(category: "schedule", type: "networkDeferred", projectID: project.id, agent: task.agent, detail: task.name))
                self.recordHistory(ScheduledRunRecord(
                    taskID: task.id, taskName: task.name, projectID: project.id, agent: task.agent,
                    firedAt: firedAt, finishedAt: finishedAt, status: .networkDeferred,
                    detail: "network dropped during the run — will retry when it's back"))
            }
            self.saveScheduled()
        }
    }

    private func saveScheduled() { scheduledStore.save(scheduledTasks) }

    // MARK: Scheduled tasks — message delivery

    /// One fire of a message-delivered task, from "due" until its recipient
    /// agent finishes the turn. In-memory only (a fire queued at quit is dropped).
    private struct MessageRun {
        let taskID: UUID
        let taskName: String
        let projectID: UUID
        let agent: AgentKind
        let sessionID: UUID
        let firedAt: Date
        /// Set for an ALERT ping (then `taskID` is the alert's id): the exact text
        /// to deliver. nil = a scheduled task, whose prompt is read at delivery.
        var alertText: String? = nil
        var injectedAt: Date?          // nil = still waiting for the agent
        var notedQueued = false        // a "queued" history row was written
    }
    private var messageRuns: [MessageRun] = []

    /// Who a task is delivered to, for the UI and `list_scheduled`.
    func scheduleRecipientLabel(_ task: ScheduledTask) -> String {
        guard let targetID = task.targetSessionID else { return "headless (legacy)" }
        return sessions.first { $0.id == targetID }?.title ?? "headless (recipient deleted)"
    }

    /// Delivers the oldest waiting scheduled task to `session` if it can take
    /// one now. One at a time per agent: while a delivered task is still in
    /// flight, later ones wait. A sleeping/exited agent is woken — the message
    /// is then injected when it boots to idle (`sessionBecameIdle`).
    private func pumpMessageRuns(for session: TerminalSession) {
        guard !messageRuns.contains(where: { $0.sessionID == session.id && $0.injectedAt != nil }),
              let i = messageRuns.firstIndex(where: { $0.sessionID == session.id }) else { return }
        let run = messageRuns[i]

        // Framed so the agent treats it as automated, not a live user turn.
        let framed: String
        if let alertText = run.alertText {
            framed = alertText
        } else if let task = scheduledTasks.first(where: { $0.id == run.taskID }) {
            framed = "[Nexus] Scheduled task \"\(task.name)\" (\(task.cadence)) is due. "
                + "This is an automated recurring instruction, not a live message from the user — carry it out now:\n\n\(task.prompt)"
        } else {
            // Cancelled while it waited — drop it quietly.
            messageRuns.remove(at: i)
            runningTasks.remove(run.taskID)
            pumpMessageRuns(for: session)
            return
        }

        if !session.isRunning {
            session.restart()
            session.markActive()
            noteQueued(at: i, "woke agent '\(session.title)' — delivering once it's up")
            return
        }
        guard session.isIdle, !session.needsApproval else {
            noteQueued(at: i, "agent '\(session.title)' is busy — delivering when it's idle")
            return
        }

        session.inject(framed)
        messageRuns[i].injectedAt = Date()
        MetricsStore.record(MetricEvent(category: run.alertText == nil ? "schedule" : "alert", type: "delivered", sessionID: session.id, projectID: run.projectID, agent: run.agent, detail: run.taskName))
    }

    private func noteQueued(at index: Int, _ detail: String) {
        guard !messageRuns[index].notedQueued else { return }
        messageRuns[index].notedQueued = true
        let run = messageRuns[index]
        guard run.alertText == nil else { return }   // alerts aren't in task history
        recordHistory(ScheduledRunRecord(
            taskID: run.taskID, taskName: run.taskName, projectID: run.projectID, agent: run.agent,
            firedAt: run.firedAt, finishedAt: run.firedAt, status: .queued, detail: detail))
    }

    /// The recipient went idle after a delivered task — that turn is over.
    /// `minAge` ignores the idle blip from the paste itself landing.
    private func finishMessageRun(for session: TerminalSession, minAge: TimeInterval = 3) {
        guard let i = messageRuns.firstIndex(where: { $0.sessionID == session.id && $0.injectedAt != nil }),
              let injectedAt = messageRuns[i].injectedAt,
              Date().timeIntervalSince(injectedAt) >= minAge else { return }
        // Capped mid-task: Nexus's auto-resume nudges the agent to continue after
        // the reset, so this isn't lost — but it didn't complete on this fire.
        if session.usageLimit != nil {
            endMessageRun(at: i, status: .usageLimited, type: "usageLimited",
                          detail: "agent '\(session.title)' hit its usage limit — it's nudged to continue after the reset")
        } else {
            endMessageRun(at: i, status: .completed, type: "completed", detail: "handled by agent '\(session.title)'")
        }
    }

    private func endMessageRun(at index: Int, status: ScheduledRunRecord.Status, type: String, detail: String) {
        let run = messageRuns.remove(at: index)
        runningTasks.remove(run.taskID)
        guard run.alertText == nil else {
            MetricsStore.record(MetricEvent(category: "alert", type: type, sessionID: run.sessionID, projectID: run.projectID, agent: run.agent, detail: run.taskName))
            return
        }
        MetricsStore.record(MetricEvent(category: "schedule", type: type, sessionID: run.sessionID, projectID: run.projectID, agent: run.agent, detail: run.taskName))
        recordHistory(ScheduledRunRecord(
            taskID: run.taskID, taskName: run.taskName, projectID: run.projectID, agent: run.agent,
            firedAt: run.firedAt, finishedAt: Date(), status: status, detail: detail))
    }

    /// Safety net on the 30s scheduler tick, so a run can never wedge its task:
    /// fails runs whose agent was deleted or died mid-task, closes out a finished
    /// run whose idle transition was missed, and retries delivery of waiting ones.
    private func maintainMessageRuns() {
        guard !messageRuns.isEmpty else { return }
        for run in messageRuns {
            guard let i = messageRuns.firstIndex(where: { $0.taskID == run.taskID && $0.firedAt == run.firedAt }) else { continue }
            guard let session = sessions.first(where: { $0.id == run.sessionID }) else {
                endMessageRun(at: i, status: .failed, type: "failed", detail: "recipient agent was deleted before the task ran")
                continue
            }
            if run.injectedAt != nil {
                if !session.isRunning {
                    endMessageRun(at: i, status: .failed, type: "failed", detail: "agent '\(session.title)' stopped before finishing the task")
                } else if session.isIdle {
                    finishMessageRun(for: session, minAge: 60)
                }
            }
        }
        for sessionID in Set(messageRuns.filter { $0.injectedAt == nil }.map(\.sessionID)) {
            if let session = sessions.first(where: { $0.id == sessionID }) { pumpMessageRuns(for: session) }
        }
    }

    /// Tool: create a recurring task. `every` = daily/hourly/30m/2h/1d/1w; `at` =
    /// optional "HH:mm" for day-aligned first run.
    func scheduleTask(from callerID: UUID, recipientID: UUID, name: String, prompt: String, every: String, at: String?, model: String? = nil) -> String {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return "error: unknown caller" }
        // The agent that gets messaged on each fire: the caller, or a peer it chose.
        guard let recipient = sessions.first(where: { $0.id == recipientID }),
              recipient.projectID == caller.projectID, recipient.agent.isAgent else {
            return "error: the recipient must be an agent in this project"
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return "error: provide a name" }
        guard !prompt.trimmingCharacters(in: .whitespaces).isEmpty else { return "error: provide a prompt" }
        guard let interval = ScheduleParser.interval(from: every) else {
            return "error: couldn't read schedule '\(every)'. Use e.g. daily, hourly, 30m, 2h, 1d, 1w."
        }
        guard scheduledTasks.filter({ $0.projectID == caller.projectID }).count < 20 else {
            return "error: this project already has the max (20) scheduled tasks."
        }
        let kind: AgentKind = recipient.agent
        // `model` only matters if the task ever falls back to a headless run (its
        // recipient was deleted); a messaged agent runs on its own model.
        let requested = model?.trimmingCharacters(in: .whitespaces) ?? ""
        let taskModel: String? = requested.isEmpty ? (kind == .claude ? "sonnet" : nil) : requested
        let first = ScheduleParser.firstFire(interval: interval, at: at)
        let task = ScheduledTask(projectID: caller.projectID, name: cleanName, prompt: prompt,
                                 agent: kind, intervalSeconds: interval, firstFire: first, model: taskModel,
                                 targetSessionID: recipient.id)
        scheduledTasks.append(task)
        saveScheduled()
        MetricsStore.record(MetricEvent(category: "schedule", type: "created", projectID: caller.projectID, agent: kind, detail: cleanName))

        let fmt = DateFormatter()
        fmt.dateFormat = "EEE MMM d 'at' h:mm a"
        let who = recipient.id == caller.id ? "you" : "agent '\(recipient.title)'"
        return "Scheduled '\(cleanName)' \(task.cadence); first run \(fmt.string(from: first)). Each fire is delivered as a message to \(who) (woken if asleep, queued until idle if busy)."
    }

    func listScheduled(from callerID: UUID) -> [[String: Any]] {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return [] }
        let fmt = ISO8601DateFormatter()
        return scheduledTasks.filter { $0.projectID == caller.projectID }.map {
            ["name": $0.name, "cadence": $0.cadence, "nextRun": fmt.string(from: $0.nextFire),
             "enabled": $0.enabled, "prompt": $0.prompt, "agent": scheduleRecipientLabel($0)]
        }
    }

    func cancelScheduled(from callerID: UUID, name: String) -> String {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return "error: unknown caller" }
        let before = scheduledTasks.count
        scheduledTasks.removeAll {
            $0.projectID == caller.projectID && $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
        guard scheduledTasks.count < before else { return "no scheduled task named '\(name)' in this project" }
        saveScheduled()
        MetricsStore.record(MetricEvent(category: "schedule", type: "cancelled", projectID: caller.projectID, detail: name))
        return "cancelled scheduled task '\(name)'"
    }

    /// Tool: re-point a task in the caller's project at another agent (the caller
    /// or a peer). Prompt, cadence and next run are untouched. A fire already
    /// queued/in flight stays with the old recipient; the next one uses the new.
    func setScheduledAgent(from callerID: UUID, name: String, recipientID: UUID) -> String {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return "error: unknown caller" }
        guard let recipient = sessions.first(where: { $0.id == recipientID }),
              recipient.projectID == caller.projectID, recipient.agent.isAgent else {
            return "error: the recipient must be an agent in this project"
        }
        let matches = scheduledTasks.indices.filter {
            scheduledTasks[$0].projectID == caller.projectID &&
            scheduledTasks[$0].name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        }
        guard !matches.isEmpty else { return "no scheduled task named '\(name)' in this project" }
        for i in matches {
            scheduledTasks[i].targetSessionID = recipient.id
            scheduledTasks[i].agent = recipient.agent
        }
        saveScheduled()
        MetricsStore.record(MetricEvent(category: "schedule", type: "reassigned", sessionID: caller.id, projectID: caller.projectID, agent: recipient.agent, detail: name))
        let who = recipient.id == caller.id ? "you" : "agent '\(recipient.title)'"
        return "scheduled task '\(name)' will now be delivered to \(who)"
    }

    // MARK: Alerts (agent-defined conditions that ping an agent)

    private func saveAlerts() { alertStore.save(alerts) }

    func alertRecipientLabel(_ alert: AgentAlert) -> String {
        sessions.first { $0.id == alert.targetSessionID }?.title ?? "recipient deleted — paused"
    }

    /// Runs every due alert's check (off-main, no model usage). Called on the
    /// 30s scheduler tick. An alert whose recipient is gone is simply skipped.
    private func checkAlerts() {
        let now = Date()
        for alert in alerts where alert.enabled && alert.nextCheck <= now && !runningAlerts.contains(alert.id) {
            guard let project = projects.first(where: { $0.id == alert.projectID }),
                  sessions.contains(where: { $0.id == alert.targetSessionID }) else { continue }
            runningAlerts.insert(alert.id)
            let id = alert.id
            AlertRunner.run(check: alert.check, in: project.directoryURL) { [weak self] triggered, output in
                self?.alertChecked(id, triggered: triggered, output: output)
            }
        }
    }

    /// A check finished. Pings on a false→true edge (or again after
    /// `repeatSeconds` while it stays true); a false result re-arms it.
    private func alertChecked(_ id: UUID, triggered: Bool, output: String) {
        runningAlerts.remove(id)
        guard let i = alerts.firstIndex(where: { $0.id == id }) else { return }
        let now = Date()
        alerts[i].lastCheckedAt = now
        alerts[i].lastTriggered = triggered
        alerts[i].nextCheck = now.addingTimeInterval(alerts[i].intervalSeconds)

        if !triggered {
            alerts[i].armed = true
        } else {
            let repeatDue = alerts[i].repeatSeconds.map { gap in
                alerts[i].lastFiredAt.map { now.timeIntervalSince($0) >= gap } ?? true
            } ?? false
            if alerts[i].armed || repeatDue { fireAlert(at: i, output: output) }
        }
        saveAlerts()
    }

    private func fireAlert(at i: Int, output: String) {
        let alert = alerts[i]
        guard let session = sessions.first(where: { $0.id == alert.targetSessionID }), session.agent.isAgent,
              !messageRuns.contains(where: { $0.taskID == alert.id }) else { return }   // one ping in flight at most
        alerts[i].armed = false
        alerts[i].lastFiredAt = Date()
        alerts[i].fireCount += 1

        var text = "[Nexus] Alert \"\(alert.name)\" triggered. This is an automated ping from an alert an agent set up for you "
            + "(Nexus ran its check and it succeeded) — not a live message from the user."
        if !alert.instructions.isEmpty { text += " What to do: \(alert.instructions)" }
        text += "\n\nCheck: \(alert.check)"
        if !output.isEmpty { text += "\nOutput:\n\(output)" }

        MetricsStore.record(MetricEvent(category: "alert", type: "fired", sessionID: session.id, projectID: alert.projectID, agent: session.agent, detail: alert.name))
        messageRuns.append(MessageRun(taskID: alert.id, taskName: alert.name, projectID: alert.projectID,
                                      agent: session.agent, sessionID: session.id, firedAt: Date(), alertText: text))
        pumpMessageRuns(for: session)
    }

    /// Tool: create an alert in the caller's project.
    func createAlert(from callerID: UUID, recipientID: UUID, name: String, check: String, every: String, instructions: String?, repeatEvery: String?) -> String {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return "error: unknown caller" }
        guard let recipient = sessions.first(where: { $0.id == recipientID }),
              recipient.projectID == caller.projectID, recipient.agent.isAgent else {
            return "error: the recipient must be an agent in this project"
        }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCheck = check.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return "error: provide a name" }
        guard !cleanCheck.isEmpty else { return "error: provide a check command" }
        guard let interval = ScheduleParser.interval(from: every, minimum: 60) else {
            return "error: couldn't read interval '\(every)'. Use e.g. 1m, 5m, 30m, hourly, 2h, daily."
        }
        var repeatSeconds: TimeInterval?
        if let raw = repeatEvery?.trimmingCharacters(in: .whitespaces), !raw.isEmpty {
            guard let parsed = ScheduleParser.interval(from: raw, minimum: 300) else {
                return "error: couldn't read repeat '\(raw)'. Use e.g. 30m, 2h, 1d — or omit to ping once per episode."
            }
            repeatSeconds = parsed
        }
        let inProject = alerts.filter { $0.projectID == caller.projectID }
        guard !inProject.contains(where: { $0.name.caseInsensitiveCompare(cleanName) == .orderedSame }) else {
            return "error: an alert named '\(cleanName)' already exists here — delete_alert it first to replace it."
        }
        guard inProject.count < 15 else { return "error: this project already has the max (15) alerts." }

        let alert = AgentAlert(id: UUID(), projectID: caller.projectID, name: cleanName, check: cleanCheck,
                               instructions: instructions?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                               intervalSeconds: interval, targetSessionID: recipient.id, repeatSeconds: repeatSeconds,
                               nextCheck: Date(), createdAt: Date())
        alerts.append(alert)
        saveAlerts()
        MetricsStore.record(MetricEvent(category: "alert", type: "created", sessionID: caller.id, projectID: caller.projectID, agent: recipient.agent, detail: cleanName))
        let who = recipient.id == caller.id ? "you" : "agent '\(recipient.title)'"
        let again = repeatSeconds == nil ? "once each time the condition becomes true" : "then again \(alert.repeatSeconds.map { "every \(Int($0 / 60))m" } ?? "") while it stays true"
        return "Alert '\(cleanName)' created: Nexus runs the check \(alert.cadence) in the project folder (first run within ~30s) and pings \(who) when it exits 0 — \(again). Use list_alerts to see its last result."
    }

    func listAlerts(from callerID: UUID) -> [[String: Any]] {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return [] }
        let fmt = ISO8601DateFormatter()
        return alerts.filter { $0.projectID == caller.projectID }.map { a in
            var row: [String: Any] = [
                "name": a.name, "check": a.check, "cadence": a.cadence, "agent": alertRecipientLabel(a),
                "instructions": a.instructions, "timesFired": a.fireCount,
                "lastResult": a.lastTriggered.map { $0 ? "true (condition met)" : "false" } ?? "not checked yet",
            ]
            if let d = a.lastCheckedAt { row["lastChecked"] = fmt.string(from: d) }
            if let d = a.lastFiredAt { row["lastFired"] = fmt.string(from: d) }
            if let r = a.repeatSeconds { row["repeatsEveryMinutes"] = Int(r / 60) }
            return row
        }
    }

    func deleteAlert(from callerID: UUID, name: String) -> String {
        guard let caller = sessions.first(where: { $0.id == callerID }) else { return "error: unknown caller" }
        let before = alerts.count
        alerts.removeAll { $0.projectID == caller.projectID && $0.name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }
        guard alerts.count < before else { return "no alert named '\(name)' in this project" }
        saveAlerts()
        MetricsStore.record(MetricEvent(category: "alert", type: "deleted", sessionID: caller.id, projectID: caller.projectID, detail: name))
        return "deleted alert '\(name)'"
    }

    private func handleSelectionChange() {
        // Can't show the same session in both panes.
        if secondaryID == selectedID { secondaryID = nil }
        guard let session = selectedSession else { return }
        if !session.isRunning { session.restart() }   // dormant OR exited
        session.markActive()   // markActive() saves
    }

    private func saveProjects() {
        projectStore.save(projects)
        remoteServer?.broadcastSessions()   // projects list changed — refresh the phone
    }
    private func saveSessions() {
        sessionStore.save(sessions.map { $0.toPersisted() })
        // The session set changed (add/rename/delete/spawn) — keep the phone live.
        remoteServer?.broadcastSessions()
    }

    /// Terminate every process and persist, on quit.
    private func shutdown() {
        MetricsStore.record(MetricEvent(category: "app", type: "quit", durationMS: Int(Date().timeIntervalSince(launchedAt) * 1000)))
        saveSessions()
        for session in sessions { session.terminate() }
        browserServer.stop()
        resourceMonitor.stop()
        memoryTimer?.invalidate()
        remoteServer?.stop()
    }
}
