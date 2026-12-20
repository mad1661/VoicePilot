import XCTest
@testable import VoicePilotCore

final class ConversationTests: XCTestCase {
    private let router = FastPathRouter()

    func testContextGoesToPlanner() {
        for speech in ["I was going to go back tomorrow", "don't go back", "copy this to the other window",
                       "go back to that article", "click that one", "go to the first result",
                       "search for that again", "write a short note saying hi", "type hi and hit return",
                       "open TextEdit and write a note saying hi", "actually put it on the right"] {
            XCTAssertNil(router.match(transcript: speech), speech)
            var consumed = ""
            XCTAssertNil(router.matchIncremental(partialTranscript: speech, alreadyConsumed: &consumed), speech)
            XCTAssertTrue(consumed.isEmpty)
        }
    }

    func testLiteralSpeech() {
        XCTAssertEqual(router.match(transcript: "Could you please type Hello, Mark!")?.action.parameters["text"], "Hello, Mark!")
        XCTAssertEqual(router.match(transcript: "Dictate click this and press enter")?.action.parameters["text"], "click this and press enter")
        XCTAssertEqual(router.match(transcript: "Would you go back please")?.action.kind, .back)
    }

    func testShortPause() {
        XCTAssertLessThan(router.pauseMilliseconds(for: "new tab"), router.pauseMilliseconds(for: "type hello"))
        XCTAssertGreaterThan(router.pauseMilliseconds(for: "open TextEdit and"), router.pauseMilliseconds(for: "open TextEdit"))
    }

    func testRelevanceDuringWork() {
        let task = "search for cats"
        XCTAssertEqual(SpeechRelevance.classify("actually make that dogs", activeIntent: task), .correction)
        XCTAssertEqual(SpeechRelevance.classify("use Safari instead", activeIntent: task), .correction)
        XCTAssertEqual(SpeechRelevance.classify("thanks", activeIntent: task), .aside)
        XCTAssertEqual(SpeechRelevance.classify("I'll stop by tonight", activeIntent: task), .evaluate)
        XCTAssertEqual(SpeechRelevance.classify("stop", activeIntent: task), .stop)
        XCTAssertEqual(SpeechRelevance.classify("type stop", activeIntent: task), .evaluate)
    }

    func testStopExtensionsDoNotBecomeFollowUpCommands() {
        for (partial, final) in [("Stop", "Stop that."), ("Cancel", "Cancel that please"),
                                 ("Stop", "Stop typing"), ("Please stop", "Please stop doing that"),
                                 ("Scroll down", "Scroll down, please.")] {
            XCTAssertEqual(FastPathRouter.unconsumedRawTail(partial: final, consumed: partial), "", final)
            XCTAssertEqual(FastPathRouter.unconsumedTail(partial: final, consumed: partial), "", final)
        }
        XCTAssertEqual(FastPathRouter.unconsumedRawTail(partial: "Stop. Type Hello, Mark!", consumed: "stop"),
                       "Type Hello, Mark!")
        XCTAssertEqual(FastPathRouter.unconsumedRawTail(partial: "Scroll down please go back", consumed: "scroll down"),
                       "please go back")
    }

    func testSpokenStopAndCorrectionVariants() {
        let task = "open Safari"
        for speech in ["Could you please stop?", "Stop typing", "Please cancel that", "Stop doing that please"] {
            XCTAssertEqual(SpeechRelevance.classify(speech, activeIntent: task), .stop, speech)
        }
        for speech in ["Don’t open Safari", "Wait, don’t click there", "No, do not type that"] {
            XCTAssertEqual(SpeechRelevance.classify(speech, activeIntent: task), .correction, speech)
        }
        for speech in ["Dictate stop typing", "Please type stop", "I’ll stop by", "Stop by tomorrow"] {
            XCTAssertEqual(SpeechRelevance.classify(speech, activeIntent: task), .evaluate, speech)
        }
        XCTAssertEqual(router.match(transcript: "Type Don’t stop.")?.action.parameters["text"], "Don’t stop.")
    }

    func testIgnoreIsExplicit() throws {
        let result = try PlannerJSONParser().parse(#"{"actions":[{"kind":"noop","parameters":{"ignore":"true"}}]}"#)
        XCTAssertTrue(result.isAside)
        let answer = try PlannerJSONParser().parse(#"{"actions":[{"kind":"noop","parameters":{"message":"7"}}]}"#)
        XCTAssertFalse(answer.isAside)
    }

    func testUnknownStepCannotLeaveOrphanedKeystrokes() {
        XCTAssertThrowsError(try PlannerJSONParser().parse(#"{"actions":[{"kind":"unknown"},{"kind":"pressReturn"}]}"#))
    }

    func testNestedTargetsAndAmbiguity() {
        let compactor = AXTreeCompactor()
        let button = AXCompactNode(index: 0, role: "button", title: "Save")
        let toolbar = AXCompactNode(index: 0, role: "toolbar", children: [button, button, .init(index: 0, role: "textarea")])
        let tree = compactor.compact(tree: .init(appName: "Test", roots: [toolbar]))
        XCTAssertEqual(tree.roots.count, 4)
        XCTAssertNil(compactor.findBestIndex(forLabel: "save", in: tree))
        XCTAssertNil(compactor.findBestIndex(forLabel: "sa", in: tree))
    }

    func testCacheBoundary() {
        func split(_ text: String) -> PlannerAnthropicMessages.Split {
            PlannerAnthropicMessages.splitForCaching(systemPrompt: "system", request:
                .init(spokenCommand: "next", frontmostApp: "Calculator", compactAXJSON: "{}",
                      screenDSL: "UNTRUSTED_ON_SCREEN_DATA\nKEYFRAME seq=1\nbutton\n" + text + "\nEND_UNTRUSTED_ON_SCREEN_DATA"))
        }
        let first = split("--- REP ---\nSNAP snap_1")
        let second = split("DELTA seq=2 base=1\n~changed 7\n--- REP ---\nSNAP snap_2")
        XCTAssertEqual(first.immutablePrefix, second.immutablePrefix)
        XCTAssertTrue(second.mutableTail.contains("~changed 7"))
        XCTAssertTrue(second.mutableTail.contains("snap_2"))
        XCTAssertFalse(first.immutablePrefix.contains("snap_1"))
    }
}
