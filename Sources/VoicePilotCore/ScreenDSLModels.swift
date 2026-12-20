import Foundation

public struct ScreenDSLElement: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case ax
        case ocr
    }

    public var index: Int
    public var kind: String
    public var label: String
    public var logicalX: Int
    public var logicalY: Int
    public var value: String?
    public var isSecure: Bool
    public var source: Source

    public init(
        index: Int,
        kind: String,
        label: String,
        logicalX: Int,
        logicalY: Int,
        value: String? = nil,
        isSecure: Bool = false,
        source: Source
    ) {
        self.index = index
        self.kind = kind
        self.label = label
        self.logicalX = logicalX
        self.logicalY = logicalY
        self.value = value
        self.isSecure = isSecure
        self.source = source
    }

    public func canonicalLine(redactSecure: Bool = true) -> String {
        let safeLabel = ScreenDSLSerializer.escapeQuoted(label)
        var line = "[\(index)] \(kind) \"\(safeLabel)\" @\(logicalX),\(logicalY)"
        if let value {
            let shown = (redactSecure && isSecure) ? "[REDACTED]" : value
            line += " val=\"\(ScreenDSLSerializer.escapeQuoted(shown))\""
        }
        return line
    }
}

public struct ScreenDSLSnapshot: Codable, Equatable, Sendable {
    public var header: String
    public var elements: [ScreenDSLElement]

    public init(header: String, elements: [ScreenDSLElement]) {
        self.header = header
        self.elements = elements
    }

    public var dslText: String {
        ScreenDSLSerializer.render(snapshot: self)
    }
}

public struct ScreenDSLQueryParams: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        case full
        case diff
    }

    public var mode: Mode
    public var includeOCRFallback: Bool
    public var representationMode: VisualRepresentationMode
    public var asciiColumns: Int?
    public var asciiRows: Int?
    public var preferVisionFallback: Bool
    public var detailLevel: DetailLevel?
    public var plannerTier: PlannerModelTier
    public var inspectEntityID: String?

    public init(
        mode: Mode = .full,
        includeOCRFallback: Bool = true,
        representationMode: VisualRepresentationMode = .auto,
        asciiColumns: Int? = nil,
        asciiRows: Int? = nil,
        preferVisionFallback: Bool = false,
        detailLevel: DetailLevel? = nil,
        plannerTier: PlannerModelTier = .smart,
        inspectEntityID: String? = nil
    ) {
        self.mode = mode
        self.includeOCRFallback = includeOCRFallback
        self.representationMode = representationMode
        self.asciiColumns = asciiColumns
        self.asciiRows = asciiRows
        self.preferVisionFallback = preferVisionFallback
        self.detailLevel = detailLevel
        self.plannerTier = plannerTier
        self.inspectEntityID = inspectEntityID
    }
}

public struct BotScreenDSLResult: Codable, Sendable, Equatable {
    public var mode: String
    public var dsl: String
    public var elementCount: Int
    public var usedOCRFallback: Bool
    public var isDiff: Bool
    public var representationMode: String
    public var requestedRepresentationMode: String
    public var byteEstimate: Int
    public var tokenEstimate: Int
    public var worldStreamKind: String
    public var worldSequence: Int
    public var worldBaseSequence: Int?
    public var cacheHitRate: Double
    public var worldSnapshotID: String

    public init(
        mode: String,
        dsl: String,
        elementCount: Int,
        usedOCRFallback: Bool,
        isDiff: Bool,
        representationMode: String = VisualRepresentationMode.accessibility.rawValue,
        requestedRepresentationMode: String = VisualRepresentationMode.auto.rawValue,
        byteEstimate: Int = 0,
        tokenEstimate: Int = 0,
        worldStreamKind: String = WorldStreamKind.keyframe.rawValue,
        worldSequence: Int = 0,
        worldBaseSequence: Int? = nil,
        cacheHitRate: Double = 0,
        worldSnapshotID: String = ""
    ) {
        self.mode = mode
        self.dsl = dsl
        self.elementCount = elementCount
        self.usedOCRFallback = usedOCRFallback
        self.isDiff = isDiff
        self.representationMode = representationMode
        self.requestedRepresentationMode = requestedRepresentationMode
        self.byteEstimate = byteEstimate
        self.tokenEstimate = tokenEstimate
        self.worldStreamKind = worldStreamKind
        self.worldSequence = worldSequence
        self.worldBaseSequence = worldBaseSequence
        self.cacheHitRate = cacheHitRate
        self.worldSnapshotID = worldSnapshotID
    }
}