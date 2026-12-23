import XCTest
@testable import Nexus

final class AgentToolTests: XCTestCase {
    private var tools: URL!

    override func setUpWithError() throws {
        tools = FileManager.default.temporaryDirectory.appendingPathComponent("tools-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: tools) }

    private func mark(_ tool: AgentTool, _ revision: String) throws {
        let folder = tools.appendingPathComponent(tool.rawValue)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try (revision + "\n").write(to: folder.appendingPathComponent(".ready"), atomically: true, encoding: .utf8)
    }

    func testStateAndGuidanceFollowWhatIsInstalled() throws {
        XCTAssertTrue(AgentTool.guidance(in: tools).contains("NOT INSTALLED YET: browser, video, smooth"))
        try mark(.browser, AgentTool.revision)
        try mark(.video, "0")
        XCTAssertEqual(AgentTool.browser.state(in: tools), .installed)
        XCTAssertEqual(AgentTool.video.state(in: tools), .outdated)
        XCTAssertEqual(AgentTool.smooth.state(in: tools), .missing)
        let text = AgentTool.guidance(in: tools)
        XCTAssertTrue(text.contains("NOT INSTALLED YET: smooth."))
        try mark(.smooth, AgentTool.revision)
        XCTAssertFalse(AgentTool.guidance(in: tools).contains("NOT INSTALLED"))
    }

    func testRevisionMatchesTheInstaller() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Resources/tools/install.sh").standardized
        XCTAssertTrue(try String(contentsOf: script, encoding: .utf8).contains("\nREVISION=\(AgentTool.revision) "))
    }

    func testAgentsCanFindTheTools() {
        XCTAssertTrue(ChildEnvironment.make()["PATH"]!.hasSuffix(AgentTool.binDirectory.path))
    }
}
