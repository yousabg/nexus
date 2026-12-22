import Foundation

/// One recorded run (or deferral) of a scheduled task — the history behind the
/// live task list: did it run, did it succeed, was it held back by a usage
/// limit or missing network, and a short tail of what it produced.
struct ScheduledRunRecord: Codable, Identifiable {
    enum Status: String, Codable {
        case completed          // ran and exited cleanly
        case failed             // ran but errored / non-zero exit
        case usageLimited       // hit the cap; a retry is queued for reset
        case networkDeferred    // no network; will run when connectivity is back
        case queued             // recipient agent was busy/asleep; message is waiting for it

        var label: String {
            switch self {
            case .completed: return "completed"
            case .failed: return "failed"
            case .usageLimited: return "usage limit"
            case .networkDeferred: return "no network"
            case .queued: return "queued"
            }
        }
    }

    let id: UUID
    let taskID: UUID
    let taskName: String
    let projectID: UUID
    let agent: AgentKind
    let firedAt: Date
    let finishedAt: Date
    let status: Status
    /// Short human context: the run's output tail, the retry time, or why it
    /// was deferred. nil when there's nothing extra to say.
    let detail: String?

    init(taskID: UUID, taskName: String, projectID: UUID, agent: AgentKind,
         firedAt: Date, finishedAt: Date, status: Status, detail: String?) {
        self.id = UUID()
        self.taskID = taskID
        self.taskName = taskName
        self.projectID = projectID
        self.agent = agent
        self.firedAt = firedAt
        self.finishedAt = finishedAt
        self.status = status
        self.detail = detail
    }
}
