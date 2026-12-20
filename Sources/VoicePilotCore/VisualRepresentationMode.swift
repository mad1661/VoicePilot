import Foundation

/// How VoicePilot encodes the focused window for planners and MCP tools.
public enum VisualRepresentationMode: String, Codable, Sendable, CaseIterable, Equatable {
    case auto
    case accessibility
    case ocrLayout
    case asciiSpatial
    case hybrid
    case objectList
    case visionFallback

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .accessibility: return "AX Tree"
        case .ocrLayout: return "OCR Layout"
        case .asciiSpatial: return "ASCII Grid"
        case .hybrid: return "Hybrid"
        case .objectList: return "Object List"
        case .visionFallback: return "Vision Fallback"
        }
    }
}

public struct AdaptiveScreenSignals: Equatable, Sendable {
    public var axInteractiveCount: Int
    public var ocrLineCount: Int
    public var ocrCharacterCount: Int
    public var visualVariance: Double
    public var bundleID: String?
    public var windowTitle: String?
    public var preferVisionFallback: Bool

    public init(
        axInteractiveCount: Int,
        ocrLineCount: Int = 0,
        ocrCharacterCount: Int = 0,
        visualVariance: Double = 0,
        bundleID: String? = nil,
        windowTitle: String? = nil,
        preferVisionFallback: Bool = false
    ) {
        self.axInteractiveCount = axInteractiveCount
        self.ocrLineCount = ocrLineCount
        self.ocrCharacterCount = ocrCharacterCount
        self.visualVariance = visualVariance
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.preferVisionFallback = preferVisionFallback
    }
}

/// Deterministic mode selection for adaptive Matrix-style screen text.
public struct AdaptiveScreenModeSelector: Sendable {
    public var richAXThreshold: Int
    public var sparseAXThreshold: Int
    public var highOCRCharacterThreshold: Int
    public var highOCRLineThreshold: Int
    public var gameLikeVarianceThreshold: Double

    public init(
        richAXThreshold: Int = 8,
        sparseAXThreshold: Int = 3,
        highOCRCharacterThreshold: Int = 180,
        highOCRLineThreshold: Int = 12,
        gameLikeVarianceThreshold: Double = 42
    ) {
        self.richAXThreshold = richAXThreshold
        self.sparseAXThreshold = sparseAXThreshold
        self.highOCRCharacterThreshold = highOCRCharacterThreshold
        self.highOCRLineThreshold = highOCRLineThreshold
        self.gameLikeVarianceThreshold = gameLikeVarianceThreshold
    }

    public func resolve(
        requested: VisualRepresentationMode,
        signals: AdaptiveScreenSignals,
        perAppOverride: VisualRepresentationMode?
    ) -> VisualRepresentationMode {
        if requested == .visionFallback || signals.preferVisionFallback {
            return .visionFallback
        }
        if requested != .auto { return requested }
        if let perAppOverride, perAppOverride != .auto { return perAppOverride }

        let ax = signals.axInteractiveCount
        let ocrChars = signals.ocrCharacterCount
        let ocrLines = signals.ocrLineCount

        if ax >= richAXThreshold {
            return .accessibility
        }
        if ocrChars >= highOCRCharacterThreshold || ocrLines >= highOCRLineThreshold {
            return .ocrLayout
        }
        if ax >= sparseAXThreshold, (ocrLines > 0 || ocrChars > 40) {
            return .hybrid
        }
        if ax >= sparseAXThreshold {
            return .accessibility
        }
        if ax < sparseAXThreshold, signals.visualVariance >= gameLikeVarianceThreshold {
            return ocrChars >= 20 ? .objectList : .asciiSpatial
        }
        if ax < sparseAXThreshold, ocrChars < 40 {
            return .objectList
        }
        if ocrLines > 0 || ocrChars > 20 {
            return .ocrLayout
        }
        return .objectList
    }
}