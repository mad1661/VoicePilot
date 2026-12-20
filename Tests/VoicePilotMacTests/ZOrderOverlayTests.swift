
import XCTest
import ApplicationServices
@testable import VoicePilotMac
import VoicePilotCore

@MainActor final class ZOrderOverlayTests: XCTestCase {
    private func row(_ id: Int, _ pid: pid_t, _ owner: String, _ layer: Int, _ rect: CGRect) -> [String: Any] {
        [kCGWindowNumber as String: CGWindowID(id),
         kCGWindowOwnerPID as String: pid,
         kCGWindowOwnerName as String: owner,
         kCGWindowLayer as String: layer,
         kCGWindowBounds as String: CGRectCreateDictionaryRepresentation(rect),
         kCGWindowAlpha as String: 1.0]
    }

    // Reproduces 5:01-5:03 PM ET: full-screen screencaptureui "Screenshot" (layer 24) and Dock (layer 20)
    // windows sit above every app window, so every clickPoint/clickTarget was refused.
    func testSystemFullScreenSurfacesDoNotBlockClicks() {
        let frame = CGRect(x: 0, y: 33, width: 1728, height: 997)
        let win = DialogVision.Window(id: 1174, pid: 8115, rect: frame)
        let full = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        let stack = [
            row(50600, getpid(), "VoicePilot", 3, CGRect(x: 594, y: 47, width: 540, height: 40)),
            row(49957, 65030, "Screenshot", 24, full),
            row(16, 730, "Dock", 20, full),
            row(1174, 8115, "Grok Bot", 0, frame),
        ]
        XCTAssertTrue(win.ownsPoint(CGPoint(x: 166, y: 827), stack: stack))
        XCTAssertTrue(win.ownsPoint(CGPoint(x: 700, y: 60), stack: stack), "VoicePilot bar must not block clicks beneath it")
    }

    func testSameAppChildWindowOnTopStillOwned() {
        let win = DialogVision.Window(id: 10, pid: 500, rect: CGRect(x: 0, y: 33, width: 1200, height: 900))
        let stack = [
            row(11, 500, "Adobe Photoshop 2027", 0, CGRect(x: 300, y: 200, width: 400, height: 300)),
            row(10, 500, "Adobe Photoshop 2027", 0, CGRect(x: 0, y: 33, width: 1200, height: 900)),
        ]
        XCTAssertTrue(win.ownsPoint(CGPoint(x: 400, y: 300), stack: stack))
    }

    func testOtherAppWindowOnTopStillBlocks() {
        let win = DialogVision.Window(id: 10, pid: 500, rect: CGRect(x: 0, y: 33, width: 1200, height: 900))
        let stack = [
            row(16, 730, "Dock", 20, CGRect(x: 0, y: 0, width: 1728, height: 1117)),
            row(20, 900, "Safari", 0, CGRect(x: 100, y: 100, width: 800, height: 600)),
            row(10, 500, "Notes", 0, CGRect(x: 0, y: 33, width: 1200, height: 900)),
        ]
        XCTAssertFalse(win.ownsPoint(CGPoint(x: 400, y: 300), stack: stack))
        XCTAssertTrue(win.ownsPoint(CGPoint(x: 1000, y: 800), stack: stack))
    }
}

extension ZOrderOverlayTests {
    func testOrdinaryButtonsAndMismatchedOverlays() {
        typealias W = DialogVision.Window
        XCTAssertTrue(W.matchesVisibleLabel("Create", title: "Create…", description: nil))
        XCTAssertTrue(W.matchesVisibleLabel("Next / Step 2", title: nil, description: "Next"))
        XCTAssertFalse(W.matchesVisibleLabel("Next", title: "Send", description: "Next"))
        XCTAssertFalse(W.matchesVisibleLabel("Create", title: "Delete", description: nil))
        XCTAssertFalse(W.matchesVisibleLabel("Create", title: nil, description: nil))
    }

    func testWindowKeyRejectsReplacementAndMovement() {
        typealias W = DialogVision.Window
        let r = CGRect(x: 0, y: 30, width: 900, height: 600)
        let key = W(id: 7, pid: 20, rect: r).captureKey
        XCTAssertNotEqual(key, W(id: 8, pid: 20, rect: r).captureKey)
        XCTAssertNotEqual(key, W(id: 7, pid: 21, rect: r).captureKey)
        XCTAssertNotEqual(key, W(id: 7, pid: 20, rect: r.offsetBy(dx: 15, dy: 0)).captureKey)
    }
}
