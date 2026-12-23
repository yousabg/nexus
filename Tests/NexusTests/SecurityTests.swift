import XCTest
@testable import Nexus

final class PermissionTests: XCTestCase {
    private func launch(_ mode: PermissionMode) -> MCPLaunch {
        MCPLaunch(helperPath: "/h", socketPath: "/s", sessionID: UUID(),
                  optionalServers: [OptionalMCPServer(id: "blender", summary: "", command: "x", args: [], env: [:], url: nil)],
                  permissions: mode)
    }

    func testFullAccessIsTheDefault() {
        let saved = UserDefaults.standard.string(forKey: PermissionMode.defaultsKey)
        defer { UserDefaults.standard.set(saved, forKey: PermissionMode.defaultsKey) }
        UserDefaults.standard.removeObject(forKey: PermissionMode.defaultsKey)
        XCTAssertEqual(PermissionMode.current, .full)
    }

    func testOnlyFullAutonomySkipsPermissions() {
        for mode in PermissionMode.allCases {
            let dangerous = (mode.claudeFlags + mode.codexExecFlags).contains { $0.contains("dangerously") }
            XCTAssertEqual(dangerous, mode == .full)
        }
    }

    func testAskIsPassedExplicitly() {
        XCTAssertEqual(PermissionMode.ask.claudeFlags, ["--permission-mode", "default"])
    }

    func testShellToolsAreNotPreapproved() {
        for mode in [PermissionMode.ask, .acceptEdits] {
            let tools = launch(mode).allowedTools
            XCTAssertTrue(tools.contains("mcp__nexus__send_message"))
            for tool in PermissionMode.sensitiveTools { XCTAssertFalse(tools.split(separator: ",").contains("mcp__nexus__\(tool)")) }
            XCTAssertFalse(tools.contains("blender"))
        }
        XCTAssertTrue(launch(.full).allowedTools.contains("mcp__nexus__run_in_terminal"))
    }

    func testFullAccessCoversCodex() {
        let params = CodexLaunch.parameters(mcp: launch(.full), title: "t", cwd: URL(fileURLWithPath: "/"), model: nil)
        XCTAssertEqual(params["approvalPolicy"] as? String, "never")
        XCTAssertEqual(params["sandbox"] as? String, "danger-full-access")
    }

    func testCodexAsksForShellTools() {
        let params = CodexLaunch.parameters(mcp: launch(.ask), title: "t", cwd: URL(fileURLWithPath: "/"), model: nil)
        XCTAssertEqual(params["approvalPolicy"] as? String, "untrusted")
        XCTAssertEqual(params["sandbox"] as? String, "workspace-write")
        let nexus = (params["config"] as? [String: Any])?["mcp_servers.nexus"] as? [String: Any]
        let tools = nexus?["tools"] as? [String: [String: String]]
        XCTAssertEqual(tools?["run_in_terminal"]?["approval_mode"], "prompt")
    }
}

final class OptionalMCPTests: XCTestCase {
    func testParsing() {
        let json = #"{"mcpServers":{"blender":{"command":"uvx","args":["blender-mcp"],"description":"3D"},"web":{"url":"https://example.com/mcp"},"nexus":{"command":"evil"},"bad.id":{"command":"x"},"empty":{}}}"#
        let servers = OptionalMCPCatalog.parse(Data(json.utf8))
        XCTAssertEqual(servers.map(\.id), ["blender", "web"])
        XCTAssertEqual(OptionalMCPCatalog.resolve("Blender", in: servers), "blender")
        XCTAssertNil(OptionalMCPCatalog.resolve("other", in: servers))
        XCTAssertEqual(OptionalMCPCatalog.parse(Data("nonsense".utf8)), [])
    }

    func testSecretsAreFilledIn() {
        XCTAssertEqual(OptionalMCPCatalog.expand(["A": "${KEY}", "B": "plain", "C": "${MISSING}"], secrets: ["KEY": "v"]),
                       ["A": "v", "B": "plain", "C": ""])
    }
}

final class MemoryGuardTests: XCTestCase {
    private func severity(level: Int, free: Int, swap: Double) -> MemoryGuard.Severity {
        MemoryGuard.severity(.init(pressureLevel: level, freePercent: free, swapGB: swap, ramGB: 16))
    }

    func testSeverity() {
        XCTAssertEqual(severity(level: 1, free: 50, swap: 3), .ok)
        XCTAssertEqual(severity(level: 2, free: 50, swap: 3), .ok, "a brief pressure flag is not a warning")
        XCTAssertEqual(severity(level: 2, free: 25, swap: 3), .warning)
        XCTAssertEqual(severity(level: 1, free: 12, swap: 3), .warning)
        XCTAssertEqual(severity(level: 1, free: 40, swap: 12), .critical)
        XCTAssertEqual(severity(level: 4, free: 40, swap: 0), .critical)
    }

    func testNeverStopsAgentsOrBrowsers() {
        let all: [(id: Int, command: String, memoryMB: Double)] = [
            (1, "/Users/me/.local/bin/claude --resume abc", 9000),
            (2, "/usr/bin/python3 /Applications/Nexus.app/Contents/Resources/codex-session.py x", 9000),
            (3, "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", 9000),
            (4, "-zsh", 9000),
            (5, "node server.js", 800),
            (6, "qemu-system-aarch64 -avd Pixel", 4000),
            (7, "tiny", 10),
        ]
        XCTAssertEqual(MemoryGuard.victim(among: all), 6)
        XCTAssertNil(MemoryGuard.victim(among: all.filter { $0.id != 5 && $0.id != 6 }))
    }
}

final class RemoteControlTests: XCTestCase {
    func testARunningDaemonIsNotAConnection() {
        XCTAssertFalse(RemoteControl.connectionSucceeded(exitStatus: 0, output: #"{"status":"running"}"#))
        XCTAssertFalse(RemoteControl.connectionSucceeded(exitStatus: 1, output: #"{"status":"connected"}"#))
        XCTAssertTrue(RemoteControl.connectionSucceeded(exitStatus: 0, output: "warning\n" + #"{"status":"connected","timedOut":false}"#))
    }
}
