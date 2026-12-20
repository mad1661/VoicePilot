import XCTest
import ApplicationServices
@testable import VoicePilotMac
import VoicePilotCore

@MainActor final class PhotoshopPopupTests: XCTestCase {
    func testUnobscuredFallsBackToWindowOrderWhenAXFails() throws {
        let winRect = CGRect(x: 100, y: 80, width: 800, height: 500)
        let win = DialogVision.Window(id: 42, pid: 999, rect: winRect)
        let point = CGPoint(x: 500, y: 300)
        let req = try XCTUnwrap(ButtonRequest("click next"))

        let ownStack: [[String: Any]] = [
            [
                kCGWindowNumber as String: CGWindowID(42),
                kCGWindowOwnerPID as String: pid_t(999),
                kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(winRect),
                kCGWindowAlpha as String: 1.0
            ]
        ]

        // AX returns .notImplemented (typical Photoshop UXP/CEF custom UI) -> ownsPoint verifies topmost window -> allowed!
        let res = win.validatePoint(
            point,
            request: req,
            stackProvider: { ownStack },
            axHitProvider: { _ in (.notImplemented, nil) }
        )
        XCTAssertTrue(res.ok, "Expected window-order fallback to pass when AX returns .notImplemented: \(res.reason)")

        // Another app's window is on top at the same point -> MUST be rejected!
        let coveredStack: [[String: Any]] = [
            [
                kCGWindowNumber as String: CGWindowID(77),
                kCGWindowOwnerPID as String: pid_t(1234),
                kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(CGRect(x: 400, y: 200, width: 300, height: 300)),
                kCGWindowAlpha as String: 1.0
            ],
            ownStack[0]
        ]
        let covered = win.validatePoint(
            point,
            request: req,
            stackProvider: { coveredStack },
            axHitProvider: { _ in (.notImplemented, nil) }
        )
        XCTAssertFalse(covered.ok, "Expected covered point to be rejected")
    }

    func testLocateCloseFindsCornerXAndCloseButton() throws {
        let bounds = CGRect(x: 100, y: 100, width: 600, height: 400)
        // Top-right corner X
        let lines = [
            DialogVision.Line(text: "What's New", rect: CGRect(x: 130, y: 130, width: 140, height: 24), confidence: 0.95),
            DialogVision.Line(text: "×", rect: CGRect(x: 660, y: 118, width: 18, height: 18), confidence: 0.85),
            DialogVision.Line(text: "Next", rect: CGRect(x: 580, y: 440, width: 60, height: 24), confidence: 0.95),
        ]
        let hit = try XCTUnwrap(DialogVision.locateClose(in: lines, bounds: bounds))
        XCTAssertEqual(hit.x, 669, accuracy: 0.5)
        XCTAssertEqual(hit.y, 127, accuracy: 0.5)

        // Explicit "Close" button text when no corner X is present
        let closeOnly = [
            DialogVision.Line(text: "Welcome", rect: CGRect(x: 140, y: 140, width: 120, height: 24), confidence: 0.95),
            DialogVision.Line(text: "Close", rect: CGRect(x: 560, y: 440, width: 70, height: 26), confidence: 0.92),
        ]
        let closeHit = try XCTUnwrap(DialogVision.locateClose(in: closeOnly, bounds: bounds))
        XCTAssertEqual(closeHit.x, 595, accuracy: 0.5)
        XCTAssertEqual(closeHit.y, 453, accuracy: 0.5)
    }

    func testMatchingAccessibleNameIsNotAnObstruction() throws {
        let request = try XCTUnwrap(ButtonRequest("click next"))
        XCTAssertTrue(DialogVision.Window.agrees(request, title: "Next", description: nil))
        XCTAssertTrue(DialogVision.Window.agrees(request, title: nil, description: "NEXT"))
        XCTAssertFalse(DialogVision.Window.agrees(request, title: "Done", description: nil))
        XCTAssertFalse(DialogVision.Window.agrees(request, title: "Next", description: "Delete"))
    }

    func testRefreshNeverClicksOldControl() async {
        var presses = 0
        let old = ButtonControl.Target(title: "Next", point: .zero, source: "fixture", valid: { false }, press: { XCTFail(); return false })
        let fresh = ButtonControl.Target(title: "Next", point: .zero, source: "fixture", valid: { true }, press: { presses += 1; return true })
        let result = await ButtonControl.refreshed(old, permitted: { true }, lookup: { .found(fresh) })
        guard case .found(let target) = result else { return XCTFail() }
        XCTAssertEqual(presses, 0)
        XCTAssertTrue(target.valid() && target.press())
        XCTAssertEqual(presses, 1)
    }
}
