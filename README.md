# Nexus

A native macOS app for running a team of Claude Code and Codex agents.

Each agent is a real CLI session in its own terminal, grouped by project. Agents know about each other: they can message a teammate, hand off work, start a helper, and get woken up on a schedule. You watch and steer from one window.

Nexus drives the `claude` and `codex` command-line tools you already have, using the logins they already use. It is an independent project, not affiliated with Anthropic or OpenAI.

## What it does

- **Projects and sessions.** Every project is a folder. Its agents and terminals live in the sidebar, and pick up where they left off after a restart.
- **Agents that work together.** They can see who is on the project, message each other, and create new agents, including the other model for a second opinion.
- **Scheduled tasks and alerts.** Send an agent an instruction every morning, or have Nexus run a cheap check and wake an agent only when something happens.
- **Usage and resource panels.** Tokens per agent, CPU and memory per agent, and a list of what they left running in the background.
- **Low-memory guard.** Tells the heaviest agents to clean up when your Mac runs low. If you switch it on, it also stops the largest process an agent started before the Mac freezes.

## Requirements

- macOS 14 or later
- [Claude Code](https://code.claude.com), [Codex](https://developers.openai.com/codex), or both, installed and signed in
- For Codex agents, `python3`. If you don't have it, run `xcode-select --install`.

Each running agent uses roughly 100–400 MB of memory, plus whatever it starts.

## Install

1. Download **Nexus.zip** from the [latest release](https://github.com/yousabg/nexus/releases/latest) and open it.
2. Drag **Nexus** into your Applications folder and open it.
3. macOS will block it the first time, because the app isn't notarized by Apple. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once per version.

If you'd rather not run an app Apple hasn't checked, build it yourself instead.

## Build it yourself

You need Xcode 16 or later.

```sh
./build_app.sh             # builds Nexus.app in this folder
./build_app.sh --install   # also copies it to /Applications
```

## Permissions and safety

Agents can run commands on your Mac, so read this part.

- **⚠️ Agents have full access by default.** They can run any command and change any file your account can, without asking. Claude runs with `--dangerously-skip-permissions`, and Codex runs without its sandbox or approval prompts. To make agents ask first, change Settings → Permissions **before you start one**.
- **Remote Control is off by default.** Switching it on makes sessions reachable from your Claude and ChatGPT accounts. For Codex it also adds a login item.
- **Browser access is off by default.** Switching it on lets agents use your own signed-in Chrome.
- **Keys reach every agent.** Anything in Settings → Keys is stored in a file only your user account can read, and is given to every session as an environment variable.

See [SECURITY.md](SECURITY.md) for the details and how to report a problem.

## Adding MCP servers

Open the MCP Servers window and choose **Edit servers…**, then add servers in the usual format. You switch them on per agent.

```json
{
  "mcpServers": {
    "blender": {
      "command": "uvx",
      "args": ["blender-mcp"],
      "description": "Needs Blender open"
    },
    "designer": {
      "command": "npx",
      "args": ["-y", "some-mcp-package"],
      "env": { "API_TOKEN": "${DESIGNER_TOKEN}" }
    }
  }
}
```

`${DESIGNER_TOKEN}` is filled in from Settings → Keys.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

Made by [yousabg](https://github.com/yousabg). Free to use under the [MIT license](LICENSE). Bundled libraries are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
