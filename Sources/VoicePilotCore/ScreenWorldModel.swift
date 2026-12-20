import Foundation

public struct WorldGeometry: Codable, Equatable, Sendable {
    /// Normalized top-left origin in window space (0…1).
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    public var centerX: Double { x + w / 2 }
    public var centerY: Double { y + h / 2 }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }

    public func iou(with other: WorldGeometry) -> Double {
        let ix0 = max(x, other.x)
        let iy0 = max(y, other.y)
        let ix1 = min(maxX, other.maxX)
        let iy1 = min(maxY, other.maxY)
        let iw = max(0, ix1 - ix0)
        let ih = max(0, iy1 - iy0)
        let inter = iw * ih
        let union = w * h + other.w * other.h - inter
        guard union > 1e-9 else { return 0 }
        return inter / union
    }

    public func contains(_ other: WorldGeometry) -> Bool {
        other.x >= x && other.y >= y && other.maxX <= maxX && other.maxY <= maxY
    }
}

public struct WorldEntity: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: String
    public var label: String
    public var geometry: WorldGeometry
    public var confidence: Double
    public var source: String

    public init(id: String, kind: String, label: String, geometry: WorldGeometry, confidence: Double, source: String) {
        self.id = id
        self.kind = kind
        self.label = label
        self.geometry = geometry
        self.confidence = confidence
        self.source = source
    }
}

public struct SpatialRelation: Codable, Equatable, Sendable {
    public var fromID: String
    public var relation: String
    public var toID: String

    public init(fromID: String, relation: String, toID: String) {
        self.fromID = fromID
        self.relation = relation
        self.toID = toID
    }
}

public struct ScreenWorldModel: Codable, Equatable, Sendable {
    public var sequence: Int
    public var snapshotID: String
    public var appName: String
    public var windowTitle: String?
    public var entities: [WorldEntity]
    public var relations: [SpatialRelation]

    public init(
        sequence: Int,
        snapshotID: String = "",
        appName: String,
        windowTitle: String?,
        entities: [WorldEntity],
        relations: [SpatialRelation]
    ) {
        self.sequence = sequence
        self.snapshotID = snapshotID
        self.appName = appName
        self.windowTitle = windowTitle
        self.entities = entities
        self.relations = relations
    }
}

public struct WorldObservation: Equatable, Sendable {
    public var kind: String
    public var label: String
    public var geometry: WorldGeometry
    public var confidence: Double
    public var source: String
    public var idPrefix: String
    public var isSecure: Bool

    public init(
        kind: String,
        label: String,
        geometry: WorldGeometry,
        confidence: Double,
        source: String,
        idPrefix: String = "E",
        isSecure: Bool = false
    ) {
        self.kind = kind
        self.label = label
        self.geometry = geometry
        self.confidence = confidence
        self.source = source
        self.idPrefix = idPrefix
        self.isSecure = isSecure
    }
}

/// Stable-ID world model across frames.
public struct ScreenWorldModelBuilder: Sendable {
    private var counters: [String: Int] = [:]
    private var previous: [WorldEntity] = []
    public private(set) var lastModel: ScreenWorldModel?

    public init() {}

    public mutating func reset(appName: String, windowTitle: String?) {
        counters = [:]
        previous = []
        lastModel = ScreenWorldModel(sequence: 0, appName: appName, windowTitle: windowTitle, entities: [], relations: [])
    }

    public mutating func update(
        sequence: Int,
        appName: String,
        windowTitle: String?,
        observations: [WorldObservation]
    ) -> ScreenWorldModel {
        var entities: [WorldEntity] = []
        entities.reserveCapacity(observations.count)
        var usedPrevious = Set<String>()

        let scrubber = SecurityScrubber()
        for obs in observations {
            let normLabel = scrubber.scrubLabel(obs.label, isSecure: obs.isSecure, role: obs.kind).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            let match = previous
                .filter { !usedPrevious.contains($0.id) }
                .map { ent -> (WorldEntity, Double) in
                    let score = matchScore(observation: obs, entity: ent, normLabel: normLabel)
                    return (ent, score)
                }
                .max(by: { $0.1 < $1.1 })

            let id: String
            if let match, match.1 >= 0.62 {
                id = match.0.id
                usedPrevious.insert(id)
            } else {
                id = allocateID(prefix: obs.idPrefix)
            }

            entities.append(
                WorldEntity(
                    id: id,
                    kind: scrubber.scrubKind(obs.kind, isSecure: obs.isSecure, role: obs.kind),
                    label: scrubber.scrubLabel(obs.label, isSecure: obs.isSecure, role: obs.kind),
                    geometry: obs.geometry,
                    confidence: obs.confidence,
                    source: obs.source
                )
            )
        }

        let relations = Self.computeRelations(entities: entities)
        let model = ScreenWorldModel(
            sequence: sequence,
            snapshotID: "",
            appName: appName,
            windowTitle: windowTitle,
            entities: entities,
            relations: relations
        )
        previous = entities
        lastModel = model
        return model
    }

    public static func inspectRegion(id: String, in model: ScreenWorldModel) -> ScreenWorldModel {
        guard let root = model.entities.first(where: { $0.id == id }) else { return model }
        let inner = model.entities.filter { $0.id != id && root.geometry.contains($0.geometry) }
        let ids = Set(inner.map(\.id) + [id])
        let rels = model.relations.filter { ids.contains($0.fromID) && ids.contains($0.toID) }
        return ScreenWorldModel(
            sequence: model.sequence,
            snapshotID: model.snapshotID,
            appName: model.appName,
            windowTitle: model.windowTitle,
            entities: [root] + inner,
            relations: rels
        )
    }

    public func prune(_ model: ScreenWorldModel, level: DetailLevel, policy: RepresentationDensityPolicy = RepresentationDensityPolicy()) -> ScreenWorldModel {
        let cap = policy.maxEntities(for: level)
        let sorted = model.entities.sorted { $0.confidence > $1.confidence }
        let kept = Array(sorted.prefix(cap))
        let ids = Set(kept.map(\.id))
        let relCap = policy.maxRelations(for: level)
        let rels = model.relations.filter { ids.contains($0.fromID) && ids.contains($0.toID) }.prefix(relCap)
        return ScreenWorldModel(
            sequence: model.sequence,
            snapshotID: model.snapshotID,
            appName: model.appName,
            windowTitle: model.windowTitle,
            entities: kept,
            relations: Array(rels)
        )
    }

    private mutating func allocateID(prefix: String) -> String {
        let next = (counters[prefix] ?? 0) + 1
        counters[prefix] = next
        return "\(prefix)\(next)"
    }

    private func matchScore(observation: WorldObservation, entity: WorldEntity, normLabel: String) -> Double {
        let entLabel = entity.label.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        var score = observation.geometry.iou(with: entity.geometry)
        if observation.kind == entity.kind { score += 0.15 }
        if normLabel == entLabel { score += 0.25 }
        else if !normLabel.isEmpty, !entLabel.isEmpty, (normLabel.contains(entLabel) || entLabel.contains(normLabel)) {
            score += 0.1
        }
        if observation.source == entity.source { score += 0.05 }
        return min(1, score)
    }

    private static func computeRelations(entities: [WorldEntity]) -> [SpatialRelation] {
        var relations: [SpatialRelation] = []
        for i in 0..<entities.count {
            for j in (i + 1)..<entities.count {
                let a = entities[i]
                let b = entities[j]
                if a.geometry.contains(b.geometry) {
                    relations.append(SpatialRelation(fromID: b.id, relation: "inside", toID: a.id))
                    continue
                }
                if b.geometry.contains(a.geometry) {
                    relations.append(SpatialRelation(fromID: a.id, relation: "inside", toID: b.id))
                    continue
                }
                if a.geometry.maxX <= b.geometry.x + 0.002 {
                    relations.append(SpatialRelation(fromID: a.id, relation: "leftOf", toID: b.id))
                } else if b.geometry.maxX <= a.geometry.x + 0.002 {
                    relations.append(SpatialRelation(fromID: b.id, relation: "leftOf", toID: a.id))
                }
                if a.geometry.maxY <= b.geometry.y + 0.002 {
                    relations.append(SpatialRelation(fromID: a.id, relation: "above", toID: b.id))
                } else if b.geometry.maxY <= a.geometry.y + 0.002 {
                    relations.append(SpatialRelation(fromID: b.id, relation: "above", toID: a.id))
                }
            }
        }
        return relations
    }
}

public enum ScreenWorldModelSerializer: Sendable {
    public static func render(_ model: ScreenWorldModel, level: DetailLevel) -> String {
        var lines = ["WORLD seq=\(model.sequence) \(model.appName)"]
        if !model.snapshotID.isEmpty {
            lines[0] += " \(model.snapshotID)"
        }
        if let t = model.windowTitle, !t.isEmpty {
            lines[0] += " | \"\(ScreenDSLSerializer.escapeQuoted(t))\""
        }
        lines.append("DETAIL \(level.rawValue)")
        lines.append("ENTITY_TABLE id|kind|label|box999|conf")
        for ent in model.entities {
            let safe = ScreenDSLSerializer.escapeQuoted(ent.label)
            let box = NormalizedCoords999.box999(from: ent.geometry)
            lines.append("\(ent.id)|\(ent.kind)|\(safe)|[\(box.x1),\(box.y1),\(box.x2),\(box.y2)]|\(String(format: "%.2f", ent.confidence))")
        }
        if level != .overview {
            for rel in model.relations {
                lines.append("REL \(rel.fromID) \(rel.relation) \(rel.toID)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public static func compactEntityLine(_ ent: WorldEntity) -> String {
        let box = NormalizedCoords999.box999(from: ent.geometry)
        let safe = ScreenDSLSerializer.escapeQuoted(ent.label)
        return "\(ent.id)|\(ent.kind)|\(safe)|[\(box.x1),\(box.y1),\(box.x2),\(box.y2)]|\(String(format: "%.2f", ent.confidence))"
    }
}