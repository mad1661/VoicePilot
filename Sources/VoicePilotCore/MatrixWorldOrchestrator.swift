import Foundation

public struct ScreenWorldSession: Sendable {
    public var builder = ScreenWorldModelBuilder()
    public var encoder = KeyframeDeltaEncoder()
    public var dirtyTracker = DirtyRegionTracker()
    public var regionCache = VisualRegionCache()
    public var sequence: Int = 0
    public var snapshotMonotonic: Int = 0
    public var lastSnapshot: SnapshotStamp?
    public var lastAppName: String = ""
    public var lastWindowTitle: String?

    public init() {}
}

public struct MatrixWorldFrame: Equatable, Sendable {
    public var combinedText: String
    public var worldStream: KeyframeDeltaEncoder.EncodeResult
    public var worldModel: ScreenWorldModel
    public var representationBody: String
    public var cacheHitRate: Double
    public var dirtyQuadrants: Set<Int>
    public var streamKind: WorldStreamKind

    public init(
        combinedText: String,
        worldStream: KeyframeDeltaEncoder.EncodeResult,
        worldModel: ScreenWorldModel,
        representationBody: String,
        cacheHitRate: Double,
        dirtyQuadrants: Set<Int>,
        streamKind: WorldStreamKind
    ) {
        self.combinedText = combinedText
        self.worldStream = worldStream
        self.worldModel = worldModel
        self.representationBody = representationBody
        self.cacheHitRate = cacheHitRate
        self.dirtyQuadrants = dirtyQuadrants
        self.streamKind = streamKind
    }
}

public struct MatrixWorldOrchestrator: Sendable {
    private let density = RepresentationDensityPolicy()

    public init() {}

    public mutating func buildFrame(
        session: inout ScreenWorldSession,
        appName: String,
        windowTitle: String?,
        observations: [WorldObservation],
        representationBody: String,
        tier: PlannerModelTier,
        detailOverride: DetailLevel?,
        inspectEntityID: String?,
        luminanceSamples: [UInt8]?,
        sampleWidth: Int,
        sampleHeight: Int,
        forceKeyframe: Bool = false,
        bundleID: String? = nil,
        windowBounds: LogicalRect? = nil
    ) -> MatrixWorldFrame {
        let sceneChanged = appName != session.lastAppName || windowTitle != session.lastWindowTitle
        if sceneChanged {
            session.builder.reset(appName: appName, windowTitle: windowTitle)
            session.encoder = KeyframeDeltaEncoder()
        }
        session.lastAppName = appName
        session.lastWindowTitle = windowTitle
        session.sequence += 1

        var dirty = Set<Int>()
        if let luminanceSamples, sampleWidth > 0, sampleHeight > 0 {
            dirty = session.dirtyTracker.observe(samples: luminanceSamples, width: sampleWidth, height: sampleHeight)
        } else {
            dirty = Set(0..<session.dirtyTracker.quadrantHashes.count)
        }

        let detail = density.detailLevel(for: tier, override: detailOverride)
        let rawModel = session.builder.update(
            sequence: session.sequence,
            appName: appName,
            windowTitle: windowTitle,
            observations: observations
        )
        session.snapshotMonotonic += 1
        let bounds = windowBounds ?? LogicalRect(minX: 0, minY: 0, width: 1440, height: 900)
        let stamp = SnapshotClickLock().makeStamp(
            monotonic: session.snapshotMonotonic,
            sequence: session.sequence,
            appName: appName,
            bundleID: bundleID,
            windowBounds: bounds
        )
        session.lastSnapshot = stamp

        var pruned = session.builder.prune(rawModel, level: detail)
        pruned.snapshotID = stamp.snapshotID
        let stream = session.encoder.encode(
            current: pruned,
            sceneChanged: sceneChanged || forceKeyframe,
            detail: detail,
            inspectEntityID: inspectEntityID
        )

        var combined = "SNAP \(stamp.snapshotID) seq=\(stamp.sequence)\n\(stream.text)\n--- REP ---\n\(representationBody)"
        if density.includeSetOfMarkHint(for: tier, averageConfidence: averageConfidence(pruned)) {
            combined += "\nSOM_HINT numbered crops available via capture_window zoom"
        }

        return MatrixWorldFrame(
            combinedText: combined,
            worldStream: stream,
            worldModel: pruned,
            representationBody: representationBody,
            cacheHitRate: session.regionCache.hitRate,
            dirtyQuadrants: dirty,
            streamKind: stream.kind
        )
    }

    private func averageConfidence(_ model: ScreenWorldModel) -> Double {
        guard !model.entities.isEmpty else { return 1 }
        return model.entities.reduce(0.0) { $0 + $1.confidence } / Double(model.entities.count)
    }
}

public enum WorldObservationFactory: Sendable {
    public static func fromAXNodes(_ nodes: [AXCompactNode], windowWidth: Int, windowHeight: Int) -> [WorldObservation] {
        let w = max(1, Double(windowWidth))
        let h = max(1, Double(windowHeight))
        let scrubber = SecurityScrubber()
        return nodes.compactMap { node -> WorldObservation? in
            let rawLabel = (node.title ?? node.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard node.isSecure || !rawLabel.isEmpty else { return nil }
            let label = scrubber.scrubLabel(rawLabel, isSecure: node.isSecure, role: node.role)
            let frame = node.frame
            let geo: WorldGeometry
            if let frame {
                geo = WorldGeometry(
                    x: frame.x / w,
                    y: frame.y / h,
                    w: max(0.01, frame.width / w),
                    h: max(0.01, frame.height / h)
                )
            } else {
                geo = WorldGeometry(x: 0, y: 0, w: 0.05, h: 0.05)
            }
            return WorldObservation(
                kind: scrubber.scrubKind(node.role.lowercased(), isSecure: node.isSecure, role: node.role),
                label: label,
                geometry: geo,
                confidence: node.isEnabled ? 0.9 : 0.4,
                source: "ax",
                idPrefix: "E",
                isSecure: node.isSecure
            )
        }
    }

    public static func fromOCRLines(_ lines: [OCRLayoutLine], prefix: String = "O") -> [WorldObservation] {
        let scrubber = SecurityScrubber()
        return lines.compactMap { line in
            let text = scrubber.scrubSecrets(in: line.text)
            guard !text.isEmpty, !scrubber.containsSecretPattern(text) else { return nil }
            return WorldObservation(
                kind: "text",
                label: text,
                geometry: WorldGeometry(x: line.normX, y: line.normY, w: line.normW, h: line.normH),
                confidence: 0.82,
                source: "ocr",
                idPrefix: prefix,
                isSecure: false
            )
        }
    }
}