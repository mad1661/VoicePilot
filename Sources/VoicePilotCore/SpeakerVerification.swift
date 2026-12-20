import Foundation

public struct Voiceprint: Codable, Equatable, Sendable {
    public var features: [Double]
    public var sampleRate: Double
    public var enrolledAt: Date
    public var clipEmbeddings: [[Float]]?
    public var modelVersion: String?

    public var isNeural: Bool {
        modelVersion == MultiClipMatcher.neuralModelVersion && (clipEmbeddings?.isEmpty == false)
    }

    public var isLegacy: Bool { !isNeural }

    public init(
        features: [Double] = [],
        sampleRate: Double = 16000,
        enrolledAt: Date = Date(),
        clipEmbeddings: [[Float]]? = nil,
        modelVersion: String? = nil
    ) {
        self.features = features
        self.sampleRate = sampleRate
        self.enrolledAt = enrolledAt
        self.clipEmbeddings = clipEmbeddings
        self.modelVersion = modelVersion
    }
}

public struct SpeakerScore: Equatable, Sendable {
    public var similarity: Double
    public var accepted: Bool
    public var threshold: Double

    public init(similarity: Double, accepted: Bool, threshold: Double) {
        self.similarity = similarity
        self.accepted = accepted
        self.threshold = threshold
    }
}

/// Pluggable speaker verification (on-device acoustic or CoreML adapter).
public protocol SpeakerVerifier: Sendable {
    var threshold: Double { get set }
    func enroll(samples: [[Float]], sampleRate: Double) throws -> Voiceprint
    func score(audio: [Float], sampleRate: Double, against: Voiceprint) -> SpeakerScore
}

/// MFCC-ish acoustic fingerprint: log-energy bands + pitch estimate + spectral centroid + ZCR.
public struct AcousticSpeakerVerifier: SpeakerVerifier, Sendable {
    public var threshold: Double

    public init(threshold: Double = 0.72) {
        self.threshold = threshold
    }

    public func enroll(samples: [[Float]], sampleRate: Double) throws -> Voiceprint {
        guard !samples.isEmpty else { throw SpeakerVerificationError.emptyEnrollment }
        var accum = [Double](repeating: 0, count: AcousticFeatureExtractor.featureCount)
        for s in samples {
            let f = AcousticFeatureExtractor.extract(from: s, sampleRate: sampleRate)
            for i in 0..<accum.count { accum[i] += f[i] }
        }
        let n = Double(samples.count)
        let mean = accum.map { $0 / n }
        return Voiceprint(features: mean, sampleRate: sampleRate)
    }

    public func score(audio: [Float], sampleRate: Double, against: Voiceprint) -> SpeakerScore {
        let f = AcousticFeatureExtractor.extract(from: audio, sampleRate: sampleRate)
        let sim = Self.cosineSimilarity(f, against.features)
        return SpeakerScore(similarity: sim, accepted: sim >= threshold, threshold: threshold)
    }

    public static func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        let denom = (na.squareRoot() * nb.squareRoot())
        guard denom > 1e-9 else { return 0 }
        return max(0, min(1, dot / denom))
    }
}

public enum SpeakerVerificationError: Error, Equatable {
    case emptyEnrollment
    case modelUnavailable
}

/// Adapter hook for CoreML / ONNX neural embeddings (loads external model at runtime).
public struct NeuralSpeakerVerifierAdapter: SpeakerVerifier, Sendable {
    public var threshold: Double
    public let modelPath: URL?

    public init(threshold: Double = 0.75, modelPath: URL? = nil) {
        self.threshold = threshold
        self.modelPath = modelPath
    }

    public func enroll(samples: [[Float]], sampleRate: Double) throws -> Voiceprint {
        // On macOS, VoicePilotMac.NeuralSpeakerVerifierRuntime swaps in CoreML when modelPath exists.
        guard modelPath != nil else { throw SpeakerVerificationError.modelUnavailable }
        var accum = [Double]()
        for s in samples {
            let emb = NeuralEmbeddingPlaceholder.embed(s, sampleRate: sampleRate)
            if accum.isEmpty { accum = emb }
            else {
                for i in 0..<accum.count { accum[i] += emb[i] }
            }
        }
        let n = Double(samples.count)
        return Voiceprint(features: accum.map { $0 / n }, sampleRate: sampleRate)
    }

    public func score(audio: [Float], sampleRate: Double, against: Voiceprint) -> SpeakerScore {
        let emb = NeuralEmbeddingPlaceholder.embed(audio, sampleRate: sampleRate)
        let sim = AcousticSpeakerVerifier.cosineSimilarity(emb, against.features)
        return SpeakerScore(similarity: sim, accepted: sim >= threshold, threshold: threshold)
    }
}

public enum NeuralEmbeddingPlaceholder {
    /// Deterministic pseudo-embedding for tests when no CoreML model is installed.
    public static func embed(_ samples: [Float], sampleRate: Double) -> [Double] {
        let base = AcousticFeatureExtractor.extract(from: samples, sampleRate: sampleRate)
        return base + base.map { $0 * 0.37 + 0.1 }
    }
}

public enum AcousticFeatureExtractor {
    public static let featureCount = 24

    public static func extract(from samples: [Float], sampleRate: Double) -> [Double] {
        guard !samples.isEmpty, sampleRate > 0 else {
            return [Double](repeating: 0, count: featureCount)
        }
        let frameSize = 512
        let hop = 256
        var frames: [[Float]] = []
        var i = 0
        while i + frameSize <= samples.count {
            frames.append(Array(samples[i..<(i + frameSize)]))
            i += hop
        }
        if frames.isEmpty {
            frames.append(samples + [Float](repeating: 0, count: max(0, frameSize - samples.count)))
        }

        var bandEnergies = [Double](repeating: 0, count: 12)
        var zcrSum = 0.0
        var centroidSum = 0.0
        var pitchSum = 0.0

        for frame in frames {
            zcrSum += zeroCrossingRate(frame)
            let mags = magnitudeSpectrum(frame)
            centroidSum += spectralCentroid(mags, sampleRate: sampleRate)
            pitchSum += estimatePitch(frame, sampleRate: sampleRate)
            let bands = melBands(mags, bands: 12)
            for b in 0..<12 { bandEnergies[b] += bands[b] }
        }
        let n = Double(frames.count)
        var features: [Double] = bandEnergies.map { log10(1 + $0 / n) }
        features.append(zcrSum / n)
        features.append(centroidSum / n)
        features.append(pitchSum / n)
        // Pad / normalize length
        while features.count < featureCount { features.append(0) }
        return Array(features.prefix(featureCount))
    }

    static func zeroCrossingRate(_ frame: [Float]) -> Double {
        guard frame.count > 1 else { return 0 }
        var crossings = 0
        for i in 1..<frame.count {
            if (frame[i - 1] >= 0 && frame[i] < 0) || (frame[i - 1] < 0 && frame[i] >= 0) {
                crossings += 1
            }
        }
        return Double(crossings) / Double(frame.count - 1)
    }

    static func magnitudeSpectrum(_ frame: [Float]) -> [Double] {
        let n = frame.count
        var mags = [Double](repeating: 0, count: n / 2)
        for k in 0..<mags.count {
            var re = 0.0, im = 0.0
            for t in 0..<n {
                let angle = 2.0 * Double.pi * Double(k) * Double(t) / Double(n)
                re += Double(frame[t]) * cos(angle)
                im -= Double(frame[t]) * sin(angle)
            }
            mags[k] = (re * re + im * im).squareRoot()
        }
        return mags
    }

    static func spectralCentroid(_ mags: [Double], sampleRate: Double) -> Double {
        var num = 0.0, den = 0.0
        for i in 0..<mags.count {
            let freq = Double(i) * sampleRate / Double(mags.count * 2)
            num += freq * mags[i]
            den += mags[i]
        }
        guard den > 1e-9 else { return 0 }
        return num / den
    }

    static func estimatePitch(_ frame: [Float], sampleRate: Double) -> Double {
        let minLag = Int(sampleRate / 400)
        let maxLag = min(Int(sampleRate / 70), frame.count - 1)
        guard maxLag > minLag else { return 0 }
        var bestLag = minLag
        var bestCorr = -Double.infinity
        for lag in minLag...maxLag {
            var corr = 0.0
            for i in 0..<(frame.count - lag) {
                corr += Double(frame[i] * frame[i + lag])
            }
            if corr > bestCorr {
                bestCorr = corr
                bestLag = lag
            }
        }
        return sampleRate / Double(bestLag)
    }

    static func melBands(_ mags: [Double], bands: Int) -> [Double] {
        var out = [Double](repeating: 0, count: bands)
        let perBand = max(1, mags.count / bands)
        for b in 0..<bands {
            let start = b * perBand
            let end = min(mags.count, start + perBand)
            out[b] = mags[start..<end].reduce(0, +)
        }
        return out
    }
}