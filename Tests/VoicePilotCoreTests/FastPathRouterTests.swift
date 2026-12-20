import XCTest
@testable import VoicePilotCore

final class FastPathRouterTests: XCTestCase {
    func testScrollCommands() {
        let router = FastPathRouter()
        XCTAssertEqual(router.match(transcript: "scroll down")?.action.kind, .scrollDown)
        XCTAssertEqual(router.match(transcript: "page up")?.action.kind, .scrollUp)
    }

    func testAppAlias() {
        let router = FastPathRouter()
        let m = router.match(transcript: "switch to chrome")!
        XCTAssertEqual(m.action.kind, .switchApp)
        XCTAssertEqual(m.action.parameters["app"], "Google Chrome")
    }

    func testClickLabel() {
        let router = FastPathRouter()
        let m = router.match(transcript: "click submit")!
        XCTAssertEqual(m.action.kind, .clickElement)
        XCTAssertEqual(m.action.parameters["label"], "submit")
    }

    func testIncrementalConsumes() {
        let router = FastPathRouter()
        var consumed = ""
        let m1 = router.matchIncremental(partialTranscript: "scroll down please", alreadyConsumed: &consumed)
        XCTAssertEqual(m1?.action.kind, .scrollDown)
        XCTAssertFalse(consumed.isEmpty)
    }

    func testCompoundCommandEscalatesToPlanner() {
        let router = FastPathRouter()
        XCTAssertNil(router.match(transcript: "click the Compose button and draft an email to Bob"))
    }

    func testSimpleClickStillFastPath() {
        let router = FastPathRouter()
        XCTAssertEqual(router.match(transcript: "click Compose")?.action.parameters["label"], "compose")
    }

    func testOpenSafariStillFastPath() {
        let router = FastPathRouter()
        XCTAssertEqual(router.match(transcript: "open Safari")?.action.kind, .openApp)
    }
}