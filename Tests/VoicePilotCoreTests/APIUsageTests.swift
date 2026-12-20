import XCTest
@testable import VoicePilotCore

final class APIUsageTests: XCTestCase {
    func testClaudeReportedUsageAndPrice() {
        let data = Data(#"{"usage":{"input_tokens":100,"output_tokens":50,"cache_read_input_tokens":1000,"cache_creation_input_tokens":200}}"#.utf8)
        let u = APIUsageParser.parseAnthropicUsage(data, promptFallback: "", completionFallback: "")
        XCTAssertFalse(u.estimated)
        XCTAssertEqual(u.prompt, 1300)
        XCTAssertEqual(u.total, 1350)
        let pricing = ModelPricingTable()
        func cost(_ model: String) -> Double {
            pricing.estimatedCostUSD(provider: "anthropic", modelID: model, promptTokens: u.prompt, completionTokens: u.completion,
                                     isLocal: false, cacheRead: u.cacheRead, cacheWrite: u.cacheWrite)
        }
        XCTAssertEqual(cost("claude-sonnet-5-5"), 0.0013, accuracy: 0.0000001)
        XCTAssertEqual(cost("claude-haiku-5-5"), 0.00007, accuracy: 0.0000001)
        XCTAssertTrue(APIUsageParser.parseAnthropicUsage(Data(), promptFallback: "abc", completionFallback: "def").estimated)
    }

    func testAPIUsageExcludesLocalAndPersists() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let tracker = ModelUsageTracker(fileURL: file)
        for local in [false, true] {
            tracker.record(provider: "anthropic", modelID: "claude-sonnet-5-5", callKind: .planner, promptTokens: 1300,
                           completionTokens: 50, tokensEstimated: false, usedScreenDSL: true, usedScreenshot: false,
                           latencyMs: 40, isLocal: local, cacheRead: 1000, cacheWrite: 200)
        }
        for period in ModelUsageTracker.Period.allCases {
            XCTAssertEqual(tracker.apiSummary(period).totalCalls, 1)
            XCTAssertEqual(tracker.apiSummary(period).totalTokens, 1350)
        }
        XCTAssertEqual(tracker.allTimeSummary().totalCalls, 2)
        let loaded = ModelUsageTracker(fileURL: file)
        XCTAssertEqual(loaded.apiSummary(.all).estimatedCostUSD, 0.0013, accuracy: 0.0000001)
        XCTAssertTrue(loaded.exportCSV().contains(",1000,200"))
    }

    func testOffScreenSpeechStaysLocal() {
        for phrase in ["go outside", "I think she's on the train", "you already ate lunch"] {
            XCTAssertEqual(SpeechRelevance.classify(phrase, activeIntent: ""), .aside)
        }
        for phrase in ["type go upstairs", "show me the first tab", "can you open up Safari"] {
            XCTAssertEqual(SpeechRelevance.classify(phrase, activeIntent: ""), .evaluate)
        }
    }
}
