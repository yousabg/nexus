import Foundation

/// The in-app MCP server + message router. Each connected session speaks
/// newline-delimited JSON-RPC (via its relay); this handles `initialize`,
/// `tools/list`, `tools/call`, keeps the roster, and routes messages.
///
/// Runs on the main actor so it shares state with the UI directly. Everything a
/// tool needs about *who* a session is comes from `sessionsProvider` (AppState);
/// *what* it's doing (status) and its inbox live here.
@MainActor
final class CommsRouter: ObservableObject {
    /// Self-reported status per session id.
    @Published private(set) var statuses: [UUID: PeerStatus] = [:]
    /// Full message log (for the comms panel).
    @Published private(set) var log: [CommsMessage] = []
    /// Projects whose comms are paused (manually or by the loop guard).
    @Published private(set) var pausedProjects: Set<UUID> = []

    // Guardrails against runaway agent-to-agent loops. Deliberately low: every
    // message re-bills the recipient's whole context on its next turn, so chatter
    // is the biggest usage sink in a multi-agent project. Tightened from 20/40.
    private let maxPerSenderPerMinute = 8
    private let maxPerProjectPerMinute = 30
    private var sendTimes: [UUID: [Date]] = [:]      // per sender
    private var projectSendTimes: [UUID: [Date]] = [:]  // per project

    /// Provided by AppState: identity of every live session.
    var sessionsProvider: () -> [SessionDescriptor] = { [] }
    /// Provided by AppState: project id → name, for cross-project addressing.
    var projectNames: () -> [UUID: String] = { [:] }
    /// Provided by AppState: deliver a message to a recipient (inject when idle).
    var deliver: (CommsMessage) -> Void = { _ in }
    /// Provided by AppState: run a command in a plain terminal session.
    var runInTerminal: (UUID, String) -> Void = { _, _ in }
    /// Provided by AppState: read a terminal session's current screen.
    var terminalScreen: (UUID) -> String = { _ in "" }
    /// Provided by AppState: create a new agent (caller, kind, name, model?) → new id.
    var spawnAgent: (UUID, String, String, String?, [String]) -> UUID? = { _, _, _, _, _ in nil }
    /// Provided by AppState: change a session's model by id (target, model) —
    /// relaunches it to apply.
    var setAgentModel: (UUID, String) -> Void = { _, _ in }
    /// Provided by AppState: rename a session by id (target, new name).
    var renameAgent: (UUID, String) -> Void = { _, _ in }
    /// Provided by AppState: delete an agent by id. Guarded behaviorally — the
    /// agent must get the user's explicit verbal go-ahead before calling
    /// `delete_agent` (see the tool description + brief), not by a UI gate.
    var deleteAgent: (UUID) -> Void = { _ in }
    /// Provided by AppState: wake a dormant agent by id (agent-initiated).
    /// Returns a human-readable status line. Idempotent (a running agent is
    /// left as-is). Safe from the old idle-loop: agents can't sleep each other
    /// anymore, so a wake can't oscillate — only the user (or memory pressure)
    /// sleeps agents.
    var wakeAgent: (UUID) -> String = { _ in "" }
    /// Provided by AppState: scheduled-task management (caller, …).
    /// (caller, recipient agent, name, prompt, every, at).
    var scheduleTask: (UUID, UUID, String, String, String, String?) -> String = { _, _, _, _, _, _ in "" }
    var listScheduled: (UUID) -> [[String: Any]] = { _ in [] }
    var cancelScheduled: (UUID, String) -> String = { _, _ in "" }
    /// Alerts: (caller, recipient, name, check, every, instructions?, repeat?).
    var createAlert: (UUID, UUID, String, String, String, String?, String?) -> String = { _, _, _, _, _, _, _ in "" }
    var listAlerts: (UUID) -> [[String: Any]] = { _ in [] }
    var deleteAlert: (UUID, String) -> String = { _, _ in "" }
    /// (caller, task name, new recipient agent) — re-point a task at another agent.
    var setScheduledAgent: (UUID, String, UUID) -> String = { _, _, _ in "" }

    /// Cap on agents per project so agents can't runaway-spawn.
    private let maxAgentsPerProject = 8

    private var inboxes: [UUID: [CommsMessage]] = [:]
    private var connections: [UUID: SocketConnection] = [:]

    // MARK: Connection lifecycle

    func register(_ connection: SocketConnection, sessionID: UUID) {
        connections[sessionID] = connection
        connection.setOnLine { [weak self, weak connection] line in
            Task { @MainActor in
                self?.handle(line: line, from: sessionID) { connection?.send($0) }
            }
        }
        connection.onClose = { [weak self] in
            Task { @MainActor in self?.connections[sessionID] = nil }
        }
    }

    func clearStatus(for sessionID: UUID) {
        statuses[sessionID] = nil
        inboxes[sessionID] = nil
    }

    /// Pending (undelivered) messages for a recipient, used by AppState to flush
    /// the queue when a session becomes idle.
    func pendingMessages(for sessionID: UUID) -> [CommsMessage] {
        (inboxes[sessionID] ?? []).filter { !$0.delivered }
    }

    func markDelivered(_ messageID: UUID, for sessionID: UUID) {
        if let i = inboxes[sessionID]?.firstIndex(where: { $0.id == messageID }) {
            inboxes[sessionID]?[i].delivered = true
        }
        if let j = log.firstIndex(where: { $0.id == messageID }) {
            log[j].delivered = true
        }
    }

    // MARK: JSON-RPC dispatch

    private func handle(line: String, from sessionID: UUID, reply: @escaping (String) -> Void) {
        guard
            let data = line.data(using: .utf8),
            let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return }

        let method = msg["method"] as? String
        let id = msg["id"]  // NSNumber / String / nil
        let params = msg["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            let version = params["protocolVersion"] as? String ?? "2025-06-18"
            reply(response(id, [
                "protocolVersion": version,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "nexus", "version": "1.0"],
            ]))
        case "notifications/initialized":
            break
        case "ping":
            reply(response(id, [:]))
        case "tools/list":
            reply(response(id, ["tools": Self.toolSchemas]))
        case "tools/call":
            handleToolCall(params: params, id: id, from: sessionID, reply: reply)
        default:
            if id != nil, !(id is NSNull) {
                reply(errorResponse(id, code: -32601, message: "method not found: \(method ?? "?")"))
            }
        }
    }

    private func handleToolCall(params: [String: Any], id: Any?, from sessionID: UUID, reply: (String) -> Void) {
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]

        let text: String
        switch name {
        case "list_peers":
            text = jsonText(listPeers(from: sessionID))
        case "list_all_agents":
            text = jsonText(listAllAgents(from: sessionID))
        case "update_status":
            let state = SessionState(rawValue: args["state"] as? String ?? "") ?? .working
            updateStatus(sessionID, state: state, task: args["task"] as? String ?? "")
            text = "status updated"
        case "send_message":
            text = sendMessage(from: sessionID, toName: args["to"] as? String ?? "", content: args["content"] as? String ?? "", projectName: args["project"] as? String)
        case "read_inbox":
            text = jsonText(readInbox(sessionID))
        case "list_terminals":
            text = jsonText(listTerminals(from: sessionID))
        case "run_in_terminal":
            text = runTerminalCommand(from: sessionID, terminalName: args["terminal"] as? String ?? "", command: args["command"] as? String ?? "")
        case "read_terminal":
            text = readTerminalScreen(from: sessionID, terminalName: args["terminal"] as? String ?? "")
        case "create_agent":
            text = createAgent(from: sessionID, kind: args["agent"] as? String ?? "claude", name: args["name"] as? String ?? "", task: args["task"] as? String, model: args["model"] as? String, mcp: args["mcp"] as? [String] ?? [])
        case "set_agent_model":
            text = setAgentModelTool(from: sessionID, target: args["target"] as? String ?? "", model: args["model"] as? String ?? "")
        case "rename_agent":
            text = renameAgentTool(from: sessionID, target: args["target"] as? String ?? "", newName: args["new_name"] as? String ?? "")
        case "delete_agent":
            text = deleteAgentTool(from: sessionID, target: args["target"] as? String ?? "")
        case "wake_agent":
            text = wakeAgentTool(from: sessionID, target: args["target"] as? String ?? "")
        case "schedule_task":
            let recipientName = args["agent"] as? String ?? ""
            if let recipient = resolveSelfOrPeer(from: sessionID, target: recipientName) {
                text = scheduleTask(sessionID, recipient.id, args["name"] as? String ?? "", args["prompt"] as? String ?? "",
                                    args["every"] as? String ?? "", args["at"] as? String)
            } else {
                text = "error: no agent named '\(recipientName)' in this project. Omit `agent` to receive the task yourself, or use a name from list_peers."
            }
        case "list_scheduled":
            text = jsonText(listScheduled(sessionID))
        case "cancel_scheduled":
            text = cancelScheduled(sessionID, args["name"] as? String ?? "")
        case "create_alert":
            let recipientName = args["agent"] as? String ?? ""
            if let recipient = resolveSelfOrPeer(from: sessionID, target: recipientName) {
                text = createAlert(sessionID, recipient.id, args["name"] as? String ?? "", args["check"] as? String ?? "",
                                   args["every"] as? String ?? "", args["instructions"] as? String, args["repeat"] as? String)
            } else {
                text = "error: no agent named '\(recipientName)' in this project. Omit `agent` to be pinged yourself, or use a name from list_peers."
            }
        case "list_alerts":
            text = jsonText(listAlerts(sessionID))
        case "delete_alert":
            text = deleteAlert(sessionID, args["name"] as? String ?? "")
        case "set_scheduled_agent":
            let recipientName = args["agent"] as? String ?? ""
            if let recipient = resolveSelfOrPeer(from: sessionID, target: recipientName) {
                text = setScheduledAgent(sessionID, args["name"] as? String ?? "", recipient.id)
            } else {
                text = "error: no agent named '\(recipientName)' in this project. Use \"self\" or a name from list_peers."
            }
        default:
            reply(errorResponse(id, code: -32602, message: "unknown tool: \(name)"))
            return
        }
        reply(response(id, ["content": [["type": "text", "text": text]], "isError": false]))
    }

    // MARK: Tools

    private func listPeers(from sessionID: UUID) -> [[String: Any]] {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return [] }
        return all
            .filter { $0.projectID == me.projectID && $0.id != sessionID && $0.agent.isAgent }
            .map { peer in
                var row: [String: Any] = ["name": peer.name, "agent": peer.agent.displayName, "running": peer.isRunning]
                if let status = statuses[peer.id] {
                    row["state"] = status.state.rawValue
                    row["task"] = status.task
                } else {
                    row["state"] = "unknown"
                    row["task"] = ""
                }
                return row
            }
    }

    private func updateStatus(_ sessionID: UUID, state: SessionState, task: String) {
        statuses[sessionID] = PeerStatus(state: state, task: task, updatedAt: Date())
    }

    /// Sends to an agent in the caller's OWN project by default. `projectName`
    /// (optional) targets an agent in a DIFFERENT project — the escape hatch for
    /// the rare case an agent genuinely needs to reach across projects.
    private func sendMessage(from sessionID: UUID, toName: String, content: String, projectName: String?) -> String {
        let all = sessionsProvider()
        guard let sender = all.first(where: { $0.id == sessionID }) else { return "error: unknown sender" }

        // Resolve which project to look in: another named project, or own.
        let targetProjectID: UUID
        if let projectName, !projectName.trimmingCharacters(in: .whitespaces).isEmpty {
            let names = projectNames()
            guard let pid = names.first(where: { $0.value.caseInsensitiveCompare(projectName) == .orderedSame })?.key else {
                return "error: no project named '\(projectName)'. Use list_all_agents to see projects and their agents."
            }
            targetProjectID = pid
        } else {
            targetProjectID = sender.projectID
        }

        guard let recipient = all.first(where: {
            $0.projectID == targetProjectID && $0.id != sessionID && $0.agent.isAgent &&
            $0.name.caseInsensitiveCompare(toName) == .orderedSame
        }) else {
            let scope = projectName.map { "in project '\($0)'" } ?? "in this project"
            return "error: no agent named '\(toName)' \(scope)"
        }
        return enqueue(from: sender, to: recipient, content: content)
    }

    /// Every agent across ALL projects (not just the caller's), each tagged with
    /// its project — discovery for the rare cross-project message. `same_project`
    /// flags the caller's own peers (which `list_peers` shows without the noise).
    private func listAllAgents(from sessionID: UUID) -> [[String: Any]] {
        let all = sessionsProvider()
        let names = projectNames()
        guard let me = all.first(where: { $0.id == sessionID }) else { return [] }
        return all
            .filter { $0.agent.isAgent && $0.id != sessionID }
            .map { peer in
                var row: [String: Any] = [
                    "name": peer.name,
                    "project": names[peer.projectID] ?? "?",
                    "agent": peer.agent.displayName,
                    "running": peer.isRunning,
                    "same_project": peer.projectID == me.projectID,
                ]
                if let status = statuses[peer.id] {
                    row["state"] = status.state.rawValue
                    row["task"] = status.task
                }
                return row
            }
    }

    private func enqueue(from sender: SessionDescriptor, to recipient: SessionDescriptor, content: String) -> String {
        if let blocked = guardrail(for: sender) { return blocked }
        let wasRunning = recipient.isRunning
        let message = CommsMessage(from: sender.id, fromName: sender.name, to: recipient.id, content: content)
        inboxes[recipient.id, default: []].append(message)
        log.append(message)
        deliver(message)
        MetricsStore.record(MetricEvent(
            category: "comms", type: "sent", sessionID: sender.id, projectID: sender.projectID, agent: sender.agent
        ))
        return wasRunning
            ? "delivered to \(recipient.name)"
            : "\(recipient.name) is asleep — your message is queued. Call wake_agent(target: \"\(recipient.name)\") to wake it now so it reads this; otherwise it'll see the message the next time it's woken."
    }

    // MARK: Terminal tools (agents driving plain terminals)

    private func terminal(named name: String, inProjectOf sessionID: UUID) -> SessionDescriptor? {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return nil }
        return all.first {
            $0.projectID == me.projectID && $0.agent == .terminal &&
            $0.name.caseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func listTerminals(from sessionID: UUID) -> [[String: Any]] {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return [] }
        return all
            .filter { $0.projectID == me.projectID && $0.agent == .terminal }
            .map { ["name": $0.name, "running": $0.isRunning] }
    }

    private func runTerminalCommand(from sessionID: UUID, terminalName: String, command: String) -> String {
        guard let term = terminal(named: terminalName, inProjectOf: sessionID) else {
            return "error: no terminal named '\(terminalName)' in this project"
        }
        guard term.isRunning else { return "error: terminal '\(terminalName)' is not running" }
        runInTerminal(term.id, command)
        return "ran in terminal '\(term.name)'. Use read_terminal to see the output."
    }

    private func readTerminalScreen(from sessionID: UUID, terminalName: String) -> String {
        guard let term = terminal(named: terminalName, inProjectOf: sessionID) else {
            return "error: no terminal named '\(terminalName)' in this project"
        }
        return terminalScreen(term.id)
    }

    // MARK: Agent creation (agents spawning helper agents)

    private func createAgent(from sessionID: UUID, kind: String, name: String, task: String?, model: String?, mcp: [String]) -> String {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return "error: unknown caller" }

        let agentCount = all.filter { $0.projectID == me.projectID && $0.agent.isAgent }.count
        guard agentCount < maxAgentsPerProject else {
            MetricsStore.record(MetricEvent(category: "comms", type: "agentSpawnRejected", sessionID: sessionID, projectID: me.projectID))
            return "error: this project already has \(agentCount) agents (max \(maxAgentsPerProject)). Reuse an existing peer instead of creating another."
        }
        let cleanKind = kind.lowercased() == "codex" ? "codex" : "claude"
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return "error: provide a name for the new agent" }

        let cleanModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = cleanModel?.isEmpty == false ? cleanModel : nil

        // Resolve requested MCP servers to canonical names; a typo fails loudly
        // rather than silently spawning an agent without the tools it needs.
        let available = OptionalMCPCatalog.all()
        var mcpServers: [String] = []
        var unknown: [String] = []
        for raw in mcp {
            if let canon = OptionalMCPCatalog.resolve(raw, in: available) {
                if !mcpServers.contains(canon) { mcpServers.append(canon) }
            } else if !raw.trimmingCharacters(in: .whitespaces).isEmpty {
                unknown.append(raw)
            }
        }
        if !unknown.isEmpty {
            return "error: unknown mcp server(s): \(unknown.joined(separator: ", ")). Set up on this Mac: \(available.isEmpty ? "none" : available.map(\.id).joined(separator: ", "))."
        }
        guard let newID = spawnAgent(sessionID, cleanKind, cleanName, effectiveModel, mcpServers) else {
            return "error: could not create the agent"
        }
        MetricsStore.record(MetricEvent(
            category: "comms", type: "agentSpawned", sessionID: sessionID, projectID: me.projectID, detail: cleanKind
        ))

        // Delegate the initial task as a peer message (delivered when it's ready).
        if let task, !task.trimmingCharacters(in: .whitespaces).isEmpty {
            let updated = sessionsProvider()
            if let sender = updated.first(where: { $0.id == sessionID }),
               let recipient = updated.first(where: { $0.id == newID }) {
                _ = enqueue(from: sender, to: recipient, content: "You were created to help with this task: \(task)")
            }
        }

        let taskNote = (task?.trimmingCharacters(in: .whitespaces).isEmpty == false) ? " and delegated the task to it" : ""
        let modelNote = effectiveModel.map { " on model \($0)" } ?? ""
        let mcpNote = mcpServers.isEmpty ? "" : " with MCP: \(mcpServers.joined(separator: ", "))"
        return "created \(cleanKind) agent '\(cleanName)'\(modelNote)\(mcpNote)\(taskNote). It's in the sidebar now; message it by name to coordinate."
    }

    /// Changes an agent's model — a peer or the caller itself — matched by name,
    /// then relaunches it (resuming the same conversation).
    private func setAgentModelTool(from sessionID: UUID, target targetName: String, model: String) -> String {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return "error: unknown caller" }
        let cleanModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanModel.isEmpty else { return "error: provide a model supported by that agent's CLI" }
        guard let target = resolveSelfOrPeer(from: sessionID, target: targetName) else {
            return "error: no agent named '\(targetName)' in this project"
        }
        setAgentModel(target.id, cleanModel)
        MetricsStore.record(MetricEvent(category: "comms", type: "agentModelChanged", sessionID: sessionID, projectID: me.projectID, detail: cleanModel))
        return target.id == sessionID
            ? "switching yourself to model \(cleanModel) — restarting now (your conversation is preserved)."
            : "set '\(target.name)' to model \(cleanModel); it's relaunching on the new model (conversation preserved)."
    }

    /// Resolves a tool's `target` to a session: the caller itself for
    /// ""/"self"/"me" (so an agent can act on itself even if it doesn't know its
    /// own name), otherwise an agent matched by name in the caller's project.
    private func resolveSelfOrPeer(from sessionID: UUID, target: String) -> SessionDescriptor? {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return nil }
        let n = target.trimmingCharacters(in: .whitespaces)
        if n.isEmpty || n.caseInsensitiveCompare("self") == .orderedSame || n.caseInsensitiveCompare("me") == .orderedSame {
            return me
        }
        return all.first {
            $0.projectID == me.projectID && $0.agent.isAgent &&
            $0.name.caseInsensitiveCompare(n) == .orderedSame
        }
    }

    /// Renames an agent in the caller's project — a peer OR the caller itself,
    /// matched by its current name. Names are display-only (sessions resume by
    /// id, not title), so this is safe; peers address each other by the new
    /// name afterward.
    private func renameAgentTool(from sessionID: UUID, target targetName: String, newName: String) -> String {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return "error: unknown caller" }
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return "error: provide a new name" }
        // Can target the caller itself: pass "self"/"me" or your own name.
        guard let target = resolveSelfOrPeer(from: sessionID, target: targetName) else {
            return "error: no agent named '\(targetName)' in this project"
        }
        renameAgent(target.id, clean)
        MetricsStore.record(MetricEvent(category: "comms", type: "agentRenamed", sessionID: sessionID, projectID: me.projectID))
        return target.id == sessionID
            ? "renamed yourself to '\(clean)'"
            : "renamed '\(target.name)' to '\(clean)'"
    }

    /// Deletes an agent in the caller's project — a peer or the caller itself.
    /// The user's confirmation is VERBAL, not a UI gate: agents are instructed
    /// (tool description + brief) to only call this after the user has
    /// explicitly said to delete it. Removal is immediate.
    private func deleteAgentTool(from sessionID: UUID, target targetName: String) -> String {
        let all = sessionsProvider()
        guard let me = all.first(where: { $0.id == sessionID }) else { return "error: unknown caller" }
        guard let target = resolveSelfOrPeer(from: sessionID, target: targetName) else {
            return "error: no agent named '\(targetName)' in this project"
        }
        let isSelf = target.id == sessionID
        deleteAgent(target.id)
        MetricsStore.record(MetricEvent(category: "comms", type: "agentDeleted", sessionID: sessionID, projectID: me.projectID))
        return isSelf ? "deleted yourself" : "deleted '\(target.name)'"
    }

    /// Wakes a dormant peer in the caller's project so it can act on your
    /// message now (rather than waiting for the user to open it). Matched by
    /// name. Waking is idempotent; a running peer is left alone.
    private func wakeAgentTool(from sessionID: UUID, target targetName: String) -> String {
        guard let target = resolveSelfOrPeer(from: sessionID, target: targetName) else {
            return "error: no agent named '\(targetName)' in this project"
        }
        guard target.id != sessionID else { return "you're already awake" }
        MetricsStore.record(MetricEvent(category: "comms", type: "agentWoken", sessionID: sessionID, projectID: target.projectID, agent: target.agent))
        return wakeAgent(target.id)
    }

    /// Returns a rejection reason if this send should be blocked, else records
    /// it and returns nil. Enforces pause, per-sender rate, and a per-project
    /// loop guard that auto-pauses runaway exchanges.
    private func guardrail(for sender: SessionDescriptor) -> String? {
        let project = sender.projectID
        if pausedProjects.contains(project) { return "comms are paused for this project" }

        let now = Date()
        let cutoff = now.addingTimeInterval(-60)
        var senderTimes = (sendTimes[sender.id] ?? []).filter { $0 > cutoff }
        var projTimes = (projectSendTimes[project] ?? []).filter { $0 > cutoff }

        if senderTimes.count >= maxPerSenderPerMinute {
            MetricsStore.record(MetricEvent(category: "comms", type: "rateLimited", sessionID: sender.id, projectID: project, agent: sender.agent))
            return "rate limit reached (\(maxPerSenderPerMinute)/min) — slow down"
        }
        if projTimes.count >= maxPerProjectPerMinute {
            pausedProjects.insert(project)
            MetricsStore.record(MetricEvent(category: "comms", type: "autoPaused", projectID: project))
            return "comms auto-paused: too many messages in this project (possible loop). Resume from the Comms panel."
        }

        senderTimes.append(now); sendTimes[sender.id] = senderTimes
        projTimes.append(now); projectSendTimes[project] = projTimes
        return nil
    }

    // MARK: Pause control (comms panel)

    func isPaused(_ projectID: UUID) -> Bool { pausedProjects.contains(projectID) }

    func setPaused(_ projectID: UUID, _ paused: Bool) {
        if paused { pausedProjects.insert(projectID) } else { pausedProjects.remove(projectID) }
    }

    /// The message log restricted to a set of session ids (one project's sessions).
    func log(for sessionIDs: Set<UUID>) -> [CommsMessage] {
        log.filter { sessionIDs.contains($0.from) || sessionIDs.contains($0.to) }
    }

    private func readInbox(_ sessionID: UUID) -> [[String: Any]] {
        let messages = inboxes[sessionID] ?? []
        inboxes[sessionID] = []
        for message in messages { markDelivered(message.id, for: sessionID) }
        return messages.map { ["from": $0.fromName, "content": $0.content] }
    }

    // MARK: JSON-RPC helpers

    private func response(_ id: Any?, _ result: [String: Any]) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
    }

    private func errorResponse(_ id: Any?, code: Int, message: String) -> String {
        encode(["jsonrpc": "2.0", "id": id ?? NSNull(), "error": ["code": code, "message": message]])
    }

    private func encode(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func jsonText(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Tool schemas

    private static var optionalServerList: String {
        let servers = OptionalMCPCatalog.all()
        if servers.isEmpty { return "none set up" }
        return servers.map { $0.summary.isEmpty ? $0.id : "\($0.id) (\($0.summary))" }.joined(separator: ", ")
    }

    private static var toolSchemas: [[String: Any]] { [
        [
            "name": "list_peers",
            "description": "List the other AI sessions in this project and what each is currently working on.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "update_status",
            "description": "Report what you are currently working on so peers can see it. Call on start and whenever your focus changes.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "state": ["type": "string", "enum": ["working", "idle", "blocked", "done"]],
                    "task": ["type": "string", "description": "Short description of your current task."],
                ],
                "required": ["state", "task"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "send_message",
            "description": "Send a message to another agent, addressed by name. Defaults to your OWN project (from list_peers). To reach an agent in a DIFFERENT project — rare, only when you genuinely need to coordinate across projects — pass its project name in `project` (find agents and their projects with list_all_agents).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "to": ["type": "string", "description": "Recipient agent name."],
                    "content": ["type": "string"],
                    "project": ["type": "string", "description": "Optional. Omit to message within your own project (the normal case). Provide another project's name ONLY to message across projects."],
                ],
                "required": ["to", "content"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "list_all_agents",
            "description": "List every agent across ALL projects (not just yours), each tagged with its project and status. Use this only when you need to find or coordinate with an agent OUTSIDE your project; for your own project, prefer list_peers. Then send_message with the `project` argument to reach one.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "read_inbox",
            "description": "Read and clear messages other sessions have sent you.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "list_terminals",
            "description": "List the plain terminal sessions in this project that you can run commands in.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "run_in_terminal",
            "description": "Run a shell command in a named project terminal so the user can watch it execute. Then use read_terminal to see the output.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "terminal": ["type": "string", "description": "Terminal name (from list_terminals)."],
                    "command": ["type": "string", "description": "The shell command to run."],
                ],
                "required": ["terminal", "command"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "read_terminal",
            "description": "Read the current on-screen output of a named project terminal.",
            "inputSchema": [
                "type": "object",
                "properties": ["terminal": ["type": "string", "description": "Terminal name (from list_terminals)."]],
                "required": ["terminal"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "create_agent",
            "description": "Create another AI agent in this project to split work. It persists, appears in the sidebar, joins this comms bus, and can be messaged by name. Especially useful to bring in the OTHER model for its complementary strengths (see the brief).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "agent": ["type": "string", "enum": ["claude", "codex"], "description": "Which AI to create."],
                    "name": ["type": "string", "description": "Short name for the new agent (shown in the sidebar; used to message it)."],
                    "task": ["type": "string", "description": "Optional initial task to delegate to the new agent."],
                    "model": ["type": "string", "description": "Optional model understood by the selected CLI (for example sonnet/opus for Claude or a Codex model id). Omit to use that CLI's default."],
                    "mcp": ["type": "array", "items": ["type": "string"], "description": "Optional MCP servers to enable on the new agent, by name. Available: \(optionalServerList). Omit for none. Only enable what the agent actually needs — each local server spawns a process."],
                ],
                "required": ["agent", "name"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "set_agent_model",
            "description": "Change the model a Claude or Codex agent runs on — a peer (from list_peers) or yourself. The model name must be valid for that agent's CLI. Relaunches the agent and RESUMES its conversation. Changing your OWN model restarts you.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": ["type": "string", "description": "Name of the agent to change (a peer's name, or your own name to change yourself)."],
                    "model": ["type": "string", "description": "A model name supported by the target agent's CLI."],
                ],
                "required": ["target", "model"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "rename_agent",
            "description": "Rename an agent in this project — a peer (from list_peers) or yourself. Updates the name it's shown and addressed by. Use to give a freshly created agent a clearer <model>-<role> name, or to relabel yourself. Names are display-only; the session keeps its history.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": ["type": "string", "description": "Which agent to rename: a peer's name, your own name, or \"self\" to rename yourself (use \"self\" if you're unsure of your current name)."],
                    "new_name": ["type": "string", "description": "The new name."],
                ],
                "required": ["target", "new_name"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "delete_agent",
            "description": "Delete an agent in this project — a peer (from list_peers) or yourself. Stops its process (transcript stays on disk). IMPORTANT: only call this AFTER the user has explicitly told you to delete this agent, in their own words. Never delete an agent on your own initiative or infer it — get their direct say-so first, then call this.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": ["type": "string", "description": "Name of the agent to delete (a peer's name, or your own name to delete yourself)."],
                ],
                "required": ["target"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "wake_agent",
            "description": "Wake a dormant (asleep) peer in this project so it acts on your message now, instead of waiting for the user to open it. Use this right after send_message when the recipient is asleep and you actually need it working — e.g. handing off a task it must pick up. Only wake a peer you genuinely need active; waking uses memory, so don't wake the whole team by default. You cannot put a peer back to sleep — only the user does that.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "target": ["type": "string", "description": "Name of the dormant peer to wake (from list_peers)."],
                ],
                "required": ["target"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "schedule_task",
            "description": "Schedule a recurring instruction (e.g. 'write and post a blog'). On each fire Nexus MESSAGES a live agent in this project with the prompt — you by default, or the peer you name in `agent` — and that agent carries it out in its own session (woken if asleep, queued until it is idle if busy).",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Short task name."],
                    "prompt": ["type": "string", "description": "The full instruction to run each time it fires."],
                    "every": ["type": "string", "description": "Cadence: daily, hourly, weekly, or a number+unit like 30m, 2h, 1d, 1w (min 5m)."],
                    "at": ["type": "string", "description": "Optional clock time 'HH:mm' (24h) for the first/daily run, e.g. '09:00'."],
                    "agent": ["type": "string", "description": "Optional. Which agent receives the task each time it fires: omit (or \"self\") for yourself, or a peer's name from list_peers. Pick the agent best suited to do the work."],
                ],
                "required": ["name", "prompt", "every"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "list_scheduled",
            "description": "List this project's scheduled tasks (name, cadence, next run, and the agent each one messages).",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "create_alert",
            "description": "Set up an alert: Nexus itself runs a shell `check` command on a cadence (in the project folder, with the user's secrets as env vars — NO model usage) and messages an agent only when the check exits 0. Use this instead of a scheduled task whenever the job is 'watch for X and act only if it happens' (a price crossing a level, a deploy failing, a file or API changing, a process dying). Write the check so exit 0 means 'ping now'; whatever it prints to stdout is included in the ping. Edge-triggered: one ping each time the condition becomes true, unless `repeat` is set.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Short alert name, unique in this project."],
                    "check": ["type": "string", "description": "Shell command (zsh) run from the project folder. Exit status 0 = condition met → ping. Non-zero = nothing happens. Keep it fast (killed after 45s) and side-effect free; put anything long in a script file and call it. Print the relevant facts to stdout."],
                    "every": ["type": "string", "description": "How often to run the check: 1m, 5m, 30m, hourly, 2h, daily (min 1m)."],
                    "instructions": ["type": "string", "description": "What the pinged agent should do when it triggers. Make it self-contained — it may arrive long after you set it up."],
                    "agent": ["type": "string", "description": "Optional. Who gets pinged: omit (or \"self\") for yourself, or a peer's name from list_peers."],
                    "repeat": ["type": "string", "description": "Optional. Re-ping this often while the condition STAYS true (e.g. 2h, min 5m). Omit to ping once per episode."],
                ],
                "required": ["name", "check", "every"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "list_alerts",
            "description": "List this project's alerts: check command, cadence, who gets pinged, last result and when it last fired.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
        ],
        [
            "name": "delete_alert",
            "description": "Delete an alert in this project by name.",
            "inputSchema": [
                "type": "object",
                "properties": ["name": ["type": "string", "description": "Name of the alert to delete."]],
                "required": ["name"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "set_scheduled_agent",
            "description": "Change which agent a scheduled task in this project is delivered to — yourself or a peer. Keeps the task's prompt, cadence and next run; only the recipient changes. Also use it to move a legacy headless task onto a live agent.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "name": ["type": "string", "description": "Name of the scheduled task (from list_scheduled)."],
                    "agent": ["type": "string", "description": "The agent that should receive it from now on: \"self\" for yourself, or a peer's name from list_peers."],
                ],
                "required": ["name", "agent"],
                "additionalProperties": false,
            ],
        ],
        [
            "name": "cancel_scheduled",
            "description": "Cancel a scheduled task by name.",
            "inputSchema": [
                "type": "object",
                "properties": ["name": ["type": "string", "description": "Name of the scheduled task to cancel."]],
                "required": ["name"],
                "additionalProperties": false,
            ],
        ],
    ] }
}
