import Foundation

/// A session as reported by the Mac's Nexus server.
struct RemoteSession: Identifiable, Equatable, Hashable {
    let id: String
    let title: String
    let agent: String
    let projectID: String
    let projectName: String
    let running: Bool
    let needsApproval: Bool
    /// e.g. "limited · resets 8:50 PM" — empty when the agent isn't rate-limited.
    let limit: String

    var isLimited: Bool { !limit.isEmpty }

    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String, let title = dict["title"] as? String else { return nil }
        self.id = id
        self.title = title
        self.agent = dict["agent"] as? String ?? "claude"
        self.projectID = dict["projectID"] as? String ?? ""
        self.projectName = dict["projectName"] as? String ?? ""
        self.running = dict["running"] as? Bool ?? false
        self.needsApproval = dict["needsApproval"] as? Bool ?? false
        self.limit = dict["limit"] as? String ?? ""
    }

    var iconName: String {
        switch agent {
        case "codex": return "chevron.left.slash.chevron.right"
        case "terminal": return "terminal"
        default: return "sparkle"
        }
    }
}

/// A project as reported by the Mac's Nexus server.
struct RemoteProject: Identifiable, Equatable {
    let id: String
    let name: String

    init?(dict: [String: Any]) {
        guard let id = dict["id"] as? String, let name = dict["name"] as? String else { return nil }
        self.id = id
        self.name = name
    }
}
