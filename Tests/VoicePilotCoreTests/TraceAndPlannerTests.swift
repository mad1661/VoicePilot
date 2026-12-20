import XCTest
@testable import VoicePilotCore

final class TraceAndPlannerTests: XCTestCase {
    func testTraceRedaction() throws {
        let tree = AXCompactTree(
            appName: "App",
            roots: [AXCompactNode(index: 0, role: "text field", title: "Password", value: "secret", isSecure: true)]
        )
        let json = try AXTreeCompactor().serializeJSON(tree)
        let redacted = TraceRedactor().redactAXJSON(json)
        XCTAssertFalse(redacted.contains("secret"))
        XCTAssertTrue(redacted.contains("REDACTED"))
    }

    func testPlannerParser() throws {
        let parser = PlannerJSONParser()
        let text = """
        ```json
        {"actions":[{"kind":"scrollDown","parameters":{}}],"rationale":"ok"}
        ```
        """
        let env = try parser.parse(text)
        XCTAssertEqual(env.actions.first?.kind, .scrollDown)
    }

    func testJSONLWriter() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("traces.jsonl")
        let writer = TraceJSONLWriter(url: url)
        try writer.append(TraceRecord(
            spokenCommand: "scroll down",
            frontmostApp: "Safari",
            compactAXElements: "{}",
            actionJSON: "{}",
            latencyMs: 12
        ))
        let content = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(content.contains("scroll down"))
    }
}