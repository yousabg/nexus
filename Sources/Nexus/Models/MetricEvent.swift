import Foundation

/// One operational event, appended to a durable local log so the Metrics panel
/// can answer "where does this tool lack, and where does it make me wait" over
/// time — not just "right now." Metadata only: never message/transcript content.
struct MetricEvent: Codable {
    let id: UUID
    let at: Date
    let category: String   // "session" | "approval" | "usageLimit" | "comms" | "schedule" | "remote" | "app" | "improver"
    let type: String        // e.g. "started", "exited", "resumeMiss", "selfUpdateRestart"
    var sessionID: UUID?
    var projectID: UUID?
    var agent: AgentKind?
    /// Set for events that measure a wait or span (approval wait, time capped, uptime).
    var durationMS: Int?
    /// Set for resource-usage events — summed CPU% (can exceed 100 across cores)
    /// and resident memory in MB, from a `ps`-based process-tree sample.
    var cpuPercent: Double?
    var memoryMB: Double?
    /// Total cost-weighted tokens across all agent sessions at sample time — the
    /// `usage.totalSample` series the tokens-over-time chart diffs into a rate.
    var weightedTokens: Int?
    /// Short label only — exit code, reset text, cadence. Never message content.
    var detail: String?

    init(
        category: String, type: String,
        sessionID: UUID? = nil, projectID: UUID? = nil, agent: AgentKind? = nil,
        durationMS: Int? = nil, cpuPercent: Double? = nil, memoryMB: Double? = nil,
        weightedTokens: Int? = nil, detail: String? = nil
    ) {
        self.id = UUID()
        self.at = Date()
        self.category = category
        self.type = type
        self.sessionID = sessionID
        self.projectID = projectID
        self.agent = agent
        self.durationMS = durationMS
        self.cpuPercent = cpuPercent
        self.memoryMB = memoryMB
        self.weightedTokens = weightedTokens
        self.detail = detail
    }
}

/// A compact daily summary for one (day, category, type) bucket — what raw
/// events fold into once they age out of the raw log, so long-term history
/// survives without keeping every individual event forever. A handful of
/// these lines (roughly one per category/type per day) replaces what could
/// be thousands of raw events, at a small fraction of the storage.
struct MetricDailyRollup: Codable {
    let day: String   // "yyyy-MM-dd", local calendar day
    let category: String
    let type: String
    var count: Int
    var durationSumMS: Int
    /// How many of `count` carried a duration (for a correct average — not
    /// every event type has one).
    var durationSampleCount: Int
    var durationMaxMS: Int
}
