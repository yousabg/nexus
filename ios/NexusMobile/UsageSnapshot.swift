import Foundation

/// Token usage for one session (or the roll-up across all of them), as sent by
/// the Mac's `usage` endpoint.
struct UsageEntry: Identifiable {
    let id: String
    let title: String
    let agent: String
    let weighted: Int      // cost-weighted (cache reads ~0.1×, output ~5×) — the number to act on
    let total: Int         // raw tokens
    let output: Int
    let freshInput: Int
    let cacheRead: Int
    let models: [String]

    init?(dict d: [String: Any]) {
        guard let id = d["id"] as? String else { return nil }
        self.id = id
        title = d["title"] as? String ?? "session"
        agent = d["agent"] as? String ?? "claude"
        weighted = d["weighted"] as? Int ?? 0
        total = d["total"] as? Int ?? 0
        output = d["output"] as? Int ?? 0
        freshInput = d["freshInput"] as? Int ?? 0
        cacheRead = d["cacheRead"] as? Int ?? 0
        models = d["models"] as? [String] ?? []
    }

    /// The all-sessions roll-up has no id/title.
    init(totals d: [String: Any]) {
        id = "__total__"
        title = "All sessions"
        agent = "claude"
        weighted = d["weighted"] as? Int ?? 0
        total = d["total"] as? Int ?? 0
        output = d["output"] as? Int ?? 0
        freshInput = d["freshInput"] as? Int ?? 0
        cacheRead = d["cacheRead"] as? Int ?? 0
        models = d["models"] as? [String] ?? []
    }

    /// Share of input served from cache — higher is cheaper.
    var cacheHit: Double {
        let denom = freshInput + cacheRead
        return denom > 0 ? Double(cacheRead) / Double(denom) : 0
    }
}

struct UsageSnapshot {
    var total: UsageEntry
    var sessions: [UsageEntry]
}

extension Int {
    /// 1523 → "1.5K", 2_300_000 → "2.3M".
    var compactTokens: String {
        if self >= 1_000_000 { return String(format: "%.1fM", Double(self) / 1_000_000) }
        if self >= 1_000 { return String(format: "%.1fK", Double(self) / 1_000) }
        return "\(self)"
    }
}
