# Security

## Reporting a problem

Please report vulnerabilities privately through GitHub: **Security → Report a vulnerability** on this repository. Please don't open a public issue for them.

## What Nexus protects

**Agent permissions.** By default agents have full access: Claude and Codex run any command without asking, and Codex runs without its sandbox. Settings → Permissions can switch agents to asking first. Then Nexus's own tools that run commands, create or delete agents, or set up unattended work also ask, so they can't be used to get around those prompts.

**Folder trust.** Claude asks whether you trust a project folder. With full access, the default, Nexus answers yes for you.

**Tools.** The optional tools come from their own projects, not from this repository. `Resources/tools/install.sh` pins every version and rejects a download that doesn't match its recorded fingerprint. The exceptions are the video renderer and voice model, which HyperFrames downloads itself. Nexus turns off HyperFrames' usage reporting.

**Files.** Nexus keeps its data in `~/Library/Application Support/Nexus`, readable only by your account.

## What it does not protect against

- **Other software running as you.** It can read Nexus's data, including the keys. Agents run as you too.
- **Prompt injection.** A web page, file or message an agent reads can try to give it instructions. Permission prompts are the main defence, and they are off by default.
- **What an agent does with a key.** Every key you store is available to every session.
