import Foundation

/// A session's self-reported coordination state, set via the `update_status`
/// MCP tool. Peers see this so they know what everyone is working on.
enum SessionState: String, Codable, CaseIterable {
    case working
    case idle
    case blocked
    case done
}

/// A peer's roster entry: identity + what it reported working on.
struct PeerStatus: Equatable {
    var state: SessionState
    var task: String
    var updatedAt: Date
}
