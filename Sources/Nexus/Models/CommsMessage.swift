import Foundation

/// A message from one session to another within the same project.
struct CommsMessage: Identifiable, Equatable {
    let id: UUID
    let from: UUID          // sender session id
    let fromName: String
    let to: UUID            // recipient session id
    let content: String
    let sentAt: Date
    var delivered: Bool     // injected into the recipient's terminal yet?

    init(from: UUID, fromName: String, to: UUID, content: String) {
        self.id = UUID()
        self.from = from
        self.fromName = fromName
        self.to = to
        self.content = content
        self.sentAt = Date()
        self.delivered = false
    }
}

/// Lightweight identity of a session, provided by AppState to the router.
struct SessionDescriptor: Identifiable {
    let id: UUID
    let name: String
    let agent: AgentKind
    let projectID: UUID
    let isRunning: Bool
}
