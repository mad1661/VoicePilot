import Foundation

public enum CursorSpeed: String, Codable, Sendable, CaseIterable {
    case deliberate
    case balanced
    case fast

    public var clickDelayMs: Int {
        switch self {
        case .deliberate: return 220
        case .balanced: return 90
        case .fast: return 25
        }
    }

    public var preMoveDelayMs: Int {
        switch self {
        case .deliberate: return 180
        case .balanced: return 60
        case .fast: return 10
        }
    }

    public var moveSteps: Int {
        switch self {
        case .deliberate: return 12
        case .balanced: return 6
        case .fast: return 2
        }
    }
}