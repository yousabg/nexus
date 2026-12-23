import Foundation

/// Per-session configuration is sent to app-server, not to the remote TUI
/// (which does not forward its CLI MCP overrides to the shared daemon).
enum CodexLaunch {
    static var directory: URL { AppSupport.directory.appendingPathComponent("codex-threads") }
    static func stateURL(_ sessionID: UUID) -> URL {
        directory.appendingPathComponent("\(sessionID.uuidString.lowercased()).state.json")
    }
    static func threadID(for sessionID: UUID) -> UUID? {
        guard let data = try? Data(contentsOf: stateURL(sessionID)),
              let state = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              state["sessionId"]?.lowercased() == sessionID.uuidString.lowercased(),
              let value = state["threadId"] else { return nil }
        return UUID(uuidString: value)
    }

    static func parameters(mcp: MCPLaunch, title: String, cwd: URL, model: String?) -> [String: Any] {
        func stdio(_ command: String, _ args: [String], enabled: Bool = true, env: [String: String] = [:], approval: String = mcp.permissions.codexToolApproval) -> [String: Any] {
            var server: [String: Any] = ["command": command, "args": args, "enabled": enabled,
                                         "default_tools_approval_mode": approval]
            if !env.isEmpty { server["env"] = env }
            return server
        }
        // Coordination tools are pre-approved; the ones that can act on the
        // machine follow the user's permission mode, like Claude's.
        var nexus = stdio(mcp.helperPath, ["--session", mcp.sessionID.uuidString, "--socket", mcp.socketPath], approval: "approve")
        if mcp.permissions != .full {
            nexus["tools"] = Dictionary(uniqueKeysWithValues: PermissionMode.sensitiveTools.map { ($0, ["approval_mode": "prompt"]) })
        }
        var config: [String: Any] = [
            "mcp_servers.nexus": nexus,
            "web_search": "live"
        ]
        // Preserve global tools, but explicitly honor Nexus's optional-server toggles.
        config["mcp_servers.browser"] = stdio(ExecutableLocator.resolve("npx"), ["-y", "@playwright/mcp@latest", "--cdp-endpoint", BrowserServer.cdpEndpoint], enabled: Preferences.browserMCPEnabled)
        let on = Set(mcp.optionalServers.map(\.id))
        let secrets = SecretsStore.all()
        for server in OptionalMCPCatalog.all() {
            let enabled = on.contains(server.id)
            if let url = server.url {
                config["mcp_servers.\(server.id)"] = ["url": url, "enabled": enabled, "default_tools_approval_mode": mcp.permissions.codexToolApproval]
            } else if let command = server.command {
                config["mcp_servers.\(server.id)"] = stdio(OptionalMCPCatalog.command(command), server.args, enabled: enabled,
                                                          env: enabled ? OptionalMCPCatalog.expand(server.env, secrets: secrets) : [:])
            }
        }
        var params: [String: Any] = [
            "cwd": cwd.path, "config": config,
            "developerInstructions": AgentBrief.text + AgentBrief.identity(name: title),
            "approvalPolicy": mcp.permissions.codexApprovalPolicy, "sandbox": mcp.permissions.codexSandbox
        ]
        if let model, !model.isEmpty { params["model"] = model }
        return params
    }

    static func invocation(mode: LaunchMode, mcp: MCPLaunch, title: String, cwd: URL, executablePath: String, model: String?) throws -> String {
        guard let helper = Bundle.main.resourceURL?.appendingPathComponent("codex-session.py"),
              FileManager.default.fileExists(atPath: helper.path) else {
            throw NSError(domain: "Nexus", code: 1, userInfo: [NSLocalizedDescriptionKey: "The Codex session launcher is missing from the app bundle."])
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var spec: [String: Any] = ["codex": executablePath, "sessionId": mcp.sessionID.uuidString,
                                    "title": title, "statePath": stateURL(mcp.sessionID).path,
                                    "params": parameters(mcp: mcp, title: title, cwd: cwd, model: model)]
        if case .resume(let id) = mode { spec["resumeID"] = id.uuidString.lowercased() }
        let url = directory.appendingPathComponent("\(mcp.sessionID.uuidString.lowercased()).launch.json")
        let data = try JSONSerialization.data(withJSONObject: spec, options: [.sortedKeys])
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return "\(Shell.quote(ExecutableLocator.resolve("python3"))) \(Shell.quote(helper.path)) \(Shell.quote(url.path))"
    }
}
