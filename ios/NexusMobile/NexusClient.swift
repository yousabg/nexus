import Foundation

/// WebSocket client to the Mac's Nexus server. Speaks the JSON protocol:
/// hello/list/attach/detach/input → welcome/sessions/output.
@MainActor
final class NexusClient: ObservableObject {
    enum Status: Equatable {
        case disconnected, connecting, connected
        case failed(String)
    }

    @Published private(set) var status: Status = .disconnected
    @Published private(set) var sessions: [RemoteSession] = []
    @Published private(set) var projects: [RemoteProject] = []
    /// Optional MCP servers set up on the Mac, offered when creating an agent.
    @Published private(set) var mcpServers: [String] = []
    /// Messages for the chat session currently open on screen.
    @Published private(set) var chat: [ChatMessage] = []
    /// Optimistic sends shown instantly, before they appear in the transcript.
    @Published private(set) var pending: [ChatMessage] = []
    /// Image bytes fetched by path (rendered inline in chat).
    @Published private(set) var imageCache: [String: Data] = [:]
    /// A pending selection prompt from the agent (buttons shown in chat).
    @Published private(set) var prompt: SelectPrompt?
    /// Whether the open agent session is actively working (typing indicator).
    @Published private(set) var busy = false
    /// Token usage across sessions; nil until `requestUsage()` comes back.
    @Published private(set) var usage: UsageSnapshot?

    /// What the agent is doing right now — its most recent tool call. A long tool
    /// run (a build, a script) can hold the agent for many minutes, during which
    /// three bare dots are indistinguishable from a hang. Derived from `chat`, so
    /// it updates itself as tool calls stream in.
    var activity: String? {
        guard busy, let last = chat.last, last.role == "tool", let tool = last.tool else { return nil }
        let detail = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !detail.isEmpty else { return tool }
        let oneLine = detail.split(separator: "\n").first.map(String.init) ?? detail
        return "\(tool) · \(oneLine)"
    }
    private var openChatID: String?
    private var requestedImages: Set<String> = []
    /// Held sends keyed by optimistic-message id (the undo-send window).
    private var scheduledSends: [UUID: DispatchWorkItem] = [:]
    /// How long a message can be cancelled before it actually dispatches.
    private static let sendDelay: TimeInterval = 1.0

    struct SelectPrompt: Equatable {
        let question: String
        let options: [String]
    }

    /// Delivers output bytes for a session id to whoever is showing it.
    var onOutput: ((String, Data) -> Void)?

    private var task: URLSessionWebSocketTask?
    private var token = ""
    // Remembered so we can silently reconnect after iOS suspends the app.
    private var lastHost = ""
    private var lastPort = 8765

    func connect(host: String, port: Int, token: String) {
        disconnect()
        self.token = token
        self.lastHost = host
        self.lastPort = port
        guard let url = URL(string: "ws://\(host):\(port)") else {
            status = .failed("bad address")
            return
        }
        status = .connecting
        let task = URLSession(configuration: .default).webSocketTask(with: url)
        self.task = task
        task.resume()
        send(["t": "hello", "token": token])
        receive()
    }

    /// Reconnect using the last-used credentials — e.g. when the app returns to
    /// the foreground after iOS killed the socket ("connection abort").
    func reconnectIfNeeded() {
        guard status != .connected, status != .connecting,
              !token.isEmpty, !lastHost.isEmpty else { return }
        connect(host: lastHost, port: lastPort, token: token)
    }

    func disconnect() {
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        status = .disconnected
        sessions = []
    }

    /// Ask the Mac to re-send the session list (pull-to-refresh fallback; the
    /// server also pushes updates automatically when sessions change).
    func requestList() { send(["t": "list"]) }

    func attach(_ id: String) { send(["t": "attach", "id": id]) }
    func detach(_ id: String) { send(["t": "detach", "id": id]) }
    func sendInput(_ id: String, _ data: Data) {
        send(["t": "input", "id": id, "data": data.base64EncodedString()])
    }

    // MARK: Session / project management

    func createSession(projectID: String, agent: String, title: String, model: String? = nil, mcp: [String] = []) {
        var message: [String: Any] = ["t": "create", "projectID": projectID, "agent": agent, "title": title, "mcp": mcp]
        if let model, !model.isEmpty { message["model"] = model }
        send(message)
    }
    func createProject(name: String) {
        send(["t": "createProject", "name": name])
    }
    func renameSession(_ id: String, to title: String) {
        send(["t": "rename", "id": id, "title": title])
    }
    func deleteSession(_ id: String) {
        send(["t": "delete", "id": id])
    }

    // MARK: Chat (agent transcript)

    func openChat(_ id: String) {
        openChatID = id
        chat = []
        pending = []
        prompt = nil
        busy = false
        send(["t": "openChat", "id": id])
    }
    func closeChat(_ id: String) {
        if openChatID == id { openChatID = nil; chat = []; pending = []; prompt = nil; busy = false }
        send(["t": "closeChat", "id": id])
    }
    /// Send a message. It appears instantly (optimistic) but the actual dispatch
    /// is held briefly so it can be cancelled before it goes.
    func say(_ id: String, _ text: String) {
        guard id == openChatID else { send(["t": "say", "id": id, "text": text]); return }
        let msg = ChatMessage(role: "user", text: text, delivered: false)
        pending.append(msg)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.send(["t": "say", "id": id, "text": text])
            self.scheduledSends[msg.id] = nil
            // It's gone to the Mac now. Mark it delivered so it stops rendering as
            // an un-sent draft — a busy agent queues it, so it can sit out of the
            // transcript for minutes while being perfectly well delivered.
            if let i = self.pending.firstIndex(where: { $0.id == msg.id }) {
                self.pending[i].delivered = true
            }
        }
        scheduledSends[msg.id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sendDelay, execute: work)
    }

    /// Un-send a message that is still inside its undo window. This NEVER
    /// interrupts the agent: it used to fall through to sending Esc once the
    /// message had already been dispatched, so tapping "X" on a delivered-but-queued
    /// message silently killed whatever tool the agent was running.
    /// Interrupting is the Stop button's job, and only the Stop button's.
    func cancelPending(_ messageID: UUID) {
        guard let work = scheduledSends[messageID] else { return }
        work.cancel()
        scheduledSends[messageID] = nil
        pending.removeAll { $0.id == messageID }
    }

    /// Interrupt the agent mid-response (like pressing Esc / Ctrl-C).
    func interrupt(_ id: String) {
        send(["t": "key", "id": id, "key": "esc"])
    }

    // MARK: Prompt improver (standalone, app-level)

    /// Improved-prompt result delivered to whoever requested it.
    var onImproved: ((String) -> Void)?

    func improve(_ text: String) {
        send(["t": "improve", "text": text])
    }

    func requestUsage() {
        send(["t": "usage"])
    }
    /// Answer a selection prompt by option index.
    func choose(_ id: String, _ index: Int) {
        send(["t": "choose", "id": id, "index": index])
    }
    /// Manual prompt controls: "up" | "down" | "enter" | "esc".
    func sendKey(_ id: String, _ key: String) {
        send(["t": "key", "id": id, "key": key])
    }
    func sendImage(_ id: String, data: Data, ext: String, caption: String) {
        send(["t": "image", "id": id, "data": data.base64EncodedString(), "ext": ext, "caption": caption])
    }
    /// Fetch an image referenced in the transcript (once per path).
    func requestImage(_ path: String) {
        guard imageCache[path] == nil, !requestedImages.contains(path) else { return }
        requestedImages.insert(path)
        send(["t": "getImage", "path": path])
    }

    // MARK: Transport

    private func receive() {
        task?.receive { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .string(let text): self.handle(text)
                    case .data(let data): if let text = String(data: data, encoding: .utf8) { self.handle(text) }
                    @unknown default: break
                    }
                    self.receive()
                case .failure(let error):
                    self.status = .failed(error.localizedDescription)
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard
            let data = text.data(using: .utf8),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["t"] as? String
        else { return }

        switch type {
        case "welcome":
            status = .connected
        case "error":
            status = .failed(obj["msg"] as? String ?? "server error")
        case "sessions":
            let raw = obj["sessions"] as? [[String: Any]] ?? []
            sessions = raw.compactMap(RemoteSession.init(dict:))
            let rawProjects = obj["projects"] as? [[String: Any]] ?? []
            projects = rawProjects.compactMap(RemoteProject.init(dict:))
            mcpServers = obj["mcpServers"] as? [String] ?? []
        case "output":
            if let id = obj["id"] as? String,
               let b64 = obj["data"] as? String,
               let bytes = Data(base64Encoded: b64) {
                onOutput?(id, bytes)
            }
        case "chat":
            if obj["id"] as? String == openChatID {
                chat = (obj["messages"] as? [[String: Any]] ?? []).compactMap(ChatMessage.init(dict:))
                pending.removeAll()
            }
        case "chatAppend":
            if obj["id"] as? String == openChatID {
                let new = (obj["messages"] as? [[String: Any]] ?? []).compactMap(ChatMessage.init(dict:))
                chat += new
                // Drop optimistic sends now confirmed in the transcript.
                for m in new where m.role == "user" {
                    if let i = pending.firstIndex(where: { $0.text == m.text }) { pending.remove(at: i) }
                }
            }
        case "imageData":
            if let path = obj["path"] as? String, let b64 = obj["data"] as? String,
               let data = Data(base64Encoded: b64) {
                imageCache[path] = data
            }
        case "prompt":
            if obj["id"] as? String == openChatID {
                prompt = SelectPrompt(question: obj["question"] as? String ?? "",
                                      options: obj["options"] as? [String] ?? [])
            }
        case "promptCleared":
            if obj["id"] as? String == openChatID { prompt = nil }
        case "busy":
            if obj["id"] as? String == openChatID { busy = obj["busy"] as? Bool ?? false }
        case "usage":
            let totals = obj["total"] as? [String: Any] ?? [:]
            let rows = (obj["sessions"] as? [[String: Any]] ?? []).compactMap(UsageEntry.init(dict:))
            usage = UsageSnapshot(total: UsageEntry(totals: totals), sessions: rows)
        case "improved":
            if let text = obj["text"] as? String { onImproved?(text) }
        default:
            break
        }
    }

    private func send(_ object: [String: Any]) {
        guard
            let data = try? JSONSerialization.data(withJSONObject: object),
            let text = String(data: data, encoding: .utf8)
        else { return }
        task?.send(.string(text)) { _ in }
    }
}
