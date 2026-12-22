import Foundation

/// What powers a session: an AI CLI (Claude/Codex) or a plain shell. This is the
/// single place that knows how the kinds differ; the rest of the app is uniform.
enum AgentKind: String, Codable, CaseIterable, Identifiable {
    case claude
    case codex
    case terminal

    var id: String { rawValue }

    /// True for AI-backed sessions (participate in the comms bus / roster).
    var isAgent: Bool { self != .terminal }

    /// Choices offered by "New Session" — Terminal lives in its own panel
    /// (`TerminalsPanel`) instead, created there.
    static var interactiveCases: [AgentKind] { [.claude, .codex] }

    var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .terminal: return "Terminal"
        }
    }

    /// Executable to look for on disk / PATH (unused for `.terminal`).
    var executableName: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .terminal: return "zsh"
        }
    }

    var iconSystemName: String {
        switch self {
        case .claude: return "sparkle"
        case .codex: return "chevron.left.slash.chevron.right"
        case .terminal: return "terminal"
        }
    }

    /// Builds the program invocation (without the surrounding shell). Not called
    /// for `.terminal`, which launches the shell directly.
    func invocation(mode: LaunchMode, pinnedID: UUID, title: String, workingDirectory: URL, executablePath: String, mcp: MCPLaunch?, model: String? = nil, remoteControlName: String? = nil) throws -> String {
        let exe = Shell.quote(executablePath)
        let claudePermission = PermissionMode.current.claudeFlags.map { " \($0)" }.joined()

        var command: String
        switch (self, mode) {
        case (.claude, .fresh):
            command = "\(exe) --session-id \(pinnedID.uuidString.lowercased()) -n \(Shell.quote(title))\(claudePermission)"
        case (.claude, .resume(let id)):
            command = "\(exe) --resume \(id.uuidString.lowercased())\(claudePermission)"
        case (.codex, _):
            guard let mcp else { throw NSError(domain: "Nexus", code: 2, userInfo: [NSLocalizedDescriptionKey: "Codex requires a Nexus session identity."]) }
            return try CodexLaunch.invocation(mode: mode, mcp: mcp, title: title, cwd: workingDirectory, executablePath: executablePath, model: model)
        case (.terminal, _):
            return ""
        }
        // Both CLIs accept `--model`; callers supply a provider-appropriate name.
        if let model, !model.isEmpty {
            command += " --model \(Shell.quote(model))"
        }
        // Claude registers this session with Anthropic's cloud. Codex is already
        // attached to the shared app-server through `--remote unix://` above.
        if case .claude = self, let remoteControlName, !remoteControlName.isEmpty {
            command += " --remote-control \(Shell.quote(remoteControlName))"
        }
        if let mcp { command += mcpFlags(mcp, title: title) }
        return command
    }

    /// Per-agent flags that attach the session to the comms bus. `title` is the
    /// session's name, injected so the agent knows its own identity.
    private func mcpFlags(_ mcp: MCPLaunch, title: String) -> String {
        switch self {
        case .claude:
            // `--strict-mcp-config`: use ONLY the servers we pass here, ignoring
            // the user's global `~/.claude.json`, so a session doesn't start every
            // server they have. Extra ones are opt-in per session.
            return " --mcp-config \(Shell.quote(AgentKind.privateFile(mcp.claudeConfigJSON, name: "\(mcp.sessionID.uuidString).mcp.json") ?? mcp.claudeConfigJSON)) --strict-mcp-config"
                + " --allowedTools \(Shell.quote(mcp.allowedTools))"
                // Strip Claude Code's built-in `SendMessage` tool: it targets CC's
                // own background subagents, NOT Nexus peers, so the model would
                // grab it instead of `mcp__nexus__send_message` and its message
                // would vanish ("no agent named 'X' is reachable"). Removing it
                // leaves send_message (the Nexus one) as the only messaging tool.
                + " --disallowedTools \(Shell.quote("SendMessage"))"
                + AgentKind.systemPromptFlag(AgentBrief.text + AgentBrief.identity(name: title), sessionID: mcp.sessionID)
        case .codex, .terminal:
            return ""
        }
    }
}

extension AgentKind {
    /// Passes the agent brief as a FILE, not inline. Inline, the whole brief sat
    /// on every agent's command line, so any loose `pkill -f <pattern>` an agent
    /// ran to stop its own script could match words in it and kill the others.
    /// Falls back to inline only if the file cannot be written.
    fileprivate static func systemPromptFlag(_ text: String, sessionID: UUID) -> String {
        if let path = privateFile(text, name: "\(sessionID.uuidString).txt") {
            return " --append-system-prompt-file \(Shell.quote(path))"
        }
        return " --append-system-prompt \(Shell.quote(text))"
    }

    /// Writes launch data only this user can read. The MCP config can hold tokens,
    /// and anything on a command line is visible to every process on the Mac.
    fileprivate static func privateFile(_ text: String, name: String) -> String? {
        let fm = FileManager.default
        let dir = AppSupport.directory.appendingPathComponent("prompts", isDirectory: true)
        let file = dir.appendingPathComponent(name)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try text.write(to: file, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            return file.path
        } catch {
            return nil
        }
    }
}

/// How a session's process should start.
enum LaunchMode {
    case fresh
    case resume(UUID)
}
