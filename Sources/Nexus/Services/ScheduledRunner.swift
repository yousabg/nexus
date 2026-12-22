import Foundation

/// Runs a scheduled task HEADLESSLY — `claude -p` / `codex exec` as a one-shot
/// process, with the prompt passed as a shell-quoted argument.
///
/// This replaces the old approach of typing the prompt into a live agent TUI
/// and simulating Enter, which was fragile: a long multi-line prompt could sit
/// in the composer unsent (the CLI's paste-detection swallowed the injected
/// return), so tasks had to be submitted by hand. Passing the prompt as an
/// argument makes delivery guaranteed. Both CLIs persist and resume one stable
/// conversation per task so context accumulates across fires while continuing
/// to use each CLI's subscription login.
/// How a scheduled run ended. `usageLimited` carries the reset time (if the
/// CLI printed one) so the scheduler can retry the run right after the limit
/// lifts instead of losing it until the next cadence.
enum ScheduledRunOutcome {
    case completed
    case failed
    case usageLimited(resetAt: Date?)
    /// The run couldn't reach the network (e.g. no wifi) — the scheduler defers
    /// it and re-fires when connectivity returns.
    case networkUnavailable
}

/// What a headless run produced: the conversation to persist, how it ended, and
/// a short tail of its output for the run-history view.
struct ScheduledRunResult {
    let conversationID: UUID?
    let outcome: ScheduledRunOutcome
    let summary: String
}

enum ScheduledRunner {
    /// Runs `task` once. Calls back on the main queue with the full result
    /// (conversation id, outcome, and an output summary for history).
    static func run(task: ScheduledTask, projectDir: URL, completion: @escaping (ScheduledRunResult) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = execute(task: task, projectDir: projectDir)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func execute(task: ScheduledTask, projectDir: URL) -> ScheduledRunResult {
        switch task.agent {
        case .claude:   return runClaude(task: task, projectDir: projectDir)
        case .codex:    return runCodex(task: task, projectDir: projectDir)
        case .terminal: return ScheduledRunResult(conversationID: nil, outcome: .failed, summary: "terminal sessions can't be scheduled")
        }
    }

    // MARK: Claude — pinned/resumed conversation for context accumulation

    private static func runClaude(task: ScheduledTask, projectDir: URL) -> ScheduledRunResult {
        let claude = ExecutableLocator.resolve("claude")
        // Reuse the task's conversation if it exists, else pin a fresh one.
        // Existence of the transcript (not a stored flag) decides fresh vs
        // resume, so it's idempotent even if a prior run was interrupted.
        let cid = task.conversationID ?? UUID()
        let resuming = SessionFileLocator.claudeSessionExists(cid)

        var invocation = Shell.quote(claude)
        if resuming {
            invocation += " --resume \(cid.uuidString.lowercased())"
        } else {
            invocation += " --session-id \(cid.uuidString.lowercased())"
        }
        invocation += " -p \(Shell.quote(task.prompt))" + PermissionMode.current.claudeFlags.map { " \($0)" }.joined()
        if let model = task.model, !model.isEmpty {
            invocation += " --model \(Shell.quote(model))"
        }
        let (ok, output) = runShell(invocation, in: projectDir, taskID: task.id)
        return ScheduledRunResult(conversationID: cid, outcome: outcome(ok: ok, output: output), summary: summarize(output))
    }

    // MARK: Codex — persistent headless conversation

    private static func runCodex(task: ScheduledTask, projectDir: URL) -> ScheduledRunResult {
        let codex = ExecutableLocator.resolve("codex")
        let resumeID = task.conversationID.flatMap { TranscriptStore.codexURL($0) == nil ? nil : $0 }
        var invocation = "\(Shell.quote(codex)) exec "
        if resumeID != nil {
            invocation += "resume "
        }
        invocation += "--json --skip-git-repo-check " + PermissionMode.current.codexExecFlags.map(Shell.quote).joined(separator: " ")
        if let model = task.model, !model.isEmpty {
            invocation += " --model \(Shell.quote(model))"
        }
        if let cid = resumeID {
            invocation += " \(cid.uuidString.lowercased())"
        }
        invocation += " \(Shell.quote(task.prompt))"
        let (ok, output) = runShell(invocation, in: projectDir, taskID: task.id)
        let conversationID = codexConversationID(in: output) ?? resumeID
        return ScheduledRunResult(
            conversationID: conversationID,
            outcome: outcome(ok: ok, output: output),
            summary: codexSummary(output) ?? summarize(output)
        )
    }

    /// `codex exec --json` emits `thread.started` with `thread_id`. Keep a few
    /// compatibility fallbacks because older builds used session-oriented names.
    private static func codexConversationID(in output: String) -> UUID? {
        for line in output.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            if let id = uuid(obj["thread_id"]) ?? uuid(obj["session_id"]) { return id }
            if (obj["type"] as? String) == "thread.started", let id = uuid(obj["id"]) { return id }
            if let payload = obj["payload"] as? [String: Any],
               ((obj["type"] as? String) == "session_meta" || (payload["type"] as? String) == "session_meta"),
               let id = uuid(payload["id"]) { return id }
        }
        return nil
    }

    private static func uuid(_ value: Any?) -> UUID? {
        guard let text = value as? String else { return nil }
        return UUID(uuidString: text)
    }

    /// Pull the final agent text out of JSONL rather than exposing raw protocol
    /// events in scheduled-run history.
    private static func codexSummary(_ output: String) -> String? {
        var messages: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let item = (obj["item"] as? [String: Any]) ?? (obj["payload"] as? [String: Any]) ?? obj
            let type = item["type"] as? String
            guard type == "agent_message" || (type == "message" && (item["role"] as? String) == "assistant") else { continue }
            if let text = item["text"] as? String, !text.isEmpty { messages.append(text) }
            if let content = item["content"] as? [[String: Any]] {
                messages.append(contentsOf: content.compactMap { $0["text"] as? String }.filter { !$0.isEmpty })
            }
        }
        guard let last = messages.last?.trimmingCharacters(in: .whitespacesAndNewlines), !last.isEmpty else { return nil }
        return last.count > 600 ? String(last.suffix(600)) : last
    }

    /// Classifies a run. Order matters: a usage/session-limit message (even on a
    /// non-zero exit) becomes `.usageLimited` so the scheduler retries at reset;
    /// a connectivity failure becomes `.networkUnavailable` so it retries when
    /// the network is back. Everything else is a plain success/failure.
    private static func outcome(ok: Bool, output: String) -> ScheduledRunOutcome {
        if let limit = UsageLimitDetector.detect(in: output) {
            return .usageLimited(resetAt: limit.resetAt)
        }
        if !ok, isNetworkError(output) { return .networkUnavailable }
        return ok ? .completed : .failed
    }

    /// Phrases the CLIs (and the underlying fetch/DNS/TCP layers) emit when
    /// there's no usable network — so a scheduled run that failed purely because
    /// wifi was off is retried when it returns, not written off as a failure.
    private static let networkErrorPhrases = [
        "unable to connect", "econnreset", "econnrefused", "enotfound",
        "getaddrinfo", "network is unreachable", "could not resolve",
        "connection refused", "no address associated with hostname",
        "temporary failure in name resolution", "fetch failed", "err_network",
        "connection error", "socket hang up", "etimedout", "offline",
    ]
    private static func isNetworkError(_ output: String) -> Bool {
        let low = output.lowercased()
        return networkErrorPhrases.contains(where: low.contains)
    }

    /// A short tail of the run's output for the history view — the last few
    /// non-empty lines, trimmed, so a glance shows what actually happened.
    private static func summarize(_ output: String) -> String {
        let lines = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let tail = lines.suffix(4).joined(separator: "\n")
        return tail.count > 600 ? String(tail.suffix(600)) : tail
    }

    // MARK: Process

    /// Runs `invocation` inside an interactive login shell (so the agent's own
    /// Bash tool inherits the user's real PATH — same reason `TerminalSession`
    /// launches through `zsh -i`), in `projectDir`, with the shared agent
    /// environment. Captures combined output to a per-task log for inspection.
    /// Returns whether the process exited 0 and the captured output.
    private static func runShell(_ invocation: String, in projectDir: URL, taskID: UUID) -> (ok: Bool, output: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // cd explicitly: `--resume` keys the transcript by cwd, so it must match
        // the project dir every run.
        proc.arguments = ["-i", "-c", "cd \(Shell.quote(projectDir.path)) && \(invocation)"]
        proc.currentDirectoryURL = projectDir
        proc.environment = ChildEnvironment.make()

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe

        do { try proc.run() } catch { return (false, "") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        writeLog(data, taskID: taskID)
        return (proc.terminationStatus == 0, String(decoding: data, as: UTF8.self))
    }

    /// Last run's output, kept per task for debugging a failed run.
    private static func writeLog(_ data: Data, taskID: UUID) {
        let dir = AppSupport.directory.appendingPathComponent("scheduled-logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: dir.appendingPathComponent("\(taskID.uuidString).log"))
    }
}
