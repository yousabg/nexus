import Foundation

/// Tracks CPU/memory usage of Nexus's own process tree — every session's
/// shell and its subprocesses (Bash tool calls, subagents), the `nexus-mcp`
/// relays, and the browser-automation node/Chrome tree — so a repeat of a
/// prior app silently burning resources without being noticed can't happen
/// invisibly here.
///
/// Sampled via `ps`, not libproc/FFI: one `ps -axo pid,ppid,pcpu,rss` per
/// tick gives the whole system's process table; walking `ppid` chains from a
/// root PID collects that root's full descendant subtree, so summing
/// `pcpu`/`rss` across it captures subprocess usage too, not just the
/// top-level shell.
@MainActor
final class ResourceMonitor: ObservableObject {
    struct Snapshot {
        var appTotalCPU: Double = 0
        var appTotalMemoryMB: Double = 0
        var perSession: [UUID: (cpu: Double, memoryMB: Double)] = [:]
        /// Long-running things agents have started in the background (dev
        /// servers, watchers, ...) — see `Views/BackgroundProcessesPanel.swift`.
        var backgroundProcesses: [BackgroundProcess] = []
    }

    /// One background process discovered under a session's tree, alive long
    /// enough (`minAliveSeconds`) to not just be an in-flight tool call.
    struct BackgroundProcess: Identifiable, Sendable {
        var id: Int32 { pid }
        let pid: Int32
        let sessionID: UUID
        let projectID: UUID
        let agent: AgentKind
        let command: String
        let aliveSeconds: Int
        let cpu: Double
        let memoryMB: Double
    }

    /// Identity Nexus needs to attribute a subtree to a session — injected
    /// so this doesn't have a hard dependency on AppState.
    struct SessionRef: Sendable {
        let id: UUID
        let projectID: UUID
        let agent: AgentKind
        let pid: pid_t
    }

    @Published private(set) var current = Snapshot()

    /// Provided by AppState: identity + PID of every running session.
    var sessionsProvider: () -> [SessionRef] = { [] }

    private var timer: Timer?
    private var tickCount = 0
    /// sessionID -> consecutive ticks over threshold, so a crossing logs
    /// once (latched) rather than firing every tick while it stays high.
    private var overThresholdStreak: [UUID: Int] = [:]
    private var loggedHigh: Set<UUID> = []

    private let tickInterval: TimeInterval = 30
    /// Two consecutive ticks (~60s) before logging, so a one-off spike doesn't count.
    private let sustainedTicks = 2
    /// Every 10th tick (~5 min) records a baseline app-total sample.
    private let baselineEveryNTicks = 10

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Re-samples immediately instead of waiting for the next 30s tick — used
    /// after stopping a process so the panel updates promptly.
    func refreshNow() { tick() }

    /// Stops a background process the user chose to end. SIGTERM first (lets
    /// it clean up); a SIGKILL follows a couple seconds later only if it's
    /// still alive, then a re-sample so the panel reflects it promptly.
    func stop(pid: Int32) {
        kill(pid, SIGTERM)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            self?.refreshNow()
        }
    }

    /// Re-reads the process table and calls back on the main actor with whether
    /// `process`'s PID still belongs to the same command.
    static func stillRunning(_ process: BackgroundProcess, completion: @escaping @MainActor (Bool) -> Void) {
        Task {
            let same = await Task.detached { processTable()?[process.pid]?.command == process.command }.value
            completion(same)
        }
    }

    private func tick() {
        let sessions = sessionsProvider()
        let nexusPID = ProcessInfo.processInfo.processIdentifier
        tickCount += 1
        let isBaselineTick = tickCount % baselineEveryNTicks == 0

        Task { [weak self] in
            let task = Task.detached(priority: .utility) {
                Self.computeUsage(nexusPID: nexusPID, sessions: sessions)
            }
            let computed = await task.value
            guard let result = computed, let self else { return }

            self.current = Snapshot(
                appTotalCPU: result.appTotal.cpu, appTotalMemoryMB: result.appTotal.memoryMB,
                perSession: result.perSession, backgroundProcesses: result.background
            )
            self.checkThresholds(sessions: sessions, perSession: result.perSession)
            if isBaselineTick {
                MetricsStore.record(MetricEvent(
                    category: "resource", type: "appTotalSample",
                    cpuPercent: result.appTotal.cpu, memoryMB: result.appTotal.memoryMB
                ))
            }
        }
    }

    /// Below this, a child process is almost certainly just an in-flight
    /// tool call (a quick `ls`/`grep`/`git status`), not something worth
    /// showing as a manageable "background process."
    private nonisolated static let minAliveSecondsForBackground = 15
    /// Plumbing/helpers agents didn't deliberately background — not worth
    /// showing or offering a Stop for. `nexus-mcp` (our relay), `caffeinate` (Claude Code keeping the Mac awake),
    /// and `playwright-mcp` (the per-session browser MCP node process — note the
    /// hyphen; the installed binary is `.bin/playwright-mcp`).
    private nonisolated static let excludedCommandSubstrings = [
        "nexus-mcp", "caffeinate", "playwright-mcp", "@playwright/mcp",
    ]

    /// Marks Claude Code's own Bash-tool wrapper shell. Anything under one of
    /// these is a tool call in progress (grep, tail -f, a build), NOT a task the
    /// agent deliberately backgrounded — a real `&`'d server detaches and
    /// reparents away, so it still shows.
    private nonisolated static let toolShellMarker = "shell-snapshots"

    private nonisolated static func computeUsage(
        nexusPID: Int32, sessions: [SessionRef]
    ) -> (
        appTotal: (cpu: Double, memoryMB: Double),
        perSession: [UUID: (cpu: Double, memoryMB: Double)],
        background: [BackgroundProcess]
    )? {
        guard let table = processTable() else { return nil }
        let children = childrenMap(table)
        let appTotal = sum(pids: descendants(of: nexusPID, children: children), table: table)
        let perSession = Dictionary(uniqueKeysWithValues: sessions.map { s in
            (s.id, sum(pids: descendants(of: s.pid, children: children), table: table))
        })

        var background: [BackgroundProcess] = []
        for s in sessions {
            let rootPID = Int32(s.pid)
            for pid in descendants(of: s.pid, children: children) where pid != rootPID {
                guard let row = table[pid],
                      row.aliveSeconds >= minAliveSecondsForBackground,
                      !excludedCommandSubstrings.contains(where: row.command.contains),
                      !isUnderToolShell(pid, root: rootPID, table: table) else { continue }
                background.append(BackgroundProcess(
                    pid: pid, sessionID: s.id, projectID: s.projectID, agent: s.agent,
                    command: row.command, aliveSeconds: row.aliveSeconds, cpu: row.cpu, memoryMB: row.rssKB / 1024
                ))
            }
        }
        return (appTotal, perSession, background)
    }

    private func checkThresholds(sessions: [SessionRef], perSession: [UUID: (cpu: Double, memoryMB: Double)]) {
        let threshold = Preferences.highCPUThresholdPercent
        let bySessionID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        var stillOver: Set<UUID> = []

        for (id, usage) in perSession where usage.cpu >= threshold {
            stillOver.insert(id)
            let streak = (overThresholdStreak[id] ?? 0) + 1
            overThresholdStreak[id] = streak
            if streak >= sustainedTicks, !loggedHigh.contains(id) {
                loggedHigh.insert(id)
                let ref = bySessionID[id]
                MetricsStore.record(MetricEvent(
                    category: "resource", type: "highCPU", sessionID: id, projectID: ref?.projectID, agent: ref?.agent,
                    cpuPercent: usage.cpu, memoryMB: usage.memoryMB
                ))
            }
        }
        // Clear the streak/latch for anything that dropped back under threshold.
        for id in overThresholdStreak.keys where !stillOver.contains(id) {
            overThresholdStreak[id] = nil
            loggedHigh.remove(id)
        }
    }

    // MARK: `ps` sampling (pure functions, `nonisolated` so they can run
    // off the main actor inside `Task.detached`)

    private struct ProcRow { let ppid: Int32; let cpu: Double; let rssKB: Double; let aliveSeconds: Int; let command: String }

    private nonisolated static func processTable() -> [Int32: ProcRow]? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        // "command" is last and greedy (may itself contain spaces), so every
        // other field is fixed-position before it.
        proc.arguments = ["-axo", "pid,ppid,pcpu,rss,etime,command"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do { try proc.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }

        var table: [Int32: ProcRow] = [:]
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n").dropFirst() {   // drop the header row
            let fields = line.split(separator: " ", maxSplits: 5, omittingEmptySubsequences: true)
            guard fields.count >= 6,
                  let pid = Int32(fields[0]), let ppid = Int32(fields[1]),
                  let cpu = Double(fields[2]), let rss = Double(fields[3]) else { continue }
            table[pid] = ProcRow(
                ppid: ppid, cpu: cpu, rssKB: rss,
                aliveSeconds: etimeToSeconds(String(fields[4])), command: String(fields[5])
            )
        }
        return table
    }

    /// Parses `ps`'s `etime` column: `MM:SS`, `HH:MM:SS`, or `DD-HH:MM:SS`.
    private nonisolated static func etimeToSeconds(_ raw: String) -> Int {
        var days = 0
        var rest = raw
        if let dash = raw.firstIndex(of: "-") {
            days = Int(raw[raw.startIndex..<dash]) ?? 0
            rest = String(raw[raw.index(after: dash)...])
        }
        let parts = rest.split(separator: ":").compactMap { Int($0) }
        var seconds = days * 86_400
        switch parts.count {
        case 3: seconds += parts[0] * 3_600 + parts[1] * 60 + parts[2]
        case 2: seconds += parts[0] * 60 + parts[1]
        case 1: seconds += parts[0]
        default: break
        }
        return seconds
    }

    /// Whether `pid` (or any ancestor up to the session root) is a Claude
    /// Bash-tool wrapper shell — i.e. this process is part of a tool call, not
    /// a deliberately-backgrounded task.
    private nonisolated static func isUnderToolShell(_ pid: Int32, root: Int32, table: [Int32: ProcRow]) -> Bool {
        var cur = pid
        var hops = 0
        while cur != root, hops < 64, let row = table[cur] {
            if row.command.contains(toolShellMarker) { return true }
            cur = row.ppid
            hops += 1
        }
        return false
    }

    private nonisolated static func childrenMap(_ table: [Int32: ProcRow]) -> [Int32: [Int32]] {
        var map: [Int32: [Int32]] = [:]
        for (pid, row) in table { map[row.ppid, default: []].append(pid) }
        return map
    }

    /// Every descendant of `root`, including `root` itself.
    private nonisolated static func descendants(of root: pid_t, children: [Int32: [Int32]]) -> [Int32] {
        let rootPID = Int32(root)
        var out: [Int32] = [rootPID]
        var stack: [Int32] = [rootPID]
        var seen: Set<Int32> = [rootPID]
        while let next = stack.popLast() {
            for child in children[next] ?? [] where !seen.contains(child) {
                seen.insert(child)
                out.append(child)
                stack.append(child)
            }
        }
        return out
    }

    private nonisolated static func sum(pids: [Int32], table: [Int32: ProcRow]) -> (cpu: Double, memoryMB: Double) {
        var cpu = 0.0, rssKB = 0.0
        for pid in pids {
            guard let row = table[pid] else { continue }
            cpu += row.cpu
            rssKB += row.rssKB
        }
        return (cpu, rssKB / 1024)
    }
}
