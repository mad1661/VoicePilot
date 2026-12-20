import XCTest
@testable import VoicePilotCore

final class GoToNavigationTests: XCTestCase {
    let router = FastPathRouter()

    func testGoToKnownSiteOpensURL() {
        for (phrase, url) in [("go to google", "https://www.google.com"),
                              ("Go to YouTube.", "https://www.youtube.com"),
                              ("navigate to google", "https://www.google.com"),
                              ("goto gmail", "https://mail.google.com"),
                              ("open google", "https://www.google.com")] {
            let m = router.match(transcript: phrase)
            XCTAssertEqual(m?.action.kind, .openURL, phrase)
            XCTAssertEqual(m?.action.parameters["url"], url, phrase)
        }
    }

    func testSpokenDomains() {
        XCTAssertEqual(router.match(transcript: "go to nhra dot com")?.action.parameters["url"], "https://nhra.com")
        XCTAssertEqual(router.match(transcript: "go to nhra.com")?.action.parameters["url"], "https://nhra.com")
        XCTAssertEqual(router.match(transcript: "open apple.com")?.action.parameters["url"], "https://apple.com")
        XCTAssertEqual(router.match(transcript: "visit www dot espn dot com")?.action.parameters["url"], "https://espn.com")
    }

    func testGoToAppStillSwitchesApp() {
        let m = router.match(transcript: "go to finder")
        XCTAssertEqual(m?.action.kind, .switchApp)
        XCTAssertEqual(m?.action.parameters["app"], "Finder")
        XCTAssertNil(m?.action.parameters["urlFallback"])
        XCTAssertEqual(router.match(transcript: "switch to chrome")?.action.parameters["app"], "Google Chrome")
    }

    func testUnknownGoToCarriesURLFallback() {
        let m = router.match(transcript: "go to notion")
        XCTAssertEqual(m?.action.kind, .switchApp)
        XCTAssertEqual(m?.action.parameters["urlFallback"], "https://www.notion.com")
        // "open" has no URL fallback: unknown apps go to the planner.
        XCTAssertNil(router.match(transcript: "open notion")?.action.parameters["urlFallback"])
    }

    func testGoBackUnchanged() {
        XCTAssertEqual(router.match(transcript: "go back")?.action.kind, .back)
    }

    func testIncrementalWaitsForFinalOnURLsAndText() {
        var consumed = ""
        XCTAssertNil(router.matchIncremental(partialTranscript: "go to you", alreadyConsumed: &consumed))
        consumed = ""
        XCTAssertNil(router.matchIncremental(partialTranscript: "type hel", alreadyConsumed: &consumed))
        consumed = ""
        XCTAssertEqual(router.matchIncremental(partialTranscript: "open safari", alreadyConsumed: &consumed)?.action.kind, .openApp)
    }

    func testURLTargetRejectsNonSites() {
        XCTAssertNil(FastPathRouter.urlTarget(from: "google chrome"))
        XCTAssertNil(FastPathRouter.urlTarget(from: "the settings page"))
    }
}

final class RunningTranscriptTests: XCTestCase {
    func testTailAfterHandledCommand() {
        let tail = FastPathRouter.unconsumedTail(partial: "Open Safari go to Google.com", consumed: "open safari")
        XCTAssertEqual(tail, "go to google com")
        let m = FastPathRouter().match(transcript: tail)
        XCTAssertEqual(m?.action.kind, .openURL)
        XCTAssertEqual(m?.action.parameters["url"], "https://google.com")
    }

    func testTailWhenRecognizerRewritesEarlierWords() {
        XCTAssertEqual(FastPathRouter.unconsumedTail(partial: "Open Safari. Go to YouTube", consumed: "open safar"),
                       "go to youtube")
    }

    func testSequenceOpenSafariThenGoTo() {
        let router = FastPathRouter()
        var consumed = ""
        XCTAssertEqual(router.matchIncremental(partialTranscript: "open safari", alreadyConsumed: &consumed)?.action.kind, .openApp)
        // URL commands wait for the pause instead of firing mid-sentence.
        XCTAssertNil(router.matchIncremental(partialTranscript: "open safari go to google", alreadyConsumed: &consumed))
        XCTAssertEqual(FastPathRouter.unconsumedTail(partial: "open safari go to google com", consumed: consumed), "go to google com")
    }
}

final class NaturalCommandTests: XCTestCase {
    let router = FastPathRouter()

    func testTypeKeepsOriginalTextAndBeatsTrailingCommandWords() {
        let m = router.match(transcript: "Type Hello World")
        XCTAssertEqual(m?.action.kind, .typeText)
        XCTAssertEqual(m?.action.parameters["text"], "Hello World")
        XCTAssertEqual(router.match(transcript: "type I'll be back")?.action.kind, .typeText)
        XCTAssertEqual(router.match(transcript: "type copy that")?.action.parameters["text"], "copy that")
        XCTAssertEqual(router.match(transcript: "please type hello")?.action.parameters["text"], "hello")
        XCTAssertEqual(router.match(transcript: "write thanks")?.action.kind, .typeText)
    }

    func testTabsAndKeys() {
        XCTAssertEqual(router.match(transcript: "new tab")?.action.kind, .newTab)
        XCTAssertEqual(router.match(transcript: "open a new tab")?.action.kind, .newTab)
        XCTAssertEqual(router.match(transcript: "next tab")?.action.kind, .nextTab)
        XCTAssertEqual(router.match(transcript: "press enter")?.action.kind, .pressReturn)
        XCTAssertEqual(router.match(transcript: "press submit")?.action.kind, .clickElement)
        XCTAssertEqual(router.match(transcript: "please scroll down")?.action.kind, .scrollDown)
    }

    func testSearch() {
        let m = router.match(transcript: "search for drag racing results")
        XCTAssertEqual(m?.action.kind, .openURL)
        XCTAssertEqual(m?.action.parameters["url"], "https://www.google.com/search?q=drag%20racing%20results")
        XCTAssertEqual(router.match(transcript: "google weather in hartford")?.action.kind, .openURL)
    }

    func testRawTailKeepsCase() {
        XCTAssertEqual(FastPathRouter.unconsumedRawTail(partial: "Open Safari Type Hello Mark", consumed: "open safari"),
                       "Type Hello Mark")
        XCTAssertEqual(FastPathRouter.unconsumedRawTail(partial: "go to google.com Type Hi", consumed: "go to google com"),
                       "Type Hi")
    }

    func testPlannerPromptCarriesHistory() {
        let req = PlannerRequest(spokenCommand: "search for cats there", frontmostApp: "Safari", compactAXJSON: "{}",
                                 recentHistory: "said \"open safari\" -> openApp app=Safari -> ok")
        let split = PlannerAnthropicMessages.splitForCaching(systemPrompt: "sys", request: req)
        XCTAssertTrue(split.mutableTail.contains("open safari"))
        XCTAssertFalse(split.immutablePrefix.contains("open safari"), "history must stay out of the cached prefix")
    }
}
