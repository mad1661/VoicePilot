import Accelerate
import Foundation

/// Layer 1: System-audio bleed gate.
/// Compares the captured utterance's raw mic audio, AEC-cleaned mic audio, and ScreenCaptureKit
/// system-audio reference using 10 ms RMS envelope cross-correlation across small lag offsets
/// plus residual-vs-reference energy ratio.
public enum SystemAudioBleedGate {
    public struct Result: Equatable, Sendable {
        public let isBleed: Bool
        public let correlation: Double
        public let residualRatio: Double
        public let refRMS: Double
        public let cleanedRMS: Double

        public init(isBleed: Bool, correlation: Double, residualRatio: Double, refRMS: Double, cleanedRMS: Double) {
            self.isBleed = isBleed
            self.correlation = correlation
            self.residualRatio = residualRatio
            self.refRMS = refRMS
            self.cleanedRMS = cleanedRMS
        }
    }

    /// Evaluates whether the utterance is pure speaker bleed rather than the user speaking (or barging in).
    /// All three buffers should be mono, time-aligned, and at the same sample rate (e.g. 8 kHz).
    public static func evaluate(
        rawMic: [Float],
        cleanedMic: [Float],
        reference: [Float],
        sampleRate: Double
    ) -> Result {
        let n = min(rawMic.count, min(cleanedMic.count, reference.count))
        guard n >= Int(sampleRate * 0.15), sampleRate >= 4000 else {
            return Result(isBleed: false, correlation: 0, residualRatio: 1, refRMS: 0, cleanedRMS: 0)
        }
        let hop = max(1, Int(sampleRate * 0.01))
        let nFrames = n / hop
        guard nFrames >= 12 else {
            return Result(isBleed: false, correlation: 0, residualRatio: 1, refRMS: 0, cleanedRMS: 0)
        }

        func rms(_ x: [Float], count: Int) -> Double {
            var v: Float = 0
            x.withUnsafeBufferPointer { buf in
                vDSP_rmsqv(buf.baseAddress!, 1, &v, vDSP_Length(count))
            }
            return Double(v)
        }

        let refRMS = rms(reference, count: n)
        let rawRMS = rms(rawMic, count: n)
        let cleanedRMS = rms(cleanedMic, count: n)

        guard refRMS >= 0.002, rawRMS >= 0.0005 else {
            return Result(isBleed: false, correlation: 0, residualRatio: 1, refRMS: refRMS, cleanedRMS: cleanedRMS)
        }

        func envelope(_ x: [Float]) -> [Double] {
            var env = [Double](repeating: 0, count: nFrames)
            x.withUnsafeBufferPointer { buf in
                for i in 0..<nFrames {
                    var v: Float = 0
                    vDSP_rmsqv(buf.baseAddress! + i * hop, 1, &v, vDSP_Length(hop))
                    env[i] = Double(v)
                }
            }
            return env
        }

        let rawEnv = envelope(rawMic)
        let refEnv = envelope(reference)

        let maxPosLag = min(15, nFrames / 3)
        let maxNegLag = min(4, nFrames / 4)
        var bestCorr: Double = 0
        for lag in (-maxNegLag)...maxPosLag {
            let start = max(0, lag)
            let end = min(nFrames, nFrames + lag)
            let count = end - start
            guard count >= 8 else { continue }
            var meanR = 0.0, meanM = 0.0
            for i in start..<end {
                meanM += rawEnv[i]
                meanR += refEnv[i - lag]
            }
            meanM /= Double(count)
            meanR /= Double(count)
            var num = 0.0, denM = 0.0, denR = 0.0
            for i in start..<end {
                let dm = rawEnv[i] - meanM
                let dr = refEnv[i - lag] - meanR
                num += dm * dr
                denM += dm * dm
                denR += dr * dr
            }
            let denom = sqrt(denM * denR)
            if denom > 1e-10 {
                let c = num / denom
                if c > bestCorr { bestCorr = c }
            }
        }

        let residualRatio = cleanedRMS / max(rawRMS, 1e-6)

        let isBleed = (residualRatio < 0.45 && bestCorr >= 0.50)
            || (bestCorr >= 0.72 && residualRatio < 0.65 && cleanedRMS < 0.03)
            || (residualRatio < 0.18 && refRMS >= 0.005)

        return Result(
            isBleed: isBleed,
            correlation: bestCorr,
            residualRatio: residualRatio,
            refRMS: refRMS,
            cleanedRMS: cleanedRMS
        )
    }
}

/// Layer 3: Multi-clip closest-prototype scoring for L2-normalized neural speaker embeddings.
public enum MultiClipMatcher {
    public static let neuralModelVersion = "wespeaker-campp-v1"
    public static let defaultNeuralThreshold = 0.45

    public struct MatchResult: Equatable, Sendable {
        public let score: Double
        public let bestClipIndex: Int
        public let clipScores: [Double]
    }

    public static func score(live: [Float], prototypes: [[Float]]) -> MatchResult {
        guard !live.isEmpty, !prototypes.isEmpty else {
            return MatchResult(score: 0, bestClipIndex: -1, clipScores: [])
        }
        let sims = prototypes.map { KaldiFbank.cosine(live, $0) }
        var bestIdx = 0
        var bestVal = sims[0]
        for i in 1..<sims.count where sims[i] > bestVal {
            bestVal = sims[i]
            bestIdx = i
        }
        let sorted = sims.sorted(by: >)
        let finalScore: Double
        if sorted.count >= 2 {
            let top2Mean = 0.5 * (sorted[0] + sorted[1])
            finalScore = 0.75 * sorted[0] + 0.25 * top2Mean
        } else {
            finalScore = sorted[0]
        }
        return MatchResult(score: max(0, min(1, finalScore)), bestClipIndex: bestIdx, clipScores: sims)
    }
}
