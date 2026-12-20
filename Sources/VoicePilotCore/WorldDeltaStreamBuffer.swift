import Foundation

public struct WorldDeltaStreamEntry: Codable, Equatable, Sendable {
    public var sequence: Int
    public var kind: WorldStreamKind
    public var line: String
    public var capturedAt: Date

    public init(sequence: Int, kind: WorldStreamKind, line: String, capturedAt: Date = Date()) {
        self.sequence = sequence
        self.kind = kind
        self.line = line
        self.capturedAt = capturedAt
    }
}

/// Rolling compact KEYFRAME/DELTA text stream for planner awareness without video frames.
public struct WorldDeltaStreamBuffer: Sendable {
    public var capacity: Int
    private var entries: [WorldDeltaStreamEntry] = []
    private var immutableKeyframePrefix: String?
    public private(set) var lastSequence: Int = 0

    public init(capacity: Int = 32) {
        self.capacity = max(1, capacity)
    }

    public mutating func ingest(worldStreamText: String, kind: WorldStreamKind, sequence: Int) {
        lastSequence = sequence
        let trimmed = worldStreamText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if kind == .keyframe {
            immutableKeyframePrefix = extractKeyframeBlock(from: trimmed)
        }

        let compact: String
        if kind == .delta {
            compact = compactDeltaLines(from: trimmed)
        } else {
            compact = trimmed
        }

        entries.append(WorldDeltaStreamEntry(sequence: sequence, kind: kind, line: compact))
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
    }

    public func rollingPlannerAppendix(maxBytes: Int = 12_000) -> String {
        var lines: [String] = ["WORLD_DELTA_STREAM"]
        if let prefix = immutableKeyframePrefix, !prefix.isEmpty {
            lines.append("CACHED_KEYFRAME_PREFIX")
            lines.append(prefix)
        }
        for entry in entries.suffix(capacity) {
            lines.append("\(entry.kind.rawValue.uppercased()) seq=\(entry.sequence) \(entry.line)")
        }
        var body = lines.joined(separator: "\n")
        if body.utf8.count > maxBytes {
            body = String(body.prefix(maxBytes)) + "\n…"
        }
        return body
    }

    public func snapshotEntries() -> [WorldDeltaStreamEntry] {
        entries
    }

    private func extractKeyframeBlock(from text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("KEYFRAME") }) else { return text }
        var end = start + 1
        while end < lines.count, !lines[end].hasPrefix("DELTA"), !lines[end].hasPrefix("--- REP ---") {
            end += 1
        }
        return lines[start..<end].joined(separator: "\n")
    }

    private func compactDeltaLines(from text: String) -> String {
        text.split(separator: "\n")
            .map(String.init)
            .filter { $0.hasPrefix("GONE ") || $0.hasPrefix("+") || $0.hasPrefix("~") || $0.hasPrefix("DELTA") }
            .joined(separator: "\n")
    }
}