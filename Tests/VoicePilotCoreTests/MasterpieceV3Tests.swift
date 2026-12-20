import XCTest
@testable import VoicePilotCore

final class MasterpieceV3Tests: XCTestCase {
    func testSpeculativeStabilityThreshold() {
        var spec = SpeculativePlannerController(minWords: 4, stabilityMs: 350)
        let t0 = Date()
        _ = spec.observePartial("click compose and draft", now: t0, ownerVerified: true, isComplex: true)
        let event = spec.observePartial("click compose and draft", now: t0.addingTimeInterval(0.4), ownerVerified: true, isComplex: true)
        if case .beginPrefetch(let prefix, _) = event {
            XCTAssertTrue(prefix.contains("compose"))
        } else {
            XCTFail("expected prefetch event")
        }
    }

    func testSpeculativeDivergenceCancels() {
        var spec = SpeculativePlannerController()
        let now = Date()
        _ = spec.observePartial("open notes and write memo", now: now, ownerVerified: true, isComplex: true)
        _ = spec.observePartial("open notes and write memo", now: now.addingTimeInterval(0.5), ownerVerified: true, isComplex: true)
        let fin = spec.finalize("open Safari and browse news")
        if case .cancelAndReplan = fin {
            // ok
        } else {
            XCTFail("expected cancel")
        }
    }

    func testWorldDeltaStreamBufferRing() {
        var buffer = WorldDeltaStreamBuffer(capacity: 3)
        buffer.ingest(worldStreamText: "KEYFRAME seq=1\nE1", kind: .keyframe, sequence: 1)
        buffer.ingest(worldStreamText: "DELTA seq=2\nGONE id=E1", kind: .delta, sequence: 2)
        buffer.ingest(worldStreamText: "DELTA seq=3\n+ E2", kind: .delta, sequence: 3)
        buffer.ingest(worldStreamText: "DELTA seq=4\n+ E3", kind: .delta, sequence: 4)
        let text = buffer.rollingPlannerAppendix()
        XCTAssertTrue(text.contains("WORLD_DELTA_STREAM"))
        XCTAssertTrue(text.contains("GONE"))
        XCTAssertEqual(buffer.snapshotEntries().count, 3)
    }

    func testMCPOfflineInitializeAndToolsList() {
        let initRes = MCPStaticCatalog.initializeResult()
        XCTAssertNotNil(initRes.objectValue?["protocolVersion"])
        let tools = MCPStaticCatalog.toolsListResult().objectValue?["tools"]
        if case .array(let list) = tools ?? .null {
            XCTAssertTrue(list.contains { $0.objectValue?["name"]?.stringValue == "perform_action" })
            XCTAssertTrue(list.contains { $0.objectValue?["name"]?.stringValue == "get_screen" })
        } else {
            XCTFail("missing tools")
        }
        let response = MCPStaticCatalog.responseForMethod("initialize", id: .number(1))
        XCTAssertNotNil(response?.result)
    }

    func testVoicePilotSelfTestAllPass() {
        let report = VoicePilotSelfTest.run()
        XCTAssertEqual(report.failed, 0, report.checks.filter { !$0.passed }.map(\.name).joined(separator: ", "))
        XCTAssertGreaterThanOrEqual(report.passed, 10)
    }

    func testPlannerPromptExtrasCodable() throws {
        let extras = PlannerPromptExtras(customInstructions: "be concise", memoryNotes: "- prefers Notes")
        let data = try JSONEncoder().encode(extras)
        let decoded = try JSONDecoder().decode(PlannerPromptExtras.self, from: data)
        XCTAssertEqual(decoded.customInstructions, "be concise")
    }
}