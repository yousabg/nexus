import Foundation

/// Token usage for a single session, summed from its transcript. On a Claude
/// subscription there's no per-token bill, so this is about *visibility* — seeing
/// which sessions and models burn the most so usage can be steered (lighter
/// models, fewer redundant runs) before hitting a cap.
struct SessionUsage: Equatable {
    var inputTokens = 0
    var cacheCreationTokens = 0
    var cacheReadTokens = 0
    var outputTokens = 0
    var models: [String] = []

    /// Everything that counts against context/throughput.
    var totalTokens: Int { inputTokens + cacheCreationTokens + cacheReadTokens + outputTokens }
    /// Fresh input the model actually had to read (cache reads are ~10% cost).
    var freshInputTokens: Int { inputTokens + cacheCreationTokens }
    var isEmpty: Bool { totalTokens == 0 }

    /// Cost-weighted tokens, in units of one fresh input token (cache write ~1.25×,
    /// cache read ~0.1×, output ~5×). Raw totals badly misrank sessions — one that
    /// re-reads a big cached context racks up billions of "tokens" while being cheap.
    /// This is the number worth acting on, so it drives the ranking.
    var weightedTokens: Int {
        Int(Double(inputTokens)
            + Double(cacheCreationTokens) * 1.25
            + Double(cacheReadTokens) * 0.1
            + Double(outputTokens) * 5.0)
    }

    static func + (a: SessionUsage, b: SessionUsage) -> SessionUsage {
        SessionUsage(
            inputTokens: a.inputTokens + b.inputTokens,
            cacheCreationTokens: a.cacheCreationTokens + b.cacheCreationTokens,
            cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens,
            outputTokens: a.outputTokens + b.outputTokens,
            models: Array(Set(a.models + b.models)).sorted()
        )
    }
}

/// Everything needed to locate a session's transcript, snapshotted on the main
/// actor so the (potentially slow) parse can run off it.
struct UsageTarget: Hashable, Identifiable {
    let id: UUID
    let agent: AgentKind
    let title: String
    let projectID: UUID
    let resumeID: UUID?
    let model: String?

    @MainActor init(_ s: TerminalSession) {
        id = s.id; agent = s.agent; title = s.title
        projectID = s.projectID; resumeID = s.resumeID; model = s.model
    }
}

/// Reads token usage out of Claude/Codex transcript JSONL. Results are cached by
/// file size so a HUD can poll cheaply — an unchanged file is never re-parsed.
/// Safe to call off the main actor (takes a `UsageTarget`, not a live session).
enum UsageReader {
    private static var cache: [String: (size: Int, usage: SessionUsage)] = [:]
    private static let lock = NSLock()

    /// Usage for one session (resolves its transcript by agent kind).
    static func usage(for target: UsageTarget) -> SessionUsage {
        switch target.agent {
        case .claude:
            guard let url = TranscriptStore.claudeURL(target.id) else { return SessionUsage() }
            return usage(at: url, parse: parseClaude)
        case .codex:
            guard let rid = target.resumeID, let url = TranscriptStore.codexURL(rid) else { return SessionUsage() }
            return usage(at: url, parse: parseCodex)
        case .terminal:
            return SessionUsage()
        }
    }

    private static func usage(at url: URL, parse: (String) -> SessionUsage) -> SessionUsage {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil ?? 0
        lock.lock()
        if let hit = cache[url.path], hit.size == size { lock.unlock(); return hit.usage }
        lock.unlock()
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return SessionUsage() }
        let result = parse(text)
        lock.lock(); cache[url.path] = (size, result); lock.unlock()
        return result
    }

    // MARK: Parsers

    private static func parseClaude(_ text: String) -> SessionUsage {
        var u = SessionUsage()
        var models = Set<String>()
        for line in text.split(separator: "\n") {
            guard line.contains("\"usage\""),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let msg = obj["message"] as? [String: Any],
                  let usage = msg["usage"] as? [String: Any] else { continue }
            u.inputTokens += usage["input_tokens"] as? Int ?? 0
            u.cacheCreationTokens += usage["cache_creation_input_tokens"] as? Int ?? 0
            u.cacheReadTokens += usage["cache_read_input_tokens"] as? Int ?? 0
            u.outputTokens += usage["output_tokens"] as? Int ?? 0
            if let m = msg["model"] as? String, m != "<synthetic>" { models.insert(shortModel(m)) }
        }
        u.models = models.sorted()
        return u
    }

    /// Codex maintains a cumulative `total_token_usage` object; take the last one.
    private static func parseCodex(_ text: String) -> SessionUsage {
        var u = SessionUsage()
        var models = Set<String>()
        for line in text.split(separator: "\n") {
            if line.contains("\"model\""),
               let data = line.data(using: .utf8),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let m = firstString(forKey: "model", in: obj) { models.insert(shortModel(m)) }
            guard line.contains("total_token_usage"),
                  let data = line.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let totals = firstDict(forKey: "total_token_usage", in: obj) else { continue }
            // Cumulative → overwrite each time; last line wins.
            let cached = totals["cached_input_tokens"] as? Int ?? 0
            u.inputTokens = (totals["input_tokens"] as? Int ?? 0) - cached
            u.cacheReadTokens = cached
            u.outputTokens = totals["output_tokens"] as? Int ?? 0
            u.cacheCreationTokens = 0
        }
        u.inputTokens = max(0, u.inputTokens)
        u.models = models.sorted()
        return u
    }

    // MARK: Helpers

    /// "claude-opus-4-8" → "opus-4-8"; "gpt-5-codex" stays as-is.
    private static func shortModel(_ m: String) -> String {
        m.hasPrefix("claude-") ? String(m.dropFirst("claude-".count)) : m
    }

    private static func firstDict(forKey key: String, in obj: [String: Any]) -> [String: Any]? {
        if let v = obj[key] as? [String: Any] { return v }
        for value in obj.values {
            if let child = value as? [String: Any], let found = firstDict(forKey: key, in: child) { return found }
        }
        return nil
    }

    private static func firstString(forKey key: String, in obj: [String: Any]) -> String? {
        if let v = obj[key] as? String { return v }
        for value in obj.values {
            if let child = value as? [String: Any], let found = firstString(forKey: key, in: child) { return found }
        }
        return nil
    }
}

extension Int {
    /// Compact token count: 1523 → "1.5K", 2_300_000 → "2.3M".
    var compactTokens: String {
        if self >= 1_000_000 { return String(format: "%.1fM", Double(self) / 1_000_000) }
        if self >= 1_000 { return String(format: "%.1fK", Double(self) / 1_000) }
        return "\(self)"
    }
}
