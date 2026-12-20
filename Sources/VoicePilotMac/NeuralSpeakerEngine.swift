import CoreML
import Foundation
import VoicePilotCore

/// Layer 2: Native Swift CoreML speaker-embedding engine backed by WeSpeaker CAM++ (512-dim, 16 kHz, 80-dim Kaldi Fbank).
/// 100% local, offline, zero Python at runtime, runs on Apple Neural Engine / CPU in ~4-10 ms.
public final class NeuralSpeakerEngine: @unchecked Sendable {
    public static let shared = NeuralSpeakerEngine()
    public static let embeddingDim = 512
    public static let modelResourceName = "WeSpeakerCAMPP"

    private let lock = NSLock()
    private var model: MLModel?
    private var loadAttempted = false

    public var isAvailable: Bool {
        loadedModel() != nil
    }

    public static func locateModelURL() -> URL? {
        if let url = Bundle.main.url(forResource: modelResourceName, withExtension: "mlmodelc") {
            return url
        }
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Models/\(modelResourceName).mlmodelc"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: modelResourceName, withExtension: "mlmodelc") {
            return url
        }
        if let url = Bundle.module.resourceURL?.appendingPathComponent("Models/\(modelResourceName).mlmodelc"),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        #endif
        let appSupport = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/VoicePilot/models/\(modelResourceName).mlmodelc")
        if FileManager.default.fileExists(atPath: appSupport.path) {
            return appSupport
        }
        return nil
    }

    private func loadedModel() -> MLModel? {
        lock.lock()
        defer { lock.unlock() }
        if loadAttempted { return model }
        loadAttempted = true
        guard let url = Self.locateModelURL() else {
            DebugLog.shared.log("voice", "neural speaker model not found; falling back to legacy acoustic scorer")
            return nil
        }
        do {
            let config = MLModelConfiguration()
            config.computeUnits = .cpuAndNeuralEngine
            model = try MLModel(contentsOf: url, configuration: config)
            DebugLog.shared.log("voice", "loaded neural speaker model: \(url.lastPathComponent)")
        } catch {
            DebugLog.shared.log("voice", "failed to load neural speaker model: \(error.localizedDescription)")
            model = nil
        }
        return model
    }

    /// Extracts an L2-normalized 512-dim speaker embedding from mono PCM audio at any sample rate.
    /// Returns nil if the model is unavailable or audio has insufficient speech.
    public func embed(_ samples: [Float], sampleRate: Double) -> (embedding: [Float], latencyMs: Double)? {
        guard let model = loadedModel() else { return nil }
        let t0 = CFAbsoluteTimeGetCurrent()
        let chunks = KaldiFbank.extractChunks(samples, sampleRate: sampleRate)
        guard !chunks.isEmpty else { return nil }

        var accum = [Float](repeating: 0, count: Self.embeddingDim)
        var validChunks = 0

        for chunk in chunks {
            guard chunk.count == KaldiFbank.chunkFrames * KaldiFbank.numMelBins else { continue }
            guard let arr = try? MLMultiArray(
                shape: [1, NSNumber(value: KaldiFbank.chunkFrames), NSNumber(value: KaldiFbank.numMelBins)],
                dataType: .float32
            ) else { continue }
            let dst = arr.dataPointer.bindMemory(to: Float.self, capacity: chunk.count)
            chunk.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    dst.update(from: base, count: chunk.count)
                }
            }
            guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["feats": MLFeatureValue(multiArray: arr)]),
                  let out = try? model.prediction(from: provider),
                  let embs = out.featureValue(for: "embs")?.multiArrayValue,
                  embs.count >= Self.embeddingDim else { continue }

            var vec = [Float](repeating: 0, count: Self.embeddingDim)
            if embs.dataType == .float32 {
                let p = embs.dataPointer.bindMemory(to: Float.self, capacity: Self.embeddingDim)
                for i in 0..<Self.embeddingDim { vec[i] = p[i] }
            } else {
                for i in 0..<Self.embeddingDim { vec[i] = embs[i].floatValue }
            }
            let norm = KaldiFbank.l2Normalize(vec)
            for i in 0..<Self.embeddingDim { accum[i] += norm[i] }
            validChunks += 1
        }

        guard validChunks > 0 else { return nil }
        let finalEmb = KaldiFbank.l2Normalize(accum)
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        return (finalEmb, ms)
    }
}
