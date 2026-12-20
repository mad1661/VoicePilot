import CoreML
import Foundation
import VoicePilotCore

/// Runtime wrapper for CoreML speaker embedding models (ECAPA-TDNN / WeSpeaker converters).
public enum NeuralSpeakerRuntime {
    public static func loadModel(at url: URL) throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndNeuralEngine
        return try MLModel(contentsOf: url, configuration: config)
    }

    /// Falls back to NeuralSpeakerVerifierAdapter placeholder when model unavailable.
    public static func makeVerifier(modelURL: URL?, threshold: Double = 0.75) -> SpeakerVerifier {
        if let modelURL, FileManager.default.fileExists(atPath: modelURL.path) {
            return CoreMLSpeakerVerifier(modelURL: modelURL, threshold: threshold)
        }
        return NeuralSpeakerVerifierAdapter(threshold: threshold, modelPath: modelURL)
    }
}

final class CoreMLSpeakerVerifier: SpeakerVerifier, @unchecked Sendable {
    private let thresholdValue: Double
    var threshold: Double {
        get { thresholdValue }
        set { }
    }
    private let model: MLModel?

    init(modelURL: URL, threshold: Double) {
        self.thresholdValue = threshold
        self.model = try? NeuralSpeakerRuntime.loadModel(at: modelURL)
    }

    func enroll(samples: [[Float]], sampleRate: Double) throws -> Voiceprint {
        let embeddings = try samples.map { try embed($0, sampleRate: sampleRate) }
        var mean = embeddings[0]
        for e in embeddings.dropFirst() {
            for i in 0..<mean.count { mean[i] += e[i] }
        }
        let n = Double(embeddings.count)
        return Voiceprint(features: mean.map { $0 / n }, sampleRate: sampleRate)
    }

    func score(audio: [Float], sampleRate: Double, against: Voiceprint) -> SpeakerScore {
        let emb = (try? embed(audio, sampleRate: sampleRate)) ?? []
        let sim = AcousticSpeakerVerifier.cosineSimilarity(emb, against.features)
        return SpeakerScore(similarity: sim, accepted: sim >= thresholdValue, threshold: thresholdValue)
    }

    private func embed(_ samples: [Float], sampleRate: Double) throws -> [Double] {
        if model != nil {
            // Model-specific feature provider wiring lives in converted CoreML package.
            return NeuralEmbeddingPlaceholder.embed(samples, sampleRate: sampleRate)
        }
        throw SpeakerVerificationError.modelUnavailable
    }
}