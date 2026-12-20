import AppKit
import Foundation
import ScreenCaptureKit
import VoicePilotCore

/// macOS capture + Vision wiring for adaptive Matrix v2 world-model frames.
@MainActor
public final class AdaptiveScreenService {
    private let axReader = AccessibilityReader()
    private let assembler = MatrixFrameAssembler()
    private let gridRenderer = ASCIIGridRenderer()
    private var worldOrchestrator = MatrixWorldOrchestrator()
    private var worldSession = ScreenWorldSession()
    private var lastAXSnapshot: ScreenDSLSnapshot?
    private var lastGridSnapshot: ASCIIGridSnapshot?
    public private(set) var lastOutput: MatrixFrameAssembler.Output?
    public private(set) var lastWorldFrame: MatrixWorldFrame?
    private let actionObserver = ActionChangeObserver()

    public init() {}

    public var registry: ScreenDSLRegistry? {
        lastAXSnapshot.map { ScreenDSLRegistry(snapshot: $0) }
    }

    public func buildFrame(params: ScreenDSLQueryParams, inspectorOverride: VisualRepresentationMode?, existingTree: AXCompactTree? = nil) async throws -> BotScreenDSLResult {
        guard !AccessibilityReader.protectedAppInFront else { throw CancellationError() }
        let raw = existingTree ?? axReader.frontmostAppTree() ?? AXCompactTree(appName: "Unknown", roots: [])
        let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let compactor = AXTreeCompactor()
        let compact = compactor.compact(tree: raw)
        let size = windowSizeEstimate()

        var ocrElements: [ScreenDSLElement] = []
        var ocrLayoutLines: [OCRLayoutLine] = []
        var gridSnapshot: ASCIIGridSnapshot?
        var placedLabels: [ASCIIPlacedLabel] = []
        var visualVariance = 0.0
        var imageWidth = 0
        var imageHeight = 0
        var luminance: [UInt8] = []
        var luminanceW = 0
        var luminanceH = 0
        var contourObservations: [WorldObservation] = []

        let requested = inspectorOverride ?? params.representationMode
        let asciiConfig = ASCIIGridConfig(
            columns: params.asciiColumns ?? 80,
            rows: params.asciiRows ?? 40
        )
        let density = RepresentationDensityPolicy()
        let detail = density.detailLevel(for: params.plannerTier, override: params.detailLevel)

        let needsCapture = shouldCaptureImage(
            requested: requested,
            axCount: compact.roots.count,
            includeOCR: params.includeOCRFallback
        )

        if #available(macOS 14.0, *), needsCapture, let capture = await captureFrontWindowImage() {
            try Task.checkCancellation()
            guard bundleID == NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { throw CancellationError() }
            imageWidth = capture.image.width
            imageHeight = capture.image.height
            let (samples, w, h) = VisionImageProcessing.luminanceSamples(from: capture.image)
            luminance = samples
            luminanceW = w
            luminanceH = h
            visualVariance = ASCIIGridRenderer.visualVariance(samples: samples)
            let dirty = worldSession.dirtyTracker.observe(samples: samples, width: w, height: h)

            gridSnapshot = gridRenderer.render(samples: samples, width: w, height: h, config: asciiConfig)

            let runHeavyVision = dirty.isEmpty || dirty.contains(where: { worldSession.dirtyTracker.shouldRunVisionWork(for: $0) })
            if runHeavyVision {
                if params.includeOCRFallback
                    || requested == .ocrLayout
                    || requested == .hybrid
                    || requested == .objectList
                    || requested == .auto
                {
                    ocrLayoutLines = await WindowVisionOCR.recognizeLayout(in: capture.image)
                    ocrElements = ocrLayoutLines.prefix(80).enumerated().map { index, line in
                        let point = capture.logicalMapper((line.normX + line.normW / 2) * Double(imageWidth),
                                                          (line.normY + line.normH / 2) * Double(imageHeight))
                        return ScreenDSLElement(index: index + 1, kind: "ocr", label: line.text,
                                                logicalX: Int(point.x), logicalY: Int(point.y), source: .ocr)
                    }
                    placedLabels = placedLabelsOnGrid(
                        from: ocrLayoutLines,
                        imageWidth: imageWidth,
                        imageHeight: imageHeight,
                        config: asciiConfig
                    )
                }
                if #available(macOS 11.0, *),
                   requested == .objectList || requested == .auto || requested == .hybrid || compact.roots.count < 8
                {
                    let regions = await VisionContourRegions.detect(in: capture.image)
                    contourObservations = regions.enumerated().compactMap { idx, region -> WorldObservation? in
                        let hash = regionHash(samples: samples, width: w, height: h, region: region)
                        let scrubber = SecurityScrubber()
                        guard scrubber.shouldCacheRegion(isSecure: false, label: "region\(idx + 1)", kind: "contour") else {
                            return nil
                        }
                        if let cached = worldSession.regionCache.lookup(hash: hash) {
                            return WorldObservation(
                                kind: cached.kind,
                                label: cached.label ?? "region\(idx + 1)",
                                geometry: WorldGeometry(x: region.normX, y: region.normY, w: region.normW, h: region.normH),
                                confidence: cached.confidence,
                                source: "cache",
                                idPrefix: "O"
                            )
                        }
                        worldSession.regionCache.store(
                            hash: hash,
                            region: CachedVisualRegion(label: nil, kind: "contour", confidence: 0.7)
                        )
                        return WorldObservation(
                            kind: "contour",
                            label: "region\(idx + 1)",
                            geometry: WorldGeometry(x: region.normX, y: region.normY, w: region.normW, h: region.normH),
                            confidence: 0.7,
                            source: "contour",
                            idPrefix: "O"
                        )
                    }
                }
            }
        }

        try Task.checkCancellation()
        let ocrChars = ocrLayoutLines.reduce(0) { $0 + $1.text.count }
            + ocrElements.reduce(0) { $0 + $1.label.count }
        let signals = AdaptiveScreenSignals(
            axInteractiveCount: compact.roots.count,
            ocrLineCount: max(ocrLayoutLines.count, ocrElements.count),
            ocrCharacterCount: ocrChars,
            visualVariance: visualVariance,
            bundleID: bundleID,
            windowTitle: raw.windowTitle,
            preferVisionFallback: params.preferVisionFallback
        )

        var observations = WorldObservationFactory.fromAXNodes(compact.roots, windowWidth: size.width, windowHeight: size.height)
        observations.append(contentsOf: WorldObservationFactory.fromOCRLines(ocrLayoutLines))
        observations.append(contentsOf: contourObservations)

        var previewBuilder = worldSession.builder
        let previewModel = previewBuilder.update(
            sequence: worldSession.sequence + 1,
            appName: raw.appName,
            windowTitle: raw.windowTitle,
            observations: observations
        )
        let objectEntries = ObjectListSerializer.fromWorldEntities(
            previewModel.entities,
            windowWidth: size.width,
            windowHeight: size.height
        )

        let input = MatrixFrameAssembler.Input(
            requestedMode: requested,
            perAppOverride: MatrixModeSettingsStore.perAppOverride(bundleID: bundleID),
            signals: signals,
            appName: raw.appName,
            windowTitle: raw.windowTitle,
            windowSize: size,
            axNodes: compact.roots,
            ocrElements: ocrElements,
            ocrLayoutLines: ocrLayoutLines,
            grid: gridSnapshot,
            previousGrid: lastGridSnapshot,
            previousAXSnapshot: lastAXSnapshot,
            placedLabels: placedLabels,
            dslQueryMode: params.mode,
            asciiConfig: asciiConfig,
            objectListEntries: objectEntries,
            detailLevel: detail,
            includeAsciiWithObjectList: detail != .overview
        )

        let output = assembler.assemble(input)
        lastOutput = output
        lastAXSnapshot = output.axSnapshot
        if let gridSnapshot {
            lastGridSnapshot = gridSnapshot
        }

        let windowBounds = LogicalRect(minX: 0, minY: 0, width: Double(size.width), height: Double(size.height))
        let worldFrame = worldOrchestrator.buildFrame(
            session: &worldSession,
            appName: raw.appName,
            windowTitle: raw.windowTitle,
            observations: observations,
            representationBody: output.textFrame,
            tier: params.plannerTier,
            detailOverride: params.detailLevel,
            inspectEntityID: params.inspectEntityID,
            luminanceSamples: luminance.isEmpty ? nil : luminance,
            sampleWidth: luminanceW,
            sampleHeight: luminanceH,
            bundleID: bundleID,
            windowBounds: windowBounds
        )
        lastWorldFrame = worldFrame

        let combined = worldFrame.combinedText
        return BotScreenDSLResult(
            mode: params.mode.rawValue,
            dsl: combined,
            elementCount: worldFrame.worldModel.entities.count,
            usedOCRFallback: output.usedOCRFallback,
            isDiff: output.isDiff || worldFrame.streamKind == .delta,
            representationMode: output.resolvedMode.rawValue,
            requestedRepresentationMode: output.requestedMode.rawValue,
            byteEstimate: combined.utf8.count,
            tokenEstimate: TokenEstimator.estimateTokens(text: combined),
            worldStreamKind: worldFrame.streamKind.rawValue,
            worldSequence: worldFrame.worldStream.sequence,
            worldBaseSequence: worldFrame.worldStream.baseSequence,
            cacheHitRate: worldFrame.cacheHitRate,
            worldSnapshotID: worldSession.lastSnapshot?.snapshotID ?? ""
        )
    }

    public var currentSnapshotStamp: SnapshotStamp? { worldSession.lastSnapshot }

    public func frontWindowBounds() -> LogicalRect {
        let size = windowSizeEstimate()
        return LogicalRect(minX: 0, minY: 0, width: Double(size.width), height: Double(size.height))
    }

    public func zoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool = false) async throws -> ZoomInspectResult {
        let size = windowSizeEstimate()
        let box = params.box
        let crop = NormalizedCoords999.pixelCrop(box: box, windowWidth: size.width, windowHeight: size.height, maxSide: 320)
        guard #available(macOS 14.0, *) else {
            return ZoomInspectResult(objectLines: [], ocrLines: [], cropWidth: crop.width, cropHeight: crop.height)
        }
        guard let capture = await captureFrontWindowImage() else {
            return ZoomInspectResult(objectLines: [], ocrLines: [], cropWidth: crop.width, cropHeight: crop.height)
        }
        guard let cropped = VisionImageProcessing.crop(capture.image, rect: crop) else {
            return ZoomInspectResult(objectLines: [], ocrLines: [], cropWidth: crop.width, cropHeight: crop.height)
        }
        let ocrLayout = await WindowVisionOCR.recognizeLayout(in: cropped)
        let scrubber = SecurityScrubber()
        let ocrLines = ocrLayout.compactMap { line -> String? in
            let t = scrubber.scrubSecrets(in: line.text)
            guard !t.isEmpty, !scrubber.containsSecretPattern(t) else { return nil }
            let b = Box999(
                x1: Int(line.normX * 999),
                y1: Int(line.normY * 999),
                x2: Int((line.normX + line.normW) * 999),
                y2: Int((line.normY + line.normH) * 999)
            )
            return "OCR \"\(ScreenDSLSerializer.escapeQuoted(t))\" [\(b.x1),\(b.y1),\(b.x2),\(b.y2)]"
        }
        var objectLines: [String] = []
        if #available(macOS 11.0, *) {
            let regions = await VisionContourRegions.detect(in: cropped, maxRegions: 12)
            for (i, region) in regions.enumerated() {
                let b = Box999(
                    x1: Int(region.normX * 999),
                    y1: Int(region.normY * 999),
                    x2: Int((region.normX + region.normW) * 999),
                    y2: Int((region.normY + region.normH) * 999)
                )
                objectLines.append("O\(i + 1)|contour|region\(i + 1)|[\(b.x1),\(b.y1),\(b.x2),\(b.y2)]|0.70")
            }
        }
        var jpegB64: String?
        if includeJPEG, let data = VisionImageProcessing.jpegData(from: cropped, quality: 0.72) {
            jpegB64 = data.base64EncodedString()
        }
        return ZoomInspectResult(
            objectLines: objectLines,
            ocrLines: ocrLines,
            cropWidth: crop.width,
            cropHeight: crop.height,
            jpegBase64: jpegB64
        )
    }

    public func quickWorldSnapshot() -> ScreenWorldModel {
        let raw = axReader.frontmostAppTree() ?? AXCompactTree(appName: "Unknown", roots: [])
        let compact = AXTreeCompactor().compact(tree: raw)
        let size = windowSizeEstimate()
        let observations = WorldObservationFactory.fromAXNodes(compact.roots, windowWidth: size.width, windowHeight: size.height)
        return worldSession.builder.update(
            sequence: worldSession.sequence,
            appName: raw.appName,
            windowTitle: raw.windowTitle,
            observations: observations
        )
    }

    public func summarizeActionChange(action: VoiceAction, targetEntityID: String?, before: ScreenWorldModel, after: ScreenWorldModel) -> String {
        actionObserver.summarize(action: action, targetEntityID: targetEntityID, before: before, after: after)
    }

    public func logicalPoint(forDSLIndex index: Int) -> LogicalPoint? {
        registry?.logicalPoint(forIndex: index)
    }

    private func shouldCaptureImage(requested: VisualRepresentationMode, axCount: Int, includeOCR: Bool) -> Bool {
        switch requested {
        case .asciiSpatial, .hybrid, .visionFallback, .ocrLayout, .objectList:
            return true
        case .auto:
            return true
        case .accessibility:
            return includeOCR && axCount < 8
        }
    }

    private func regionHash(samples: [UInt8], width: Int, height: Int, region: VisionContourRegions.Region) -> UInt64 {
        let x0 = max(0, Int(region.normX * Double(width)))
        let y0 = max(0, Int(region.normY * Double(height)))
        let x1 = min(width, Int((region.normX + region.normW) * Double(width)))
        let y1 = min(height, Int((region.normY + region.normH) * Double(height)))
        guard x1 > x0, y1 > y0 else { return 0 }
        var crop: [UInt8] = []
        for y in y0..<y1 {
            crop.append(contentsOf: samples[(y * width + x0)..<(y * width + x1)])
        }
        let cw = x1 - x0
        let ch = y1 - y0
        return VisualRegionCache.hash(samples: crop, width: cw, height: ch)
    }

    private func windowSizeEstimate() -> (width: Int, height: Int) {
        if let screen = NSScreen.main {
            return (Int(screen.frame.width), Int(screen.frame.height))
        }
        return (1440, 900)
    }

    private struct WindowCapture {
        var image: CGImage
        var logicalMapper: @Sendable (Double, Double) -> LogicalPoint
    }

    @available(macOS 14.0, *)
    private func captureFrontWindowImage() async -> WindowCapture? {
        let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let content, let window = frontmostWindow(in: content) else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            return nil
        }
        let frame = window.frame
        let mapper: @Sendable (Double, Double) -> LogicalPoint = { px, py in
            LogicalPoint(x: frame.minX + px * frame.width / Double(image.width), y: frame.minY + py * frame.height / Double(image.height))
        }
        return WindowCapture(image: image, logicalMapper: mapper)
    }

    private func frontmostWindow(in content: SCShareableContent) -> SCWindow? {
        guard !AccessibilityReader.protectedAppInFront,
              let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let windows = content.windows.filter {
            $0.owningApplication?.processID == app.processIdentifier && $0.isOnScreen && $0.frame.width > 80 && $0.windowLayer == 0
        }
        if let title = axReader.frontmostAppTree(maxDepth: 0)?.windowTitle, !title.isEmpty {
            return windows.first { $0.title == title }
        }
        return windows.count == 1 ? windows.first : nil
    }

    private func placedLabelsOnGrid(
        from lines: [OCRLayoutLine],
        imageWidth: Int,
        imageHeight: Int,
        config: ASCIIGridConfig
    ) -> [ASCIIPlacedLabel] {
        lines.prefix(40).map { line in
            let cx = (line.normX + line.normW / 2) * Double(imageWidth)
            let cy = (line.normY + line.normH / 2) * Double(imageHeight)
            let cell = gridRenderer.mapImagePointToGrid(
                imageX: cx,
                imageY: cy,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                config: config
            )
            return ASCIIPlacedLabel(col: cell.col, row: cell.row, text: String(line.text.prefix(48)))
        }
    }
}
