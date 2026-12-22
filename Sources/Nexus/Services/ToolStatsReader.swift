import Foundation

/// Per-tool usage mined from an agent's transcript: how many times each tool
/// was called and how long calls took (`tool_use` timestamp → matching
/// `tool_result` timestamp). Covers ALL tools the agent used — MCP tools
/// (`mcp__nexus__*`, `mcp__browser__*`) and built-ins (Bash/Read/Edit/…) —
/// which the comms bus never sees. Cached by transcript file size (same
/// pattern as `UsageReader`) so the Metrics window can poll cheaply.
///
struct ToolStat: Identifiable {
    let name: String
    var count: Int
    var totalDurationMS: Int
    var maxDurationMS: Int

    var id: String { name }
    var isMCP: Bool { name.hasPrefix("mcp__") }
    var avgDurationMS: Int { count > 0 ? totalDurationMS / count : 0 }

    /// "mcp__nexus__send_message" → "nexus · send_message"; built-ins unchanged.
    var displayName: String {
        guard isMCP else { return name }
        let parts = name.dropFirst("mcp__".count).components(separatedBy: "__")
        return parts.count == 2 ? "\(parts[0]) · \(parts[1])" : parts.joined(separator: " · ")
    }
}

enum ToolStatsReader {
    private static var cache: [String: (size: Int, stats: [String: ToolStat])] = [:]
    private static let lock = NSLock()

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static func parseDate(_ s: String?) -> Date? {
        guard let s else { return nil }
        return isoFractional.date(from: s) ?? isoPlain.date(from: s)
    }

    /// Merged tool stats across many sessions (what the Metrics window charts).
    /// Safe off the main actor: takes value snapshots, not live sessions.
    static func aggregate(_ targets: [UsageTarget]) -> [ToolStat] {
        var merged: [String: ToolStat] = [:]
        for target in targets where target.agent.isAgent {
            for (name, stat) in cachedStats(for: target) {
                if var m = merged[name] {
                    m.count += stat.count
                    m.totalDurationMS += stat.totalDurationMS
                    m.maxDurationMS = max(m.maxDurationMS, stat.maxDurationMS)
                    merged[name] = m
                } else {
                    merged[name] = stat
                }
            }
        }
        return Array(merged.values)
    }

    private static func cachedStats(for target: UsageTarget) -> [String: ToolStat] {
        let url: URL?
        switch target.agent {
        case .claude: url = TranscriptStore.claudeURL(target.id)
        case .codex: url = target.resumeID.flatMap(TranscriptStore.codexURL)
        case .terminal: url = nil
        }
        guard let url else { return [:] }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil ?? 0
        lock.lock()
        if let hit = cache[url.path], hit.size == size { lock.unlock(); return hit.stats }
        lock.unlock()
        let stats = target.agent == .codex ? parseCodex(url) : parseClaude(url)
        lock.lock(); cache[url.path] = (size, stats); lock.unlock()
        return stats
    }

    private static func parseClaude(_ url: URL) -> [String: ToolStat] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var useByID: [String: (name: String, at: Date?)] = [:]
        var stats: [String: ToolStat] = [:]

        for line in text.split(separator: "\n") {
            guard line.contains("tool_use") || line.contains("tool_result"),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let ts = parseDate(obj["timestamp"] as? String)
            let type = obj["type"] as? String
            let content = (obj["message"] as? [String: Any])?["content"] as? [[String: Any]]
            guard let content else { continue }

            if type == "assistant" {
                for b in content where (b["type"] as? String) == "tool_use" {
                    guard let id = b["id"] as? String, let name = b["name"] as? String else { continue }
                    useByID[id] = (name, ts)
                    var s = stats[name] ?? ToolStat(name: name, count: 0, totalDurationMS: 0, maxDurationMS: 0)
                    s.count += 1
                    stats[name] = s
                }
            } else if type == "user" {
                for b in content where (b["type"] as? String) == "tool_result" {
                    guard let id = b["tool_use_id"] as? String,
                          let use = useByID[id], let started = use.at, let ended = ts else { continue }
                    let ms = max(0, Int(ended.timeIntervalSince(started) * 1000))
                    var s = stats[use.name] ?? ToolStat(name: use.name, count: 0, totalDurationMS: 0, maxDurationMS: 0)
                    s.totalDurationMS += ms
                    s.maxDurationMS = max(s.maxDurationMS, ms)
                    stats[use.name] = s
                }
            }
        }
        return stats
    }

    /// Codex rollout calls use a call_id shared by `function_call` /
    /// `function_call_output` (and their custom-tool equivalents), so durations
    /// are as precise as Claude's tool_use/tool_result pairs.
    private static func parseCodex(_ url: URL) -> [String: ToolStat] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var useByID: [String: (name: String, at: Date?)] = [:]
        var stats: [String: ToolStat] = [:]

        for line in text.split(separator: "\n") {
            guard line.contains("call"),
                  let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
            let payload = (obj["payload"] as? [String: Any]) ?? obj
            let type = payload["type"] as? String
            let ts = parseDate(obj["timestamp"] as? String)

            if type == "function_call" || type == "custom_tool_call" {
                guard let id = payload["call_id"] as? String,
                      let baseName = payload["name"] as? String else { continue }
                let name = (payload["namespace"] as? String).map { "\($0)__\(baseName)" } ?? baseName
                useByID[id] = (name, ts)
                var stat = stats[name] ?? ToolStat(name: name, count: 0, totalDurationMS: 0, maxDurationMS: 0)
                stat.count += 1
                stats[name] = stat
            } else if type == "function_call_output" || type == "custom_tool_call_output" {
                guard let id = payload["call_id"] as? String,
                      let use = useByID[id], let started = use.at, let ended = ts else { continue }
                let ms = max(0, Int(ended.timeIntervalSince(started) * 1000))
                var stat = stats[use.name] ?? ToolStat(name: use.name, count: 0, totalDurationMS: 0, maxDurationMS: 0)
                stat.totalDurationMS += ms
                stat.maxDurationMS = max(stat.maxDurationMS, ms)
                stats[use.name] = stat
            }
        }
        return stats
    }
}
