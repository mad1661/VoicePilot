import Foundation

public enum DetailLevel: String, Codable, Sendable, CaseIterable {
    case overview
    case standard
    case detailed

    public var displayName: String {
        switch self {
        case .overview: return "Overview"
        case .standard: return "Standard"
        case .detailed: return "Detailed"
        }
    }
}

/// Fast vs. smart planner tiers map to token/latency budgets.
public enum PlannerModelTier: String, Codable, Sendable {
    case fast
    case smart

    public var detailLevel: DetailLevel {
        switch self {
        case .fast: return .overview
        case .smart: return .standard
        }
    }
}

public struct RepresentationDensityPolicy: Sendable {
    public init() {}

    public func detailLevel(for tier: PlannerModelTier, override: DetailLevel?) -> DetailLevel {
        override ?? tier.detailLevel
    }

    public func preferStreamDelta(for tier: PlannerModelTier) -> Bool {
        tier == .fast
    }

    public func includeSetOfMarkHint(for tier: PlannerModelTier, averageConfidence: Double) -> Bool {
        tier == .smart && averageConfidence < 0.55
    }

    public func maxEntities(for level: DetailLevel) -> Int {
        switch level {
        case .overview: return 12
        case .standard: return 40
        case .detailed: return 200
        }
    }

    public func maxRelations(for level: DetailLevel) -> Int {
        switch level {
        case .overview: return 8
        case .standard: return 24
        case .detailed: return 80
        }
    }
}