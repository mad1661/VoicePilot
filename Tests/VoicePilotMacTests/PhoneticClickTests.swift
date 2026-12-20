import XCTest
@testable import VoicePilotCore
@testable import VoicePilotMac

final class PhoneticClickTests: XCTestCase {
    func testSoundAlikeWordsMatch() {
        for (a, b) in [("cletus", "cleetus"), ("grock", "grok"), ("filly", "philly"), ("sponser", "sponsor"), ("true", "tru")] {
            XCTAssertGreaterThanOrEqual(PhoneticMatcher.wordScore(a, b), 0.9, "\(a)/\(b)")
        }
        XCTAssertGreaterThanOrEqual(PhoneticMatcher.score(target: "cletus", candidate: "Cleetus McFarland"), 0.9)
        XCTAssertGreaterThanOrEqual(PhoneticMatcher.score(target: "sponser", candidate: "Sponsor segment"), 0.9)
    }

    func testMisheardYouTubeTitlePhrases() {
        let c = ["Home", "Shorts", "Tru Illusion Band is live! Read description :)", "Subscriptions"]
        for t in ["true illusion", "trail illusion", "tru illusion", "are you illusion"] {
            let hit = PhoneticMatcher.bestMatch(target: t, candidates: c)
            XCTAssertEqual(hit.map { c[$0.index] }, c[2], t)
        }
    }

    func testSpacedAcronymAndThumbnailPhrase() {
        XCTAssertGreaterThanOrEqual(PhoneticMatcher.score(target: "N H R A finals", candidate: "NHRA Finals Tonight"), 0.9)
        XCTAssertGreaterThanOrEqual(PhoneticMatcher.score(target: "1000 hp drag car", candidate: "I BUILT A 1000HP DRAG CAR"), 0.9)
    }

    func testTinyWordsAndUnrelatedLabelsDoNotMatch() {
        XCTAssertEqual(PhoneticMatcher.wordScore("on", "in"), 0)
        XCTAssertEqual(PhoneticMatcher.wordScore("go", "no"), 0)
        XCTAssertNil(PhoneticMatcher.bestMatch(target: "cooking pasta", candidates: ["Home", "Shorts", "Subscriptions", "Tru Illusion Band"]))
        XCTAssertNil(PhoneticMatcher.bestMatch(target: "weather tomorrow", candidates: ["Cleetus McFarland", "NHRA Finals Tonight"]))
    }

    func testSpokenTargetExtraction() {
        XCTAssertEqual(PhoneticMatcher.spokenTarget("Click on true illusion"), "true illusion")
        XCTAssertEqual(PhoneticMatcher.spokenTarget("Open true illusion"), "true illusion")
        XCTAssertEqual(PhoneticMatcher.spokenTarget("play cleetus video"), "cleetus")
        XCTAssertNil(PhoneticMatcher.spokenTarget("scroll down"))
    }

    func testStackedThumbnailLinesClusterAndCenter() {
        typealias B = OCRThumbnailCluster.Box
        let boxes = [
            B(text: "I BUILT A", x: 0.10, y: 0.20, w: 0.18, h: 0.05),
            B(text: "1000HP", x: 0.11, y: 0.26, w: 0.14, h: 0.06),
            B(text: "DRAG CAR", x: 0.10, y: 0.33, w: 0.17, h: 0.05),
            B(text: "Other video", x: 0.60, y: 0.20, w: 0.18, h: 0.04),
            B(text: "Far below", x: 0.10, y: 0.70, w: 0.18, h: 0.04),
        ]
        let groups = OCRThumbnailCluster.clusters(boxes)
        XCTAssertEqual(groups, [[0, 1, 2]])
        let u = OCRThumbnailCluster.union(boxes, groups[0])
        XCTAssertEqual(u.text, "I BUILT A 1000HP DRAG CAR")
        XCTAssertEqual(u.midX, 0.19, accuracy: 0.001)
        XCTAssertEqual(u.midY, 0.29, accuracy: 0.001)
        // Window at screen (100, 50), 1000x800: center maps to screen coords.
        let sx = 100 + u.midX * 1000, sy = 50 + u.midY * 800
        XCTAssertEqual(sx, 290, accuracy: 1)
        XCTAssertEqual(sy, 282, accuracy: 1)
        XCTAssertGreaterThanOrEqual(PhoneticMatcher.score(target: "1000 hp drag car", candidate: u.text), 0.9)
    }

    @MainActor func testClickCommandsKeepScreenshotForLocalPlanner() {
        XCTAssertNotNil(PhoneticMatcher.spokenTarget("Click on I get it now"))
        XCTAssertEqual(VoicePilotCoordinator.bareScreenTarget("Are you illusion", router: FastPathRouter()), "Are you illusion")
        XCTAssertNil(VoicePilotCoordinator.bareScreenTarget("What time is it", router: FastPathRouter()))
    }
}
