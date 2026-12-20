import Foundation

public struct DirtyRegionTracker: Sendable {
    public var quadrantHashes: [UInt64]
    public private(set) var dirtyMask: UInt8

    public init(quadrants: Int = 4) {
        quadrantHashes = [UInt64](repeating: 0, count: max(1, quadrants))
        dirtyMask = 0x0F
    }

  /// Returns quadrant indices that changed since last observation.
    public mutating func observe(samples: [UInt8], width: Int, height: Int) -> Set<Int> {
        guard width > 0, height > 0, samples.count >= width * height else {
            dirtyMask = 0x0F
            return Set(0..<quadrantHashes.count)
        }
        var dirty = Set<Int>()
        let n = quadrantHashes.count
        for q in 0..<n {
            let hash = Self.quadrantFingerprint(samples: samples, width: width, height: height, quadrant: q, total: n)
            if q < quadrantHashes.count, quadrantHashes[q] != hash {
                dirty.insert(q)
                quadrantHashes[q] = hash
            }
        }
        dirtyMask = dirty.reduce(UInt8(0)) { $0 | (1 << UInt8($1)) }
        if dirty.isEmpty { return [] }
        return dirty
    }

    public func shouldRunVisionWork(for quadrant: Int) -> Bool {
        (dirtyMask & (1 << UInt8(quadrant))) != 0
    }

    private static func quadrantFingerprint(samples: [UInt8], width: Int, height: Int, quadrant: Int, total: Int) -> UInt64 {
        let cols = 2
        let rows = max(1, total / cols)
        let qx = quadrant % cols
        let qy = quadrant / cols
        let x0 = qx * width / cols
        let x1 = (qx + 1) * width / cols
        let y0 = qy * height / rows
        let y1 = (qy + 1) * height / rows
        var sum = 0
        var count = 0
        for y in y0..<y1 {
            for x in x0..<x1 {
                sum += Int(samples[y * width + x])
                count += 1
            }
        }
        let avg = count > 0 ? UInt64(sum / count) : 0
        return (avg << 32) ^ UInt64(count)
    }
}

public enum WorldStreamKind: String, Codable, Sendable {
    case keyframe
    case delta
}

public struct KeyframeDeltaEncoder: Sendable {
    public var lastKeyframe: ScreenWorldModel?
    public var keyframeEvery: Int

    public init(keyframeEvery: Int = 12) {
        self.keyframeEvery = keyframeEvery
    }

    public struct EncodeResult: Equatable, Sendable {
        public var kind: WorldStreamKind
        public var text: String
        public var sequence: Int
        public var baseSequence: Int?
    }

    public mutating func encode(
        current: ScreenWorldModel,
        sceneChanged: Bool,
        detail: DetailLevel,
        inspectEntityID: String? = nil
    ) -> EncodeResult {
        let model: ScreenWorldModel
        if let inspectEntityID {
            model = ScreenWorldModelBuilder.inspectRegion(id: inspectEntityID, in: current)
        } else {
            model = current
        }

        let forceKeyframe = sceneChanged
            || lastKeyframe == nil
            || lastKeyframe?.appName != model.appName
            || lastKeyframe?.windowTitle != model.windowTitle
            || (model.sequence % keyframeEvery == 0)

        if forceKeyframe {
            lastKeyframe = model
            let body = ScreenWorldModelSerializer.render(model, level: detail)
            let snap = model.snapshotID.isEmpty ? "" : " \(model.snapshotID)"
            return EncodeResult(
                kind: .keyframe,
                text: "KEYFRAME seq=\(model.sequence) base=\(model.sequence)\(snap)\n\(body)",
                sequence: model.sequence,
                baseSequence: model.sequence
            )
        }

        guard let base = lastKeyframe else {
            lastKeyframe = model
            let body = ScreenWorldModelSerializer.render(model, level: detail)
            return EncodeResult(
                kind: .keyframe,
                text: "KEYFRAME seq=\(model.sequence)\n\(body)",
                sequence: model.sequence,
                baseSequence: model.sequence
            )
        }

        let deltaText = buildDelta(base: base, current: model, detail: detail)
        lastKeyframe = model
        return EncodeResult(
            kind: .delta,
            text: "DELTA seq=\(model.sequence) base=\(base.sequence)\n\(deltaText)",
            sequence: model.sequence,
            baseSequence: base.sequence
        )
    }

    private func buildDelta(base: ScreenWorldModel, current: ScreenWorldModel, detail: DetailLevel) -> String {
        let baseMap = Dictionary(uniqueKeysWithValues: base.entities.map { ($0.id, $0) })
        let currentMap = Dictionary(uniqueKeysWithValues: current.entities.map { ($0.id, $0) })
        var lines: [String] = []

        for (id, ent) in currentMap where baseMap[id] == nil {
            lines.append("+\(formatEntity(ent))")
        }
        for id in baseMap.keys where currentMap[id] == nil {
            lines.append("GONE id=\(id)")
        }
        var shifts: [(id: String, dx: Double, dy: Double)] = []
        for (id, cur) in currentMap {
            guard let old = baseMap[id] else { continue }
            let dx = cur.geometry.x - old.geometry.x
            let dy = cur.geometry.y - old.geometry.y
            if abs(dx) > 0.002 || abs(dy) > 0.002 {
                shifts.append((id, dx, dy))
            }
            if cur.label != old.label || cur.kind != old.kind {
                lines.append("~changed \(id) kind=\(cur.kind) label=\"\(ScreenDSLSerializer.escapeQuoted(cur.label))\"")
            }
        }

        if let translate = uniformTranslate(shifts: shifts) {
            lines.append(String(format: "~translate dx=%.3f dy=%.3f count=%d", translate.dx, translate.dy, shifts.count))
            for s in shifts {
                lines.append(String(format: "~moved %@ dx=%.3f dy=%.3f", s.id, s.dx, s.dy))
            }
        } else {
            for s in shifts {
                lines.append(String(format: "~moved %@ dx=%.3f dy=%.3f", s.id, s.dx, s.dy))
            }
        }

        if detail != .overview {
            for rel in current.relations where !base.relations.contains(rel) {
                lines.append("REL \(rel.fromID) \(rel.relation) \(rel.toID)")
            }
        }

        if lines.isEmpty {
            lines.append("(unchanged)")
        }
        return lines.joined(separator: "\n")
    }

    private func uniformTranslate(shifts: [(id: String, dx: Double, dy: Double)]) -> (dx: Double, dy: Double)? {
        guard shifts.count >= 3 else { return nil }
        let dx0 = shifts[0].dx
        let dy0 = shifts[0].dy
        let tol = 0.004
        let uniform = shifts.allSatisfy { abs($0.dx - dx0) < tol && abs($0.dy - dy0) < tol }
        return uniform ? (dx0, dy0) : nil
    }

    private func formatEntity(_ ent: WorldEntity) -> String {
        "+" + ScreenWorldModelSerializer.compactEntityLine(ent)
    }
}