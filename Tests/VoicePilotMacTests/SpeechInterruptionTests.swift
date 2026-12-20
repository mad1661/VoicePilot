import XCTest
import VoicePilotCore
@testable import VoicePilotMac

private final class TestSpeechSession: SessionSpeechTranscribing {
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onSessionRestart: ((String) -> Void)?
    var rotations = 0
    var running = false

    func start() { running = true }
    func stop() { running = false }
    func rotateSession(reason: String) {
        rotations += 1
        onSessionRestart?(reason)
    }
}

@MainActor
final class SpeechInterruptionTests: XCTestCase {
    private func withSession(_ check: @MainActor (VoicePilotCoordinator, TestSpeechSession) async -> Void) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let log = DebugLog(directory: directory)
        defer {
            log.flush()
            try? FileManager.default.removeItem(at: directory)
        }
        try await DebugLog.$shared.withValue(log) {
            let coordinator = VoicePilotCoordinator(startDesktopServices: false)
            let session = TestSpeechSession()
            try coordinator.startListening(speech: session)
            defer { coordinator.stopListening() }
            coordinator.uxSettings.micMuted = false
            coordinator.ownerAccepted = true
            await check(coordinator, session)
        }
    }

    func testManualStopDropsPendingSpeechAndKeepsListening() async throws {
        try await withSession { coordinator, session in
            session.onPartial?("Thanks")
            XCTAssertTrue(coordinator.isHearingSpeech)
            coordinator.stopCurrentTask()
            XCTAssertFalse(coordinator.isHearingSpeech)
            XCTAssertEqual(session.rotations, 1)
            XCTAssertTrue(session.running)

            // A final delivered just before Stop must not cancel the next utterance.
            session.onFinal?("Cancel that")
            coordinator.stopCurrentTask()
            session.onPartial?("Thank you")
            await Task.yield()
            XCTAssertTrue(coordinator.isHearingSpeech)
            XCTAssertEqual(coordinator.liveTranscript, "Thank you")
            XCTAssertEqual(session.rotations, 2)
        }
    }

    func testSpokenStopFinishesInOneSession() async throws {
        try await withSession { coordinator, session in
            session.onPartial?("Stop")
            XCTAssertEqual(coordinator.statusLine, "Stopped. Still listening")
            session.onPartial?("Stop that")
            session.onFinal?("Stop that please")
            XCTAssertEqual(session.rotations, 0)
            session.rotateSession(reason: "session final")
            await Task.yield()
            XCTAssertFalse(DebugLog.shared.tail().contains("utterance end"))
            XCTAssertEqual(coordinator.statusLine, "Stopped. Still listening")
            XCTAssertFalse(coordinator.isHearingSpeech)
            XCTAssertTrue(coordinator.isListening)
        }
    }
}

extension SpeechInterruptionTests {
    func testSpokenNextOnceThenAnotherCommand() async throws {
        try await withSession { coordinator, session in
            coordinator.uxSettings.guideMeEnabled = false
            var pressed = [String]()
            coordinator.buttonResolver = { request,_ in
                .found(.init(title:request.label,point:.zero,source:"fixture",valid:{true},press:{pressed.append(request.label);return true}))
            }
            session.onPartial?("Next")
            try? await Task.sleep(for:.milliseconds(650))
            XCTAssertEqual(pressed,["next"])
            XCTAssertEqual(session.rotations,1)
            session.onPartial?("Learn")
            session.onFinal?("Learn more")
            try? await Task.sleep(for:.milliseconds(250))
            XCTAssertEqual(pressed,["next","learn more"])
            session.onPartial?("Next")
            coordinator.stopCurrentTask()
            try? await Task.sleep(for:.milliseconds(450))
            XCTAssertEqual(pressed,["next","learn more"])
        }
    }
}
