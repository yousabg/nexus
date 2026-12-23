# Security

## Reporting a problem

Please report vulnerabilities privately through GitHub: **Security → Report a vulnerability** on this repository. Please don't open a public issue for them.

## What Nexus protects

**Agent permissions.** By default agents have full access: Claude and Codex run any command without asking, and Codex runs without its sandbox. Settings → Permissions can switch agents to asking first. Then Nexus's own tools that run commands, create or delete agents, or set up unattended work also ask, so they can't be used to get around those prompts.

**Folder trust.** Claude asks whether you trust a project folder. With full access, the default, Nexus answers yes for you.

**iPhone connection.** Off by default. When on:

- It listens on `127.0.0.1` and on the Mac's Tailscale address, not on other interfaces, and drops connections from any other address.
- The connection is plain WebSocket. Tailscale provides the encryption.
- The pairing token is 256 random bits. Five wrong tokens from one address in a minute block it for that minute.
- Requests from web pages are refused.
- Someone with the token can do what you can do in Nexus, including typing into terminals. **New token** in Settings → Remote disconnects every phone.

**Files.** Nexus keeps its data in `~/Library/Application Support/Nexus`, readable only by your account.

## What it does not protect against

- **Other software running as you.** It can read Nexus's data, including the keys and the pairing token. Agents run as you too.
- **Prompt injection.** A web page, file or message an agent reads can try to give it instructions. Permission prompts are the main defence, and they are off by default.
- **What an agent does with a key.** Every key you store is available to every session.
