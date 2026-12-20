import XCTest
@testable import VoicePilotCore

final class ModelUsageTrackerTests: XCTestCase {
    func testCostLocalZero() {
        let pricing = ModelPricingTable()
        let cost = pricing.estimatedCostUSD(provider: "ollama", modelID: "llama3", promptTokens: 1000, completionTokens: 500, isLocal: true)
        XCTAssertEqual(cost, 0)
    }

    func testAggregationAndReset() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("usage-\(UUID().uuidString).json")
        let tracker = ModelUsageTracker(fileURL: url)
        tracker.record(
            provider: "openai", modelID: "gpt-4o-mini", callKind: .planner,
            promptTokens: 100, completionTokens: 50, tokensEstimated: false,
            usedScreenDSL: true, usedScreenshot: false, latencyMs: 120, isLocal: false
        )
        tracker.record(
            provider: "ollama", modelID: "llama3", callKind: .planner,
            promptTokens: 80, completionTokens: 20, tokensEstimated: true,
            usedScreenDSL: false, usedScreenshot: false, latencyMs: 40, isLocal: true
        )
        let all = tracker.allTimeSummary()
        XCTAssertEqual(all.totalCalls, 2)
        XCTAssertEqual(all.totalTokens, 250)
        XCTAssertEqual(all.buckets.count, 2)
        XCTAssertGreaterThan(all.localSharePercent, 0)
        XCTAssertTrue(tracker.exportCSV().contains("openai"))
        tracker.resetAll()
        XCTAssertEqual(tracker.allTimeSummary().totalCalls, 0)
    }

    func testOllamaParser() throws {
        let json = #"{"models":[{"name":"llama3:latest"},{"name":"qwen2.5:1.5b"}]}"#.data(using: .utf8)!
        let models = try LocalModelListParser.parseOllamaTags(json)
        XCTAssertEqual(models, ["llama3:latest", "qwen2.5:1.5b"])
    }

    func testOpenAIModelsParser() throws {
        let json = #"{"data":[{"id":"voicepilot-router"},{"id":"gpt-4o-mini"}]}"#.data(using: .utf8)!
        let models = try LocalModelListParser.parseOpenAIModels(json)
        XCTAssertEqual(models, ["gpt-4o-mini", "voicepilot-router"])
    }

    func testProviderURLs() {
        XCTAssertTrue(ModelProviderURLs.modelsListURL(baseURL: "http://127.0.0.1:11434", preset: .ollama).absoluteString.contains("/api/tags"))
        XCTAssertTrue(ModelProviderURLs.modelsListURL(baseURL: "http://127.0.0.1:8080", preset: .mlx).absoluteString.contains("/v1/models"))
    }

    func testUsageParserFallback() {
        let data = #"{"choices":[{"message":{"content":"{}"}}]}"#.data(using: .utf8)!
        let usage = APIUsageParser.parseOpenAIUsage(data, promptFallback: "hello world", completionFallback: "{}")
        XCTAssertTrue(usage.estimated)
        XCTAssertGreaterThan(usage.total, 0)
    }
}