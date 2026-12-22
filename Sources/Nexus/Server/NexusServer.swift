import Foundation
import Network

/// WebSocket server for the iPhone companion: lists sessions, streams a session's
/// terminal, and sends input. Off by default, and only ever offered on this Mac
/// and over Tailscale — see `RemoteAccess` for the rules.
///
/// Everything runs on the main queue for simplicity (personal-scale traffic), so
/// touching the main-actor `AppState` is safe via `assumeIsolated`. Ordering of a
/// session's output is preserved because the main queue is serial.
final class NexusServer {
    private let port: UInt16
    private let token: String
    private weak var appState: AppState?

    private var listeners: [NWListener] = []
    private var tailscaleListener: (address: String, listener: NWListener)?
    private var tailscaleTimer: Timer?
    private var throttle = AuthThrottle()

    private static let maxConnections = 16
    private static let authTimeout: TimeInterval = 10
    /// Before a client has authenticated it only needs to send a short `hello`.
    private static let maxHelloBytes = 4096
    private static let maxMessageBytes = 32 * 1024 * 1024
    private var connections: [ObjectIdentifier: Conn] = [:]

    private final class Conn {
        let connection: NWConnection
        let host: String
        var authed = false
        var attached: Set<UUID> = []
        /// Sessions this client is viewing as a chat → byte offset already sent.
        var chatOffsets: [UUID: UInt64] = [:]
        /// Last prompt signature / busy state sent per chat session (change detection).
        var promptKey: [UUID: String] = [:]
        var busyState: [UUID: Bool] = [:]
        init(_ connection: NWConnection, host: String) {
            self.connection = connection
            self.host = host
        }
    }

    private var tailTimer: Timer?

    init(port: UInt16, token: String, appState: AppState?) {
        self.port = port
        self.token = token
        self.appState = appState
    }

    func start() {
        if let local = listen(on: "127.0.0.1") { listeners.append(local) }
        // Tailscale may connect, drop or change address while Nexus is running.
        refreshTailscaleListener()
        tailscaleTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.refreshTailscaleListener()
        }

        // Poll open chat transcripts for new lines and push them live. A short
        // interval keeps messages and the typing indicator feeling responsive;
        // each tick only reads newly-appended bytes.
        tailTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            self?.tailChats()
        }
    }

    func stop() {
        tailTimer?.invalidate()
        tailscaleTimer?.invalidate()
        listeners.forEach { $0.cancel() }
        tailscaleListener?.listener.cancel()
        listeners = []
        tailscaleListener = nil
        connections.values.forEach { $0.connection.cancel() }
        connections = [:]
    }

    /// Listens on one specific address, never on every interface.
    private func listen(on address: String) -> NWListener? {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = Self.maxMessageBytes
        ws.setClientRequestHandler(.main) { _, headers in
            let fromBrowser = headers.contains { $0.name.lowercased() == "origin" && RemoteAccess.isBrowserOrigin($0.value) }
            return NWProtocolWebSocket.Response(status: fromBrowser ? .reject : .accept, subprotocol: nil)
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.allowLocalEndpointReuse = true
        params.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(address), port: NWEndpoint.Port(rawValue: port)!)
        guard let listener = try? NWListener(using: params) else { return nil }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: .main)
        return listener
    }

    private func refreshTailscaleListener() {
        let address = RemoteAccess.tailscaleAddress()
        if let current = tailscaleListener {
            if current.address == address, case .ready = current.listener.state { return }
            current.listener.cancel()
            tailscaleListener = nil
        }
        if let address, let listener = listen(on: address) { tailscaleListener = (address, listener) }
    }

    /// For every client watching a chat, push new transcript lines, a pending
    /// selection prompt, and the agent's busy (typing) state as they change.
    private func tailChats() {
        for conn in connections.values where conn.authed && !conn.chatOffsets.isEmpty {
            for id in Array(conn.chatOffsets.keys) {
                let offset = conn.chatOffsets[id] ?? 0
                let (messages, newOffset, prompt, busy) = MainActor.assumeIsolated {
                    () -> ([[String: Any]], UInt64, [String: Any]?, Bool) in
                    let r = appState?.remoteChatRead(sessionID: id.uuidString, from: offset)
                    let isBusy = appState?.remoteBusy(sessionID: id.uuidString) ?? false
                    // Only look for a pending prompt when the agent is idle — while
                    // it's working it isn't waiting on us, and this skips the
                    // heavier transcript scan on every tick.
                    let prompt = isBusy ? nil : appState?.remotePrompt(sessionID: id.uuidString)
                    return (r?.messages ?? [], r?.offset ?? offset, prompt, isBusy)
                }

                conn.chatOffsets[id] = newOffset
                if !messages.isEmpty {
                    send(conn, ["t": "chatAppend", "id": id.uuidString, "messages": messages])
                }

                let key = prompt.map { "\($0["question"] ?? "")|\(($0["options"] as? [String] ?? []).joined(separator: "~"))" } ?? ""
                if conn.promptKey[id] != key {
                    conn.promptKey[id] = key
                    if let prompt {
                        send(conn, ["t": "prompt", "id": id.uuidString,
                                    "question": prompt["question"] ?? "",
                                    "options": prompt["options"] ?? [],
                                    "cursor": prompt["cursor"] ?? 0])
                    } else {
                        send(conn, ["t": "promptCleared", "id": id.uuidString])
                    }
                }

                if conn.busyState[id] != busy {
                    conn.busyState[id] = busy
                    send(conn, ["t": "busy", "id": id.uuidString, "busy": busy])
                }
            }
        }
    }

    /// Pushes the current session list to every authed client. Called when
    /// sessions are added (incl. agent-spawned helpers), renamed, removed, or
    /// change state on the desktop, so the phone stays live without polling.
    func broadcastSessions() {
        for conn in connections.values where conn.authed { sendSessions(conn) }
    }

    /// Streams a chunk of a session's output to every attached client.
    func distribute(sessionID: UUID, data: Data) {
        let b64 = data.base64EncodedString()
        for conn in connections.values where conn.authed && conn.attached.contains(sessionID) {
            send(conn, ["t": "output", "id": sessionID.uuidString, "data": b64])
        }
    }

    // MARK: Connection lifecycle

    private func accept(_ connection: NWConnection) {
        guard case .hostPort(let remote, _) = connection.endpoint, RemoteAccess.isAllowed(remote),
              connections.count < Self.maxConnections, !throttle.isBlocked("\(remote)") else {
            connection.cancel()
            return
        }
        let conn = Conn(connection, host: "\(remote)")
        connections[ObjectIdentifier(connection)] = conn
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                if self?.connections[ObjectIdentifier(connection)]?.authed == true {
                    MetricsStore.record(MetricEvent(category: "remote", type: "disconnected"))
                }
                self?.connections[ObjectIdentifier(connection)] = nil
            default: break
            }
        }
        connection.start(queue: .main)
        receive(conn)
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.authTimeout) { [weak conn] in
            if let conn, !conn.authed { conn.connection.cancel() }
        }
    }

    private func receive(_ conn: Conn) {
        conn.connection.receiveMessage { [weak self] data, _, _, error in
            if let data { self?.handle(conn, data) }
            if error == nil { self?.receive(conn) } else { conn.connection.cancel() }
        }
    }

    private func handle(_ conn: Conn, _ data: Data) {
        guard conn.authed || data.count <= Self.maxHelloBytes else { conn.connection.cancel(); return }
        guard
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = obj["t"] as? String
        else { return }

        switch type {
        case "hello":
            if !throttle.isBlocked(conn.host), RemoteAccess.matches(obj["token"] as? String ?? "", token) {
                conn.authed = true
                MetricsStore.record(MetricEvent(category: "remote", type: "connected"))
                send(conn, ["t": "welcome"])
                sendSessions(conn)
            } else {
                conn.authed = false
                throttle.recordFailure(from: conn.host)
                MetricsStore.record(MetricEvent(category: "remote", type: "authFailed"))
                send(conn, ["t": "error", "msg": "bad token"], thenClose: true)
            }

        case "list" where conn.authed:
            sendSessions(conn)

        case "attach" where conn.authed:
            guard let id = uuid(obj["id"]) else { return }
            conn.attached.insert(id)
            let snapshot = MainActor.assumeIsolated { appState?.session(id)?.recentOutput }
            if let snapshot, !snapshot.isEmpty {
                send(conn, ["t": "output", "id": id.uuidString, "data": snapshot.base64EncodedString()])
            }

        case "detach" where conn.authed:
            if let id = uuid(obj["id"]) { conn.attached.remove(id) }

        case "input" where conn.authed:
            guard let id = uuid(obj["id"]),
                  let b64 = obj["data"] as? String,
                  let bytes = Data(base64Encoded: b64) else { return }
            MainActor.assumeIsolated { appState?.session(id)?.sendInput(bytes) }

        case "create" where conn.authed:
            guard let projectID = obj["projectID"] as? String,
                  let agent = obj["agent"] as? String else { return }
            let title = obj["title"] as? String ?? ""
            let model = obj["model"] as? String
            let mcp = obj["mcp"] as? [String] ?? []
            MainActor.assumeIsolated {
                appState?.remoteCreateSession(projectID: projectID, agent: agent, title: title, model: model, mcp: mcp)
            }

        case "createProject" where conn.authed:
            guard let name = obj["name"] as? String else { return }
            MainActor.assumeIsolated { appState?.remoteCreateProject(name: name) }

        case "rename" where conn.authed:
            guard let id = obj["id"] as? String, let title = obj["title"] as? String else { return }
            MainActor.assumeIsolated { appState?.remoteRenameSession(id: id, title: title) }

        case "delete" where conn.authed:
            guard let id = obj["id"] as? String else { return }
            MainActor.assumeIsolated { appState?.remoteDeleteSession(id: id) }

        case "openChat" where conn.authed:
            guard let id = uuid(obj["id"]) else { return }
            // Wake a dormant session so it's live by the time the user types.
            MainActor.assumeIsolated { appState?.remoteWake(sessionID: id.uuidString) }
            let result = MainActor.assumeIsolated { appState?.remoteChatRead(sessionID: id.uuidString, from: 0) }
            // Send recent history (cap so a long transcript stays snappy) and
            // start tailing from the true end of file.
            let messages = result?.messages ?? []
            conn.chatOffsets[id] = result?.offset ?? 0
            // Cap initial history so a chat opens quickly over a remote link.
            send(conn, ["t": "chat", "id": id.uuidString, "messages": Array(messages.suffix(50))])

        case "closeChat" where conn.authed:
            if let id = uuid(obj["id"]) {
                conn.chatOffsets[id] = nil
                conn.promptKey[id] = nil
                conn.busyState[id] = nil
            }

        case "choose" where conn.authed:
            guard let id = obj["id"] as? String, let index = obj["index"] as? Int else { return }
            MainActor.assumeIsolated { appState?.remoteChoose(sessionID: id, index: index) }

        case "key" where conn.authed:
            guard let id = obj["id"] as? String, let key = obj["key"] as? String else { return }
            MainActor.assumeIsolated { appState?.remoteSendKey(sessionID: id, key: key) }

        case "say" where conn.authed:
            guard let id = obj["id"] as? String, let text = obj["text"] as? String else { return }
            MainActor.assumeIsolated { appState?.remoteSay(sessionID: id, text: text) }

        case "usage" where conn.authed:
            sendUsage(conn)

        case "improve" where conn.authed:
            guard let text = obj["text"] as? String else { return }
            MainActor.assumeIsolated {
                appState?.remoteImprove(text: text) { [weak self, weak conn] improved in
                    guard let self, let conn else { return }
                    self.send(conn, ["t": "improved", "text": improved])
                }
            }

        case "image" where conn.authed:
            guard let id = obj["id"] as? String, let data = obj["data"] as? String else { return }
            let ext = obj["ext"] as? String ?? "png"
            let caption = obj["caption"] as? String ?? ""
            MainActor.assumeIsolated { appState?.remoteSaveImage(sessionID: id, base64: data, ext: ext, caption: caption) }

        case "getImage" where conn.authed:
            guard let path = obj["path"] as? String else { return }
            let b64 = MainActor.assumeIsolated { appState?.remoteImageData(path: path) }
            if let b64 { send(conn, ["t": "imageData", "path": path, "data": b64]) }

        default:
            break
        }
    }

    private func sendSessions(_ conn: Conn) {
        let (list, projects) = MainActor.assumeIsolated {
            (appState?.remoteSessions() ?? [], appState?.remoteProjects() ?? [])
        }
        send(conn, ["t": "sessions", "sessions": list, "projects": projects,
                    "mcpServers": OptionalMCPCatalog.all().map(\.id)])
    }

    private func sendUsage(_ conn: Conn) {
        let payload = MainActor.assumeIsolated { appState?.remoteUsage() ?? [:] }
        var msg: [String: Any] = ["t": "usage"]
        msg.merge(payload) { a, _ in a }
        send(conn, msg)
    }

    private func send(_ conn: Conn, _ object: [String: Any], thenClose: Bool = false) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "send", metadata: [metadata])
        conn.connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
            if thenClose { conn.connection.cancel() }
        })
    }

    private func uuid(_ any: Any?) -> UUID? {
        (any as? String).flatMap(UUID.init(uuidString:))
    }
}
