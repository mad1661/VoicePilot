import Foundation

/// Secret-scrubbed rolling debug log at ~/Library/Logs/VoicePilot/voicepilot.log.
/// Rotates at ~2 MB, keeps voicepilot.1.log ... voicepilot.3.log.
public final class DebugLog: @unchecked Sendable {
    // Replays and tests can isolate their logs without changing the running app's log.
    @TaskLocal public static var shared = DebugLog()

    private let queue = DispatchQueue(label: "com.voicepilot.debuglog")
    private let scrubber = SecurityScrubber()
    private let directory: URL
    private let maxBytes: UInt64
    private let keep: Int
    private let formatter: ISO8601DateFormatter

    public init(directory: URL? = nil, maxBytes: UInt64 = 2_000_000, keep: Int = 3) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.directory = directory ?? home.appendingPathComponent("Library/Logs/VoicePilot", isDirectory: true)
        self.maxBytes = maxBytes
        self.keep = keep
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone.current
        self.formatter = f
    }

    public var fileURL: URL { directory.appendingPathComponent("voicepilot.log") }

    private func rotatedURL(_ index: Int) -> URL {
        directory.appendingPathComponent("voicepilot.\(index).log")
    }

    public func log(_ category: String, _ message: String) {
        let stamp = formatter.string(from: Date())
        let clean = scrubber.scrubSecrets(in: message)
            .replacingOccurrences(of: String(UnicodeScalar(13)), with: " ")
            .replacingOccurrences(of: String(UnicodeScalar(10)), with: " | ")
        let line = "\(stamp) [\(category)] \(clean)" + String(UnicodeScalar(10))
        queue.async { [self] in append(line) }
    }

    /// Blocks until queued lines are on disk (used by tests and shutdown paths).
    public func flush() {
        queue.sync {}
    }

    public func tail(lines: Int = 200) -> String {
        flush()
        guard let data = try? Data(contentsOf: fileURL), let text = String(data: data, encoding: .utf8) else { return "" }
        let all = text.split(separator: "\n", omittingEmptySubsequences: true)
        return all.suffix(max(1, lines)).joined(separator: "\n")
    }

    private func append(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = fileURL
        let size = ((try? fm.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.uint64Value ?? 0
        if size + UInt64(line.utf8.count) > maxBytes { rotate() }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(line.utf8))
    }

    private func rotate() {
        let fm = FileManager.default
        try? fm.removeItem(at: rotatedURL(keep))
        if keep >= 2 {
            for i in stride(from: keep - 1, through: 1, by: -1) {
                let src = rotatedURL(i)
                if fm.fileExists(atPath: src.path) {
                    try? fm.moveItem(at: src, to: rotatedURL(i + 1))
                }
            }
        }
        if fm.fileExists(atPath: fileURL.path) {
            try? fm.moveItem(at: fileURL, to: rotatedURL(1))
        }
    }
}
