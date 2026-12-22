import Foundation

/// The on-disk record for a session, written to Application Support so sessions
/// survive quitting and relaunching the app.
///
/// `resumeID` is the backend's own session id used to reattach:
/// - Claude: known at creation (we pin it).
/// - Codex: `nil` until captured from its rollout file after first launch.
struct PersistedSession: Codable, Identifiable {
    let id: UUID          // our stable identity (selection, dedup)
    let agent: AgentKind
    var projectID: UUID?  // optional only for migration of pre-Projects data
    let directory: String
    var title: String
    var resumeID: UUID?
    let createdAt: Date
    var lastActiveAt: Date
    var model: String?    // CLI --model override (e.g. scheduled tasks pin a lighter model); nil = CLI default
    var enabledMCP: [String]?  // ids from OptionalMCPCatalog switched on for this session
}
