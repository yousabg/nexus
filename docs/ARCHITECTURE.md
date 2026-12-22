# Architecture

```
 claude / codex session ──stdio──> nexus-mcp ──unix socket──> Nexus.app
                                   (thin relay)               roster, messages,
                                                              schedules, alerts
 iPhone app ──WebSocket over Tailscale──────────────────────> NexusServer
```

| Folder | What's in it |
|---|---|
| `Sources/Nexus/App` | `AppState` (projects, sessions, schedules, alerts) and the app's windows |
| `Sources/Nexus/Terminal` | One `TerminalSession` per agent or shell, built on SwiftTerm |
| `Sources/Nexus/Comms` | The MCP tools agents use, message routing, and the brief each agent gets |
| `Sources/Nexus/Server` | The iPhone connection and its access rules |
| `Sources/Nexus/Services` | Launching, permissions, usage, metrics, secrets, memory guard |
| `Sources/NexusMCP` | The relay each CLI starts as its `nexus` MCP server |
| `Resources` | File viewer libraries, icon, and the Codex launcher |
| `ios` | The iPhone companion |

## Sessions

A session is a CLI running in a terminal inside the app. Claude sessions get a fixed session id at launch; Codex ids are recorded once Codex creates the thread. Restarting resumes the same conversation. At launch Nexus resumes only recently active sessions, one after another, and leaves the rest asleep.

The agent brief and MCP configuration are passed as private files, not on the command line. That keeps tokens out of the process list, and stops a loose `pkill -f` run by one agent from matching the others.

## Codex

Codex sessions share one app-server. Its terminal client doesn't forward per-session MCP settings, so `Resources/codex-session.py` sits between the client and the server on a private socket and adds them to that session's own start and resume requests. Everything else, approvals included, passes through unchanged.

## Messages, schedules and alerts

A message to a busy or sleeping agent waits until it is free. Scheduled tasks and alerts use the same path. An alert's check is a shell command that Nexus runs itself, so it costs no model usage until it succeeds.

## iPhone protocol

JSON messages with a type in `t`. The client sends `hello` with the token first. Chat is read from the CLIs' transcript files, so replies appear when a turn finishes instead of word by word.
