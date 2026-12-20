import XCTest
@testable import VoicePilotCore

final class NextGenArchitectureTests: XCTestCase {
    func testSpeechIntentGateDropsNoiseAndAllowsCommands() {
        XCTAssertFalse(SpeechIntentGate.evaluate("um").isAllowed)
        XCTAssertFalse(SpeechIntentGate.evaluate("uh huh").isAllowed)
        XCTAssertFalse(SpeechIntentGate.evaluate("don't forget to subscribe to my channel and hit the bell button").isAllowed)
        XCTAssertFalse(SpeechIntentGate.evaluate("quarterback threw a touchdown on first down").isAllowed)
        XCTAssertFalse(SpeechIntentGate.evaluate("and then").isAllowed)

        XCTAssertTrue(SpeechIntentGate.evaluate("click on Podcasts").isAllowed)
        XCTAssertTrue(SpeechIntentGate.evaluate("close the tab").isAllowed)
        XCTAssertTrue(SpeechIntentGate.evaluate("hit command W").isAllowed)
        XCTAssertTrue(SpeechIntentGate.evaluate("what is on my calendar today?").isAllowed)
        XCTAssertTrue(SpeechIntentGate.evaluate("hey voicepilot check this").isAllowed)
        XCTAssertTrue(SpeechIntentGate.evaluate("left").isAllowed)
    }

    func testStreamingActionBufferIncrementalAndSSE() {
        // Anthropic SSE line extraction
        let anthropicLine = #"data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"{\"kind\":\"hotkey\",\"parameters\":{\"keyCode\":\"124\"}}\n"}}"#
        let deltaA = StreamingActionBuffer.extractSSEDelta(from: anthropicLine)
        XCTAssertNotNil(deltaA)

        // OpenAI SSE line extraction
        let openaiLine = #"data: {"choices":[{"delta":{"content":"hello"}}]}"#
        XCTAssertEqual(StreamingActionBuffer.extractSSEDelta(from: openaiLine), "hello")
        XCTAssertNil(StreamingActionBuffer.extractSSEDelta(from: "data: [DONE]"))

        // Streaming one-command-per-line (NDJSON)
        var ndjson = StreamingActionBuffer()
        XCTAssertTrue(ndjson.feed("{\"kind\":\"scroll").isEmpty)
        let first = ndjson.feed("Down\"}\n{\"kind\":\"pressReturn\"}\n")
        XCTAssertEqual(first.map(\.kind), [.scrollDown, .pressReturn])

        // Streaming {"actions":[...]} burst incrementally
        var buf = StreamingActionBuffer()
        XCTAssertTrue(buf.feed("{\"actions\":[{\"kind\":\"hotkey\",\"parameters\":{\"keyCode\":\"124\"}").isEmpty)
        let a1 = buf.feed("},{\"kind\":\"hotkey\",\"parameters\":{\"keyCode\":\"126\"}}],\"done\":false}")
        XCTAssertEqual(a1.map(\.kind), [.hotkey, .hotkey])
        XCTAssertEqual(a1.map { $0.parameters["keyCode"] }, ["124", "126"])
    }

    func testInputModesCodableAndMetadata() throws {
        for mode in InputMode.allCases {
            let data = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(InputMode.self, from: data)
            XCTAssertEqual(decoded, mode)
            XCTAssertFalse(mode.displayName.isEmpty)
            XCTAssertFalse(mode.symbolName.isEmpty)
        }
    }

    func testDoubleEscapeDetector() {
        var det = DoubleEscapeDetector(windowSeconds: 0.45)
        XCTAssertFalse(det.recordKeyDown(keyCode: 53, at: 10.0))
        XCTAssertTrue(det.recordKeyDown(keyCode: 53, at: 10.25))
        // Resets after firing
        XCTAssertFalse(det.recordKeyDown(keyCode: 53, at: 10.40))
        // Too slow (> 0.45s)
        XCTAssertFalse(det.recordKeyDown(keyCode: 53, at: 11.00))
        // Intervening non-Esc key cancels sequence
        XCTAssertFalse(det.recordKeyDown(keyCode: 53, at: 20.0))
        XCTAssertFalse(det.recordKeyDown(keyCode: 13, at: 20.1))
        XCTAssertFalse(det.recordKeyDown(keyCode: 53, at: 20.2))
    }

    func testAutonomousLoopDoneAndMultiActionBurst() throws {
        let parser = PlannerJSONParser()
        let burstJSON = #"""
        {"actions":[
          {"kind":"hotkey","parameters":{"keyCode":"124"}},
          {"kind":"hotkey","parameters":{"keyCode":"124"}},
          {"kind":"hotkey","parameters":{"keyCode":"125"}}
        ],"done":false,"inspectAfter":true}
        """#
        let burst = try parser.parse(burstJSON)
        XCTAssertEqual(burst.actions.count, 3)
        XCTAssertTrue(burst.shouldContinueLoop)

        let finished = try parser.parse(#"{"actions":[{"kind":"nativeTool","parameters":{"tool":"readClipboard"}}],"done":true}"#)
        XCTAssertEqual(finished.actions.first?.kind, .nativeTool)
        XCTAssertFalse(finished.shouldContinueLoop)
    }

    func testSafetyGateOnNativeToolsAndDestructiveShortcuts() {
        let policy = SafetyPolicy.default
        // Draft-only mail is safe (never sends)
        let draft = VoiceAction(kind: .nativeTool, parameters: ["tool": "createMailDraft", "to": "a@b.com", "subject": "Hi", "body": "Test"])
        XCTAssertFalse(policy.requiresConfirmation(for: draft))
        // Destructive or send native tools require confirmation
        let sendAction = VoiceAction(kind: .nativeTool, parameters: ["tool": "sendEmail", "to": "a@b.com"])
        XCTAssertTrue(policy.requiresConfirmation(for: sendAction))
        let deleteAction = VoiceAction(kind: .nativeTool, parameters: ["tool": "deleteFile", "path": "/tmp/foo"])
        XCTAssertTrue(policy.requiresConfirmation(for: deleteAction))
        // Destructive hotkeys require confirmation
        let quit = VoiceAction(kind: .hotkey, parameters: ["keyCode": "12", "command": "true", "label": "Cmd+Q"])
        XCTAssertTrue(policy.requiresConfirmation(for: quit))
        let forceQuit = VoiceAction(kind: .hotkey, parameters: ["keyCode": "53", "command": "true", "option": "true", "label": "Option+Cmd+Esc"])
        XCTAssertTrue(policy.requiresConfirmation(for: forceQuit))
        let closeTab = VoiceAction(kind: .hotkey, parameters: ["keyCode": "13", "command": "true", "label": "Cmd+W"])
        XCTAssertFalse(policy.requiresConfirmation(for: closeTab))
    }

    func testCrossAppWorkingMemoryParsing() throws {
        let parser = PlannerJSONParser()
        let e1 = try parser.parse(#"{"actions":[{"kind":"openApp","parameters":{"app":"Notes"}}],"memory":"Order #4821 — $142.50 due Friday","done":false,"inspectAfter":true}"#)
        XCTAssertEqual(e1.memory, "Order #4821 — $142.50 due Friday")
        XCTAssertTrue(e1.shouldContinueLoop)

        let e2 = try parser.parse(#"{"actions":[{"kind":"switchApp","parameters":{"app":"Mail"}}],"extracted":"Flight DL402 at 6:15 PM","done":false}"#)
        XCTAssertEqual(e2.memory, "Flight DL402 at 6:15 PM")
    }
}
