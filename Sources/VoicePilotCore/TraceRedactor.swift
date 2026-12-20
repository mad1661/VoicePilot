import Foundation

public struct TraceRecord: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var spokenCommand: String
    public var frontmostApp: String
    public var compactAXElements: String
    public var actionJSON: String
    public var latencyMs: Int
    public var userAccepted: Bool?

    public init(
        timestamp: Date = Date(),
        spokenCommand: String,
        frontmostApp: String,
        compactAXElements: String,
        actionJSON: String,
        latencyMs: Int,
        userAccepted: Bool? = nil
    ) {
        self.timestamp = timestamp
        self.spokenCommand = spokenCommand
        self.frontmostApp = frontmostApp
        self.compactAXElements = compactAXElements
        self.actionJSON = actionJSON
        self.latencyMs = latencyMs
        self.userAccepted = userAccepted
    }
}

public struct TraceRedactor: Sendable {
    public init() {}

    public func redactAXJSON(_ json: String) -> String {
        guard let data = json.data(using: .utf8),
              var tree = try? JSONDecoder().decode(AXCompactTree.self, from: data) else {
            return json
        }
        tree.roots = tree.roots.map { redact(node: $0) }
        if let encoded = try? JSONEncoder().encode(tree) {
            return String(decoding: encoded, as: UTF8.self)
        }
        return json
    }

    private func redact(node: AXCompactNode) -> AXCompactNode {
        var n = node
        if n.isSecure {
            n.value = "[REDACTED]"
            if n.role.lowercased().contains("text") {
                n.title = n.title.map { _ in "[SECURE FIELD]" }
            }
        }
        n.children = n.children.map { redact(node: $0) }
        return n
    }

    public func redactCommand(_ command: String) -> String {
        let patterns = [
            #"(?i)\bpassword\s+is\s+\S+"#,
            #"(?i)\bpin\s+\d+"#,
        ]
        var result = command
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p) {
                let range = NSRange(result.startIndex..<result.endIndex, in: result)
                result = re.stringByReplacingMatches(in: result, range: range, withTemplate: "[REDACTED]")
            }
        }
        return result
    }
}

/// Append-only JSONL trace logger (file path injection for tests).
public struct TraceJSONLWriter: Sendable {
    public let url: URL
    private let redactor: TraceRedactor

    public init(url: URL, redactor: TraceRedactor = TraceRedactor()) {
        self.url = url
        self.redactor = redactor
    }

    public func append(_ record: TraceRecord) throws {
        var r = record
        let scrubber = SecurityScrubber()
        r.spokenCommand = scrubber.scrubSecrets(in: redactor.redactCommand(record.spokenCommand))
        r.compactAXElements = scrubber.scrubSecrets(in: redactor.redactAXJSON(record.compactAXElements))
        r.actionJSON = scrubber.scrubSecrets(in: record.actionJSON)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let line = try encoder.encode(r)
        let lineString = String(decoding: line, as: UTF8.self) + "\n"

        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        if fm.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            if let data = lineString.data(using: .utf8) {
                try handle.write(contentsOf: data)
            }
        } else {
            try lineString.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
