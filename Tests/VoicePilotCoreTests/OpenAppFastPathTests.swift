import XCTest
@testable import VoicePilotCore

final class OpenAppFastPathTests: XCTestCase {
    func testOpenSafariRoutesToFastPathOpenApp() {
        let router = FastPathRouter()
        for phrase in ["open safari", "Open Safari", "open Safari.", "launch safari", "Open up Safari.",
                       "Can you open up Safari please?", "bring up Safari", "pull up Safari"] {
            let match = router.match(transcript: phrase)
            XCTAssertNotNil(match, "no fast-path match for \(phrase)")
            XCTAssertEqual(match?.action.kind, .openApp, phrase)
            XCTAssertEqual(match?.action.parameters["app"], "Safari", phrase)
        }
    }

    func testOpenUpWaitsForAppAndPreservesCompoundRequests() {
        let router = FastPathRouter()
        var consumed = ""
        XCTAssertNil(router.matchIncremental(partialTranscript: "open up", alreadyConsumed: &consumed))
        XCTAssertEqual(router.matchIncremental(partialTranscript: "open up Safari", alreadyConsumed: &consumed)?.action.parameters["app"], "Safari")
        XCTAssertNil(router.match(transcript: "open up Safari and search for cats"))
        XCTAssertEqual(router.match(transcript: "type open up Safari")?.action.parameters["text"], "open up Safari")
    }
}
