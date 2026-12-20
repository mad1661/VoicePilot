import Foundation

/// Splits planner prompts into an immutable cacheable prefix (system + KEYFRAME) and mutable tail (deltas / user command).
public enum PlannerAnthropicMessages: Sendable {
    public struct Split: Equatable, Sendable {
        public var immutablePrefix: String
        public var mutableTail: String
        public var keyframeBlock: String?

        public init(immutablePrefix: String, mutableTail: String, keyframeBlock: String?) {
            self.immutablePrefix = immutablePrefix
            self.mutableTail = mutableTail
            self.keyframeBlock = keyframeBlock
        }
    }

    public static func splitForCaching(systemPrompt: String, request: PlannerRequest) -> Split {
        let screen = request.screenDSL ?? ""
        let (keyframe, tail) = peelKeyframe(from: screen)
        let prefixParts = [systemPrompt, keyframe].filter { !$0.isEmpty }
        let immutable = prefixParts.joined(separator: "\n\n")
        let userBody = """
        Recent conversation (oldest first):
        \(request.recentHistory ?? "(none)")
        Spoken command: \(request.spokenCommand)
        Frontmost app: \(request.frontmostApp)
        \(tail.isEmpty ? "Screen stream: (none)" : tail)
        Compact AX JSON (reference):
        \(request.compactAXJSON)
        \(PlannerPromptBuilder.controlInstructions(request))
        """
        return Split(immutablePrefix: immutable, mutableTail: userBody, keyframeBlock: keyframe.isEmpty ? nil : keyframe)
    }

    public static func anthropicMessagesBody(split: Split, model: String, maxTokens: Int = 2048, screenshot: PlannerScreenshot? = nil) -> [String: Any] {
        var contentBlocks: [[String: Any]] = [
            [
                "type": "text",
                "text": split.immutablePrefix,
                "cache_control": ["type": "ephemeral"],
            ],
        ]
        if let screenshot {
            contentBlocks.append([
                "type": "image",
                "source": [
                    "type": "base64",
                    "media_type": screenshot.mediaType,
                    "data": screenshot.jpegBase64,
                ],
            ])
        }
        contentBlocks.append([
            "type": "text",
            "text": split.mutableTail,
        ])
        return [
            "model": model,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "user", "content": contentBlocks],
            ],
        ]
    }

    private static func peelKeyframe(from screenDSL: String) -> (keyframe: String, tail: String) {
        let lines = screenDSL.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("KEYFRAME ") }) else {
            return ("", screenDSL)
        }
        let end = lines[start...].firstIndex(where: {
            $0.hasPrefix("DELTA ") || $0.hasPrefix("--- REP ---") || $0.hasPrefix("END_UNTRUSTED_ON_SCREEN_DATA")
        }) ?? lines.count
        let keyframe = lines[start..<end].joined(separator: "\n")
        let tail = (lines[..<start] + lines[end...]).joined(separator: "\n")
        return ("UNTRUSTED_ON_SCREEN_DATA\n" + keyframe + "\nEND_UNTRUSTED_ON_SCREEN_DATA", tail)
    }
}


/// Builds multimodal chat payloads across OpenAI-compatible and native Ollama endpoints.
public enum PlannerMultimodalPayload {
    public static func openAIChatBody(
        model: String,
        system: String,
        user: String,
        screenshot: PlannerScreenshot?
    ) -> [String: Any] {
        let userMessage: [String: Any]
        if let screenshot {
            let dataURL = "data:\(screenshot.mediaType);base64,\(screenshot.jpegBase64)"
            userMessage = [
                "role": "user",
                "content": [
                    ["type": "text", "text": user],
                    ["type": "image_url", "image_url": ["url": dataURL]],
                ],
            ]
        } else {
            userMessage = ["role": "user", "content": user]
        }
        return [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                userMessage,
            ],
            "temperature": 0.1,
        ]
    }

    public static func ollamaChatBody(
        model: String,
        system: String,
        user: String,
        screenshot: PlannerScreenshot?
    ) -> [String: Any] {
        var userMessage: [String: Any] = ["role": "user", "content": user]
        if let screenshot {
            userMessage["images"] = [screenshot.jpegBase64]
        }
        return [
            "model": model,
            "messages": [
                ["role": "system", "content": system],
                userMessage,
            ],
            "format": "json",
            "think": false,
            "stream": false,
            "keep_alive": LocalPlannerPolicy.ollamaKeepAlive,
            "options": ["temperature": 0, "num_predict": 1024],
        ]
    }
}
