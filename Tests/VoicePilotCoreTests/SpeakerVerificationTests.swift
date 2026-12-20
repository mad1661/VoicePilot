import XCTest
@testable import VoicePilotCore

final class SpeakerVerificationTests: XCTestCase {
    func testCosineIdentical() {
        let v = [1.0, 2.0, 3.0]
        XCTAssertEqual(AcousticSpeakerVerifier.cosineSimilarity(v, v), 1.0, accuracy: 0.0001)
    }

    func testEnrollAndScore() throws {
        let verifier = AcousticSpeakerVerifier(threshold: 0.5)
        let sample = syntheticVoice(440)
        let print = try verifier.enroll(samples: [sample, sample], sampleRate: 16_000)
        let score = verifier.score(audio: sample, sampleRate: 16_000, against: print)
        XCTAssertGreaterThan(score.similarity, 0.9)
        XCTAssertTrue(score.accepted)
        let other = syntheticVoice(180)
        let bad = verifier.score(audio: other, sampleRate: 16_000, against: print)
        XCTAssertLessThan(bad.similarity, score.similarity)
    }

    private func syntheticVoice(_ freq: Double) -> [Float] {
        (0..<16_000).map { i in
            Float(sin(2 * Double.pi * freq * Double(i) / 16_000))
        }
    }
}