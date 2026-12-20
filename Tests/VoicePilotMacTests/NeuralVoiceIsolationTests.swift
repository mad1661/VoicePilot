import AVFoundation
import XCTest
@testable import VoicePilotCore
@testable import VoicePilotMac

final class NeuralVoiceIsolationTests: XCTestCase {
    // MARK: - Layer 1: System-Audio Bleed Gate

    private func burstSignal(sampleRate: Double, duration: Double, freq: Double, modFreq: Double, amp: Float) -> [Float] {
        let n = Int(sampleRate * duration)
        return (0..<n).map { i in
            let t = Double(i) / sampleRate
            let env = Float(max(0, sin(2 * .pi * modFreq * t)))
            return amp * env * Float(sin(2 * .pi * freq * t))
        }
    }

    func testBleedGateBlocksCorrelatedSpeakerBleed() {
        let sr = 8000.0
        let ref = burstSignal(sampleRate: sr, duration: 1.5, freq: 310, modFreq: 3.0, amp: 0.25)
        // Acoustic delay of 30 ms (240 samples) in raw mic, AEC knocks residual down to 15%.
        let delay = 240
        var rawMic = [Float](repeating: 0, count: ref.count)
        for i in delay..<ref.count { rawMic[i] = ref[i - delay] * 0.45 }
        let cleanedMic = rawMic.map { $0 * 0.15 }

        let res = SystemAudioBleedGate.evaluate(rawMic: rawMic, cleanedMic: cleanedMic, reference: ref, sampleRate: sr)
        XCTAssertTrue(res.isBleed, "Expected speaker bleed to be gated (corr=\(res.correlation), ratio=\(res.residualRatio))")
        XCTAssertGreaterThan(res.correlation, 0.70)
        XCTAssertLessThan(res.residualRatio, 0.30)
    }

    func testBleedGateAllowsBargeInOverYouTube() {
        let sr = 8000.0
        let ref = burstSignal(sampleRate: sr, duration: 1.5, freq: 280, modFreq: 2.3, amp: 0.12)
        // Independent strong near-end speech (different cadence/phase) survives AEC cleanly.
        let nearEnd = burstSignal(sampleRate: sr, duration: 1.5, freq: 145, modFreq: 5.7, amp: 0.30)
        let rawMic = zip(ref, nearEnd).map { $0 * 0.15 + $1 }
        let cleanedMic = nearEnd // AEC removes speaker component, near-end stays strong

        let res = SystemAudioBleedGate.evaluate(rawMic: rawMic, cleanedMic: cleanedMic, reference: ref, sampleRate: sr)
        XCTAssertFalse(res.isBleed, "Expected near-end barge-in to pass (corr=\(res.correlation), ratio=\(res.residualRatio))")
        XCTAssertGreaterThan(res.residualRatio, 0.70)
    }

    func testBleedGatePassesWhenSpeakersSilent() {
        let sr = 8000.0
        let ref = [Float](repeating: 0, count: Int(sr * 1.0))
        let speech = burstSignal(sampleRate: sr, duration: 1.0, freq: 150, modFreq: 4.0, amp: 0.20)
        let res = SystemAudioBleedGate.evaluate(rawMic: speech, cleanedMic: speech, reference: ref, sampleRate: sr)
        XCTAssertFalse(res.isBleed)
    }

    // MARK: - Layer 3: Multi-Clip Prototype Matching & Legacy Detection

    func testMultiClipClosestPrototypeMatching() {
        func unit(_ hot: Int, dim: Int = 8) -> [Float] {
            var v = [Float](repeating: 0, count: dim)
            v[hot] = 1
            return v
        }
        let protos = [unit(0), unit(1), unit(2), unit(3)]
        var live = [Float](repeating: 0, count: 8)
        live[2] = 0.95
        live[1] = 0.31225
        live = KaldiFbank.l2Normalize(live)

        let m = MultiClipMatcher.score(live: live, prototypes: protos)
        XCTAssertEqual(m.bestClipIndex, 2)
        XCTAssertGreaterThan(m.score, 0.85)
    }

    func testLegacyProfileDetectionAndUpgradeToNeural() throws {
        // Decode an old voiceprint.json without clipEmbeddings or modelVersion.
        let legacyJSON = """
        {"features":[\(Array(repeating: "0.1", count: 51).enumerated().map { $0.offset % 17 == 0 ? "6.8" : $0.element }.joined(separator: ","))],"sampleRate":8000,"enrolledAt":819418539.0}
        """
        let legacy = try JSONDecoder().decode(Voiceprint.self, from: Data(legacyJSON.utf8))
        XCTAssertTrue(legacy.isLegacy)
        XCTAssertFalse(legacy.isNeural)
        XCTAssertTrue(OwnerVoice.valid(legacy))

        var roster = SpeakerRoster()
        try roster.add("Mark", print: legacy)
        XCTAssertTrue(roster.hasLegacyProfiles)
        XCTAssertFalse(roster.hasNeuralProfiles)
        let id = roster.people[0].id
        XCTAssertTrue(roster.people[0].allowed)

        // Upgrade via upsert() to 4-clip neural profile.
        let clips = (0..<4).map { _ in KaldiFbank.l2Normalize([Float](repeating: 1, count: NeuralSpeakerEngine.embeddingDim)) }
        let neural = Voiceprint(
            features: [],
            sampleRate: 16000,
            clipEmbeddings: clips,
            modelVersion: MultiClipMatcher.neuralModelVersion
        )
        XCTAssertTrue(neural.isNeural)
        XCTAssertFalse(neural.isLegacy)
        XCTAssertTrue(OwnerVoice.valid(neural))

        try roster.upsert("Mark", print: neural, replacing: id)
        XCTAssertEqual(roster.people.count, 1)
        XCTAssertEqual(roster.people[0].id, id)
        XCTAssertTrue(roster.people[0].allowed)
        XCTAssertTrue(roster.hasNeuralProfiles)
        XCTAssertFalse(roster.hasLegacyProfiles)
    }

    // MARK: - Layer 2: Real CoreML WeSpeaker CAM++ Same-vs-Different Speaker Separation

    private func synthesize(voice: String, text: String) throws -> ([Float], Double) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("vp_test_\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        proc.arguments = ["-v", voice, "-o", url.path, "--data-format=LEF32@16000", text]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw XCTSkip("say voice \(voice) unavailable")
        }
        let file = try AVAudioFile(forReading: url)
        let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buf)
        let ch = buf.floatChannelData![0]
        return (Array(UnsafeBufferPointer(start: ch, count: Int(buf.frameLength))), file.processingFormat.sampleRate)
    }

    func testNeuralCoreMLModelSameVsDifferentSpeakerSeparation() throws {
        guard NeuralSpeakerEngine.shared.isAvailable else {
            throw XCTSkip("WeSpeakerCAMPP.mlmodelc not available in test bundle")
        }
        let engine = NeuralSpeakerEngine.shared
        let enrollTexts = ["Scroll down", "Click that", "Pause", "Open Safari and check YouTube"]
        var protos: [[Float]] = []
        for phrase in enrollTexts {
            let (s, r) = try synthesize(voice: "Daniel", text: phrase)
            let res = try XCTUnwrap(engine.embed(s, sampleRate: r))
            XCTAssertEqual(res.embedding.count, NeuralSpeakerEngine.embeddingDim)
            protos.append(res.embedding)
        }

        let (sameAudio, sameRate) = try synthesize(voice: "Daniel", text: "Click on Stilgar")
        let sameRes = try XCTUnwrap(engine.embed(sameAudio, sampleRate: sameRate))
        XCTAssertLessThan(sameRes.latencyMs, 60.0, "Neural inference should be fast (<60ms)")
        let sameMatch = MultiClipMatcher.score(live: sameRes.embedding, prototypes: protos)

        let (diffAudio, diffRate) = try synthesize(voice: "Samantha", text: "Open Safari and check YouTube")
        let diffRes = try XCTUnwrap(engine.embed(diffAudio, sampleRate: diffRate))
        let diffMatch = MultiClipMatcher.score(live: diffRes.embedding, prototypes: protos)

        XCTAssertGreaterThan(sameMatch.score, MultiClipMatcher.defaultNeuralThreshold,
                             "Same speaker should pass threshold (got \(sameMatch.score))")
        XCTAssertLessThan(diffMatch.score, MultiClipMatcher.defaultNeuralThreshold,
                          "Different speaker should be rejected (got \(diffMatch.score))")
        XCTAssertGreaterThan(sameMatch.score - diffMatch.score, 0.25,
                             "Same speaker (\(sameMatch.score)) must clearly separate from different speaker (\(diffMatch.score))")
    }
}
