import Foundation

/// Enables each provider's official remote-control path for interactive agents.
/// Claude accepts a per-session `--remote-control <name>` flag. Codex uses one
/// experimental, device-level app-server daemon shared by all Codex sessions.
///
/// This is why Nexus doesn't need to reinvent mobile chat for Claude: the Claude
/// app already renders it, sends images, and delivers real push notifications.
/// Nexus stays the *manager* — spawning, the sidebar, the comms bus, scheduling.
///
enum RemoteControl {
    static let defaultsKey = "remoteControlEnabled"
    static let statusKey = "codexRemoteControlStatus"

    private static let codexQueue = DispatchQueue(label: "com.nexus.codex-remote-control")
    private static var codexStartProcess: Process?

    /// Off until the user turns it on: it makes sessions reachable from their
    /// Claude and ChatGPT accounts, and Codex's side installs a login item.
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: defaultsKey)
    }

    /// The name the session shows up as in the Claude app. Uses the session's own
    /// title so "api-server" and "claude-reviewer" are recognizable there, not a wall of
    /// hostname-1, hostname-2. Returns nil when Remote Control is off.
    static func name(for title: String) -> String? {
        guard isEnabled else { return nil }
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }

    /// ChatGPT must use the SAME app-server as the TUIs. A second desktop
    /// server can list their history but cannot resume a thread with an active
    /// writer, and both servers compete for the same Remote enrollment.
    /// The installed ChatGPT WebSocket transport supports ws+unix URLs. Keep
    /// hostname localhost so it does not select its remote SOCKS proxy.
    static var desktopServerURL: String {
        let socket = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/app-server-control/app-server-control.sock").path
        let encoded = socket.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? socket
        return "ws+unix://localhost\(encoded):/rpc"
    }

    /// Reapply the GUI launch environment at login for subsequent app launches.
    /// This does not modify ChatGPT's bundle or restart either app-server.
    private static func installDesktopConnection(codex: String) throws {
        let fm = FileManager.default
        let directory = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let command = "/bin/launchctl setenv CODEX_APP_SERVER_WS_URL \(Shell.quote(desktopServerURL)) && \(codex) app-server daemon start"
        let plist: [String: Any] = [
            "Label": "com.nexusagents.nexus.codex-remote",
            "ProgramArguments": ["/bin/zsh", "-lc", command],
            "RunAtLoad": true
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let url = directory.appendingPathComponent("com.nexusagents.nexus.codex-remote.plist")
        if (try? Data(contentsOf: url)) != data { try data.write(to: url, options: .atomic) }
    }

    static func connectionSucceeded(exitStatus: Int32, output: String) -> Bool {
        guard exitStatus == 0 else { return false }
        return output.split(separator: "\n").reversed().contains { line in
            guard let result = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return false }
            return result["status"] as? String == "connected" && result["timedOut"] as? Bool != true
        }
    }

    /// Recheck on launch rather than caching "ready" forever. Daemon startup
    /// alone does not prove Remote registered; remote-control start waits for
    /// registration and reports errors (including enrollment conflicts).
    static func ensureCodexDaemonRunning() {
        guard isEnabled else { return }

        codexQueue.async {
            guard codexStartProcess == nil else { return }

            let process = Process()
            let codex = Shell.quote(ExecutableLocator.resolve("codex"))
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", "/bin/launchctl setenv CODEX_APP_SERVER_WS_URL \(Shell.quote(desktopServerURL)) && exec \(codex) remote-control start --json"]
            process.environment = ProcessInfo.processInfo.environment
            process.standardInput = FileHandle.nullDevice
            // Terminal children may inherit pipe descriptors during concurrent
            // startup. Capture to a private file so their lifetime cannot delay
            // EOF and leave the UI stuck at Connecting after Codex has exited.
            let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent("nexus-codex-start-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
            guard let output = try? FileHandle(forWritingTo: outputURL) else {
                UserDefaults.standard.set("Codex Remote setup failed: cannot create startup log.", forKey: statusKey)
                return
            }
            process.standardOutput = output
            process.standardError = output
            UserDefaults.standard.set("Connecting Codex Remote…", forKey: statusKey)
            process.terminationHandler = { finished in
                let detail = String((try? String(contentsOf: outputURL, encoding: .utf8))?.suffix(8192) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                try? FileManager.default.removeItem(at: outputURL)
                codexQueue.async {
                    if codexStartProcess === finished { codexStartProcess = nil }
                    let ready = connectionSucceeded(exitStatus: finished.terminationStatus, output: detail)
                    UserDefaults.standard.set(
                        ready ? "Codex Remote connected. ChatGPT must be relaunched after first-time setup."
                            : "Codex Remote could not connect. Relaunch ChatGPT to use the shared server. \(detail)",
                        forKey: statusKey
                    )
                    MetricsStore.record(MetricEvent(
                        category: "remoteControl",
                        type: ready ? "codexConnected" : "codexStartFailed",
                        detail: "exit \(finished.terminationStatus): \(detail)"
                    ))
                }
            }

            do {
                try installDesktopConnection(codex: codex)
                try process.run()
                try? output.close()
                codexStartProcess = process
                codexQueue.asyncAfter(deadline: .now() + 45) {
                    if codexStartProcess === process, process.isRunning { process.terminate() }
                }
            } catch {
                try? output.close()
                try? FileManager.default.removeItem(at: outputURL)
                codexStartProcess = nil
                UserDefaults.standard.set("Codex Remote setup failed: \(error.localizedDescription)", forKey: statusKey)
                MetricsStore.record(MetricEvent(
                    category: "remoteControl", type: "codexStartFailed",
                    detail: error.localizedDescription
                ))
            }
        }
    }
}
