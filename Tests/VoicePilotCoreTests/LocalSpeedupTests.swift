import XCTest
@testable import VoicePilotCore

final class LocalSpeedupTests: XCTestCase {
    let table = "[1] button \"Create\" at (648,545)\n[2] button \"Cancel\" at (520,545)\n[3] button \"Close\" at (1240,30)"

    func testTextOnlyLaneForLocalWhenTargetsNamed() {
        let n = LocalPlannerPolicy.targetCount(in: table)
        XCTAssertEqual(n, 3)
        XCTAssertTrue(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: n, command: "Click the Create button", forceVisual: false))
        XCTAssertTrue(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: n, command: "close out that window", forceVisual: false))
    }

    func testTextOnlyLaneSkippedForCloudVisualOrForced() {
        XCTAssertFalse(LocalPlannerPolicy.shouldUseTextOnly(isLocal: false, hasScreenshot: true, targetCount: 3, command: "Click the Create button", forceVisual: false))
        XCTAssertFalse(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: 3, command: "click the blue icon on the right", forceVisual: false))
        XCTAssertFalse(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: 3, command: "what's on my screen", forceVisual: false))
        XCTAssertFalse(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: 3, command: "Click the Create button", forceVisual: true))
        XCTAssertFalse(LocalPlannerPolicy.shouldUseTextOnly(isLocal: true, hasScreenshot: true, targetCount: 0, command: "Click the Create button", forceVisual: false))
    }

    func testTextOnlyFallbackDecision() {
        let miss = PlannerActionEnvelope(actions: [VoiceAction(kind: .noop, parameters: [:])], rationale: nil)
        XCTAssertTrue(LocalPlannerPolicy.textOnlyNeedsVisionFallback(miss))
        let aside = PlannerActionEnvelope(actions: [VoiceAction(kind: .noop, parameters: ["ignore": "true"])], rationale: nil)
        XCTAssertFalse(LocalPlannerPolicy.textOnlyNeedsVisionFallback(aside))
        let hit = PlannerActionEnvelope(actions: [VoiceAction(kind: .clickTarget, parameters: ["targetId": "1"])], rationale: nil)
        XCTAssertFalse(LocalPlannerPolicy.textOnlyNeedsVisionFallback(hit))
    }

    func testLocalImageScalingAndCoordinateRestore() {
        let big = LocalScreenshotScaling.plan(imageWidth: 1280, imageHeight: 800, windowWidth: 1280, windowHeight: 800)
        XCTAssertEqual(big.width, 768)
        XCTAssertEqual(big.height, 480)
        let compact = LocalScreenshotScaling.plan(imageWidth: 1280, imageHeight: 900, windowWidth: 640, windowHeight: 450)
        XCTAssertEqual(max(compact.width, compact.height), 512)
        let small = LocalScreenshotScaling.plan(imageWidth: 500, imageHeight: 300, windowWidth: 600, windowHeight: 400)
        XCTAssertFalse(small.resized)

        // A click at (384, 240) in a 768px image corresponds to (640, 400) in the original 1280px image.
        let click = VoiceAction(kind: .clickPoint, parameters: ["x": "384", "y": "240"])
        let restored = LocalScreenshotScaling.restoreCoordinates([click], scale: big.scale)[0]
        XCTAssertEqual(Double(restored.parameters["x"]!)!, 640, accuracy: 0.6)
        XCTAssertEqual(Double(restored.parameters["y"]!)!, 400, accuracy: 0.6)
        // Mapping restored pixels through the original 1280px screenshot lands on the same screen point
        // as mapping the model's resized-image pixels through a 768px screenshot.
        let original = ScreenCoordinateMapper(imageWidth: 1280, imageHeight: 800, windowOriginX: 100, windowOriginY: 50, windowWidth: 640, windowHeight: 400)
        let resized = ScreenCoordinateMapper(imageWidth: 768, imageHeight: 480, windowOriginX: 100, windowOriginY: 50, windowWidth: 640, windowHeight: 400)
        let a = original.screenPoint(fromImagePixelX: Double(restored.parameters["x"]!)!, pixelY: Double(restored.parameters["y"]!)!)!
        let b = resized.screenPoint(fromImagePixelX: 384, pixelY: 240)!
        XCTAssertEqual(a.x, b.x, accuracy: 0.5)
        XCTAssertEqual(a.y, b.y, accuracy: 0.5)
        let screenMapped = VoiceAction(kind: .clickPoint, parameters: ["x": "10", "y": "10", "screenX": "5", "screenY": "5"])
        XCTAssertEqual(LocalScreenshotScaling.restoreCoordinates([screenMapped], scale: 0.6)[0].parameters["x"], "10")
    }

    func testCompactLocalPromptIsShorterAndKeepsSemantics() {
        let full = PlannerPromptBuilder.systemPrompt()
        let local = PlannerPromptBuilder.localSystemPrompt()
        XCTAssertLessThan(local.count, full.count * 3 / 4)
        for token in ["\"done\"", "\"memory\"", "clickTarget", "clickPoint", "inspectAfter", "ignore"] {
            XCTAssertTrue(local.contains(token), token)
        }
        XCTAssertFalse(local.contains("rationale"))
    }

    func testOllamaBodyKeepsModelWarmAndThinkingOff() throws {
        let body = PlannerMultimodalPayload.ollamaChatBody(model: "gemma4:26b", system: "s", user: "u", screenshot: nil)
        XCTAssertEqual(body["keep_alive"] as? String, "30m")
        XCTAssertEqual(body["think"] as? Bool, false)
        XCTAssertEqual(body["format"] as? String, "json")
    }

    func testParserHandlesTrailingPunctuationAndMultipleObjects() throws {
        let parser = PlannerJSONParser()
        let a = try parser.parse("{\"actions\":[{\"kind\":\"pressReturn\",\"parameters\":{}}],\"done\":true}.")
        XCTAssertEqual(a.actions.first?.kind, .pressReturn)
        let b = try parser.parse("{\"actions\":[{\"kind\":\"noop\",\"parameters\":{\"ignore\":\"true\"}}]}\n{\"actions\":[{\"kind\":\"clickTarget\",\"parameters\":{\"targetId\":\"1\",\"label\":\"Create\"}}],\"done\":true}")
        XCTAssertEqual(b.actions.first?.kind, .clickTarget)
        XCTAssertEqual(b.actions.first?.parameters["targetId"], "1")
        let c = try parser.parse("Sure! {\"actions\":[{\"kind\":\"closeTab\",\"parameters\":{\"label\":\"a } b\"}}]} Thanks.")
        XCTAssertEqual(c.actions.first?.kind, .closeTab)
    }
}

extension LocalSpeedupTests {
    private var createTarget: FusedTarget {
        let r = FusedRect(x: 600, y: 380, width: 80, height: 40)
        return FusedTarget(id: 7, label: "Create", role: "button", source: .ax,
                           screenRect: r, imageRect: r, isPopup: true, isCloseButton: false, axIndex: 0)
    }

    func testEmptyFusedViewDoesNotTriggerTextLane() {
        XCTAssertEqual(LocalPlannerPolicy.targetCount(in: UnifiedScreenFusion.renderTable([])), 0)
    }

    func testVisionTableMatchesResizedPixels() {
        let targets = [createTarget]
        XCTAssertTrue(UnifiedScreenFusion.renderTable(targets).contains("@(640,400)"))
        XCTAssertTrue(UnifiedScreenFusion.renderTable(targets, imageScale: 0.6).contains("@(384,240)"))
        XCTAssertTrue(UnifiedScreenFusion.renderTable(targets, imageScale: 0.4).contains("@(256,160)"))
    }

    func testTextOnlyInvalidTargetRetriesBeforeBurst() {
        let valid = VoiceAction(kind: .clickTarget, parameters: ["targetId":"7"])
        var plan = PlannerActionEnvelope(actions: [valid], rationale: nil)
        XCTAssertFalse(LocalPlannerPolicy.textOnlyNeedsVisionFallback(plan, targets: [createTarget]))
        for bad in ["Create", "99", ""] {
            plan.actions = [valid, VoiceAction(kind: .clickTarget, parameters: ["targetId":bad])]
            XCTAssertTrue(LocalPlannerPolicy.textOnlyNeedsVisionFallback(plan, targets: [createTarget]))
        }
        plan.actions = [VoiceAction(kind: .clickPoint, parameters: ["x":"99","y":"34"])]
        XCTAssertTrue(LocalPlannerPolicy.textOnlyNeedsVisionFallback(plan, targets: [createTarget]))
    }

    func testRiskOnEitherTargetLabelRequiresConfirmation() {
        let policy = SafetyPolicy.default
        let benign = VoiceAction(kind: .clickTarget, parameters: ["label":"Next"])
        XCTAssertFalse(policy.requiresConfirmation(for: policy.resolvedTarget(benign, label:"Continue")))
        for risk in ["Send", "Delete", "Pay now"] {
            let risky = VoiceAction(kind: .clickTarget, parameters: ["label":risk])
            XCTAssertTrue(policy.requiresConfirmation(for: policy.resolvedTarget(benign, label:risk)))
            XCTAssertTrue(policy.requiresConfirmation(for: policy.resolvedTarget(risky, label:"Continue")))
        }
    }

    func testUnfinishedWorkExcludesAnswersAndCompletedActions() {
        for kind in [VoiceAction.Kind.noop, .stop, .cancel] {
            let plan = PlannerActionEnvelope(actions: [VoiceAction(kind: kind, parameters: [:])], rationale: nil, done: false)
            XCTAssertFalse(plan.shouldContinueLoop)
        }
        var plan = PlannerActionEnvelope(actions: [VoiceAction(kind: .newTab, parameters: [:])], rationale: nil, done: true)
        XCTAssertFalse(plan.shouldContinueLoop)
        plan.done = false
        XCTAssertTrue(plan.shouldContinueLoop)
    }
}
