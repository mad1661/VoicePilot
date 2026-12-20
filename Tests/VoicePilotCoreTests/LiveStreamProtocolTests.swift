import XCTest
@testable import VoicePilotCore

final class LiveStreamProtocolTests: XCTestCase {
    func testOpenAIRealtimeEventEncodingAndDecoding() throws {
        // session.update
        let session = OpenAIRealtimeProtocol.sessionUpdate()
        XCTAssertEqual(session["type"] as? String, "session.update")
        let sessBody = try XCTUnwrap(session["session"] as? [String: Any])
        XCTAssertEqual(sessBody["input_audio_format"] as? String, "pcm16")
        let tools = try XCTUnwrap(sessBody["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains(where: { ($0["name"] as? String) == "click_target" }))
        XCTAssertTrue(tools.contains(where: { ($0["name"] as? String) == "close_popup" }))

        // input_audio_buffer.append
        let audio = OpenAIRealtimeProtocol.inputAudioAppend(pcm16Base64: "AQID")
        XCTAssertEqual(audio["type"] as? String, "input_audio_buffer.append")
        XCTAssertEqual(audio["audio"] as? String, "AQID")

        // screen frame item
        let frame = OpenAIRealtimeProtocol.screenFrameItem(
            jpegBase64: "JPEGDATA",
            fusedTargetsTable: "#1 [ax+ocr] button \"Next\" @(500,300)",
            imageWidth: 1024,
            imageHeight: 640
        )
        XCTAssertEqual(frame["type"] as? String, "conversation.item.create")
        let item = try XCTUnwrap(frame["item"] as? [String: Any])
        let content = try XCTUnwrap(item["content"] as? [[String: Any]])
        XCTAssertEqual(content.count, 2)
        XCTAssertEqual(content[0]["type"] as? String, "input_image")
        XCTAssertEqual(content[0]["image_url"] as? String, "data:image/jpeg;base64,JPEGDATA")
        XCTAssertTrue((content[1]["text"] as? String)?.contains("#1 [ax+ocr]") == true)

        // function_call_output
        let fnOut = OpenAIRealtimeProtocol.functionCallOutput(callID: "call_123", output: "Clicked Next")
        let outItem = try XCTUnwrap(fnOut["item"] as? [String: Any])
        XCTAssertEqual(outItem["type"] as? String, "function_call_output")
        XCTAssertEqual(outItem["call_id"] as? String, "call_123")
        XCTAssertEqual(outItem["output"] as? String, "Clicked Next")

        // decode incoming response.function_call_arguments.done
        let incoming = """
        {"type":"response.function_call_arguments.done","call_id":"call_99","name":"click_target","arguments":"{\\"target_id\\":\\"2\\",\\"label\\":\\"Next\\"}"}
        """
        let event = OpenAIRealtimeProtocol.decodeEvent(Data(incoming.utf8))
        guard case .functionCall(let call) = event else {
            return XCTFail("Expected functionCall, got \(event)")
        }
        XCTAssertEqual(call.id, "call_99")
        XCTAssertEqual(call.name, "click_target")
        XCTAssertEqual(call.arguments["target_id"], "2")
        XCTAssertEqual(call.arguments["label"], "Next")
    }

    func testGeminiLiveProtocolEncodingAndDecoding() throws {
        // setup
        let setup = GeminiLiveProtocol.setup(model: "gemini-2.5-flash-native-audio-preview")
        let body = try XCTUnwrap(setup["setup"] as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "models/gemini-2.5-flash-native-audio-preview")
        let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
        let decls = try XCTUnwrap(tools.first?["functionDeclarations"] as? [[String: Any]])
        XCTAssertTrue(decls.contains(where: { ($0["name"] as? String) == "click_point" }))

        // realtimeInput audio & image
        let audio = GeminiLiveProtocol.audioChunk(pcm16Base64: "PCM16", sampleRate: 16000)
        let rt = try XCTUnwrap(audio["realtimeInput"] as? [String: Any])
        let chunks = try XCTUnwrap(rt["mediaChunks"] as? [[String: Any]])
        XCTAssertEqual(chunks.first?["mimeType"] as? String, "audio/pcm;rate=16000")
        XCTAssertEqual(chunks.first?["data"] as? String, "PCM16")

        let img = GeminiLiveProtocol.imageChunk(jpegBase64: "IMG")
        let imgChunks = try XCTUnwrap((img["realtimeInput"] as? [String: Any])?["mediaChunks"] as? [[String: Any]])
        XCTAssertEqual(imgChunks.first?["mimeType"] as? String, "image/jpeg")

        // toolResponse
        let resp = GeminiLiveProtocol.toolResponse(callID: "g1", name: "close_popup", result: "Closed")
        let frs = try XCTUnwrap((resp["toolResponse"] as? [String: Any])?["functionResponses"] as? [[String: Any]])
        XCTAssertEqual(frs.first?["id"] as? String, "g1")
        XCTAssertEqual(frs.first?["name"] as? String, "close_popup")

        // decode incoming toolCall
        let incoming = """
        {"toolCall":{"functionCalls":[{"id":"g_42","name":"click_point","args":{"x":950,"y":42,"label":"X"}}]}}
        """
        let event = GeminiLiveProtocol.decodeEvent(Data(incoming.utf8))
        guard case .toolCalls(let calls) = event else {
            return XCTFail("Expected toolCalls, got \(event)")
        }
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls[0].id, "g_42")
        XCTAssertEqual(calls[0].name, "click_point")
        XCTAssertEqual(calls[0].arguments["x"], "950")
        XCTAssertEqual(calls[0].arguments["y"], "42")
    }

    func testFrameChangeDeduplicator() {
        var dedup = LiveFrameDeduplicator(minHammingDistance: 2)
        // First frame always emits
        XCTAssertTrue(dedup.shouldEmit(hash: 0b0000_0000))
        // Identical frame skipped
        XCTAssertFalse(dedup.shouldEmit(hash: 0b0000_0000))
        // 1-bit jitter skipped
        XCTAssertFalse(dedup.shouldEmit(hash: 0b0000_0001))
        // 2-bit real visual change emits
        XCTAssertTrue(dedup.shouldEmit(hash: 0b0000_0011))
        // Reset forces next frame to emit
        dedup.reset()
        XCTAssertTrue(dedup.shouldEmit(hash: 0b0000_0011))
    }

    func testLiveStreamConfigCodableAndBackendSwitching() throws {
        var cfg = LiveStreamConfig()
        XCTAssertEqual(cfg.backend, .localRealtime)
        XCTAssertEqual(cfg.audioSampleRate, 24000)

        cfg.enabled = true
        cfg.backend = .geminiLive
        XCTAssertEqual(cfg.audioSampleRate, 16000)

        let data = try JSONEncoder().encode(cfg)
        let decoded = try JSONDecoder().decode(LiveStreamConfig.self, from: data)
        XCTAssertEqual(decoded, cfg)

        cfg.backend = .openAIRealtime
        XCTAssertEqual(cfg.audioSampleRate, 24000)
        XCTAssertEqual(cfg.activeModelName, "gpt-realtime")
    }
}
