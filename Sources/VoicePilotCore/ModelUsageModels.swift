import Foundation

public enum ModelCallKind: String, Codable, Sendable {
    case planner
    case vision
    case fallback
}

public struct ModelUsageEvent: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var timestamp: Date
    public var provider: String
    public var modelID: String
    public var callKind: ModelCallKind
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int
    public var tokensEstimated: Bool
    public var cacheReadTokens: Int?
    public var cacheWriteTokens: Int?
    public var usedScreenDSL: Bool
    public var usedScreenshot: Bool
    public var latencyMs: Int
    public var estimatedCostUSD: Double
    public var isLocal: Bool

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        provider: String,
        modelID: String,
        callKind: ModelCallKind,
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int,
        tokensEstimated: Bool,
        usedScreenDSL: Bool,
        usedScreenshot: Bool,
        latencyMs: Int,
        estimatedCostUSD: Double,
        isLocal: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.provider = provider
        self.modelID = modelID
        self.callKind = callKind
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.tokensEstimated = tokensEstimated
        self.usedScreenDSL = usedScreenDSL
        self.usedScreenshot = usedScreenshot
        self.latencyMs = latencyMs
        self.estimatedCostUSD = estimatedCostUSD
        self.isLocal = isLocal
    }
}

public struct ModelUsageBucket: Codable, Equatable, Sendable {
    public var provider: String
    public var modelID: String
    public var calls: Int
    public var promptTokens: Int
    public var completionTokens: Int
    public var totalTokens: Int
    public var estimatedCostUSD: Double
    public var avgLatencyMs: Double
    public var localCalls: Int
    public var cloudCalls: Int

    public init(
        provider: String,
        modelID: String,
        calls: Int,
        promptTokens: Int,
        completionTokens: Int,
        totalTokens: Int,
        estimatedCostUSD: Double,
        avgLatencyMs: Double,
        localCalls: Int,
        cloudCalls: Int
    ) {
        self.provider = provider
        self.modelID = modelID
        self.calls = calls
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.estimatedCostUSD = estimatedCostUSD
        self.avgLatencyMs = avgLatencyMs
        self.localCalls = localCalls
        self.cloudCalls = cloudCalls
    }

    public var localSharePercent: Double {
        guard calls > 0 else { return 0 }
        return 100.0 * Double(localCalls) / Double(calls)
    }
}

public struct ModelUsageSummary: Codable, Equatable, Sendable {
    public var scope: String
    public var estimatedCalls: Int?
    public var totalCalls: Int
    public var totalTokens: Int
    public var estimatedCostUSD: Double
    public var avgLatencyMs: Double
    public var localSharePercent: Double
    public var buckets: [ModelUsageBucket]

    public init(
        scope: String,
        totalCalls: Int,
        totalTokens: Int,
        estimatedCostUSD: Double,
        avgLatencyMs: Double,
        localSharePercent: Double,
        buckets: [ModelUsageBucket]
    ) {
        self.scope = scope
        self.totalCalls = totalCalls
        self.totalTokens = totalTokens
        self.estimatedCostUSD = estimatedCostUSD
        self.avgLatencyMs = avgLatencyMs
        self.localSharePercent = localSharePercent
        self.buckets = buckets
    }
}