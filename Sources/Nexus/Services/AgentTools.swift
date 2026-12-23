import Foundation

/// Optional tools Nexus can install for agents, into its own folder. The work is
/// done by `Resources/tools/install.sh`, which can also be run by hand.
enum AgentTool: String, CaseIterable, Identifiable {
    case browser, video, smooth

    var id: String { rawValue }

    /// Same number as REVISION in install.sh.
    static let revision = "1"

    static var directory: URL { AppSupport.directory.appendingPathComponent("tools", isDirectory: true) }
    static var binDirectory: URL { directory.appendingPathComponent("bin", isDirectory: true) }

    var title: String {
        switch self {
        case .browser: return "Web browser"
        case .video: return "Video and audio"
        case .smooth: return "Smooth motion"
        }
    }

    var summary: String {
        switch self {
        case .browser: return "Playwright. Agents can open pages, click, fill in forms and take screenshots."
        case .video: return "HyperFrames, FFmpeg and a natural voice (Kokoro). Agents can make and edit videos and speak text."
        case .smooth: return "RIFE. Adds in-between frames so video looks smoother."
        }
    }

    /// Space used once installed.
    var size: String {
        switch self {
        case .browser: return "about 250 MB"
        case .video: return "about 1.2 GB, including files fetched on first use"
        case .smooth: return "about 100 MB (437 MB download)"
        }
    }

    enum State { case missing, outdated, installed }

    func state(in tools: URL = AgentTool.directory) -> State {
        let marker = tools.appendingPathComponent("\(rawValue)/.ready")
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return .missing }
        return text.trimmingCharacters(in: .whitespacesAndNewlines) == Self.revision ? .installed : .outdated
    }

    static var installer: URL? { Bundle.main.resourceURL?.appendingPathComponent("tools/install.sh") }

    /// What agents are told: how to use what's installed, and how to install the
    /// rest themselves so the user never has to.
    static func guidance(in tools: URL = AgentTool.directory) -> String {
        let have = Set(allCases.filter { $0.state(in: tools) != .missing })
        let missing = allCases.filter { !have.contains($0) }
        var text = "\n\nTools for browsing, video and audio (run them from your shell; if one isn't found, it is in \"$NEXUS_TOOLS/bin\"):"
        for tool in allCases { text += "\n" + tool.usage }
        if !missing.isEmpty {
            text += "\nNOT INSTALLED YET: \(missing.map(\.rawValue).joined(separator: ", ")). When a task needs one, install it yourself with `\"$NEXUS_TOOLS_INSTALLER\" <name>`, for example `\"$NEXUS_TOOLS_INSTALLER\" \(missing[0].rawValue)`. It needs no password, takes a minute or more, ends with DONE, and works right away. Mention it to the user in a few words; don't ask them to do it. If another agent is already installing, wait and retry. Skip it only if the command itself (playwright-cli, hyperframes, rife) already works."
        }
        return text
    }

    private var usage: String {
        switch self {
        case .browser:
            return "- [browser] `playwright-cli`: your own browser, signed in to nothing. `playwright-cli -s=<your name> open <url>`, then `snapshot`, `click <ref>`, `fill <ref> <text>`, `find <text>`, `eval '() => <js>'`, `screenshot`. Always finish with `playwright-cli -s=<your name> close`; an open browser holds hundreds of MB. If a task needs an account, open it with `--headed --persistent` and ask the user to sign in in that window; it stays signed in for next time. Never ask for a password in chat."
        case .video:
            return "- [video] `hyperframes`: make videos from HTML. Use it for any new video, animation or voiceover, even if ffmpeg or `say` is already on this Mac: the result looks and sounds much better. `hyperframes init <name> --non-interactive --example blank`, edit index.html, then `hyperframes check` and `hyperframes render -o out.mp4`. Read \"$NEXUS_TOOLS/video/node_modules/hyperframes/dist/skills/hyperframes/SKILL.md\" before your first composition. `hyperframes tts \"text\" --output voice.wav` speaks text (`--list` shows voices); `hyperframes transcribe` turns speech into text. Also `ffmpeg` and `ffprobe`: cut, join, convert and inspect audio and video."
        case .smooth:
            return "- [smooth] `rife -i <folder of PNG frames> -o <output folder>`: doubles the frame count for smoother motion (`-m rife-anime` for animation). Extract and rejoin frames with ffmpeg."
        }
    }
}

/// Runs the installer and reports progress to the Tools screen.
@MainActor
final class ToolInstaller: ObservableObject {
    static let shared = ToolInstaller()

    @Published private(set) var current: AgentTool?
    @Published private(set) var progress = ""
    @Published private(set) var problem: String?
    @Published private(set) var note: String?
    @Published private(set) var queue: [AgentTool] = []
    private var process: Process?

    func install(_ tools: [AgentTool]) {
        problem = nil
        note = nil
        for tool in tools where tool != current && !queue.contains(tool) { queue.append(tool) }
        next()
    }

    func remove(_ tool: AgentTool) {
        guard current == nil else { return }
        problem = nil
        run(["remove", tool.rawValue], for: tool, starting: "Removing")
    }

    /// Stops the installer. Partly downloaded files are cleaned up by the script.
    func stop() {
        queue = []
        process?.terminate()
    }

    private func next() {
        guard current == nil, !queue.isEmpty else { return }
        let tool = queue.removeFirst()
        run([tool.rawValue], for: tool, starting: "Starting")
    }

    private func run(_ arguments: [String], for tool: AgentTool, starting: String) {
        guard let script = AgentTool.installer,
              FileManager.default.fileExists(atPath: script.path) else {
            problem = "The installer is missing from the app. Download Nexus again."
            queue = []
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        // Only what the installer needs: no API keys, no inherited settings.
        let own = ProcessInfo.processInfo.environment
        var env = ["NEXUS_TOOLS_DIR": AgentTool.directory.path, "HOME": NSHomeDirectory(), "LANG": "en_US.UTF-8"]
        for key in ["TMPDIR", "HTTPS_PROXY", "https_proxy", "NO_PROXY", "no_proxy"] { env[key] = own[key] }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            let lines = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.read(lines) } }
        }
        process.terminationHandler = { [weak self] finished in
            // A tick later, so the last lines are read first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                MainActor.assumeIsolated { self?.finished(finished.terminationStatus) }
            }
        }
        do { try process.run() } catch {
            problem = "Couldn't start the installer: \(error.localizedDescription)"
            queue = []
            return
        }
        self.process = process
        current = tool
        progress = starting
    }

    private func read(_ lines: [String]) {
        for line in lines {
            if line.hasPrefix("STEP ") { progress = String(line.dropFirst(5)) }
            if line.hasPrefix("NOTE ") { note = String(line.dropFirst(5)) }
            if line.hasPrefix("ERROR ") { problem = String(line.dropFirst(6)) }
        }
    }

    private func finished(_ status: Int32) {
        let stopped = status == 143 || process?.terminationReason == .uncaughtSignal
        process = nil
        current = nil
        progress = ""
        if status != 0 {
            if problem == nil && !stopped { problem = "The install didn't finish. Try again." }
            queue = []
        }
        next()
    }
}
