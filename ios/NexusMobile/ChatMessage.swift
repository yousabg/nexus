import Foundation

/// One rendered chat message from an agent session's transcript.
struct ChatMessage: Identifiable, Equatable {
    let id = UUID()
    let role: String    // "user" | "assistant" | "tool"
    let text: String
    let tool: String?
    /// False only while an optimistic send is still inside its undo window. Once
    /// it's handed to the Mac it's `true` — the agent may have *queued* it (if it
    /// was mid-tool), which means it will NOT show up in the transcript for a
    /// while. Treating "not in the transcript yet" as "not sent" is what made a
    /// delivered message look stuck.
    var delivered: Bool

    init?(dict: [String: Any]) {
        guard let role = dict["role"] as? String, let text = dict["text"] as? String else { return nil }
        self.role = role
        self.text = text
        self.tool = dict["tool"] as? String
        self.delivered = true
    }

    /// Locally-constructed message (e.g. an optimistic user send shown instantly
    /// before it round-trips through the transcript).
    init(role: String, text: String, tool: String? = nil, delivered: Bool = true) {
        self.role = role
        self.text = text
        self.tool = tool
        self.delivered = delivered
    }
}
