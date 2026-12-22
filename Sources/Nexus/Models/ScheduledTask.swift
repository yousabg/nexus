import Foundation

/// A recurring instruction an agent scheduled for itself/its project (e.g. "write
/// and post a blog every day"). When it fires, Nexus messages the task's
/// recipient agent (`targetSessionID`) with the prompt. Legacy tasks with no
/// recipient fall back to a persistent headless conversation.
struct ScheduledTask: Codable, Identifiable {
    let id: UUID
    var projectID: UUID
    var name: String
    var prompt: String
    var agent: AgentKind          // which kind of agent runs it
    var intervalSeconds: TimeInterval
    var nextFire: Date
    var enabled: Bool
    var sessionID: UUID?          // legacy: the old live-TUI dedicated session (unused by the headless runner)
    var model: String?            // lighter model the task's session runs on (e.g. "sonnet"); nil = CLI default
    /// Pinned Claude or Codex conversation id so headless runs accumulate context
    /// across fires (`ScheduledRunner`). nil until the first run establishes it.
    var conversationID: UUID?
    /// The live Nexus agent this task MESSAGES when it fires (chosen by the
    /// scheduling agent: itself, or a peer in its project). nil = a legacy task
    /// created before message delivery — those still run headlessly.
    var targetSessionID: UUID?
    /// A one-off catch-up fire scheduled because a run hit the usage/session
    /// limit — set to the limit's reset time so the run happens right after the
    /// cap lifts, WITHOUT disturbing the regular `nextFire` cadence.
    var retryAt: Date?
    /// Set when a fire was held back because there was no network — the run is
    /// re-fired the moment connectivity returns (see `AppState.fireNetworkPending`).
    /// Transient (omitted from `CodingKeys`): a runtime flag, and leaving it out
    /// keeps decoding of pre-existing `scheduled.json` files working.
    var awaitsNetwork: Bool = false
    let createdAt: Date

    /// Persisted keys — `awaitsNetwork` is deliberately excluded so it stays a
    /// runtime-only flag and old saved tasks (without the key) still decode.
    private enum CodingKeys: String, CodingKey {
        case id, projectID, name, prompt, agent, intervalSeconds, nextFire
        case enabled, sessionID, model, conversationID, targetSessionID, retryAt, createdAt
    }

    init(projectID: UUID, name: String, prompt: String, agent: AgentKind,
         intervalSeconds: TimeInterval, firstFire: Date, model: String? = nil,
         targetSessionID: UUID? = nil) {
        self.id = UUID()
        self.projectID = projectID
        self.name = name
        self.prompt = prompt
        self.agent = agent
        self.intervalSeconds = intervalSeconds
        self.nextFire = firstFire
        self.enabled = true
        self.sessionID = nil
        self.model = model
        self.conversationID = nil
        self.targetSessionID = targetSessionID
        self.retryAt = nil
        self.createdAt = Date()
    }

    /// Human-readable cadence, e.g. "every 24h".
    var cadence: String {
        let s = Int(intervalSeconds)
        if s % 86_400 == 0 { return "every \(s / 86_400)d" }
        if s % 3_600 == 0 { return "every \(s / 3_600)h" }
        return "every \(max(1, s / 60))m"
    }
}

/// Parses a human cadence like "daily", "hourly", "30m", "2h", "1d", "1w" into
/// a repeat interval in seconds. Returns nil if unrecognized.
enum ScheduleParser {
    static let minInterval: TimeInterval = 300   // 5 min floor to prevent runaway

    static func interval(from raw: String, minimum: TimeInterval = minInterval) -> TimeInterval? {
        func clamp(_ v: TimeInterval) -> TimeInterval { max(minimum, v) }
        let s = raw.lowercased().trimmingCharacters(in: .whitespaces)
        switch s {
        case "minute", "minutely": return clamp(60)
        case "hour", "hourly": return clamp(3_600)
        case "day", "daily": return clamp(86_400)
        case "week", "weekly": return clamp(7 * 86_400)
        default: break
        }
        // "<number><unit>" e.g. 30m, 2h, 1d, 1w
        guard let unit = s.last, "mhdw".contains(unit),
              let n = Double(s.dropLast()), n > 0 else { return nil }
        let mult: TimeInterval = unit == "m" ? 60 : unit == "h" ? 3_600 : unit == "d" ? 86_400 : 7 * 86_400
        return clamp(n * mult)
    }

    /// First fire: if `at` ("HH:mm") is given, the next occurrence of that clock
    /// time; otherwise `now + interval`.
    static func firstFire(interval: TimeInterval, at time: String?, now: Date = Date()) -> Date {
        guard let time, let colon = time.firstIndex(of: ":"),
              let hour = Int(time[time.startIndex..<colon]),
              let minute = Int(time[time.index(after: colon)...]),
              (0..<24).contains(hour), (0..<60).contains(minute) else {
            return now.addingTimeInterval(interval)
        }
        var cal = Calendar.current
        cal.timeZone = .current
        var comps = cal.dateComponents([.year, .month, .day], from: now)
        comps.hour = hour; comps.minute = minute; comps.second = 0
        let today = cal.date(from: comps) ?? now.addingTimeInterval(interval)
        return today > now ? today : today.addingTimeInterval(interval)
    }

}
