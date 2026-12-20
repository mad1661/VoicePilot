import Foundation

public struct ObjectListEntry: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var kind: String
    public var box999: Box999
    public var confidence: Double
    public var source: String

    public init(id: String, label: String, kind: String, box999: Box999, confidence: Double, source: String) {
        self.id = id
        self.label = label
        self.kind = kind
        self.box999 = box999
        self.confidence = confidence
        self.source = source
    }
}

public struct ObjectListSerializer: Sendable {
    private let scrubber = SecurityScrubber()

    public init() {}

    public func render(header: String, entries: [ObjectListEntry], detail: DetailLevel, includeAsciiOverview: Bool, asciiOverview: String?) -> String {
        var lines = [header, "OBJECT_TABLE id|kind|label|box999|conf|src"]
        let cap: Int
        switch detail {
        case .overview: cap = 16
        case .standard: cap = 48
        case .detailed: cap = 160
        }
        for ent in entries.prefix(cap) {
            let isSecure = ent.kind == "secure_field"
            let safe = scrubber.scrubLabel(ent.label, isSecure: isSecure, role: ent.kind)
            let safeQuoted = ScreenDSLSerializer.escapeQuoted(safe)
            let b = ent.box999
            lines.append("\(ent.id)|\(ent.kind)|\(safeQuoted)|[\(b.x1),\(b.y1),\(b.x2),\(b.y2)]|\(String(format: "%.2f", ent.confidence))|\(ent.source)")
        }
        if includeAsciiOverview, let asciiOverview, !asciiOverview.isEmpty, detail != .overview {
            lines.append("--- ASCII_DEBUG ---")
            lines.append(asciiOverview)
        }
        return lines.joined(separator: "\n")
    }

    public static func fromWorldEntities(_ entities: [WorldEntity], windowWidth: Int, windowHeight: Int) -> [ObjectListEntry] {
        let scrubber = SecurityScrubber()
        return entities.map { ent in
            ObjectListEntry(
                id: ent.id,
                label: scrubber.scrubSecrets(in: ent.label),
                kind: ent.kind,
                box999: NormalizedCoords999.box999(from: ent.geometry),
                confidence: ent.confidence,
                source: ent.source
            )
        }
    }
}