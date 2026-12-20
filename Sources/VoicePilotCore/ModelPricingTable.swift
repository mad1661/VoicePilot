import Foundation

public struct ModelRate: Codable, Equatable, Sendable {
    public var promptPer1M: Double
    public var completionPer1M: Double

    public init(promptPer1M: Double, completionPer1M: Double) {
        self.promptPer1M = promptPer1M
        self.completionPer1M = completionPer1M
    }
}

/// Editable USD rates per 1M tokens. Local providers default to zero.
public struct ModelPricingTable: Codable, Sendable, Equatable {
    public var overrides: [String: ModelRate]

    public init(overrides: [String: ModelRate] = [:]) {
        self.overrides = overrides
    }

    public static let builtIn: [String: ModelRate] = [
        "openai:gpt-4o": ModelRate(promptPer1M: 2.50, completionPer1M: 10.0),
        "openai:gpt-4o-mini": ModelRate(promptPer1M: 0.15, completionPer1M: 0.60),
        "anthropic:claude-3-5-sonnet-latest": ModelRate(promptPer1M: 3.0, completionPer1M: 15.0),
        "anthropic:claude-haiku-5-5": ModelRate(promptPer1M: 0.10, completionPer1M: 0.50),
        "anthropic:claude-sonnet-5-5": ModelRate(promptPer1M: 2.00, completionPer1M: 10.00),
        "google:gemini-1.5-flash": ModelRate(promptPer1M: 0.075, completionPer1M: 0.30),
        "google:gemini-1.5-pro": ModelRate(promptPer1M: 1.25, completionPer1M: 5.0),
        "xai:grok-2-latest": ModelRate(promptPer1M: 2.0, completionPer1M: 10.0),
        "openrouter:auto": ModelRate(promptPer1M: 1.0, completionPer1M: 3.0),
    ]

    public func rate(provider: String, modelID: String, isLocal: Bool) -> ModelRate {
        if isLocal { return ModelRate(promptPer1M: 0, completionPer1M: 0) }
        let key = "\(provider.lowercased()):\(modelID)"
        if let o = overrides[key] { return o }
        if let b = Self.builtIn[key] { return b }
        if provider.lowercased().contains("ollama") || provider.lowercased().contains("mlx") || provider.lowercased() == "local" {
            return ModelRate(promptPer1M: 0, completionPer1M: 0)
        }
        return ModelRate(promptPer1M: 0.5, completionPer1M: 1.5)
    }

    public func estimatedCostUSD(
        provider: String,
        modelID: String,
        promptTokens: Int,
        completionTokens: Int,
        isLocal: Bool,
        cacheRead: Int = 0,
        cacheWrite: Int = 0
    ) -> Double {
        let r = rate(provider: provider, modelID: modelID, isLocal: isLocal)
        // This app requests the default five-minute ephemeral Claude cache.
        // https://platform.claude.com/docs/en/about-claude/pricing
        let claude = provider.lowercased() == "anthropic"
        let largeHaiku = claude && modelID == "claude-haiku-5-5" && promptTokens > 100_000
            && overrides["anthropic:" + modelID] == nil
        let read = claude ? min(max(cacheRead, 0), promptTokens) : 0
        let write = claude ? min(max(cacheWrite, 0), promptTokens - read) : 0
        let readMultiplier = modelID == "claude-sonnet-5-5" ? 0.05 : 0.1
        let weighted = Double(promptTokens - read - write) + Double(read) * readMultiplier + Double(write) * 1.25
        let prompt = weighted / 1_000_000.0 * r.promptPer1M
        let completion = Double(completionTokens) / 1_000_000.0 * r.completionPer1M
        return (prompt + completion) * (largeHaiku ? 5 : 1)
    }
}