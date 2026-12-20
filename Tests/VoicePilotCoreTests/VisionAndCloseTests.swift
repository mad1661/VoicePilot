import XCTest
@testable import VoicePilotCore

final class VisionAndCloseTests: XCTestCase {
    func testClosePopupRequestRouting() {
        let explicitPhrases = [
            "x out", "x out of the popup", "X out of popup", "click the x", "press x",
            "dismiss", "dismiss the popup", "close popup", "close the popup",
            "exit popup", "close the tour", "click the x on the popup"
        ]
        for phrase in explicitPhrases {
            let req = ClosePopupRequest(phrase)
            XCTAssertNotNil(req, "Expected ClosePopupRequest for: \(phrase)")
            XCTAssertTrue(req?.explicitPopup == true, "Expected explicitPopup=true for: \(phrase)")
        }

        let barePhrases = ["close", "close it", "click close", "press the close button"]
        for phrase in barePhrases {
            let req = ClosePopupRequest(phrase)
            XCTAssertNotNil(req, "Expected ClosePopupRequest for: \(phrase)")
            XCTAssertTrue(req?.explicitPopup == false, "Expected explicitPopup=false for: \(phrase)")
        }

        XCTAssertNil(ClosePopupRequest("open photoshop"))
        XCTAssertNil(ClosePopupRequest("close tab"))
        XCTAssertNil(ClosePopupRequest("next"))
    }

    func testScreenCoordinateMapperRetinaAndNonZeroOrigin() throws {
        // 1000x600 logical window at (200, 120) captured at Retina 2x (2000x1200 px)
        let retina = ScreenCoordinateMapper(
            imageWidth: 2000, imageHeight: 1200,
            windowOriginX: 200, windowOriginY: 120,
            windowWidth: 1000, windowHeight: 600
        )
        let center = try XCTUnwrap(retina.screenPoint(fromImagePixelX: 1000, pixelY: 600))
        XCTAssertEqual(center.x, 700, accuracy: 0.01)
        XCTAssertEqual(center.y, 420, accuracy: 0.01)

        let topRight = try XCTUnwrap(retina.screenPoint(fromImagePixelX: 1960, pixelY: 40))
        XCTAssertEqual(topRight.x, 1180, accuracy: 0.01)
        XCTAssertEqual(topRight.y, 140, accuracy: 0.01)

        // Downscaled capture (1280x800 px for a 1600x1000 pt window at (-1920, 50) on secondary display)
        let downscaled = ScreenCoordinateMapper(
            imageWidth: 1280, imageHeight: 800,
            windowOriginX: -1920, windowOriginY: 50,
            windowWidth: 1600, windowHeight: 1000
        )
        let pt = try XCTUnwrap(downscaled.screenPoint(fromImagePixelX: 640, pixelY: 400))
        XCTAssertEqual(pt.x, -1120, accuracy: 0.01)
        XCTAssertEqual(pt.y, 550, accuracy: 0.01)

        // Out-of-bounds pixels rejected
        XCTAssertNil(retina.screenPoint(fromImagePixelX: -1, pixelY: 10))
        XCTAssertNil(retina.screenPoint(fromImagePixelX: 2001, pixelY: 10))
    }

    func testMultimodalPayloadEncodingAcrossProviders() throws {
        let shot = PlannerScreenshot(
            jpegBase64: "AAAA",
            imageWidth: 1280, imageHeight: 800,
            windowOriginX: 100, windowOriginY: 50,
            windowWidth: 1280, windowHeight: 800,
            backingScale: 1.0
        )
        let req = PlannerRequest(
            spokenCommand: "click the X",
            frontmostApp: "Adobe Photoshop 2027",
            compactAXJSON: "{}",
            screenshot: shot
        )

        // Anthropic
        let split = PlannerAnthropicMessages.splitForCaching(systemPrompt: "sys", request: req)
        let anthropicBody = PlannerAnthropicMessages.anthropicMessagesBody(split: split, model: "claude-sonnet-5-5", screenshot: shot)
        let messages = try XCTUnwrap(anthropicBody["messages"] as? [[String: Any]])
        let blocks = try XCTUnwrap(messages.first?["content"] as? [[String: Any]])
        let imageBlock = try XCTUnwrap(blocks.first(where: { ($0["type"] as? String) == "image" }))
        let source = try XCTUnwrap(imageBlock["source"] as? [String: Any])
        XCTAssertEqual(source["type"] as? String, "base64")
        XCTAssertEqual(source["media_type"] as? String, "image/jpeg")
        XCTAssertEqual(source["data"] as? String, "AAAA")

        // Ollama
        let ollamaBody = PlannerMultimodalPayload.ollamaChatBody(model: "gemma4:26b", system: "sys", user: "usr", screenshot: shot)
        let oMsgs = try XCTUnwrap(ollamaBody["messages"] as? [[String: Any]])
        let oUser = try XCTUnwrap(oMsgs.last)
        XCTAssertEqual(oUser["images"] as? [String], ["AAAA"])

        // OpenAI-compatible
        let openAIBody = PlannerMultimodalPayload.openAIChatBody(model: "gpt-4o", system: "sys", user: "usr", screenshot: shot)
        let oaMsgs = try XCTUnwrap(openAIBody["messages"] as? [[String: Any]])
        let oaContent = try XCTUnwrap(oaMsgs.last?["content"] as? [[String: Any]])
        let oaImg = try XCTUnwrap(oaContent.first(where: { ($0["type"] as? String) == "image_url" }))
        let oaURL = try XCTUnwrap((oaImg["image_url"] as? [String: Any])?["url"] as? String)
        XCTAssertEqual(oaURL, "data:image/jpeg;base64,AAAA")

        // Prompt includes screenshot dimensions metadata
        let prompt = PlannerPromptBuilder.userPrompt(request: req)
        XCTAssertTrue(prompt.contains("1280x800 px"))
    }

    func testPlannerParsesClickPointAction() throws {
        let json = """
        {"actions":[{"kind":"clickPoint","parameters":{"x":"1120","y":"64","label":"close X"}}],"rationale":"Click popup X"}
        """
        let envelope = try PlannerJSONParser().parse(json)
        XCTAssertEqual(envelope.actions.count, 1)
        XCTAssertEqual(envelope.actions[0].kind, .clickPoint)
        XCTAssertEqual(envelope.actions[0].parameters["x"], "1120")
        XCTAssertEqual(envelope.actions[0].parameters["y"], "64")
    }
}
