import Foundation

/// The environment for any agent/CLI process Nexus launches — used by both the
/// interactive terminal launcher (`TerminalSession`) and the headless
/// scheduled-task runner (`ScheduledRunner`), so they behave identically.
enum ChildEnvironment {
    /// Strips Claude Code's nested-session markers and injects user secrets.
    ///
    /// The stripping matters: if Nexus was itself launched from inside a Claude
    /// Code session, `CLAUDECODE`/`CLAUDE_CODE_*`/`AI_AGENT` are inherited, and a
    /// launched `claude` then sees itself as a child session that does NOT
    /// persist to `~/.claude/projects` — silently losing history. Removing them
    /// makes launched agents normal top-level sessions.
    ///
    /// Secrets are injected as env vars so agents reference them by name without
    /// the raw value ever appearing in a prompt/chat; `NEXUS_SECRETS` lists the
    /// available names for discovery.
    /// `agent`/`project` (when known) are exported as `NEXUS_AGENT` /
    /// `NEXUS_PROJECT` so tools the agent runs — e.g. `notify-me` — can say who
    /// they are acting for.
    static func make(agent: String? = nil, project: String? = nil) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        for key in env.keys where key == "CLAUDECODE" || key == "AI_AGENT" || key.hasPrefix("CLAUDE_CODE") {
            env.removeValue(forKey: key)
        }
        if let agent, !agent.isEmpty { env["NEXUS_AGENT"] = agent }
        if let project, !project.isEmpty { env["NEXUS_PROJECT"] = project }
        // Real-Chrome browser route (`playwright-cli attach --extension=chrome`):
        // an explicit binary path stops the CLI from reading Chrome's profile
        // folder to look for the extension (macOS denies that to processes we
        // launch → "Playwright Extension not found"). Do NOT also set
        // PLAYWRIGHT_MCP_BACKGROUND: in a hidden tab Playwright clicks time out,
        // so popups (Google sign-in), Post buttons etc. silently never fire.
        if Preferences.browserAutomationEnabled && Preferences.browserUsesRealChrome {
            env["PLAYWRIGHT_MCP_EXECUTABLE_PATH"] = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
        }
        // Last on PATH, so tools the user already has win.
        env["NEXUS_TOOLS"] = AgentTool.directory.path
        env["NEXUS_TOOLS_DIR"] = AgentTool.directory.path
        env["NEXUS_TOOLS_INSTALLER"] = AgentTool.installer?.path
        env["PATH"] = (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin") + ":" + AgentTool.binDirectory.path
        let secrets = SecretsStore.all()
        for (name, value) in secrets { env[name] = value }
        if !secrets.isEmpty {
            env["NEXUS_SECRETS"] = secrets.keys.sorted().joined(separator: ",")
        }
        return env
    }
}
