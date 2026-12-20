import XCTest
@testable import VoicePilotCore

final class UnifiedScreenFusionTests: XCTestCase {
    func testFuseMergesOverlappingAXAndOCRAndPreservesStandaloneTargets() throws {
        let axTargets = [
            // Untitled AXCloseButton (standalone AX)
            RawAXTarget(label: "", role: "AXButton", screenRect: FusedRect(x: 660, y: 112, width: 24, height: 24), isPopup: true, isCloseButton: true, axIndex: 0),
            // Next button in AX (will merge with OCR "Next")
            RawAXTarget(label: "Next", role: "AXButton", screenRect: FusedRect(x: 560, y: 420, width: 80, height: 32), isPopup: true, isCloseButton: false, axIndex: 1),
        ]
        let ocrTargets = [
            // Overlaps AX "Next" button -> should merge to ax+ocr
            RawOCRTarget(text: "Next", screenRect: FusedRect(x: 580, y: 426, width: 40, height: 18), confidence: 0.96),
            // Custom-drawn "Learn More" not in AX -> should stay standalone ocr
            RawOCRTarget(text: "Learn More", screenRect: FusedRect(x: 440, y: 426, width: 90, height: 18), confidence: 0.92),
        ]

        let fused = UnifiedScreenFusion.fuse(
            axTargets: axTargets,
            ocrTargets: ocrTargets,
            windowOriginX: 100, windowOriginY: 100,
            windowWidth: 600, windowHeight: 400,
            imageWidth: 1200, imageHeight: 800
        )

        XCTAssertEqual(fused.count, 3)
        // Reading order: top-right close button (#1), then Learn More (#2), then Next (#3)
        let close = try XCTUnwrap(fused.first(where: { $0.isCloseButton }))
        XCTAssertEqual(close.source, .ax)
        XCTAssertEqual(close.role, "closeButton")
        XCTAssertEqual(close.axIndex, 0)

        let next = try XCTUnwrap(fused.first(where: { $0.label == "Next" }))
        XCTAssertEqual(next.source, .axAndOCR)
        XCTAssertEqual(next.axIndex, 1)
        // 2x Retina mapping: (560-100)*2 = 920
        XCTAssertEqual(next.imageRect.x, 920, accuracy: 0.1)
        XCTAssertEqual(next.imageRect.y, 640, accuracy: 0.1)

        let learnMore = try XCTUnwrap(fused.first(where: { $0.label == "Learn More" }))
        XCTAssertEqual(learnMore.source, .ocr)
        XCTAssertNil(learnMore.axIndex)

        let table = UnifiedScreenFusion.renderTable(fused)
        XCTAssertTrue(table.contains("[ax+ocr]"))
        XCTAssertTrue(table.contains("[ocr]"))
        XCTAssertTrue(table.contains("closeButton"))
    }

    func testPlannerParsesClickTargetAndIncludesFusedTableInPrompt() throws {
        let json = """
        {"actions":[{"kind":"clickTarget","parameters":{"targetId":"2","label":"Next"}}],"rationale":"Click fused target #2"}
        """
        let envelope = try PlannerJSONParser().parse(json)
        XCTAssertEqual(envelope.actions.count, 1)
        XCTAssertEqual(envelope.actions[0].kind, .clickTarget)
        XCTAssertEqual(envelope.actions[0].parameters["targetId"], "2")

        let shot = PlannerScreenshot(
            jpegBase64: "AAAA",
            imageWidth: 1200, imageHeight: 800,
            windowOriginX: 100, windowOriginY: 100,
            windowWidth: 600, windowHeight: 400,
            backingScale: 2.0
        )
        let req = PlannerRequest(
            spokenCommand: "click next",
            frontmostApp: "Adobe Photoshop 2027",
            compactAXJSON: "{}",
            screenshot: shot,
            fusedTargetsTable: "#1 [ax] closeButton \"\" @(1144,48)\n#2 [ax+ocr] button \"Next\" @(1000,672)"
        )
        XCTAssertNotNil(req.screenshot)
        let prompt = PlannerPromptBuilder.userPrompt(request: req)
        XCTAssertTrue(prompt.contains("Unified Fused Screen Targets"))
        XCTAssertTrue(prompt.contains("#2 [ax+ocr] button \"Next\""))
        XCTAssertTrue(prompt.contains("1200x800 px"))
    }
}
