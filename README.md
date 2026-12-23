# Nexus

A native macOS app for running a team of Claude Code and Codex agents.

Each agent is a real CLI session in its own terminal, grouped by project. Agents know about each other: they can message a teammate, hand off work, start a helper, and get woken up on a schedule. You watch and steer from one window, or from your iPhone.

Nexus drives the `claude` and `codex` command-line tools you already have, using the logins they already use. It is an independent project, not affiliated with Anthropic or OpenAI.

## What it does

- **Projects and sessions.** Every project is a folder. Its agents and terminals live in the sidebar, and pick up where they left off after a restart.
- **Agents that work together.** They can see who is on the project, message each other, and create new agents, including the other model for a second opinion.
- **Scheduled tasks and alerts.** Send an agent an instruction every morning, or have Nexus run a cheap check and wake an agent only when something happens.
- **Usage and resource panels.** Tokens per agent, CPU and memory per agent, and a list of what they left running in the background.
- **Low-memory guard.** Tells the heaviest agents to clean up when your Mac runs low. If you switch it on, it also stops the largest process an agent started before the Mac freezes.
- **iPhone companion.** Chat with agents, answer their questions, and use terminals over Tailscale.

## Requirements

- macOS 14 or later, and Xcode 16 or later to build
- [Claude Code](https://code.claude.com), [Codex](https://developers.openai.com/codex), or both, installed and signed in

Each running agent uses roughly 100–400 MB of memory, plus whatever it starts.

## Build and run

```sh
./build_app.sh             # builds Nexus.app in this folder
./build_app.sh --install   # also copies it to /Applications
```

## Permissions and safety

Agents can run commands on your Mac, so read this part.

- **⚠️ Agents have full access by default.** They can run any command and change any file your account can, without asking. Claude runs with `--dangerously-skip-permissions`, and Codex runs without its sandbox or approval prompts. To make agents ask first, change Settings → Permissions **before you start one**.
- **The iPhone connection is off by default.** When on, it accepts connections from this Mac and over Tailscale only, never from your Wi-Fi network, and needs a pairing token.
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

## iPhone app

You need [Tailscale](https://tailscale.com) on both devices and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Put your Apple team ID in `ios/project.yml`. A free account works, but the app then has to be reinstalled every 7 days.
2. Run `cd ios && xcodegen generate`, open the project in Xcode, and run it on your phone.
3. On the Mac, turn on Settings → Remote → **Allow the Nexus iPhone app**, then enter the address and token on the phone.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## License

Made by [yousabg](https://github.com/yousabg). Free to use under the [MIT license](LICENSE). Bundled libraries are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
