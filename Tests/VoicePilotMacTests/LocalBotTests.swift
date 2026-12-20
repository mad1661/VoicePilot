import XCTest
import VoicePilotCore
@testable import VoicePilotMac

final class LocalBotTests: XCTestCase {
    func testSessionDurations() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertNil(BotDuration.manual.deadline(from: start, minutes: 20))
        XCTAssertEqual(BotDuration.quarter.deadline(from: start, minutes: 20), start.addingTimeInterval(900))
        XCTAssertEqual(BotDuration.hour.deadline(from: start, minutes: 20), start.addingTimeInterval(3600))
        XCTAssertEqual(BotDuration.fourHours.deadline(from: start, minutes: 20), start.addingTimeInterval(14400))
        XCTAssertEqual(BotDuration.custom.deadline(from: start, minutes: 101), start.addingTimeInterval(6060))
        XCTAssertEqual(BotDuration.custom.deadline(from: start, minutes: 0), start.addingTimeInterval(60))
    }

    func testClosedVocabulary() {
        for args in [[], ["status","other"], ["type","secret"], ["perform_action"], ["menu"], ["click","a\nb"], ["screenshot"], ["get_logs"]] {
            XCTAssertNil(LocalBotCommand(args))
        }
        XCTAssertEqual(LocalBotCommand(["menu","New","Note"])?.label, "New Note")
        XCTAssertEqual(LocalBotCommand(["point","New Note"])?.verb,.point)
    }

    @MainActor func testLocalChannelCanDisconnect() async throws {
        let channel = LocalBotChannel()
        let name = "com.voicepilot.test." + UUID().uuidString
        let command = try XCTUnwrap(LocalBotCommand(["status"]))
        try channel.listen(name:name) { request in "test-" + request.verb.rawValue }
        let reply = await Task.detached { command.send(to:name) }.value
        XCTAssertEqual(reply,"test-status")
        channel.close()
        let after = await Task.detached { command.send(to:name) }.value
        XCTAssertNil(after)
    }
}
