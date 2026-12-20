import Accelerate
import Foundation

/// Exact WeSpeaker / Kaldi 80-dim Log-Mel Fbank feature extractor (16 kHz, 25 ms frame, 10 ms hop,
/// Povey window, 0.97 pre-emphasis, 20-8000 Hz Mel filterbank, global per-bin mean subtraction).
public enum KaldiFbank {
    public static let targetSampleRate: Double = 16000
    public static let frameLength = 400       // 25 ms at 16 kHz
    public static let frameShift = 160        // 10 ms at 16 kHz
    public static let fftSize = 512
    public static let numMelBins = 80
    public static let chunkFrames = 200       // 2.0 s fixed input for CoreML CAM++

    /// Resamples mono audio from any sample rate to 16 kHz with box-filter anti-aliasing when downsampling.
    public static func resampleTo16k(_ samples: [Float], from rate: Double) -> [Float] {
        guard !samples.isEmpty, rate > 0 else { return [] }
        if abs(rate - targetSampleRate) < 1 { return samples }
        let ratio = rate / targetSampleRate
        let outCount = max(1, Int(Double(samples.count) / ratio))
        var out = [Float](repeating: 0, count: outCount)
        if ratio > 1.0 {
            var start = 0
            for i in 0..<outCount {
                let end = min(samples.count, max(start + 1, Int(Double(i + 1) * ratio)))
                var sum: Float = 0
                for j in start..<end { sum += samples[j] }
                out[i] = sum / Float(end - start)
                start = end
            }
        } else {
            for i in 0..<outCount {
                let pos = Double(i) * ratio
                let idx = Int(pos)
                let frac = Float(pos - Double(idx))
                let a = samples[min(idx, samples.count - 1)]
                let b = samples[min(idx + 1, samples.count - 1)]
                out[i] = a + (b - a) * frac
            }
        }
        return out
    }

    /// Trims leading/trailing/internal dead silence using 10 ms RMS energy VAD while preserving +-50 ms margins.
    public static func trimSilence(_ samples16k: [Float]) -> [Float] {
        guard samples16k.count >= frameLength else { return samples16k }
        let hop = frameShift
        let nFrames = samples16k.count / hop
        guard nFrames > 0 else { return samples16k }
        var energies = [Float](repeating: 0, count: nFrames)
        var peak: Float = 0
        samples16k.withUnsafeBufferPointer { buf in
            for f in 0..<nFrames {
                var rms: Float = 0
                vDSP_rmsqv(buf.baseAddress! + f * hop, 1, &rms, vDSP_Length(hop))
                energies[f] = rms
                if rms > peak { peak = rms }
            }
        }
        guard peak > 0.002 else { return [] }
        let thresh = max(Float(0.0035), peak * 0.12)
        var active = [Bool](repeating: false, count: nFrames)
        let pad = 5 // +-50 ms
        for f in 0..<nFrames where energies[f] >= thresh {
            let lo = max(0, f - pad)
            let hi = min(nFrames - 1, f + pad)
            for k in lo...hi { active[k] = true }
        }
        var out: [Float] = []
        out.reserveCapacity(samples16k.count)
        for f in 0..<nFrames where active[f] {
            let start = f * hop
            let end = min(samples16k.count, start + hop)
            out.append(contentsOf: samples16k[start..<end])
        }
        return out.count >= 4000 ? out : samples16k
    }

    private static let poveyWindow: [Float] = {
        let n = frameLength
        return (0..<n).map { i in
            let v = 0.5 - 0.5 * cos(2.0 * Double.pi * Double(i) / Double(n - 1))
            return Float(pow(max(0.0, v), 0.85))
        }
    }()

    private static let melFilterbank: [[(bin: Int, weight: Float)]] = {
        let sr = targetSampleRate
        let lowFreq = 20.0
        let highFreq = sr / 2.0
        func hzToMel(_ f: Double) -> Double { 1127.0 * log(1.0 + f / 700.0) }
        let lowMel = hzToMel(lowFreq)
        let highMel = hzToMel(highFreq)
        let delta = (highMel - lowMel) / Double(numMelBins + 1)
        let nBins = fftSize / 2 + 1
        let binHz = sr / Double(fftSize)
        var bank: [[(bin: Int, weight: Float)]] = []
        bank.reserveCapacity(numMelBins)
        for m in 0..<numMelBins {
            let leftMel = lowMel + Double(m) * delta
            let centerMel = lowMel + Double(m + 1) * delta
            let rightMel = lowMel + Double(m + 2) * delta
            var weights: [(bin: Int, weight: Float)] = []
            for k in 0..<nBins {
                let mel = hzToMel(Double(k) * binHz)
                if mel > leftMel && mel < rightMel {
                    let w = mel <= centerMel
                        ? (mel - leftMel) / (centerMel - leftMel)
                        : (rightMel - mel) / (rightMel - centerMel)
                    if w > 0 { weights.append((k, Float(w))) }
                }
            }
            bank.append(weights)
        }
        return bank
    }()

    /// Extracts [T][80] global-mean-normalized log-Mel Fbank frames matching WeSpeaker's training pipeline.
    public static func extractFrames(_ raw: [Float], sampleRate: Double) -> [[Float]] {
        let resampled = resampleTo16k(raw, from: sampleRate)
        let speech = trimSilence(resampled)
        guard speech.count >= frameLength else { return [] }
        let nFrames = 1 + (speech.count - frameLength) / frameShift
        guard nFrames >= 10 else { return [] }

        guard let dft = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(fftSize), .FORWARD) else { return [] }
        defer { vDSP_DFT_DestroySetup(dft) }

        let zero = [Float](repeating: 0, count: fftSize)
        var realIn = [Float](repeating: 0, count: fftSize)
        var realOut = [Float](repeating: 0, count: fftSize)
        var imagOut = [Float](repeating: 0, count: fftSize)
        let win = poveyWindow
        let bank = melFilterbank

        var frames = [[Float]]()
        frames.reserveCapacity(nFrames)
        var mean = [Double](repeating: 0, count: numMelBins)

        for f in 0..<nFrames {
            let offset = f * frameShift
            var dc: Double = 0
            for i in 0..<frameLength { dc += Double(speech[offset + i]) }
            let dcMean = Float(dc / Double(frameLength))

            var prev: Float = (speech[offset] - dcMean) * 32768.0
            realIn[0] = (prev - 0.97 * prev) * win[0]
            for i in 1..<frameLength {
                let cur = (speech[offset + i] - dcMean) * 32768.0
                realIn[i] = (cur - 0.97 * prev) * win[i]
                prev = cur
            }
            for i in frameLength..<fftSize { realIn[i] = 0 }

            vDSP_DFT_Execute(dft, realIn, zero, &realOut, &imagOut)

            var mel = [Float](repeating: 0, count: numMelBins)
            for b in 0..<numMelBins {
                var energy: Float = 0
                for (k, w) in bank[b] {
                    let p = realOut[k] * realOut[k] + imagOut[k] * imagOut[k]
                    energy += p * w
                }
                let logE = log(max(energy, 1e-10))
                mel[b] = logE
                mean[b] += Double(logE)
            }
            frames.append(mel)
        }

        let invT = 1.0 / Double(nFrames)
        let meanF = mean.map { Float($0 * invT) }
        for f in 0..<nFrames {
            for b in 0..<numMelBins {
                frames[f][b] -= meanF[b]
            }
        }
        return frames
    }

    /// Produces 1 to 3 flat [chunkFrames * numMelBins] chunks for the fixed-length CoreML CAM++ model.
    public static func extractChunks(_ raw: [Float], sampleRate: Double) -> [[Float]] {
        let frames = extractFrames(raw, sampleRate: sampleRate)
        guard frames.count >= 10 else { return [] }
        let T = frames.count
        let need = chunkFrames

        func pack(_ slice: ArraySlice<[Float]>) -> [Float] {
            var flat = [Float]()
            flat.reserveCapacity(need * numMelBins)
            let count = slice.count
            let base = slice.startIndex
            for i in 0..<need {
                flat.append(contentsOf: slice[base + (i % count)])
            }
            return flat
        }

        if T <= need {
            return [pack(frames[0..<T])]
        } else if T <= need + 100 {
            return [pack(frames[0..<need]), pack(frames[(T - need)..<T])]
        } else {
            let mid = (T - need) / 2
            return [pack(frames[0..<need]), pack(frames[mid..<(mid + need)]), pack(frames[(T - need)..<T])]
        }
    }

    public static func l2Normalize(_ v: [Float]) -> [Float] {
        var normSq: Float = 0
        vDSP_dotpr(v, 1, v, 1, &normSq, vDSP_Length(v.count))
        let norm = sqrt(normSq)
        guard norm > 1e-12, norm.isFinite else { return v }
        var scale = 1.0 / norm
        var out = [Float](repeating: 0, count: v.count)
        vDSP_vsmul(v, 1, &scale, &out, 1, vDSP_Length(v.count))
        return out
    }

    public static func cosine(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0
        vDSP_dotpr(a, 1, b, 1, &dot, vDSP_Length(a.count))
        return Double(dot)
    }
}
