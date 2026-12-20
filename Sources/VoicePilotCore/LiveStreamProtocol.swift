import Foundation

public enum LiveStreamBackend: String, Codable, CaseIterable, Equatable, Sendable {
    case localRealtime
    case openAIRealtime
    case geminiLive

    public var displayName: String {
        switch self {
        case .localRealtime: return "Local /v1/realtime"
        case .openAIRealtime: return "OpenAI Realtime"
        case .geminiLive: return "Gemini Live"
        }
    }

    public var defaultAudioSampleRate: Int {
        switch self {
        case .geminiLive: return 16000
        case .localRealtime, .openAIRealtime: return 24000
        }
    }
}

public enum LiveStreamConnectionState: Equatable, Sendable {
    case off
    case connecting
    case streaming
    case error(String)

    public var shortLabel: String {
        switch self {
        case .off: return "Live Off"
        case .connecting: return "Connecting…"
        case .streaming: return "LIVE"
        case .error: return "Live Err"
        }
    }

    public var isActive: Bool {
        switch self {
        case .connecting, .streaming: return true
        case .off, .error: return false
        }
    }
}

public struct LiveStreamConfig: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var backend: LiveStreamBackend
    public var localURL: String
    public var localModel: String
    public var openAIModel: String
    public var geminiModel: String
    public var frameRateFPS: Double
    public var includeFusedTargets: Bool

    public init(
        enabled: Bool = false,
        backend: LiveStreamBackend = .localRealtime,
        localURL: String = "ws://127.0.0.1:8080/v1/realtime",
        localModel: String = "Qwen3-Omni-30B-A3B-Instruct-4bit",
        openAIModel: String = "gpt-realtime",
        geminiModel: String = "gemini-2.5-flash-native-audio-preview",
        frameRateFPS: Double = 1.0,
        includeFusedTargets: Bool = true
    ) {
        self.enabled = enabled
        self.backend = backend
        self.localURL = localURL
        self.localModel = localModel
        self.openAIModel = openAIModel
        self.geminiModel = geminiModel
        self.frameRateFPS = frameRateFPS
        self.includeFusedTargets = includeFusedTargets
    }

    public var audioSampleRate: Int {
        backend.defaultAudioSampleRate
    }

    public var clampedFPS: Double {
        min(4.0, max(0.25, frameRateFPS))
    }

    public var activeModelName: String {
        switch backend {
        case .localRealtime: return localModel
        case .openAIRealtime: return openAIModel
        case .geminiLive: return geminiModel
        }
    }
}

/// Deduplicates continuous live screen frames using 64-bit perceptual dHash so static screens never waste bandwidth or KV cache.
public struct LiveFrameDeduplicator: Sendable {
    public private(set) var lastHash: UInt64?
    public let minHammingDistance: Int

    public init(minHammingDistance: Int = 2) {
        self.minHammingDistance = max(1, minHammingDistance)
    }

    public mutating func shouldEmit(hash: UInt64) -> Bool {
        guard let prev = lastHash else {
            lastHash = hash
            return true
        }
        let dist = (prev ^ hash).nonzeroBitCount
        if dist >= minHammingDistance {
            lastHash = hash
            return true
        }
        return false
    }

    public mutating func reset() {
        lastHash = nil
    }
}

/// Canonical desktop tool call emitted by any live streaming backend.
public struct LiveToolCall: Equatable, Sendable {
    public let id: String
    public let name: String
    public let arguments: [String: String]

    public init(id: String, name: String, arguments: [String: String]) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

/// Canonical tool definitions & system instructions shared across Local Realtime, OpenAI Realtime, and Gemini Live.
public enum LiveDesktopTools {
    public static let systemInstructions: String = """
    You are VoicePilot in Live Stream Mode, a real-time macOS desktop voice agent.
    You receive continuous live audio from the user and changed screenshots of the active Mac window annotated with Set-of-Marks numbered tags (#1, #2, #3, ...) plus a fused Accessibility + OCR target table.
    Act immediately via tool calls when the user asks you to operate the Mac.
    Prefer click_target(target_id) when a numbered tag matches the desired control.
    For unlabeled icons without a tag (such as a custom-drawn X close button), use click_point(x, y) in screenshot pixel coordinates (top-left origin), or close_popup for popups/dialogs.
    Keep spoken/text confirmations ultra-brief (1 sentence max). Never execute destructive payments/deletes without confirmation.
    """

    public static func openAIToolDeclarations() -> [[String: Any]] {
        [
            toolDecl(name: "click_target", description: "Click a numbered Set-of-Marks target (#1..#N) from the latest unified screen view.", props: [
                "target_id": ["type": "string", "description": "Integer target ID from the annotated screenshot/table (e.g. '1')"],
                "label": ["type": "string", "description": "Short label of the target being clicked"]
            ], required: ["target_id"]),
            toolDecl(name: "click_point", description: "Click exact pixel coordinates (x, y, top-left origin) on the latest window screenshot.", props: [
                "x": ["type": "string", "description": "Pixel X coordinate in the latest screenshot"],
                "y": ["type": "string", "description": "Pixel Y coordinate in the latest screenshot"],
                "label": ["type": "string", "description": "What you are clicking"]
            ], required: ["x", "y"]),
            toolDecl(name: "close_popup", description: "Close or dismiss the active popup, dialog, modal, or tour overlay.", props: [:], required: []),
            toolDecl(name: "type_text", description: "Type text into the currently focused field.", props: [
                "text": ["type": "string", "description": "Exact text to type"]
            ], required: ["text"]),
            toolDecl(name: "press_key", description: "Press a standard key: return, escape, tab, copy, paste, undo.", props: [
                "key": ["type": "string", "description": "One of: return, escape, tab, copy, paste, undo"]
            ], required: ["key"]),
            toolDecl(name: "open_app", description: "Open or switch to a macOS application by name.", props: [
                "app": ["type": "string", "description": "Mac application name, e.g. Safari or Adobe Photoshop"]
            ], required: ["app"]),
            toolDecl(name: "scroll", description: "Scroll the active window up or down.", props: [
                "direction": ["type": "string", "description": "up or down"]
            ], required: ["direction"]),
            toolDecl(name: "refresh_screen", description: "Capture a fresh annotated screenshot and fused target table right now.", props: [:], required: [])
        ]
    }

    public static func geminiFunctionDeclarations() -> [[String: Any]] {
        openAIToolDeclarations().map { decl in
            [
                "name": decl["name"] as? String ?? "",
                "description": decl["description"] as? String ?? "",
                "parameters": decl["parameters"] as? [String: Any] ?? ["type": "object", "properties": [:]]
            ]
        }
    }

    private static func toolDecl(name: String, description: String, props: [String: [String: String]], required: [String]) -> [String: Any] {
        [
            "type": "function",
            "name": name,
            "description": description,
            "parameters": [
                "type": "object",
                "properties": props,
                "required": required
            ]
        ]
    }
}

// MARK: - OpenAI Realtime (/v1/realtime) Protocol (shared by Local Realtime & OpenAI Realtime)

public enum OpenAIRealtimeEvent: Equatable, Sendable {
    case sessionCreated
    case sessionUpdated
    case functionCall(LiveToolCall)
    case textDelta(String)
    case audioDelta(String)
    case error(String)
    case other(String)
}

public enum OpenAIRealtimeProtocol {
    public static func sessionUpdate(instructions: String = LiveDesktopTools.systemInstructions) -> [String: Any] {
        [
            "type": "session.update",
            "session": [
                "modalities": ["text", "audio"],
                "instructions": instructions,
                "input_audio_format": "pcm16",
                "output_audio_format": "pcm16",
                "turn_detection": [
                    "type": "server_vad",
                    "silence_duration_ms": 500
                ],
                "tools": LiveDesktopTools.openAIToolDeclarations(),
                "tool_choice": "auto"
            ]
        ]
    }

    public static func inputAudioAppend(pcm16Base64: String) -> [String: Any] {
        [
            "type": "input_audio_buffer.append",
            "audio": pcm16Base64
        ]
    }

    public static func screenFrameItem(
        jpegBase64: String,
        fusedTargetsTable: String?,
        imageWidth: Int,
        imageHeight: Int
    ) -> [String: Any] {
        var content: [[String: Any]] = [
            [
                "type": "input_image",
                "image_url": "data:image/jpeg;base64,\(jpegBase64)"
            ]
        ]
        var meta = "Live window frame (\(imageWidth)x\(imageHeight) px, top-left origin)."
        if let table = fusedTargetsTable, !table.isEmpty {
            meta += "\nFused targets:\n" + table
        }
        content.append(["type": "input_text", "text": meta])
        return [
            "type": "conversation.item.create",
            "item": [
                "type": "message",
                "role": "user",
                "content": content
            ]
        ]
    }

    public static func functionCallOutput(callID: String, output: String) -> [String: Any] {
        [
            "type": "conversation.item.create",
            "item": [
                "type": "function_call_output",
                "call_id": callID,
                "output": output
            ]
        ]
    }

    public static func responseCreate() -> [String: Any] {
        ["type": "response.create"]
    }

    public static func encodeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeEvent(_ data: Data) -> OpenAIRealtimeEvent {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else {
            return .other("invalid_json")
        }
        switch type {
        case "session.created":
            return .sessionCreated
        case "session.updated":
            return .sessionUpdated
        case "response.function_call_arguments.done":
            let callID = (obj["call_id"] as? String) ?? UUID().uuidString
            let name = (obj["name"] as? String) ?? ""
            let rawArgs = (obj["arguments"] as? String) ?? "{}"
            let args = parseFlatStringArguments(fromJSONString: rawArgs)
            return .functionCall(LiveToolCall(id: callID, name: name, arguments: args))
        case "response.text.delta", "response.audio_transcript.delta":
            return .textDelta((obj["delta"] as? String) ?? "")
        case "response.audio.delta":
            return .audioDelta((obj["delta"] as? String) ?? "")
        case "error":
            let errObj = obj["error"] as? [String: Any]
            let msg = (errObj?["message"] as? String) ?? (obj["message"] as? String) ?? "Realtime server error"
            return .error(msg)
        default:
            return .other(type)
        }
    }

    static func parseFlatStringArguments(fromJSONString raw: String) -> [String: String] {
        guard let d = raw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else {
            return [:]
        }
        return flattenStringDict(dict)
    }

    static func flattenStringDict(_ dict: [String: Any]) -> [String: String] {
        var out = [String: String]()
        for (k, v) in dict {
            if let s = v as? String {
                out[k] = s
            } else if let n = v as? NSNumber {
                out[k] = n.stringValue
            }
        }
        return out
    }
}

// MARK: - Gemini Live (BidiGenerateContent) Protocol

public enum GeminiLiveEvent: Equatable, Sendable {
    case setupComplete
    case toolCalls([LiveToolCall])
    case textDelta(String)
    case audioDelta(String)
    case error(String)
    case other
}

public enum GeminiLiveProtocol {
    public static func setup(
        model: String,
        instructions: String = LiveDesktopTools.systemInstructions
    ) -> [String: Any] {
        let modelPath = model.hasPrefix("models/") ? model : "models/\(model)"
        return [
            "setup": [
                "model": modelPath,
                "generationConfig": [
                    "responseModalities": ["TEXT"]
                ],
                "systemInstruction": [
                    "parts": [["text": instructions]]
                ],
                "tools": [
                    ["functionDeclarations": LiveDesktopTools.geminiFunctionDeclarations()]
                ]
            ]
        ]
    }

    public static func audioChunk(pcm16Base64: String, sampleRate: Int = 16000) -> [String: Any] {
        [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "audio/pcm;rate=\(sampleRate)",
                        "data": pcm16Base64
                    ]
                ]
            ]
        ]
    }

    public static func imageChunk(jpegBase64: String) -> [String: Any] {
        [
            "realtimeInput": [
                "mediaChunks": [
                    [
                        "mimeType": "image/jpeg",
                        "data": jpegBase64
                    ]
                ]
            ]
        ]
    }

    public static func fusedTargetsContext(table: String, imageWidth: Int, imageHeight: Int) -> [String: Any] {
        let text = "Latest window frame (\(imageWidth)x\(imageHeight) px, top-left origin).\nFused targets:\n\(table)"
        return [
            "clientContent": [
                "turns": [
                    [
                        "role": "user",
                        "parts": [["text": text]]
                    ]
                ],
                "turnComplete": false
            ]
        ]
    }

    public static func toolResponse(callID: String, name: String, result: String) -> [String: Any] {
        [
            "toolResponse": [
                "functionResponses": [
                    [
                        "id": callID,
                        "name": name,
                        "response": ["result": result]
                    ]
                ]
            ]
        ]
    }

    public static func encodeJSON(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }

    public static func decodeEvent(_ data: Data) -> GeminiLiveEvent {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .other
        }
        if obj["setupComplete"] != nil {
            return .setupComplete
        }
        if let err = obj["error"] as? [String: Any], let msg = err["message"] as? String {
            return .error(msg)
        }
        if let toolCall = obj["toolCall"] as? [String: Any],
           let calls = toolCall["functionCalls"] as? [[String: Any]] {
            let parsed = calls.map { fc in
                let id = (fc["id"] as? String) ?? UUID().uuidString
                let name = (fc["name"] as? String) ?? ""
                let args = OpenAIRealtimeProtocol.flattenStringDict((fc["args"] as? [String: Any]) ?? [:])
                return LiveToolCall(id: id, name: name, arguments: args)
            }
            return .toolCalls(parsed)
        }
        if let serverContent = obj["serverContent"] as? [String: Any],
           let modelTurn = serverContent["modelTurn"] as? [String: Any],
           let parts = modelTurn["parts"] as? [[String: Any]] {
            for part in parts {
                if let text = part["text"] as? String, !text.isEmpty {
                    return .textDelta(text)
                }
                if let inline = part["inlineData"] as? [String: Any],
                   let mime = inline["mimeType"] as? String, mime.hasPrefix("audio/"),
                   let b64 = inline["data"] as? String {
                    return .audioDelta(b64)
                }
            }
        }
        return .other
    }
}
