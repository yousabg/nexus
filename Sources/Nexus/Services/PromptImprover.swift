import Foundation

/// A standalone, built-in helper (not tied to any project) that rewrites a draft
/// prompt into a clearer, more effective one. Runs a one-shot Claude or Codex
/// command using that CLI's subscription login and no persistent Nexus session.
enum PromptImprover {
    /// Improve `draft`; calls back on the main queue with the rewritten prompt
    /// (or nil on failure).
    static func improve(_ draft: String, using agent: AgentKind = Preferences.promptImproverAgent, completion: @escaping (String?) -> Void) {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { completion(nil); return }
        DispatchQueue.global(qos: .userInitiated).async {
            let selected = agent.isAgent ? agent : .claude
            let result = run(trimmed, using: selected)
            MetricsStore.record(MetricEvent(category: "improver", type: "used", agent: selected, detail: result == nil ? "failed" : "ok"))
            DispatchQueue.main.async { completion(result) }
        }
    }

    private static func instruction(for draft: String) -> String {
        """
        Rewrite the following instruction for an AI coding agent so it is clearer, \
        more specific, and more effective, while preserving the original intent and \
        scope. Do not add requirements that weren't implied. Keep it concise. Return \
        ONLY the improved instruction — no preamble, no explanation, no surrounding quotes.

        \(draft)
        """
    }

    private static func run(_ draft: String, using agent: AgentKind) -> String? {
        switch agent {
        case .claude: return runClaude(draft)
        case .codex: return runCodex(draft)
        case .terminal: return nil
        }
    }

    private static func runClaude(_ draft: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ExecutableLocator.resolve("claude"))
        // Haiku + single turn + no tools: a rewrite is a cheap task, so keep it
        // off the expensive quota.
        proc.arguments = [
            "-p", instruction(for: draft),
            "--model", "haiku",
            "--max-turns", "1",
        ]
        proc.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        proc.environment = childEnvironment()
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = Pipe()
        do { try proc.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { return nil }
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func runCodex(_ draft: String) -> String? {
        let resultURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("nexus-improved-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: resultURL) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: ExecutableLocator.resolve("codex"))
        proc.arguments = [
            "--ask-for-approval", "never",
            "--sandbox", "read-only",
            "exec", "--ephemeral", "--skip-git-repo-check",
            "--output-last-message", resultURL.path,
            instruction(for: draft),
        ]
        proc.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        proc.environment = childEnvironment()
        let output = Pipe()
        proc.standardOutput = output
        proc.standardError = output
        do { try proc.run() } catch { return nil }
        _ = output.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0,
              let text = try? String(contentsOf: resultURL, encoding: .utf8) else { return nil }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// Strip parent-agent markers so the child isn't treated as nested.
    private static func childEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in env.keys where key == "CLAUDECODE" || key == "AI_AGENT" || key.hasPrefix("CLAUDE_CODE") {
            env.removeValue(forKey: key)
        }
        env["TERM"] = "xterm-256color"
        return env
    }
}
