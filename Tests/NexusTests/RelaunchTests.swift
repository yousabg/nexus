import XCTest
@testable import Nexus

/// Uses a real shell process, since the bug this covers was in how exits are noticed.
@MainActor
final class RelaunchTests: XCTestCase {
    private var session: TerminalSession!

    override class func setUp() {
        // Keep test records out of the user's real data folder.
        setenv("NEXUS_DATA_DIR", NSTemporaryDirectory() + "nexus-tests", 0)
    }

    override func tearDown() async throws { await MainActor.run { session?.terminate() } }

    private func startShell() async throws -> pid_t {
        session = TerminalSession(agent: .terminal, projectID: UUID(), workingDirectory: FileManager.default.temporaryDirectory, title: "test")
        session.start()
        try await Task.sleep(for: .seconds(1))
        return session.terminalView.process.shellPid
    }

    /// Interactive shells ignore SIGTERM, so allow for the forced stop as well.
    private func wait(for condition: () -> Bool) async throws -> Bool {
        for _ in 0..<150 {
            if condition() { return true }
            try await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    func testRelaunchStartsANewWorkingProcess() async throws {
        let old = try await startShell()
        session.relaunch()
        let replaced = try await wait { session.isRunning && session.terminalView.process.shellPid != old }
        XCTAssertTrue(replaced)
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(session.terminalView.process.running, "the new process must still be watched")
        XCTAssertNotEqual(kill(old, 0), 0, "the old process should be gone")
        XCTAssertEqual(kill(session.terminalView.process.shellPid, 0), 0)
    }

    func testWorkingCountsAsActivity() {
        session = TerminalSession(agent: .claude, projectID: UUID(), workingDirectory: FileManager.default.temporaryDirectory, title: "test")
        var saves = 0
        session.onPersistNeeded = { saves += 1 }
        let later = session.lastActiveAt.addingTimeInterval(120)
        session.noteWorking(at: later)
        session.noteWorking(at: later.addingTimeInterval(5))
        XCTAssertEqual(session.lastActiveAt, later)
        XCTAssertEqual(saves, 1)
    }

    func testSleepStopsTheProcessAndCanWake() async throws {
        let old = try await startShell()
        session.goDormant()
        let asleep = try await wait { session.status == .dormant }
        XCTAssertTrue(asleep)
        session.start()
        try await Task.sleep(for: .seconds(1))
        XCTAssertTrue(session.isRunning)
        XCTAssertNotEqual(session.terminalView.process.shellPid, old)
        XCTAssertTrue(session.terminalView.process.running)
    }
}
