import Foundation

/// How much agents may do without asking. The user picks this in
/// Settings → Permissions; it applies to agents started afterwards.
enum PermissionMode: String, CaseIterable, Identifiable {
    /// The CLI's normal behaviour: it asks before commands and edits.
    case ask
    /// File edits go through; commands still ask.
    case acceptEdits
    /// The default. Agents never ask. Fast, and only as safe as the prompts they are given.
    case full

    var id: String { rawValue }

    static let defaultsKey = "agentPermissionMode"

    static var current: PermissionMode {
        PermissionMode(rawValue: UserDefaults.standard.string(forKey: defaultsKey) ?? "") ?? .full
    }

    var title: String {
        switch self {
        case .ask: return "Ask first"
        case .acceptEdits: return "Allow file edits, ask for the rest"
        case .full: return "Full access (default)"
        }
    }

    var summary: String {
        switch self {
        case .ask:
            return "Agents ask before running commands or editing files. Nexus flags the ones waiting on you."
        case .acceptEdits:
            return "Agents edit files freely and ask before running commands."
        case .full:
            return "Claude runs with --dangerously-skip-permissions: it can run any command and touch any file you can, without asking. Web pages and files it reads can try to steer it. Codex runs without its sandbox or approval prompts."
        }
    }

    /// Flags for `claude`, interactive or headless.
    var claudeFlags: [String] {
        switch self {
        // Said explicitly: with no flag, Claude Code may start in auto mode.
        case .ask: return ["--permission-mode", "default"]
        case .acceptEdits: return ["--permission-mode", "acceptEdits"]
        case .full: return ["--dangerously-skip-permissions"]
        }
    }

    /// Approval policy and sandbox for interactive Codex threads.
    var codexApprovalPolicy: String {
        switch self {
        case .ask: return "untrusted"
        case .acceptEdits: return "on-request"
        case .full: return "never"
        }
    }

    var codexSandbox: String { self == .full ? "danger-full-access" : "workspace-write" }

    /// Flags for headless `codex exec`, where nobody is there to approve.
    var codexExecFlags: [String] {
        switch self {
        case .ask: return ["-c", "sandbox_mode=\"read-only\""]
        case .acceptEdits: return ["-c", "sandbox_mode=\"workspace-write\""]
        case .full: return ["--dangerously-bypass-approvals-and-sandbox"]
        }
    }

    /// Codex's approval mode for MCP tools that can act on the machine.
    var codexToolApproval: String { self == .full ? "approve" : "prompt" }

    /// Nexus tools that run shell commands, start or delete agents, or set up
    /// unattended work. Pre-approving these would be a way around the CLI's own
    /// permission prompts, so outside full autonomy they always ask.
    static let sensitiveTools: Set<String> = [
        "run_in_terminal", "create_alert", "schedule_task", "set_scheduled_agent",
        "create_agent", "delete_agent", "set_agent_model",
    ]

    func preapproves(tool: String) -> Bool {
        self == .full || !Self.sensitiveTools.contains(tool)
    }
}
