import Foundation
import XCTest
import VoicePilotCore
@testable import VoicePilotMac

final class ModelEditorTests: XCTestCase {
    func testOllamaExcludesCloudReferencesAndDuplicates() throws {
        let data = Data(#"""
        {"models":[{"name":"qwen3.8:latest"},{"name":"gemma4:26b"},{"name":"gemma4:26b"},
                   {"name":"glm-5.1:cloud"},{"name":"remote:20b-cloud"},{"name":"proxy","remote_host":"https://example.invalid"},
                   {"name":"alias","remote_model":"remote-name"},{"name":"  "}]}
        """#.utf8)
        XCTAssertEqual(try LocalModelListParser.parseOllamaTags(data), ["gemma4:26b","qwen3.8:latest"])
    }

    func testLoopbackDiscoveryAndOllamaCompatibilityPath() throws {
        XCTAssertTrue(ModelDiscoveryService.canAutoDiscover(.ollama, at: "http://localhost:11434"))
        XCTAssertFalse(ModelDiscoveryService.canAutoDiscover(.ollama, at: "https://example.com"))
        XCTAssertFalse(ModelDiscoveryService.canAutoDiscover(.anthropic, at: "http://localhost"))
        let request = try ModelDiscoveryService.listRequest(preset: .ollama, baseURL: "http://localhost:11434/v1/", apiKey: "example")
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:11434/api/tags")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    }

    @MainActor func testChangingProviderKeepsModelWithItsRouteAndProvider() async {
        let original = ModelRoutingSettings(useDualRouting: true, fastPreset: .anthropic, fastModelID: "small",
                                            smartPreset: .anthropic, smartModelID: "large")
        let editor = ModelEditor(routing: original)
        editor.selectProvider(.ollama, for: .fast)
        XCTAssertEqual(editor.model(.fast), "")
        XCTAssertEqual(editor.model(.smart), "large")
        XCTAssertFalse(editor.ready)
        editor.selectModel("local-a", for: .fast)
        editor.selectProvider(.ollama, for: .smart)
        editor.selectModel("local-b", for: .smart)
        XCTAssertEqual(editor.routing.fastModelID, "local-a")
        XCTAssertEqual(editor.routing.smartModelID, "local-b")
        editor.selectProvider(.anthropic, for: .fast)
        editor.selectProvider(.anthropic, for: .smart)
        XCTAssertEqual(editor.routing, original)
        editor.selectProvider(.ollama, for: .fast)
        XCTAssertEqual(editor.model(.fast), "local-a")
    }

    @MainActor func testUnavailableOllamaModelCannotBeSavedAsLocal() async {
        let editor = ModelEditor(routing: ModelRoutingSettings(singlePreset: .ollama, singleModelID: "claude-sonnet-5-5"))
        XCTAssertEqual(editor.selectedName(.single), "")
        XCTAssertFalse(editor.ready)
        editor.setDual(true)
        XCTAssertEqual(editor.roles, [.fast,.smart])
        editor.setDual(false)
        XCTAssertEqual(editor.roles, [.single])
    }
}
