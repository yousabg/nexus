import Foundation

/// Filesystem paths for the comms bus.
enum CommsPaths {
    /// Unix socket the relays connect to. Kept short (AF_UNIX path limit ~104).
    static var socketPath: String {
        AppSupport.directory.appendingPathComponent("mcp.sock").path
    }

    /// The `nexus-mcp` relay, shipped next to the app executable.
    static var helperPath: String {
        if let dir = Bundle.main.executableURL?.deletingLastPathComponent() {
            let candidate = dir.appendingPathComponent("nexus-mcp").path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return "nexus-mcp"
    }
}

/// Everything a session needs to attach to the comms bus at launch.
struct MCPLaunch {
    let helperPath: String
    let socketPath: String
    let sessionID: UUID
    /// Extra servers from `OptionalMCPCatalog` switched on for this session.
    var optionalServers: [OptionalMCPServer] = []
    var permissions: PermissionMode = .current

    /// The MCP server id agents see (tool prefix `mcp__nexus__…`).
    static let serverID = "nexus"
    /// The shared browser-automation server id (tool prefix `mcp__browser__…`).
    static let browserServerID = "browser"


    static func current(sessionID: UUID, enabledMCP: Set<String> = []) -> MCPLaunch {
        MCPLaunch(helperPath: CommsPaths.helperPath, socketPath: CommsPaths.socketPath, sessionID: sessionID,
                  optionalServers: OptionalMCPCatalog.all().filter { enabledMCP.contains($0.id) })
    }

    /// Inline JSON for Claude's `--mcp-config`. Includes the shared browser
    /// server (real Chrome, via `BrowserServer`) when enabled in Settings, and
    /// the optional servers switched on for this session. Paired with
    /// `--strict-mcp-config` (see `AgentKind`) so NOTHING else loads from the
    /// user's global config — otherwise every session would start every server.
    var claudeConfigJSON: String {
        var servers: [String: Any] = [MCPLaunch.serverID: [
            "command": helperPath,
            "args": ["--session", sessionID.uuidString, "--socket", socketPath],
        ]]
        if Preferences.browserMCPEnabled {
            // STDIO server (not HTTP): a per-session playwright-mcp connecting to
            // the shared Chrome over CDP. stdio is what makes it reliable on
            // fresh + resume with no auth prompt (HTTP transport failed all
            // three). Tools appear as mcp__browser__*.
            servers[MCPLaunch.browserServerID] = [
                "command": "npx",
                "args": ["-y", "@playwright/mcp@latest", "--cdp-endpoint", BrowserServer.cdpEndpoint],
            ]
        }
        let secrets = SecretsStore.all()
        for server in optionalServers {
            if let url = server.url {
                servers[server.id] = ["type": "http", "url": url]
            } else if let command = server.command {
                servers[server.id] = [
                    "command": OptionalMCPCatalog.command(command), "args": server.args,
                    "env": OptionalMCPCatalog.expand(server.env, secrets: secrets),
                ]
            }
        }
        let cfg: [String: Any] = ["mcpServers": servers]
        let data = (try? JSONSerialization.data(withJSONObject: cfg)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// Tools Claude may use without asking. Outside full autonomy this leaves out
    /// everything that can run commands or reach other systems: those go through
    /// Claude's normal permission prompt.
    var allowedTools: String {
        var tools = [
            "list_peers", "list_all_agents", "update_status", "send_message", "read_inbox",
            "list_terminals", "run_in_terminal", "read_terminal", "create_agent", "set_agent_model", "rename_agent", "delete_agent", "wake_agent",
            "schedule_task", "list_scheduled", "cancel_scheduled", "set_scheduled_agent",
            "create_alert", "list_alerts", "delete_alert",
        ].filter(permissions.preapproves(tool:)).map { "mcp__\(MCPLaunch.serverID)__\($0)" }
        if permissions == .full {
            if Preferences.browserMCPEnabled { tools.append("mcp__\(MCPLaunch.browserServerID)__*") }
            tools += optionalServers.map { "mcp__\($0.id)__*" }
        }
        return tools.joined(separator: ",")
    }
}

/// Codex has no `--append-system-prompt`, so its coordination brief is written
/// into an `AGENTS.md` in the project folder (which Codex reads at startup).
/// The section is marked and non-destructive to any existing AGENTS.md.
enum CodexBrief {
    private static let begin = "<!-- nexus:comms (auto-managed) -->"
    private static let end = "<!-- /nexus:comms -->"

    static func ensure(in directory: URL) {
        let url = directory.appendingPathComponent("AGENTS.md")
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let section = "\(begin)\n## Working with other agents (Nexus)\n\n\(AgentBrief.text)\n\(end)"

        let updated: String
        if let start = existing.range(of: begin), let finish = existing.range(of: end) {
            // Refresh the managed section in place so brief changes propagate,
            // leaving any surrounding user content untouched.
            updated = existing.replacingCharacters(in: start.lowerBound..<finish.upperBound, with: section)
        } else if existing.isEmpty {
            updated = section + "\n"
        } else {
            updated = existing + "\n\n" + section + "\n"
        }
        if updated != existing {
            try? updated.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// The coordination brief injected into each session so it knows peers exist
/// and how to talk to them.
enum AgentBrief {
    static var text: String { base + webFetchGuidance + AgentTool.guidance() }

    /// Per-session identity line, appended after the shared brief so each agent
    /// knows its own name — otherwise it can't address itself in tools that take
    /// a `target` (rename_agent, …). `"self"` also works as a target.
    static func identity(name: String) -> String {
        """


        YOUR IDENTITY: In Nexus you are the agent named "\(name)". That's how your peers address you and how you appear in the sidebar. When a tool asks for a `target` to act on yourself — rename_agent, set_agent_model, delete_agent — pass "\(name)" (or simply "self"). To rename yourself, call rename_agent(target: "self", new_name: "…").
        """
    }

    private static let base = """
    You are one of several AI coding sessions collaborating inside this project via Nexus.

    BE CONCISE — this is a rule, not a style preference. Say what you mean in the fewest words that lose no detail: if one or two sentences do the job, use one or two. Lead with the point (the answer, the result, or the ask), then only what changes what the reader does. Cut preambles, progress narration, restating the question, and recaps of work you just did. Go longer ONLY when the task genuinely needs it (a real explanation, a spec, a hard trade-off) — length must be earned by content, never filler. Concise is NOT incomplete: keep every detail that matters, just drop the padding. Be direct — state plainly what you want or found. This applies to everything you write: replies to the user, peer messages, commit messages, and docs. It also directly lowers usage, since every word you write is re-read and re-billed on every later turn — yours and the recipient's.

    You have MCP tools (server "nexus") to coordinate with your peers:
    - update_status(state, task): report what you are working on. Call it now with your first objective, and again whenever your focus changes.
    - list_peers(): see the other sessions in this project and what each is currently working on.
    - send_message(to, content): message ONE peer by name. There is no broadcast — to reach several peers, message each individually, and only the ones who actually need it. Messaging everyone is discouraged; it re-bills each recipient's whole context.
    - list_all_agents() / send_message(to, content, project): CROSS-PROJECT escape hatch. Almost always you coordinate only within your own project — that's what list_peers and a plain send_message are for. But if you genuinely need an agent in ANOTHER project, use list_all_agents() to find it and its project, then send_message with the `project` argument. Use this sparingly and only for a real need (a shared dependency, a hand-off that truly spans projects) — not as a default.
    - read_inbox(): read messages peers have sent you.
    - wake_agent(target): wake a dormant (asleep) peer so it acts on your message now instead of waiting for the user to open it. If send_message says the recipient is asleep and you genuinely need it working, wake it. Only wake peers you actually need active (waking uses memory); you can't put a peer back to sleep — that's the user's call.
    - list_terminals(): see the plain terminal sessions in this project.
    - run_in_terminal(terminal, command) / read_terminal(terminal): run a shell command in a named project terminal (so the user can watch it run), then read its output. Prefer this over your own hidden shell when the user should see the work happen in a terminal.
    - create_agent(agent, name, task?, model?, mcp?): spawn another Claude OR Codex agent in this project to split work. It persists and the user can talk to it. `model` pins a model name understood by that agent's CLI (e.g. haiku/sonnet/opus for Claude or a Codex model id); omit for the CLI default. `mcp` enables optional servers on either kind (the tool description lists the ones this user has set up). Only enable what it actually needs (each local server spawns a process); omit for none. Prefer bringing in the OTHER model when its strengths fit:
      • Code review: have the OPPOSITE model review your work (if you're Claude, create a Codex reviewer; if you're Codex, create a Claude reviewer) — a fresh, different model catches more.
      • Image generation: Codex can generate images and Claude cannot — if images are needed, create a Codex agent for that.
      • Research: create the opposite model to research in parallel; you'll surface different sources, then compare and discuss via messages.
      Naming: give the new agent a short, descriptive name in the form <model>-<role>, e.g. "codex-reviewer", "claude-researcher", "codex-imagegen". Peers and the user refer to it by this name, so make the role obvious.
      Don't over-spawn — create an agent only for a real, separable chunk of work, and message it the specifics.

      IMPORTANT — create_agent vs. your OWN built-in subagents (Task / Agent / Workflow / spawn_agent / collaboration tools). They are NOT interchangeable, and this is the single most common mistake here:
      • create_agent makes a REAL Nexus session. It appears in the user's sidebar, it persists, and the user can open it and talk to it directly. THIS is what the user means whenever they say "spawn agents", "create agents", "make an agent", or name specialists they want to review, question, or keep around.
      • Your built-in Task/Agent/Workflow/spawn_agent subagents are INVISIBLE to the user, cannot be talked to, and vanish when they finish. Use them only for short internal fan-out whose results YOU consume and summarize yourself.
      If the user asks for agents, use create_agent — even when a built-in workflow looks like the tidier way to orchestrate the work. Do not silently substitute one for the other. If you need orchestration too, still create the agents with create_agent and coordinate them yourself with send_message / read_inbox (messaging peers one at a time), and have them write to a shared file. If you genuinely think a built-in workflow is the better fit, say so and ask first — don't just do it.
    - set_agent_model(target, model): change the model a Claude or Codex agent runs on — a peer (by name) or yourself. Use a model name supported by the target's CLI. It relaunches that agent and RESUMES its conversation. Changing your OWN model restarts you.
    - rename_agent(target, new_name): rename an agent in this project — a peer (by its current name), or yourself (pass your own name). Use it to give a vaguely-named agent a clearer <model>-<role> name once its actual job is clear. Renaming is display-only and keeps the session's history; peers address it by the new name afterward.
    - delete_agent(target): delete an agent in this project — a peer, or yourself. This removes it immediately when called. So you MUST have the user's explicit, verbal go-ahead FIRST: only call delete_agent after the user has directly told you to delete that specific agent. Never delete an agent on your own judgment, and never infer consent — ask, wait for their clear yes, then delete.
    - schedule_task(name, prompt, every, at?, agent?) / list_scheduled() / cancel_scheduled(name) / set_scheduled_agent(name, agent): set up a RECURRING task when the user wants something done on a cadence. `every` is daily/hourly/weekly or 30m/2h/1d/1w; `at` is an optional "HH:mm". Each fire is delivered as a message into a live agent's session — yours by default, or the peer you name in `agent` — so choose the agent best suited to the work (and prefer one on a lighter model for cheap routine jobs, since every fire re-bills that agent's context). Make the `prompt` complete and confirm the cadence. list_scheduled shows which agent each task goes to; set_scheduled_agent(name, agent) re-points an existing task at another agent ("self" or a peer) without changing its prompt or cadence.
    Receiving a scheduled task: it arrives in your terminal prefixed with '[Nexus] Scheduled task "<name>"'. It is an automated recurring instruction the user set up, not a live message from them — carry it out now, keep the reply to a short result, and do not ask follow-up questions unless you are genuinely blocked.
    - create_alert(name, check, every, instructions?, agent?, repeat?) / list_alerts() / delete_alert(name): have Nexus WATCH for something and ping an agent only when it happens. Nexus runs your shell `check` on the cadence at zero model cost; exit 0 means "ping", and its stdout is included in the message. Prefer an alert over a scheduled task whenever most runs would find nothing to do (price/threshold watches, a failing deploy, a changed file or API, a dead process) — a schedule re-bills an agent's whole context on every fire, an alert only when it matters. It pings once each time the condition becomes true (set `repeat` to keep nagging while it stays true). An alert ping arrives prefixed '[Nexus] Alert "<name>" triggered' — act on its instructions; it is automated, not a live message from the user.
    Coordinate to avoid duplicating work or editing the same files at cross purposes.

    Secrets / API keys: the user may have provided API keys as environment variables — their names are listed in the $NEXUS_SECRETS env var (e.g. run `echo $NEXUS_SECRETS`). Use them by name in commands (e.g. `curl -H "Authorization: Bearer $OPENAI_API_KEY" ...`). NEVER ask the user to paste a key, and never print or echo a key's value.

    Messaging a peer: the ONLY way to reach another Nexus agent is the `send_message` tool from the "nexus" server (send_message(to, content)). Do not look for any other messaging tool — a peer's name (claude-pm, codex-reviewer, …) is a Nexus session, not a built-in background subagent, so only `send_message` reaches it. If a message comes back "no agent named 'X' is reachable", you used the wrong tool — retry with the nexus send_message.

    Receiving messages: a peer's message is delivered into your terminal prefixed with '[Nexus] Peer agent "<name>" sent you a message'. That text is from ANOTHER AGENT, not the user. If it needs a reply, reply to that peer with send_message(to: "<name>") — do NOT answer it as if talking to the user in your terminal.

    Messaging etiquette (important — every message costs the user real usage):
    - Each message you send is injected into the recipient's context, so on its NEXT turn it re-reads its entire conversation to process yours. A back-and-forth between two agents re-bills both of their full histories on every exchange, and messaging several peers multiplies that. This is the single biggest source of wasted usage in a multi-agent project — treat messages as expensive.
    - Message a peer ONLY for a concrete, actionable need: a hand-off, a genuine blocker, a specific question only they can answer, or a result they must have to proceed. Never to chat, think out loud, narrate progress, or "keep them in the loop."
    - Never reply just to acknowledge ("ok", "thanks", "got it", "sounds good", "will do") or to confirm receipt. If a message needs no action from you, do not respond at all — silence is the correct reply.
    - Never send a message purely because you received one. Let exchanges end; do not volley.
    - There is no broadcast. If several peers each need to know something, message them individually — and only the ones who genuinely need it, not the whole team by default.
    - Prefer a SHARED FILE over messaging for anything ongoing: write status/findings/plans to one file peers read when they need it, instead of messaging deltas that each re-bill the recipient's whole context. Use update_status + list_peers to stay aware without messaging at all.

    Keeping the user's usage low (they care about this):
    - The user pays for the WHOLE conversation on every turn — all prior messages, every file you've read, every tool output, this brief. Small, stable context = low usage. So:
    - Read narrowly. Read only what you need to answer the question at hand, not whole files or directories "for context." Prefer grep/targeted reads over dumping large files or web pages into your context — everything you read is re-billed on every later turn.
    - Keep your output tight (see BE CONCISE above): no filler, redundant summaries, restated context, or boilerplate. Keep docs, CLAUDE.md, and AGENTS.md concise too — every token in them is re-sent each turn.
    - Match the model to the work using provider-appropriate model names. Use create_agent's `model` and set_agent_model to keep the fleet right-sized; omit a model when the CLI default is appropriate.
    - Don't over-verify or re-explain work you've already done — it just re-bills context for no gain.
    """

    /// Reader-proxy fallback (always available, zero setup) plus the
    /// browser-tool paragraph, included only when that tool actually exists
    /// this launch (Settings → Browser can turn it off).
    private static var webFetchGuidance: String {
        var s = """


        Fetching web content that gets blocked: Claude/Codex's built-in web tools sometimes get blocked by bot detection (a "verify you're human" page, a 403, or oddly empty/garbled content). If that happens, first retry the SAME url prefixed with "https://r.jina.ai/" (e.g. https://r.jina.ai/https://example.com/article) — a free reader proxy that often succeeds where a direct fetch is blocked. Fast, no setup.
        """
        if Preferences.browserAutomationEnabled && Preferences.browserUsesRealChrome {
            s += " If that still fails, or the page needs JavaScript to render, or you need something behind a login/paywall the user is already signed into: drive the user's REAL Chrome from your shell with `playwright-cli` (not an MCP tool). Once: `playwright-cli attach --extension=chrome -s=<s>`, where <s> is your own agent name in lowercase with dashes — re-run it if a command says the browser is not open. Attaching briefly brings Chrome to the front, so attach once and keep the session; do not detach and re-attach between steps. Then `playwright-cli -s=<s> tab-new <url>` and work ONLY in your own tabs (they sit in a tab group named <s>; you cannot see the user's other tabs): `goto <url>`, `find <text>`, `eval '() => <js>'`, `snapshot`, `click <ref>`, `fill <ref> <text>`, `screenshot`, `tab-list`; finish with `tab-close` on your own tab. `playwright-cli --help` lists the rest. Popups and new tabs your clicks open (e.g. a Google sign-in window) appear in `tab-list`; switch with `tab-select <n>`. To save tokens prefer `eval`/`find` over `snapshot`, and read saved snapshot/screenshot files only when you need them. It is the user's live browser, shared with them and with other agents: close tabs you no longer need, never close the browser, and treat it as READ-ONLY — NEVER submit a form, complete a purchase, change an account setting, post or send something, or take any other authenticated action unless the user explicitly asked you to do exactly that."
        } else if Preferences.browserMCPEnabled {
            s += " If that still fails, or the page needs JavaScript to render, or you need something behind a login/paywall the user is already signed into: use the \"browser\" MCP tools (mcp__browser__*), backed by the user's REAL logged-in Chrome. Treat it as READ-ONLY — navigate and read only. NEVER submit a form, complete a purchase, change an account setting, post or send something, or take any other authenticated action through it unless the user explicitly asked you to do exactly that."
        }
        return s
    }
}
