import Foundation

public enum AnnotationKind: String, Codable, Sendable, CaseIterable {
    case pointer
    case circle
    case box
    case callout
}

public enum AnnotationColor: String, Codable, Sendable, CaseIterable {
    case nhraRed
    case black
    case white

    public var hexRGB: String {
        switch self {
        case .nhraRed: return "#CC0000"
        case .black: return "#000000"
        case .white: return "#FFFFFF"
        }
    }
}

/// On-screen teaching overlay spec anchored to normalized 0…999 space or a world-model entity id.
public struct AnnotationSpec: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var kind: AnnotationKind
    public var label: String?
    public var color: AnnotationColor
    public var entityID: String?
    public var box999: Box999?

    public init(
        id: String = UUID().uuidString,
        kind: AnnotationKind,
        label: String? = nil,
        color: AnnotationColor = .nhraRed,
        entityID: String? = nil,
        box999: Box999? = nil
    ) {
        self.id = id
        self.kind = kind
        self.label = label
        self.color = color
        self.entityID = entityID
        self.box999 = box999
    }

    /// Compact single-line serialization for traces/tests.
    public func serializedLine() -> String {
        var parts: [String] = [kind.rawValue]
        if let entityID, !entityID.isEmpty {
            parts.append("id=\(entityID)")
        }
        if let box999 {
            parts.append("box=[\(box999.x1),\(box999.y1),\(box999.x2),\(box999.y2)]")
        }
        if let label, !label.isEmpty {
            parts.append("label=\"\(ScreenDSLSerializer.escapeQuoted(label))\"")
        }
        parts.append("color=\(color.rawValue)")
        return parts.joined(separator: "|")
    }

    public static func parseLine(_ line: String) -> AnnotationSpec? {
        let pieces = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard let kindStr = pieces.first, let kind = AnnotationKind(rawValue: kindStr) else { return nil }
        var entityID: String?
        var box: Box999?
        var label: String?
        var color: AnnotationColor = .nhraRed
        for piece in pieces.dropFirst() {
            if piece.hasPrefix("id=") {
                entityID = String(piece.dropFirst(3))
            } else if piece.hasPrefix("box=[") {
                let inner = piece.dropFirst(5).dropLast()
                let nums = inner.split(separator: ",").compactMap { Int($0) }
                if nums.count == 4 {
                    box = Box999(x1: nums[0], y1: nums[1], x2: nums[2], y2: nums[3])
                }
            } else if piece.hasPrefix("label=\"") {
                label = String(piece.dropFirst(7).dropLast())
            } else if piece.hasPrefix("color=") {
                color = AnnotationColor(rawValue: String(piece.dropFirst(6))) ?? .nhraRed
            }
        }
        return AnnotationSpec(kind: kind, label: label, color: color, entityID: entityID, box999: box)
    }
}

public struct AnnotationCommand: Codable, Equatable, Sendable {
    public var spec: AnnotationSpec
    public var replaceAll: Bool

    public init(spec: AnnotationSpec, replaceAll: Bool = false) {
        self.spec = spec
        self.replaceAll = replaceAll
    }
}

public final class AnnotationBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AnnotationSpec] = []

    public init() {}

    public func add(_ spec: AnnotationSpec, replaceAll: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        if replaceAll { items = [spec] } else { items.append(spec) }
        if items.count > 48 { items.removeFirst(items.count - 48) }
    }

    public func setAll(_ specs: [AnnotationSpec]) {
        lock.lock()
        defer { lock.unlock() }
        items = Array(specs.prefix(48))
    }

    public func clear() {
        lock.lock()
        defer { lock.unlock() }
        items = []
    }

    public func all() -> [AnnotationSpec] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}