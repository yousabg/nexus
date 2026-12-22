import Foundation

/// A condition an agent asked Nexus to watch on its behalf. Nexus runs `check`
/// (a shell command, in the project folder) on a cadence — costing NO model
/// usage — and only when it succeeds (exit status 0) does it message the
/// recipient agent. This is the cheap alternative to a scheduled task that
/// wakes an agent every hour just to find nothing changed.
struct AgentAlert: Codable, Identifiable {
    let id: UUID
    var projectID: UUID
    var name: String
    /// Shell command; exit 0 = condition met. Its stdout is included in the ping.
    var check: String
    /// What the agent should do when pinged (written by the agent that set it up).
    var instructions: String
    var intervalSeconds: TimeInterval
    /// The agent that gets pinged.
    var targetSessionID: UUID
    /// If set, keep re-pinging this often while the condition STAYS true. nil =
    /// ping once per episode (edge-triggered).
    var repeatSeconds: TimeInterval?
    var enabled: Bool = true
    var nextCheck: Date
    /// True = the next successful check pings. Cleared on a ping and re-armed
    /// when the check next fails, so a condition that stays true pings once.
    var armed: Bool = true
    var lastCheckedAt: Date?
    var lastFiredAt: Date?
    var lastTriggered: Bool?
    var fireCount: Int = 0
    let createdAt: Date

    var cadence: String {
        let s = Int(intervalSeconds)
        if s % 86_400 == 0 { return "every \(s / 86_400)d" }
        if s % 3_600 == 0 { return "every \(s / 3_600)h" }
        return "every \(max(1, s / 60))m"
    }
}

/// Runs an alert's check command off the main thread with a hard timeout.
enum AlertRunner {
    static let timeout: TimeInterval = 45
    static let maxOutput = 1500

    /// Calls back on the main queue with (condition met, trimmed stdout).
    static func run(check: String, in directory: URL, completion: @escaping (Bool, String) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            // Interactive shell for the user's real PATH — same as agent sessions.
            proc.arguments = ["-i", "-c", "cd \(Shell.quote(directory.path)) && { \(check)\n}"]
            proc.currentDirectoryURL = directory
            proc.environment = ChildEnvironment.make()
            proc.standardInput = FileHandle.nullDevice
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = FileHandle.nullDevice
            guard (try? proc.run()) != nil else {
                DispatchQueue.main.async { completion(false, "") }
                return
            }
            // A hung check must never wedge its alert: kill it at the timeout.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if proc.isRunning { proc.terminate() }
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            var text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count > maxOutput { text = String(text.suffix(maxOutput)) }
            let ok = proc.terminationReason == .exit && proc.terminationStatus == 0
            DispatchQueue.main.async { completion(ok, text) }
        }
    }
}
