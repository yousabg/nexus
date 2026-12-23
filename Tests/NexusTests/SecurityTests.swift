import Network
import XCTest
@testable import Nexus

final class RemoteAccessTests: XCTestCase {
    func testOnlyLoopbackAndTailscaleMayConnect() {
        for host in ["127.0.0.1", "100.64.0.1", "100.127.255.254", "::1", "::ffff:127.0.0.1"] {
            XCTAssertTrue(RemoteAccess.isAllowed(NWEndpoint.Host(host)), host)
        }
        for host in ["10.0.0.5", "192.168.1.20", "172.16.0.3", "100.63.0.1", "100.128.0.1", "8.8.8.8", "fe80::1", "::ffff:10.0.0.5", "example.com"] {
            XCTAssertFalse(RemoteAccess.isAllowed(NWEndpoint.Host(host)), host)
        }
    }

    func testTokens() {
        let token = RemoteAccess.makeToken()
        XCTAssertGreaterThanOrEqual(token.count, 43)
        XCTAssertNotEqual(token, RemoteAccess.makeToken())
        XCTAssertTrue(RemoteAccess.matches(token, token))
        XCTAssertFalse(RemoteAccess.matches("", token))
        XCTAssertFalse(RemoteAccess.matches(String(token.dropLast()), token))
        XCTAssertFalse(RemoteAccess.matches("", ""))
    }

    func testThrottleBlocksThenForgets() {
        var throttle = AuthThrottle()
        let start = Date()
        for _ in 0..<AuthThrottle.limit { throttle.recordFailure(from: "a", at: start) }
        XCTAssertTrue(throttle.isBlocked("a", at: start))
        XCTAssertFalse(throttle.isBlocked("b", at: start))
        XCTAssertFalse(throttle.isBlocked("a", at: start.addingTimeInterval(AuthThrottle.window + 1)))
    }

    func testImageExtensionCannotCarryAPath() {
        XCTAssertEqual(RemoteAccess.safeImageExtension("JPG"), "jpg")
        XCTAssertEqual(RemoteAccess.safeImageExtension("x/../../../evil.sh"), "png")
        XCTAssertEqual(RemoteAccess.safeImageExtension(""), "png")
    }
}

/// Talks to a real server on a spare port.
final class NexusServerTests: XCTestCase {
    private let token = RemoteAccess.makeToken()
    private var server: NexusServer!
    private var port: UInt16 = 0

    override func setUp() {
        port = UInt16.random(in: 20_000...60_000)
        server = NexusServer(port: port, token: token, appState: nil)
        server.start()
    }

    override func tearDown() { server.stop() }

    /// Sends one message and returns the first reply, or nil if refused.
    private func ask(_ message: [String: Any], origin: String? = nil) async throws -> [String: Any]? {
        var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)")!)
        request.timeoutInterval = 5
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.webSocketTask(with: request)
        task.resume()
        do {
            try await task.send(.string(String(decoding: JSONSerialization.data(withJSONObject: message), as: UTF8.self)))
            guard case .string(let text) = try await task.receive() else { return nil }
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        } catch is URLError { return nil } catch let error as NSError where error.domain == NSPOSIXErrorDomain { return nil }
    }

    func testRightTokenIsWelcomed() async throws {
        let reply = try await ask(["t": "hello", "token": token])
        XCTAssertEqual(reply?["t"] as? String, "welcome")
    }

    func testWrongTokenIsRefusedThenThrottled() async throws {
        for _ in 0..<AuthThrottle.limit {
            let reply = try await ask(["t": "hello", "token": "wrong"])
            XCTAssertEqual(reply?["t"] as? String, "error")
        }
        let blocked = try await ask(["t": "hello", "token": token])
        XCTAssertNil(blocked)
    }

    func testWebPagesAreRefused() async throws {
        let reply = try await ask(["t": "hello", "token": token], origin: "https://example.com")
        XCTAssertNil(reply)
    }

    func testOversizedFirstMessageIsRefused() async throws {
        let reply = try await ask(["t": "hello", "token": token, "padding": String(repeating: "x", count: 10_000)])
        XCTAssertNil(reply)
    }

    func testNotReachableOnTheLocalNetwork() throws {
        var list: UnsafeMutablePointer<ifaddrs>?
        XCTAssertEqual(getifaddrs(&list), 0)
        defer { freeifaddrs(list) }
        var lan: in_addr?
        var cursor = list
        while let entry = cursor?.pointee {
            if String(cString: entry.ifa_name).hasPrefix("en"), let a = entry.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET) {
                lan = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            }
            cursor = entry.ifa_next
        }
        guard let lan else { throw XCTSkip("no network connection") }
        XCTAssertTrue(canConnect(to: in_addr(s_addr: inet_addr("127.0.0.1"))), "the server should be up")
        XCTAssertFalse(canConnect(to: lan))
    }

    private func canConnect(to address: in_addr) -> Bool {
        for _ in 0..<20 {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var target = sockaddr_in()
            target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            target.sin_family = sa_family_t(AF_INET)
            target.sin_port = port.bigEndian
            target.sin_addr = address
            let result = withUnsafePointer(to: &target) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if result == 0 { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }
        return false
    }
}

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
