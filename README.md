# Nexus

A native macOS app for running a team of Claude Code and Codex agents.

Each agent is a real CLI session in its own terminal, grouped by project. Agents know about each other: they can message a teammate, hand off work, start a helper, and get woken up on a schedule. You watch and steer from one window.

Nexus drives the `claude` and `codex` command-line tools you already have, using the logins they already use. It is an independent project, not affiliated with Anthropic or OpenAI.

## What it does

- **Projects and sessions.** Every project is a folder. Its agents and terminals live in the sidebar, and pick up where they left off after a restart.
- **Agents that work together.** They can see who is on the project, message each other, and create new agents, including the other model for a second opinion.
- **Scheduled tasks and alerts.** Send an agent an instruction every morning, or have Nexus run a cheap check and wake an agent only when something happens.
- **Browser, video and audio tools.** Install them with one click, and every agent knows how to use them.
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

## Set up your agents' tools

**You don't have to do anything.** Just ask for what you want, like "make me a 10-second intro video", and your agent installs the tool it needs. If you'd rather have everything ready, click **Install all** the first time you open Nexus. You can add or remove tools in **Settings → Tools**.

| Tool | What agents can do with it | Space |
|---|---|---|
| **Web browser** ([Playwright](https://github.com/microsoft/playwright-cli)) | Open pages, click, fill in forms, take screenshots | 250 MB |
| **Video and audio** ([HyperFrames](https://github.com/heygen-com/hyperframes), [FFmpeg](https://ffmpeg.org), [Kokoro](https://github.com/thewh1teagle/kokoro-onnx)) | Make and edit videos, speak text in a natural voice | 1.2 GB |
| **Smooth motion** ([RIFE](https://github.com/nihui/rife-ncnn-vulkan)) | Add in-between frames so video looks smoother | 100 MB |

You don't need Homebrew, Node.js or an admin password. Versions are pinned, and each download is checked before it's installed. HyperFrames keeps its renderer and voice files in `~/.cache/hyperframes`.

If a task needs one of your accounts, your agent opens its own browser window and asks you to sign in there once.

**To let agents use your everyday Chrome instead** (optional). Chrome only lets you do this part yourself:

1. Install the web browser tool above.
2. Add Microsoft's [Playwright Extension](https://chromewebstore.google.com/detail/playwright-extension/mmlmfjhmonkocbjadbfplnigmagldckm) to Chrome.
3. Click the extension's icon and copy its token.
4. Paste it into **Settings → Tools → Use your own Chrome**, then restart your agents.

Every agent can then act as you on the sites you're signed in to.

**Prefer to have an AI agent set it up?** Point Claude Code or Codex at this repository and say "set up Nexus". [AGENTS.md](AGENTS.md) tells it what to do.

### Also works well with

- [Blender](https://projects.blender.org/lab/blender_mcp) and [Roblox Studio](https://create.roblox.com/docs/studio/mcp): add their MCP servers, as described below.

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
- **Your own Chrome is off by default.** Connecting it lets agents use sites you're signed in to. The browser tool on its own opens a separate window with no logins.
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
