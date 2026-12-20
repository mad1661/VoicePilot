import AVFoundation
import Foundation

@MainActor
public final class SpokenRepliesController {
    private let synthesizer = AVSpeechSynthesizer()
    private let gate = SpeechGateDelegate()

    final class SpeechGateDelegate: NSObject, AVSpeechSynthesizerDelegate {
        func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
            MicrophoneCapture.ttsSpeakingUntil = .distantFuture
        }
        func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            MicrophoneCapture.ttsSpeakingUntil = Date().addingTimeInterval(0.4)
        }
        func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            MicrophoneCapture.ttsSpeakingUntil = Date().addingTimeInterval(0.4)
        }
    }

    public init() { synthesizer.delegate = gate }

    public func speak(_ text: String, enabled: Bool) {
        guard enabled else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.volume = 1.0
        synthesizer.speak(utterance)
    }

    public func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        MicrophoneCapture.ttsSpeakingUntil = Date().addingTimeInterval(0.4)
    }
}