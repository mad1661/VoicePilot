import XCTest
@testable import VoicePilotCore
@testable import VoicePilotMac

final class ScrollRepeatTests: XCTestCase {
    func testMoreRepeatsLastScrollDirection() {
        for phrase in ["more", "More.", "scroll more", "a little more", "keep scrolling", "further"] {
            XCTAssertEqual(ScrollRepeat.repeatScroll(for: phrase, lastScroll: .scrollDown), .scrollDown, phrase)
            XCTAssertEqual(ScrollRepeat.repeatScroll(for: phrase, lastScroll: .scrollUp), .scrollUp, phrase)
        }
        // No recent scroll: "more" is not turned into a scroll.
        XCTAssertNil(ScrollRepeat.repeatScroll(for: "more", lastScroll: nil))
        XCTAssertNil(ScrollRepeat.repeatScroll(for: "more", lastScroll: .clickPoint))
        XCTAssertNil(ScrollRepeat.repeatScroll(for: "Stilgar", lastScroll: .scrollDown))
    }

    func testSingleStepScrollAndNavigationDoNotLoop() {
        for phrase in ["more", "scroll down", "Scroll up", "page down", "page up", "go back", "go forward"] {
            XCTAssertTrue(ScrollRepeat.isSingleStepRequest(phrase), phrase)
        }
        XCTAssertFalse(ScrollRepeat.isSingleStepRequest("scroll down until you see Stilgar"))
        XCTAssertFalse(ScrollRepeat.isSingleStepRequest("find the NHRA video"))
    }

    @MainActor func testNewCommandInvalidatesRunningLoopGeneration() {
        let c = VoicePilotCoordinator(startDesktopServices: false)
        let loopGeneration = c.workGenerationForTesting
        // A new actionable command (fast path, OCR phonetic click, or new planner request) cancels work.
        c.cancelWorkForTesting()
        XCTAssertNotEqual(c.workGenerationForTesting, loopGeneration, "stale loop responses must see a new generation")
        XCTAssertNil(c.recentScrollDirection())
    }
}
