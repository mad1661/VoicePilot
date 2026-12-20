import Foundation

public enum ModelProviderPreset: String, Codable, CaseIterable, Sendable {
    case ollama
    case lmStudio
    case mlx
    case openAI
    case anthropic
    case gemini
    case xai
    case openRouter
    case custom

    public var displayName: String {
        switch self {
        case .ollama: return "Ollama (Local)"
        case .lmStudio: return "LM Studio (Local)"
        case .mlx: return "MLX Server (Local)"
        case .openAI: return "OpenAI"
        case .anthropic: return "Anthropic"
        case .gemini: return "Google Gemini"
        case .xai: return "xAI (Grok)"
        case .openRouter: return "OpenRouter"
        case .custom: return "Custom OpenAI-Compatible"
        }
    }

    public var isLocal: Bool {
        switch self {
        case .ollama, .lmStudio, .mlx: return true
        default: return false
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .ollama: return "http://127.0.0.1:11434"
        case .lmStudio: return "http://127.0.0.1:1234"
        case .mlx: return "http://127.0.0.1:8080"
        case .openAI: return "https://api.openai.com"
        case .anthropic: return "https://api.anthropic.com"
        case .gemini: return "https://generativelanguage.googleapis.com"
        case .xai: return "https://api.x.ai"
        case .openRouter: return "https://openrouter.ai/api"
        case .custom: return "http://127.0.0.1:8080"
        }
    }

    public var keychainAccount: String? {
        switch self {
        case .openAI: return "apiKey.openai"
        case .anthropic: return "apiKey.anthropic"
        case .gemini: return "apiKey.gemini"
        case .xai: return "apiKey.xai"
        case .openRouter: return "apiKey.openrouter"
        case .custom: return "apiKey.custom"
        default: return nil
        }
    }
}

public struct ModelRoutingSettings: Codable, Equatable, Sendable {
    public var useDualRouting: Bool
    public var fastPreset: ModelProviderPreset
    public var fastModelID: String
    public var smartPreset: ModelProviderPreset
    public var smartModelID: String
    public var singlePreset: ModelProviderPreset
    public var singleModelID: String

    public init(
        useDualRouting: Bool = false,
        fastPreset: ModelProviderPreset = .ollama,
        fastModelID: String = "",
        smartPreset: ModelProviderPreset = .anthropic,
        smartModelID: String = "claude-sonnet-5-5",
        singlePreset: ModelProviderPreset = .ollama,
        singleModelID: String = ""
    ) {
        self.useDualRouting = useDualRouting
        self.fastPreset = fastPreset
        self.fastModelID = fastModelID
        self.smartPreset = smartPreset
        self.smartModelID = smartModelID
        self.singlePreset = singlePreset
        self.singleModelID = singleModelID
    }
}

public struct ModelEndpointConfig: Codable, Equatable, Sendable {
    public var preset: ModelProviderPreset
    public var baseURL: String
    public var customModelID: String

    public init(preset: ModelProviderPreset, baseURL: String? = nil, customModelID: String = "") {
        self.preset = preset
        self.baseURL = baseURL ?? preset.defaultBaseURL
        self.customModelID = customModelID
    }
}

public enum ModelProviderCatalog: Sendable {
    public static let anthropicModels: [String] = [
        "claude-haiku-5-5",
        "claude-sonnet-5-5",
        "claude-3-5-sonnet-latest",
    ]
}

public enum ModelProviderURLs: Sendable {
    public static func chatCompletionsURL(base: URL) -> URL {
        if base.path.contains("chat/completions") { return base }
        if base.path.hasSuffix("/v1") { return base.appendingPathComponent("chat/completions") }
        return base.appendingPathComponent("v1/chat/completions")
    }

    public static func modelsListURL(baseURL: String, preset: ModelProviderPreset) -> URL {
        let trimmed = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        switch preset {
        case .ollama:
            return URL(string: trimmed + "/api/tags")!
        default:
            return URL(string: trimmed + "/v1/models")!
        }
    }

    public static func probeChatURL(base: URL, preset: ModelProviderPreset) -> URL {
        switch preset {
        case .anthropic:
            return base.appendingPathComponent("v1/messages")
        case .gemini:
            return base.appendingPathComponent("v1beta/openai/chat/completions")
        default:
            return chatCompletionsURL(base: base)
        }
    }
}

public enum LocalModelListParser: Sendable {
    public static func parseOllamaTags(_ data: Data) throws -> [String] {
        struct Model: Decodable {
            let name: String
            let remote_model: String?
            let remote_host: String?
        }
        struct Root: Decodable { let models: [Model] }
        let root = try JSONDecoder().decode(Root.self, from: data)
        // The local daemon also lists cloud references. They must not appear as local inference.
        let names = root.models.compactMap { model -> String? in
            let name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = name.lowercased()
            guard !name.isEmpty, model.remote_model?.isEmpty != false, model.remote_host?.isEmpty != false,
                  !lower.hasSuffix(":cloud"), !lower.hasSuffix("-cloud") else { return nil }
            return name
        }
        return Set(names).sorted()
    }

    public static func parseOpenAIModels(_ data: Data) throws -> [String] {
        struct Root: Decodable { struct M: Decodable { var id: String }; var data: [M] }
        let root = try JSONDecoder().decode(Root.self, from: data)
        return root.data.map(\.id).sorted()
    }
}

public enum APIUsageParser: Sendable {
    public struct Usage: Equatable, Sendable {
        public var prompt: Int
        public var completion: Int
        public var total: Int
        public var estimated: Bool
        public var cacheRead: Int = 0
        public var cacheWrite: Int = 0
    }

    public static func parseOllamaUsage(_ data: Data, promptFallback: String, completionFallback: String) -> Usage {
        struct Counts: Decodable { let prompt_eval_count: Int; let eval_count: Int }
        guard let counts = try? JSONDecoder().decode(Counts.self, from: data) else {
            return parseOpenAIUsage(data, promptFallback: promptFallback, completionFallback: completionFallback)
        }
        return Usage(prompt: counts.prompt_eval_count, completion: counts.eval_count,
                     total: counts.prompt_eval_count + counts.eval_count, estimated: false)
    }

    public static func parseAnthropicUsage(_ data: Data, promptFallback: String, completionFallback: String) -> Usage {
        struct Response: Decodable {
            struct Counts: Decodable {
                var input_tokens: Int
                var output_tokens: Int
                var cache_read_input_tokens: Int?
                var cache_creation_input_tokens: Int?
            }
            var usage: Counts
        }
        guard let counts = try? JSONDecoder().decode(Response.self, from: data).usage else {
            return parseOpenAIUsage(data, promptFallback: promptFallback, completionFallback: completionFallback)
        }
        let read = counts.cache_read_input_tokens ?? 0
        let write = counts.cache_creation_input_tokens ?? 0
        let input = counts.input_tokens + read + write
        return Usage(prompt: input, completion: counts.output_tokens, total: input + counts.output_tokens,
                     estimated: false, cacheRead: read, cacheWrite: write)
    }

    public static func parseOpenAIUsage(_ data: Data, promptFallback: String, completionFallback: String) -> Usage {
        struct Root: Decodable {
            struct U: Decodable {
                var prompt_tokens: Int?
                var completion_tokens: Int?
                var total_tokens: Int?
            }
            var usage: U?
        }
        if let root = try? JSONDecoder().decode(Root.self, from: data),
           let u = root.usage,
           let total = u.total_tokens ?? (u.prompt_tokens.flatMap { p in u.completion_tokens.map { p + $0 } }) {
            return Usage(
                prompt: u.prompt_tokens ?? 0,
                completion: u.completion_tokens ?? 0,
                total: total,
                estimated: false
            )
        }
        let est = TokenEstimator.estimatePromptCompletion(prompt: promptFallback, completion: completionFallback)
        return Usage(prompt: est.prompt, completion: est.completion, total: est.total, estimated: true)
    }
}