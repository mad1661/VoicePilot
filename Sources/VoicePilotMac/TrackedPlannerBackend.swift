import Foundation
import VoicePilotCore

/// HTTP planner with usage accounting and OpenAI-style usage parsing.
public struct TrackedHTTPPlannerBackend: PlannerBackend, Sendable {
    public var config: ModelEndpointConfig
    public var apiKey: String?
    public var modelID: String
    private let tracker: ModelUsageTracker

    public init(config: ModelEndpointConfig, apiKey: String?, modelID: String, tracker: ModelUsageTracker) {
        self.config = config
        self.apiKey = apiKey
        self.modelID = modelID
        self.tracker = tracker
    }

    public func plan(
        request: PlannerRequest,
        usedScreenDSL: Bool = false,
        usedScreenshot: Bool = false
    ) async throws -> PlannerActionEnvelope {
        guard let base = URL(string: config.baseURL), base.host != nil else { throw URLError(.badURL) }
        let nativeOllama = config.preset == .ollama
        let root = base.lastPathComponent == "v1" ? base.deletingLastPathComponent() : base
        let url = nativeOllama ? root.appendingPathComponent("api/chat") : ModelProviderURLs.probeChatURL(base: base, preset: config.preset)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let system = nativeOllama
            ? PlannerPromptBuilder.localSystemPrompt(extras: request.promptExtras)
            : PlannerPromptBuilder.systemPrompt(extras: request.promptExtras)
        let model = modelID.isEmpty ? "voicepilot-router" : modelID
        func buildRequestBody(includeScreenshot: Bool) throws -> (Data, String) {
            var activeRequest = request
            if !includeScreenshot { activeRequest.screenshot = nil }
            let shot = activeRequest.screenshot
            if config.preset == .anthropic {
                let split = PlannerAnthropicMessages.splitForCaching(systemPrompt: system, request: activeRequest)
                let body = PlannerAnthropicMessages.anthropicMessagesBody(split: split, model: model, screenshot: shot)
                return (try JSONSerialization.data(withJSONObject: body), split.immutablePrefix + split.mutableTail)
            } else {
                let user = PlannerPromptBuilder.userPrompt(request: activeRequest)
                let body: [String: Any] = nativeOllama
                    ? PlannerMultimodalPayload.ollamaChatBody(model: model, system: system, user: user, screenshot: shot)
                    : PlannerMultimodalPayload.openAIChatBody(model: model, system: system, user: user, screenshot: shot)
                return (try JSONSerialization.data(withJSONObject: body), system + user)
            }
        }

        if config.preset == .anthropic {
            if let apiKey, !apiKey.isEmpty {
                req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            }
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            if let apiKey, !apiKey.isEmpty { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        }

        var actualUsedScreenshot = usedScreenshot && request.screenshot != nil
        var (bodyData, promptFallback) = try buildRequestBody(includeScreenshot: actualUsedScreenshot)
        req.httpBody = bodyData

        let start = CFAbsoluteTimeGetCurrent()
        var (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            if actualUsedScreenshot && [400, 415, 422].contains(http.statusCode) {
                DebugLog.shared.log("planner", "vision payload rejected (HTTP \(http.statusCode)); retrying text-only")
                actualUsedScreenshot = false
                (bodyData, promptFallback) = try buildRequestBody(includeScreenshot: false)
                req.httpBody = bodyData
                (data, response) = try await URLSession.shared.data(for: req)
                if let retryHTTP = response as? HTTPURLResponse, !(200...299).contains(retryHTTP.statusCode) {
                    throw PlannerHTTPError(status: retryHTTP.statusCode)
                }
            } else {
                throw PlannerHTTPError(status: http.statusCode)
            }
        }
        let latency = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        // A successful API response can be billable even if the plan is unusable.
        let result = Result { try extractAssistantText(data: data, preset: config.preset) }
        let fallback = (try? result.get()) ?? ""
        let usage: APIUsageParser.Usage
        if nativeOllama {
            usage = APIUsageParser.parseOllamaUsage(data, promptFallback: promptFallback, completionFallback: fallback)
        } else if config.preset == .anthropic {
            usage = APIUsageParser.parseAnthropicUsage(data, promptFallback: promptFallback, completionFallback: fallback)
            DebugLog.shared.log("planner", "cache tokens read=\(usage.cacheRead) written=\(usage.cacheWrite)")
        } else {
            usage = APIUsageParser.parseOpenAIUsage(data, promptFallback: promptFallback, completionFallback: fallback)
        }
        tracker.record(
            provider: config.preset.rawValue,
            modelID: model,
            callKind: .planner,
            promptTokens: usage.prompt,
            completionTokens: usage.completion,
            tokensEstimated: usage.estimated,
            usedScreenDSL: usedScreenDSL,
            usedScreenshot: actualUsedScreenshot,
            latencyMs: latency,
            isLocal: config.preset.isLocal,
            cacheRead: usage.cacheRead, cacheWrite: usage.cacheWrite
        )

        let text = try result.get()
        do {
            return try PlannerJSONParser().parse(text)
        } catch {
            let preview = SecurityScrubber().scrubSecrets(in: text).replacingOccurrences(of: "\n", with: " ")
            DebugLog.shared.log("planner", "unparseable \(modelID) response (\(text.count) chars): \(preview.prefix(700))")
            throw error
        }
    }

    /// Streams Anthropic / OpenAI-compatible SSE tokens and invokes onAction as soon as each
    /// complete action object finishes arriving. Falls back to non-streaming plan(...) for local Ollama or non-SSE.
    public func planStreaming(
        request: PlannerRequest,
        usedScreenDSL: Bool = false,
        usedScreenshot: Bool = false,
        onAction: @escaping @Sendable (VoiceAction) async -> Void
    ) async throws -> PlannerActionEnvelope {
        guard config.preset != .ollama else {
            return try await plan(request: request, usedScreenDSL: usedScreenDSL, usedScreenshot: usedScreenshot)
        }
        guard let base = URL(string: config.baseURL), base.host != nil else { throw URLError(.badURL) }
        let url = ModelProviderURLs.probeChatURL(base: base, preset: config.preset)
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 35
        let model = modelID.isEmpty ? "voicepilot-router" : modelID
        if config.preset == .anthropic {
            if let apiKey, !apiKey.isEmpty { req.setValue(apiKey, forHTTPHeaderField: "x-api-key") }
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        let includeShot = usedScreenshot && request.screenshot != nil
        let system = PlannerPromptBuilder.systemPrompt(extras: request.promptExtras)
        let user = PlannerPromptBuilder.userPrompt(request: request)
        var bodyObj: [String: Any]
        if config.preset == .anthropic {
            let split = PlannerAnthropicMessages.splitForCaching(systemPrompt: system, request: request)
            bodyObj = PlannerAnthropicMessages.anthropicMessagesBody(split: split, model: model, screenshot: includeShot ? request.screenshot : nil)
        } else {
            bodyObj = PlannerMultimodalPayload.openAIChatBody(model: model, system: system, user: user, screenshot: includeShot ? request.screenshot : nil)
        }
        bodyObj["stream"] = true
        req.httpBody = try JSONSerialization.data(withJSONObject: bodyObj)

        let start = CFAbsoluteTimeGetCurrent()
        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return try await plan(request: request, usedScreenDSL: usedScreenDSL, usedScreenshot: usedScreenshot)
        }
        var streamBuf = StreamingActionBuffer()
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if let delta = StreamingActionBuffer.extractSSEDelta(from: line) {
                let newlyReady = streamBuf.feed(delta)
                for action in newlyReady {
                    await onAction(action)
                }
            }
        }
        let latency = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        tracker.record(
            provider: config.preset.rawValue,
            modelID: model,
            callKind: .planner,
            promptTokens: max(1, (system.count + user.count) / 4),
            completionTokens: max(1, streamBuf.fullText.count / 4),
            tokensEstimated: true,
            usedScreenDSL: usedScreenDSL,
            usedScreenshot: includeShot,
            latencyMs: latency,
            isLocal: config.preset.isLocal,
            cacheRead: 0, cacheWrite: 0
        )
        return try PlannerJSONParser().parse(streamBuf.fullText)
    }

    public func plan(request: PlannerRequest) async throws -> PlannerActionEnvelope {
        try await plan(request: request, usedScreenDSL: request.screenDSL != nil, usedScreenshot: request.screenshot != nil)
    }

    private func extractAssistantText(data: Data, preset: ModelProviderPreset) throws -> String {
        if preset == .anthropic {
            struct AnthropicResponse: Decodable {
                struct Block: Decodable { var text: String?; var type: String }
                var content: [Block]
            }
            let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
            let text = decoded.content.compactMap(\.text).joined(separator: "\n")
            guard !text.isEmpty else { throw PlannerParseError.noJSON }
            return text
        }
        if preset == .ollama {
            struct LocalResponse: Decodable {
                struct Message: Decodable { let content: String }
                let message: Message
            }
            return try JSONDecoder().decode(LocalResponse.self, from: data).message.content
        }
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String }
                var message: Message
            }
            var choices: [Choice]
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content else {
            throw PlannerParseError.noJSON
        }
        return content
    }
}

struct PlannerHTTPError: LocalizedError {
    let status: Int
    var errorDescription: String? {
        switch status {
        case 401, 403: return "Check access in Models & Usage"
        case 404: return "Model unavailable. Check Models & Usage"
        case 429: return "Planner is busy. Try again shortly"
        default: return "Planner request failed (HTTP \(status))"
        }
    }
}

public enum ModelDiscoveryService {
    static func listRequest(preset: ModelProviderPreset, baseURL: String, apiKey: String?) throws -> URLRequest {
        guard let base = URL(string: baseURL), let host = base.host?.lowercased(),
              base.user == nil, base.password == nil, base.fragment == nil, base.query == nil,
              base.scheme == "https" || (base.scheme == "http" && ["localhost","127.0.0.1","[::1]"].contains(host)) else { throw URLError(.badURL) }
        let path: String
        switch preset {
        case .ollama: path = "api/tags"
        case .gemini: path = "v1beta/openai/models"
        default: path = base.path.hasSuffix("/v1") ? "models" : "v1/models"
        }
        let root = preset == .ollama && base.lastPathComponent == "v1" ? base.deletingLastPathComponent() : base
        var req = URLRequest(url: root.appendingPathComponent(path), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        if preset == .anthropic { req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if let key = apiKey, !key.isEmpty, !preset.isLocal {
            if preset == .anthropic { req.setValue(key, forHTTPHeaderField: "x-api-key") }
            else { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        return req
    }

    static func canAutoDiscover(_ preset: ModelProviderPreset, at address: String) -> Bool {
        guard preset.isLocal, let host = URL(string: address)?.host?.lowercased() else { return false }
        return ["localhost","127.0.0.1","[::1]","::1"].contains(host)
    }

    public static func fetchModels(preset: ModelProviderPreset, baseURL: String, apiKey: String? = nil) async throws -> [String] {
        let request = try listRequest(preset: preset, baseURL: baseURL, apiKey: apiKey)
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw ModelDiscoveryError.badStatus
        }
        if preset == .ollama { return try LocalModelListParser.parseOllamaTags(data) }
        return try LocalModelListParser.parseOpenAIModels(data)
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    public static func testConnection(preset: ModelProviderPreset, baseURL: String, apiKey: String?, modelID: String) async -> ModelConnectionTestResult {
        let start = CFAbsoluteTimeGetCurrent()
        do {
            let models = try await fetchModels(preset: preset, baseURL: baseURL, apiKey: apiKey)
            let ms = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
            let valid = !models.isEmpty && (modelID.isEmpty || models.contains(modelID))
            let message = models.isEmpty ? "No models available. Load a model and try again." :
                (valid ? "Connected. Found \(models.count) models." : "Choose a listed model.")
            return .init(success: valid, latencyMs: ms, message: message, models: models)
        } catch {
            return .init(success: false, latencyMs: 0, message: actionableDiscoveryError(error), models: [])
        }
    }

    private static func actionableDiscoveryError(_ error: Error) -> String {
        if let e = error as? ModelDiscoveryError, e == .badStatus {
            return "Server returned an error. Is the endpoint running and is the base URL correct?"
        }
        return "Could not reach endpoint: \(error.localizedDescription)"
    }
}

public struct ModelConnectionTestResult: Equatable {
    public var success: Bool
    public var latencyMs: Int
    public var message: String
    public var models: [String]
}

public enum ModelDiscoveryError: Error, Equatable {
    case badStatus
}
