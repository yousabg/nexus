# Instructions for AI agents

Nexus is a native macOS app (SwiftUI) that runs Claude Code and Codex agents. Start with [README.md](README.md). For code changes, also read [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## If the user asks you to set up Nexus

1. Check that they have macOS 14 or later, and that `claude` or `codex` is installed and signed in. They must sign in themselves.
2. Get the app. Use one of these:
   - Download: `Nexus.zip` from https://github.com/yousabg/nexus/releases/latest, unzipped into `/Applications`. macOS blocks the first launch. The user must approve it in System Settings → Privacy & Security → **Open Anyway**. Don't try to bypass that for them.
   - Build: `./build_app.sh --install` (needs Xcode 16 or later).
3. Tell the user that agents have full access to their Mac by default, and that Settings → Permissions changes this.
4. Install the tools for them, unless they'd rather not. Mention the space each one uses:

   ```sh
   T=/Applications/Nexus.app/Contents/Resources/tools/install.sh
   "$T" browser   # Playwright: use a web browser. 250 MB
   "$T" video     # HyperFrames, FFmpeg and a natural voice. 1.2 GB
   "$T" smooth    # RIFE: smoother video motion. 437 MB download
   ```

   They install into `~/Library/Application Support/Nexus/tools`. No admin password is needed. Success ends with `DONE`.
5. Only if the user wants agents to use their own signed-in Chrome: send them to Settings → Tools → **Use your own Chrome**, which has the steps. They should paste the extension's token there themselves. Don't ask them to send it to you.
6. Do every step you can yourself. The user only has to sign in to `claude` or `codex`, click **Open Anyway**, and, if they want it, connect Chrome.

## If you're changing the code

- Test with `swift test` and `python3 -B Tests/test_codex_session.py`.
- Never commit secrets, personal paths or app data.
