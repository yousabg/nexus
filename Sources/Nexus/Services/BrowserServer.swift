import Foundation

/// Owns ONE shared Chrome that agents' browser tools drive over the Chrome
/// DevTools Protocol (CDP). Each session spawns its own **stdio**
/// `@playwright/mcp --cdp-endpoint …` (like `nexus-mcp`), which connects to
/// this shared Chrome — so all agents share one real, logged-in browser while
/// each talks to Claude over rock-solid stdio.
///
/// Why not an HTTP MCP server (the previous design): Claude Code's HTTP-MCP
/// client tripped on playwright-mcp's streamable-HTTP endpoint (a 406 it
/// misread as an auth prompt), it failed to reconnect on `--resume`, and it
/// popped an "authenticate" dialog on every restart. stdio has none of those
/// problems — verified it works fresh AND on resume, no prompt. The shared
/// browser is preserved by pointing every per-session playwright-mcp at this
/// one Chrome via CDP, which multiplexes multiple clients into one instance.
@MainActor
final class BrowserServer {
    /// Chrome's remote-debugging (CDP) port.
    nonisolated static let cdpPort: UInt16 = 8766
    /// The CDP endpoint per-session playwright-mcp instances connect to.
    nonisolated static var cdpEndpoint: String { "http://127.0.0.1:\(cdpPort)" }

    private static let chromePath = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

    private var process: Process?
    private var restartCount = 0
    private let maxRestarts = 5
    private var intentionalStop = false

    /// Launches the shared Chrome if browser automation is enabled in Settings.
    /// No-op if disabled — callers also omit the "browser" MCP entry from
    /// session launch, so nothing tries to connect.
    func start() {
        // Only the legacy MCP setup needs a Nexus-owned Chrome. In real-Chrome
        // mode agents attach to the user's own browser, so launching this one
        // would just put a second, logged-out Chrome window on screen.
        guard Preferences.browserMCPEnabled else { return }
        intentionalStop = false
        launch()
    }

    func stop() {
        intentionalStop = true
        process?.terminate()
        process = nil
    }

    /// Restarted from Settings when the enabled/headless toggle changes.
    func restart() {
        stop()
        start()
    }

    /// True if something is already serving Chrome's CDP port. Used to avoid
    /// spawning a second `Google Chrome …` launcher: Chrome is single-instance
    /// per profile, so when one is already running with our automation profile a
    /// new invocation just tells it to open an `about:blank` tab and exits
    /// immediately — which we'd otherwise misread as a crash and relaunch,
    /// piling on a blank tab each time. A quick localhost TCP connect (no
    /// timeout risk — a refused port fails instantly) tells us it's already up.
    nonisolated static func isEndpointUp() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var tv = timeval(tv_sec: 0, tv_usec: 250_000)   // 250ms guard
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = cdpPort.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        let rc = withUnsafePointer(to: &addr) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return rc == 0
    }

    private func launch() {
        guard FileManager.default.fileExists(atPath: Self.chromePath) else { return }
        // A Chrome with our profile is already serving CDP (it outlived a
        // previous Nexus run). Adopt it — every per-session playwright-mcp
        // connects over the same CDP port regardless of who launched Chrome.
        // Launching another would just spawn a blank tab in it and exit.
        if Self.isEndpointUp() { process = nil; return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: Self.chromePath)
        var args = [
            "--remote-debugging-port=\(Self.cdpPort)",
            "--user-data-dir=\(ChromeProfileSync.automationProfileRoot.path)",
            // Pin the profile. Without this Chrome picks whatever `Local State`
            // names as last-used, and `ChromeProfileSync` replaces that file on
            // every launch — so the browser could silently switch to an empty
            // profile and every agent login vanished.
            // This profile is never touched by the sync, so logins made in the
            // automation window persist across Nexus restarts.
            "--profile-directory=\(ChromeProfileSync.automationProfileName)",
            "--no-first-run",
            "--no-default-browser-check",
            // CLI clients send no Origin and are unaffected. Never use `*`: it
            // would let web pages open this browser's debugging connection.
            "--remote-allow-origins=http://127.0.0.1:\(Self.cdpPort)",
            "about:blank",
        ]
        // Off by default (headed): a visible automation window is a trust signal
        // since it carries the user's real cookies.
        if Preferences.browserAutomationHeadless { args.insert("--headless=new", at: 0) }
        proc.arguments = args
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.handleExit() }
        }
        do {
            try proc.run()
            process = proc
        } catch {
            process = nil
        }
    }

    /// Relaunches on an unexpected exit (crash), capped so a persistently
    /// broken setup doesn't loop forever.
    private func handleExit() {
        process = nil
        guard !intentionalStop, restartCount < maxRestarts else { return }
        // If the CDP port is still served, this "exit" was just our launcher
        // forwarding to an already-running Chrome (single-instance-per-profile),
        // not a crash — relaunching would only spawn another blank tab. Only
        // relaunch when the endpoint is genuinely down (a real crash).
        if Self.isEndpointUp() { return }
        restartCount += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.launch() }
    }
}
