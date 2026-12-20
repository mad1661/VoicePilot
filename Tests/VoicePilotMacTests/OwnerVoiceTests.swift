import XCTest
import AVFoundation
@testable import VoicePilotMac
import VoicePilotCore

final class OwnerVoiceTests: XCTestCase {
    // Synthetic voiced test frames with changing fundamental and harmonic envelope.
    // These are signal-processing checks, not accuracy measurements on people.
    private func fixture(_ hz: Double, rate: Int = 16000, variant: Double = 0) -> [Float] {
        var phase = 0.0
        return (0..<(rate * 2)).map { i in
            let t = Double(i) / Double(rate)
            phase += (hz + 9 * sin(8*t + variant)) * 2 * Double.pi / Double(rate)
            let base = 0.13 * sin(phase) + 0.072 * sin(2*phase)
            return Float(base + 0.05 * sin(5*phase) + 0.03 * sin(9*phase))
        }
    }

    private func profile() throws -> Voiceprint {
        let refs = try (0..<3).map { i in
            try XCTUnwrap(OwnerVoice.enrollmentSample(fixture(125, variant: Double(i)), rate: 16000))
        }
        return .init(features: refs.flatMap { $0 }, sampleRate: 8000)
    }

    func testRejectsSilenceAndInsufficientEvidence() throws {
        let p = try profile()
        for samples in [[], [Float.nan], [Float](repeating: 0, count: 32000), Array(fixture(125).prefix(800))] {
            XCTAssertEqual(OwnerVoice.score(samples, rate: 16000, profile: p), 0)
            XCTAssertNil(OwnerVoice.enrollmentSample(samples, rate: 16000))
        }
        XCTAssertFalse(OwnerVoice.valid(.init(features: Array(repeating: 0, count: 24), sampleRate: 16000)))
        XCTAssertFalse(OwnerVoice.valid(.init(features: Array(repeating: .nan, count: 51), sampleRate: 8000)))
    }

    func testCrossRateAndDifferentVoiceFixture() throws {
        let p = try profile()
        XCTAssertGreaterThanOrEqual(OwnerVoice.score(fixture(127, rate: 48000, variant: 0.3), rate: 48000, profile: p), 0.72)
        XCTAssertLessThan(OwnerVoice.score(fixture(211), rate: 16000, profile: p), 0.72)
        XCTAssertLessThan(OwnerVoice.score(fixture(125) + fixture(211), rate: 16000, profile: p), 0.72)
        XCTAssertLessThan(OwnerVoice.score(fixture(211) + fixture(125), rate: 16000, profile: p), 0.72)
    }

    func testEachRecognitionRequestNeedsNewAudio() throws {
        let segment = VoiceSegment()
        let f = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 256))
        buffer.frameLength = 256
        buffer.floatChannelData![0].initialize(repeating: 0.1, count: 256)
        segment.append(buffer, rate: 16000)
        XCTAssertEqual(segment.take().0.count, 256)
        XCTAssertTrue(segment.take().0.isEmpty)
        segment.append(buffer, rate: 16000)
        segment.append(buffer, rate: 48000)
        XCTAssertTrue(segment.take().0.isEmpty)
    }

    @MainActor func testOwnerFilterBlocksUnverifiedLiveTransport() async {
        let live = LiveStreamSessionController()
        live.ownerFilterActive = { true }
        live.start()
        guard case .error(let message) = live.state else { return XCTFail("Must not stream") }
        XCTAssertTrue(message.contains("voice filtering"))
    }
}

extension OwnerVoiceTests {
    func testMultipleProfilesRequireExplicitAccessAndSurviveRestart() throws {
        var roster = SpeakerRoster()
        let p = try profile()
        let second = try XCTUnwrap(OwnerVoice.enrollmentSample(fixture(211), rate: 16000))
        let other = Voiceprint(features: second + second + second, sampleRate: 8000)
        try roster.add("Mark", print: p)
        try roster.add("Guest", print: other)
        XCTAssertThrowsError(try roster.add(" mark ", print: other))
        let mark = roster.people[0].id, guest = roster.people[1].id
        XCTAssertTrue(roster.match(fixture(125), rate: 16000).accepted(at: 0.72))
        XCTAssertFalse(roster.match(fixture(211), rate: 16000).accepted(at: 0.72))
        roster.allow(guest, enabled: true)
        XCTAssertTrue(roster.match(fixture(211), rate: 16000).accepted(at: 0.72))
        XCTAssertTrue(roster.match(fixture(125), rate: 16000).accepted(at: 0.72))
        roster.allow(guest, enabled: true, exclusive: true)
        XCTAssertFalse(roster.match(fixture(125), rate: 16000).accepted(at: 0.72))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("voiceprint.json")
        try roster.save(at: url)
        XCTAssertEqual(try SpeakerRoster.read(at: url), roster)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int, 0o600)
        roster.remove(guest)
        XCTAssertFalse(roster.hasAllowed)
        XCTAssertEqual(roster.people.first?.id, mark)
        roster.remove(mark)
        XCTAssertFalse(roster.hasAllowed)
        XCTAssertFalse(roster.match(fixture(125), rate: 16000).accepted(at: 0.72))
    }

    func testAmbiguousSpeakerAndBadProfileDataFailClosed() throws {
        var roster = SpeakerRoster()
        let p = try profile()
        try roster.add("Owner", print: p)
        try roster.add("Similar", print: p)
        XCTAssertFalse(roster.match(fixture(125), rate: 16000).accepted(at: 0.72))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("broken".utf8).write(to: file)
        XCTAssertThrowsError(try SpeakerRoster.read(at: file))
        try JSONEncoder().encode(Voiceprint(features: [0, 1], sampleRate: 16000)).write(to: file)
        XCTAssertFalse(try SpeakerRoster.read(at: file).hasAllowed)
    }
}

extension OwnerVoiceTests {
    @MainActor func testLiveReviewPausesCommandsAndCannotOverwritePendingAction() async {
        let coordinator = VoicePilotCoordinator(startDesktopServices: false)
        coordinator.uxSettings.micMuted = false
        let send = VoiceAction(kind: .clickTarget, parameters: ["label":"Send"])
        coordinator.liveStream.requestReview?(send)
        XCTAssertEqual(coordinator.pendingConfirmation, send)
        XCTAssertTrue(coordinator.liveStream.isPausedOrMuted())
        coordinator.liveStream.requestReview?(.init(kind: .clickPoint, parameters: ["label":"Delete"]))
        XCTAssertEqual(coordinator.pendingConfirmation, send)
        coordinator.pendingConfirmation = nil
        XCTAssertFalse(coordinator.liveStream.isPausedOrMuted())
    }
}

extension OwnerVoiceTests {
    func testShortOwnerCommandsScoreAndPassRelaxedDefault() throws {
        let p = try profile()
        // ~0.3 s and ~0.5 s of voicing: short commands must get a real score, not 0.
        for seconds in [0.3, 0.5] {
            let clip = Array(fixture(127, variant: 0.3).prefix(Int(16000 * seconds)))
            let e = OwnerVoice.evaluate(clip, rate: 16000, profile: p)
            XCTAssertGreaterThanOrEqual(e.voicedFrames, OwnerVoice.minVoicedFrames)
            XCTAssertGreaterThanOrEqual(e.score, 0.64, "short owner clip of \(seconds)s")
        }
        XCTAssertEqual(OwnerVoice.minVoicedFrames, 5)
    }

    func testDifferentVoiceAndMixedSpeakersStillRejectedAtNewDefault() throws {
        let p = try profile()
        for hz in [150.0, 170.0, 190.0, 211.0] {
            XCTAssertLessThan(OwnerVoice.score(fixture(hz), rate: 16000, profile: p), 0.64, "\(hz) Hz")
        }
        XCTAssertLessThan(OwnerVoice.score(fixture(125) + fixture(211), rate: 16000, profile: p), 0.64)
        XCTAssertLessThan(OwnerVoice.score(fixture(211) + fixture(125), rate: 16000, profile: p), 0.64)
    }

    @MainActor func testDefaultStrictnessIsRelaxedAndKeepsOnlyMyVoice() {
        let key = "ownerThresholdV2"
        let saved = UserDefaults.standard.object(forKey: key)
        defer { if let saved { UserDefaults.standard.set(saved, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.removeObject(forKey: key)
        let c = VoicePilotCoordinator(startDesktopServices: false)
        XCTAssertEqual(c.speakerThreshold, 0.64, accuracy: 0.0001)
        XCTAssertEqual(VoicePilotCoordinator.defaultSpeakerThreshold, 0.64)
    }
}
