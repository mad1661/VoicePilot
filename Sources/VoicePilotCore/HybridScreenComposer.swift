import Foundation

public struct ASCIIPlacedLabel: Codable, Equatable, Sendable {
    public var col: Int
    public var row: Int
    public var text: String

    public init(col: Int, row: Int, text: String) {
        self.col = col
        self.row = row
        self.text = text
    }
}

public struct HybridScreenComposer: Sendable {
    private let gridDiffer = ASCIIGridDiffer()

    public init() {}

    public func compose(
        header: String,
        controlsDSL: String,
        grid: ASCIIGridSnapshot,
        labels: [ASCIIPlacedLabel],
        previousGrid: ASCIIGridSnapshot?,
        useGridDiff: Bool
    ) -> (text: String, gridIsDiff: Bool) {
        var blocks: [String] = [header, "MODE hybrid", "--- CONTROLS ---", controlsDSL, "--- SPATIAL ---"]
        let gridText: String
        let gridDiff: Bool
        if useGridDiff {
            let d = gridDiffer.diff(previous: previousGrid, current: grid, header: "ASCII")
            gridText = d.text
            gridDiff = d.isDiff
        } else {
            gridText = gridDiffer.fullFrame(snapshot: grid, header: "ASCII")
            gridDiff = false
        }
        blocks.append(gridText)
        if !labels.isEmpty {
            blocks.append("--- LABELS ---")
            for label in labels {
                let safe = ScreenDSLSerializer.escapeQuoted(label.text)
                blocks.append("@\(label.col),\(label.row) \"\(safe)\"")
            }
        }
        return (blocks.joined(separator: "\n"), gridDiff)
    }
}

public struct MatrixFrameAssembler: Sendable {
    private let selector = AdaptiveScreenModeSelector()
    private let serializer = ScreenDSLSerializer()
    private let screenDiffer = ScreenDSLDiffer()
    private let ocrLayout = OCRLayoutSerializer()
    private let gridDiffer = ASCIIGridDiffer()
    private let hybrid = HybridScreenComposer()
    private let objectList = ObjectListSerializer()

    public init() {}

    public struct Input: Sendable {
        public var requestedMode: VisualRepresentationMode
        public var perAppOverride: VisualRepresentationMode?
        public var signals: AdaptiveScreenSignals
        public var appName: String
        public var windowTitle: String?
        public var windowSize: (width: Int, height: Int)
        public var axNodes: [AXCompactNode]
        public var ocrElements: [ScreenDSLElement]
        public var ocrLayoutLines: [OCRLayoutLine]
        public var grid: ASCIIGridSnapshot?
        public var previousGrid: ASCIIGridSnapshot?
        public var previousAXSnapshot: ScreenDSLSnapshot?
        public var placedLabels: [ASCIIPlacedLabel]
        public var dslQueryMode: ScreenDSLQueryParams.Mode
        public var asciiConfig: ASCIIGridConfig
        public var objectListEntries: [ObjectListEntry]
        public var detailLevel: DetailLevel
        public var includeAsciiWithObjectList: Bool

        public init(
            requestedMode: VisualRepresentationMode,
            perAppOverride: VisualRepresentationMode? = nil,
            signals: AdaptiveScreenSignals,
            appName: String,
            windowTitle: String?,
            windowSize: (width: Int, height: Int),
            axNodes: [AXCompactNode],
            ocrElements: [ScreenDSLElement] = [],
            ocrLayoutLines: [OCRLayoutLine] = [],
            grid: ASCIIGridSnapshot? = nil,
            previousGrid: ASCIIGridSnapshot? = nil,
            previousAXSnapshot: ScreenDSLSnapshot? = nil,
            placedLabels: [ASCIIPlacedLabel] = [],
            dslQueryMode: ScreenDSLQueryParams.Mode = .full,
            asciiConfig: ASCIIGridConfig = .default,
            objectListEntries: [ObjectListEntry] = [],
            detailLevel: DetailLevel = .standard,
            includeAsciiWithObjectList: Bool = true
        ) {
            self.requestedMode = requestedMode
            self.perAppOverride = perAppOverride
            self.signals = signals
            self.appName = appName
            self.windowTitle = windowTitle
            self.windowSize = windowSize
            self.axNodes = axNodes
            self.ocrElements = ocrElements
            self.ocrLayoutLines = ocrLayoutLines
            self.grid = grid
            self.previousGrid = previousGrid
            self.previousAXSnapshot = previousAXSnapshot
            self.placedLabels = placedLabels
            self.dslQueryMode = dslQueryMode
            self.asciiConfig = asciiConfig
            self.objectListEntries = objectListEntries
            self.detailLevel = detailLevel
            self.includeAsciiWithObjectList = includeAsciiWithObjectList
        }
    }

    public struct Output: Equatable, Sendable {
        public var textFrame: String
        public var resolvedMode: VisualRepresentationMode
        public var requestedMode: VisualRepresentationMode
        public var axSnapshot: ScreenDSLSnapshot?
        public var gridSnapshot: ASCIIGridSnapshot?
        public var isDiff: Bool
        public var elementCount: Int
        public var usedOCRFallback: Bool
        public var byteCount: Int
        public var tokenEstimate: Int

        public init(
            textFrame: String,
            resolvedMode: VisualRepresentationMode,
            requestedMode: VisualRepresentationMode,
            axSnapshot: ScreenDSLSnapshot?,
            gridSnapshot: ASCIIGridSnapshot?,
            isDiff: Bool,
            elementCount: Int,
            usedOCRFallback: Bool,
            byteCount: Int,
            tokenEstimate: Int
        ) {
            self.textFrame = textFrame
            self.resolvedMode = resolvedMode
            self.requestedMode = requestedMode
            self.axSnapshot = axSnapshot
            self.gridSnapshot = gridSnapshot
            self.isDiff = isDiff
            self.elementCount = elementCount
            self.usedOCRFallback = usedOCRFallback
            self.byteCount = byteCount
            self.tokenEstimate = tokenEstimate
        }
    }

    public func assemble(_ input: Input) -> Output {
        let resolved = selector.resolve(
            requested: input.requestedMode,
            signals: input.signals,
            perAppOverride: input.perAppOverride
        )
        let headerBase = "MATRIX \(input.appName) | WIN \"\(ScreenDSLSerializer.escapeQuoted(input.windowTitle ?? ""))\" | \(input.windowSize.width)x\(input.windowSize.height)"
        let modeLine = "REP \(resolved.rawValue) (requested \(input.requestedMode.rawValue))"

        let axSnap = serializer.build(
            appName: input.appName,
            windowTitle: input.windowTitle,
            windowSize: input.windowSize,
            axNodes: input.axNodes,
            ocrLines: input.ocrElements
        )

        var text = ""
        var isDiff = false
        let usedOCR = !input.ocrElements.isEmpty || !input.ocrLayoutLines.isEmpty

        switch resolved {
        case .visionFallback:
            text = """
            \(headerBase)
            \(modeLine)
            VISION_FALLBACK
            Use capture_window for PNG detail when fine visual nuance is required.
            """
        case .accessibility:
            let mat = screenDiffer.materialize(mode: input.dslQueryMode, previous: input.previousAXSnapshot, current: axSnap)
            text = "\(headerBase)\n\(modeLine)\n\(mat.dsl)"
            isDiff = mat.isDiff
        case .ocrLayout:
            text = ocrLayout.render(header: "\(headerBase)\n\(modeLine)", lines: input.ocrLayoutLines)
        case .asciiSpatial:
            let grid = input.grid ?? ASCIIGridSnapshot(columns: input.asciiConfig.columns, rows: input.asciiConfig.rows, lines: [])
            if input.dslQueryMode == .diff {
                let d = gridDiffer.diff(previous: input.previousGrid, current: grid, header: "\(headerBase)\n\(modeLine)")
                text = d.text
                isDiff = d.isDiff
            } else {
                text = gridDiffer.fullFrame(snapshot: grid, header: "\(headerBase)\n\(modeLine)")
            }
            if !input.placedLabels.isEmpty {
                text += "\n--- LABELS ---\n"
                text += input.placedLabels.map { "@\($0.col),\($0.row) \"\(ScreenDSLSerializer.escapeQuoted($0.text))\"" }.joined(separator: "\n")
            }
        case .hybrid:
            let controls = screenDiffer.materialize(mode: .full, previous: nil, current: axSnap).dsl
            let grid = input.grid ?? ASCIIGridSnapshot(columns: input.asciiConfig.columns, rows: input.asciiConfig.rows, lines: [])
            let composed = hybrid.compose(
                header: "\(headerBase)\n\(modeLine)",
                controlsDSL: controls,
                grid: grid,
                labels: input.placedLabels,
                previousGrid: input.previousGrid,
                useGridDiff: input.dslQueryMode == .diff
            )
            text = composed.text
            isDiff = composed.gridIsDiff
        case .objectList:
            let asciiMini: String? = {
                guard input.includeAsciiWithObjectList, let grid = input.grid else { return nil }
                return grid.lines.prefix(8).joined(separator: "\n")
            }()
            text = objectList.render(
                header: "\(headerBase)\n\(modeLine)",
                entries: input.objectListEntries,
                detail: input.detailLevel,
                includeAsciiOverview: input.includeAsciiWithObjectList,
                asciiOverview: asciiMini
            )
        case .auto:
            text = "\(headerBase)\n\(modeLine)\n(unresolved auto)"
        }

        let bytes = text.utf8.count
        return Output(
            textFrame: text,
            resolvedMode: resolved,
            requestedMode: input.requestedMode,
            axSnapshot: axSnap,
            gridSnapshot: input.grid,
            isDiff: isDiff,
            elementCount: axSnap.elements.count,
            usedOCRFallback: usedOCR,
            byteCount: bytes,
            tokenEstimate: TokenEstimator.estimateTokens(text: text)
        )
    }
}