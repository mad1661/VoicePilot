
import XCTest
@testable import VoicePilotCore

final class DebugLogTests: XCTestCase {
    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vp-debuglog-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testWritesScrubbedLine() throws {
        let dir = tempDir()
        let log = DebugLog(directory: dir)
        log.log("input", "typed prompt: my key is sk-ant-api03-test-1234567890 ok")
        log.flush()
        let text = try String(contentsOf: log.fileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("[input]"))
        XCTAssertTrue(text.contains("[REDACTED]"))
        XCTAssertFalse(text.contains("sk-ant-api03-test-1234567890"))
    }

    func testRotatesWhenOverLimit() throws {
        let dir = tempDir()
        let log = DebugLog(directory: dir, maxBytes: 600, keep: 2)
        for i in 0..<60 { log.log("test", "line number \(i) --------------------------------") }
        log.flush()
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: dir.appendingPathComponent("voicepilot.1.log").path))
        XCTAssertFalse(fm.fileExists(atPath: dir.appendingPathComponent("voicepilot.3.log").path))
        let size = (try fm.attributesOfItem(atPath: log.fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertLessThanOrEqual(size, 700)
    }

    func testTailReturnsLastLines() {
        let dir = tempDir()
        let log = DebugLog(directory: dir)
        for i in 0..<10 { log.log("t", "entry \(i)") }
        let tail = log.tail(lines: 3)
        XCTAssertEqual(tail.split(separator: "\n").count, 3)
        XCTAssertTrue(tail.contains("entry 9"))
        XCTAssertFalse(tail.contains("entry 6"))
    }
}
