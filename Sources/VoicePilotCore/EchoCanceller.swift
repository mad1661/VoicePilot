import Foundation
import Accelerate

/// Two-stage real-world acoustic echo canceller for MacBook speakers + room acoustics:
///   Stage 0: Phase-immune energy-envelope cross-correlation lag estimator (covers -85ms..+365ms
///            via mic lookahead when reference is active, so SCStream-vs-AVAudioEngine offset
///            works regardless of which callback arrives first).
///   Stage 1: Partitioned frequency-domain block NLMS (cancels coherent linear echo).
///   Stage 2: Frequency-domain spectral echo suppressor (per-bin Wiener / over-subtraction) +
///            adaptive acoustic coupling gate (immune to room reverb, speaker EQ, and clock drift).
/// Never touches macOS speaker volume or audio routing.
public final class EchoCanceller: @unchecked Sendable {
    public let blockSize: Int
    private let fftSize: Int
    private let partitions: Int
    private let log2n: vDSP_Length
    private let setup: FFTSetup
    private let sampleRate: Float

    // Stage 1: Partitioned FD-NLMS state
    private var wRe: [[Float]]
    private var wIm: [[Float]]
    private var xRe: [[Float]]
    private var xIm: [[Float]]
    private var xHead = 0
    private var prevRefTail: [Float]

    // Streaming buffers
    private var refHistory: [Float] = []
    private var refCursor: Int = 0
    private var micQueue: [Float] = []
    private var lookaheadQueue: [Float] = []
    private var outputQueue: [Float] = []
    private var hasReceivedReference = false
    private let lookaheadBlocks: Int = 8 // 8 * 512 = 4096 samples (~85ms @ 48kHz) when ref is active

    // Phase-immune envelope buffers (64-sample sub-frames = 1.33ms @ 48kHz)
    private let envStep = 64
    private var refEnv: [Float] = []
    private var micEnv: [Float] = []
    private var refEnvRemainder: [Float] = []

    // Lag estimation
    private var delay = 0 // samples back from end of refHistory to align with lookahead-delayed mic
    private var delayLocked = false
    private var blocks = 0
    private let maxDelay: Int
    private var adaptedBlocks = 0

    // Stage 2: Spectral echo suppressor, decaying NLMS ERLE tracker & hard speaker-bleed gate
    private var couplingGain: Float = 0.45
    private var couplingAdapted = 0
    private var reverbRefRMS: Float = 0
    private var nlmsErleEMA: Float = 0
    private var gateHoldBlocks = 0
    private var recentActiveBlocks = 0
    private var recentSuppressedBlocks = 0
    private var recentGateOpenBlocks = 0
    private var binCoupling: [Float]
    private var smoothEchoMag: [Float]
    private var prevOutTail: [Float]

    // Live telemetry
    public private(set) var lastERLE: Float = 0
    public private(set) var lastRefRMS: Float = 0
    public private(set) var lastMicRMS: Float = 0
    public private(set) var lastOutRMS: Float = 0
    public private(set) var estimatedLagMs: Float = 0
    public private(set) var lastEnvCorr: Float = 0
    public private(set) var suppressedBlocks = 0
    /// Fraction of recent active-reference blocks (last ~1.5s) that were pure speaker bleed.
    public var recentSuppressionRatio: Float {
        recentActiveBlocks >= 10 ? Float(recentSuppressedBlocks) / Float(recentActiveBlocks) : 0
    }
    /// True when system audio has been active and no near-end voice opened the gate recently.
    public var isPureSpeakerBleedRecently: Bool {
        recentActiveBlocks >= 20 && recentGateOpenBlocks == 0 && recentSuppressionRatio > 0.85
    }
    public var referenceActiveRMS: Float = 0.0012

    public init(blockSize: Int = 512, partitions: Int = 12, maxDelaySamples: Int = 19200, sampleRate: Float = 48000) {
        self.blockSize = blockSize
        self.fftSize = blockSize * 2
        self.partitions = partitions
        self.maxDelay = maxDelaySamples
        self.sampleRate = sampleRate
        self.log2n = vDSP_Length(log2(Double(blockSize * 2)))
        self.setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        let half = blockSize
        wRe = Array(repeating: [Float](repeating: 0, count: half), count: partitions)
        wIm = Array(repeating: [Float](repeating: 0, count: half), count: partitions)
        xRe = Array(repeating: [Float](repeating: 0, count: half), count: partitions)
        xIm = Array(repeating: [Float](repeating: 0, count: half), count: partitions)
        prevRefTail = [Float](repeating: 0, count: blockSize)
        binCoupling = [Float](repeating: 0.55, count: half)
        smoothEchoMag = [Float](repeating: 0, count: half)
        prevOutTail = [Float](repeating: 0, count: blockSize)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    public func reset() {
        for p in 0..<partitions {
            wRe[p] = [Float](repeating: 0, count: blockSize)
            wIm[p] = [Float](repeating: 0, count: blockSize)
            xRe[p] = [Float](repeating: 0, count: blockSize)
            xIm[p] = [Float](repeating: 0, count: blockSize)
        }
        refHistory.removeAll()
        refCursor = 0
        micQueue.removeAll()
        lookaheadQueue.removeAll()
        outputQueue.removeAll()
        refEnv.removeAll()
        micEnv.removeAll()
        refEnvRemainder.removeAll()
        prevRefTail = [Float](repeating: 0, count: blockSize)
        binCoupling = [Float](repeating: 0.55, count: blockSize)
        smoothEchoMag = [Float](repeating: 0, count: blockSize)
        prevOutTail = [Float](repeating: 0, count: blockSize)
        hasReceivedReference = false
        adaptedBlocks = 0
        couplingAdapted = 0
        couplingGain = 0.45
        reverbRefRMS = 0
        nlmsErleEMA = 0
        gateHoldBlocks = 0
        recentActiveBlocks = 0
        recentSuppressedBlocks = 0
        recentGateOpenBlocks = 0
        delayLocked = false
        delay = 0
        blocks = 0
        lastERLE = 0
        lastRefRMS = 0
        lastMicRMS = 0
        lastOutRMS = 0
        estimatedLagMs = 0
        lastEnvCorr = 0
        suppressedBlocks = 0
    }

    public func pushReference(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        hasReceivedReference = true
        refHistory.append(contentsOf: samples)
        let cap = maxDelay + blockSize * (partitions + lookaheadBlocks + 8)
        if refHistory.count > cap * 2 {
            let drop = refHistory.count - cap
            refHistory.removeFirst(drop)
            refCursor = max(0, refCursor - drop)
        }

        // Update 64-sample RMS envelope for phase-immune lag estimation
        refEnvRemainder.append(contentsOf: samples)
        var idx = 0
        while idx + envStep <= refEnvRemainder.count {
            var r: Float = 0
            refEnvRemainder.withUnsafeBufferPointer { bp in
                vDSP_rmsqv(bp.baseAddress! + idx, 1, &r, vDSP_Length(envStep))
            }
            refEnv.append(r)
            idx += envStep
        }
        if idx > 0 { refEnvRemainder.removeFirst(idx) }
        let maxEnvBins = 1000 // ~1.33s @ 48kHz
        if refEnv.count > maxEnvBins {
            refEnv.removeFirst(refEnv.count - maxEnvBins)
        }
    }

    /// Process mic samples. Output has the exact same length as input.
    public func process(mic: [Float]) -> [Float] {
        guard !mic.isEmpty else { return [] }
        micQueue.append(contentsOf: mic)
        if hasReceivedReference {
            let expectedStart = max(0, refHistory.count - micQueue.count)
            if refCursor == 0 || abs(refCursor - expectedStart) > blockSize * 12 {
                refCursor = expectedStart
            }
        }
        var processed: [Float] = []
        while micQueue.count >= blockSize {
            let block = Array(micQueue[0..<blockSize])
            micQueue.removeFirst(blockSize)
            if !hasReceivedReference {
                processed.append(contentsOf: block)
                continue
            }
            // Buffer mic by lookaheadBlocks so negative SCStream-vs-mic lag (up to ~85ms)
            // maps to a positive index inside refHistory.
            lookaheadQueue.append(contentsOf: block)
            let targetLookahead = lookaheadBlocks * blockSize
            if lookaheadQueue.count <= targetLookahead {
                processed.append(contentsOf: [Float](repeating: 0, count: blockSize))
                continue
            }
            let delayedMic = Array(lookaheadQueue[0..<blockSize])
            lookaheadQueue.removeFirst(blockSize)
            processed.append(contentsOf: processBlock(delayedMic))
        }
        outputQueue.append(contentsOf: processed)
        if outputQueue.count >= mic.count {
            let out = Array(outputQueue[0..<mic.count])
            outputQueue.removeFirst(mic.count)
            return out
        }
        let out = outputQueue
        outputQueue.removeAll()
        return out + [Float](repeating: 0, count: mic.count - out.count)
    }

    private func fft(_ input: [Float]) -> ([Float], [Float]) {
        var re = [Float](repeating: 0, count: fftSize / 2)
        var im = [Float](repeating: 0, count: fftSize / 2)
        var padded = input
        if padded.count < fftSize { padded.append(contentsOf: [Float](repeating: 0, count: fftSize - padded.count)) }
        re.withUnsafeMutableBufferPointer { rp in
            im.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                padded.withUnsafeBufferPointer { pp in
                    pp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
            }
        }
        return (re, im)
    }

    private func ifft(_ re: [Float], _ im: [Float]) -> [Float] {
        var r = re, i = im
        var out = [Float](repeating: 0, count: fftSize)
        r.withUnsafeMutableBufferPointer { rp in
            i.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                out.withUnsafeMutableBufferPointer { op in
                    op.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: fftSize / 2) { cp in
                        vDSP_ztoc(&split, 1, cp, 2, vDSP_Length(fftSize / 2))
                    }
                }
            }
        }
        var scale = Float(1.0 / Float(2 * fftSize))
        vDSP_vsmul(out, 1, &scale, &out, 1, vDSP_Length(fftSize))
        return out
    }

    private func rms(_ x: [Float]) -> Float {
        guard !x.isEmpty else { return 0 }
        var v: Float = 0
        vDSP_rmsqv(x, 1, &v, vDSP_Length(x.count))
        return v
    }

    private func referenceSlice(endingAt end: Int) -> [Float]? {
        let start = end - blockSize
        guard start >= 0, end <= refHistory.count else { return nil }
        return Array(refHistory[start..<end])
    }

    /// Phase-immune energy-envelope cross-correlation across 0..maxDelay (covers -85ms..+365ms real lag),
    /// optionally refined to exact sample via fine waveform dot-product when phase is coherent.
    private func estimateDelay(mic block: [Float]) {
        let W = min(150, micEnv.count) // ~200ms envelope window
        guard W >= 32, refEnv.count >= W + 4 else { return }

        let mStart = micEnv.count - W
        var mMean: Float = 0
        for i in 0..<W { mMean += micEnv[mStart + i] }
        mMean /= Float(W)

        var mVar: Float = 0
        var mCentered = [Float](repeating: 0, count: W)
        for i in 0..<W {
            let v = micEnv[mStart + i] - mMean
            mCentered[i] = v
            mVar += v * v
        }

        let refEnvEnd = max(W, min(refEnv.count, refEnv.count - max(0, (refHistory.count - refCursor) / envStep)))
        let maxLagBins = min(maxDelay / envStep, refEnvEnd - W)
        var bestLagBins = delay / envStep
        var bestCorr: Float = -1

        if mVar > 1e-10 && maxLagBins > 0 {
            for lag in 0...maxLagBins {
                let rStart = refEnvEnd - W - lag
                var rMean: Float = 0
                for i in 0..<W { rMean += refEnv[rStart + i] }
                rMean /= Float(W)
                var dot: Float = 0
                var rVar: Float = 0
                for i in 0..<W {
                    let rv = refEnv[rStart + i] - rMean
                    dot += mCentered[i] * rv
                    rVar += rv * rv
                }
                let denom = sqrt(mVar * rVar) + 1e-9
                let corr = dot / denom
                if corr > bestCorr {
                    bestCorr = corr
                    bestLagBins = lag
                }
            }
        }
        lastEnvCorr = max(0, bestCorr)

        var candidateDelay = bestLagBins * envStep
        var accepted = bestCorr > 0.30

        // Fine waveform refinement within ±envStep samples (or full fine scan if signal is steady noise where envelope variance is tiny).
        let searchMin = accepted ? max(0, candidateDelay - envStep) : 0
        let searchMax = accepted ? min(maxDelay, candidateDelay + envStep) : min(maxDelay, refCursor - blockSize)
        let step = accepted ? 2 : 4

        var micN: Float = 0
        vDSP_svesq(block, 1, &micN, vDSP_Length(blockSize))
        if micN > 1e-8 && searchMax > searchMin {
            var bestWaveD = candidateDelay
            var bestWaveScore: Float = 0
            var d = searchMin
            while d <= searchMax {
                let end = refCursor - d
                let start = end - blockSize
                if start < 0 { break }
                var dot: Float = 0, rn: Float = 0
                refHistory.withUnsafeBufferPointer { rp in
                    block.withUnsafeBufferPointer { mp in
                        vDSP_dotpr(rp.baseAddress! + start, 1, mp.baseAddress!, 1, &dot, vDSP_Length(blockSize))
                    }
                    vDSP_svesq(rp.baseAddress! + start, 1, &rn, vDSP_Length(blockSize))
                }
                let score = abs(dot) / (sqrt(rn * micN) + 1e-9)
                if score > bestWaveScore {
                    bestWaveScore = score
                    bestWaveD = d
                }
                d += step
            }
            if bestWaveScore > 0.30 {
                candidateDelay = bestWaveD
                accepted = true
            }
        }

        if accepted {
            let oldDelay = delay
            delay = candidateDelay
            delayLocked = true
            let netSamples = Float(delay - lookaheadBlocks * blockSize)
            estimatedLagMs = netSamples * 1000.0 / sampleRate
            if abs(delay - oldDelay) > blockSize / 2 {
                // Significant lag shift: reset NLMS weights so they re-converge cleanly at the new lag.
                for p in 0..<partitions {
                    wRe[p] = [Float](repeating: 0, count: blockSize)
                    wIm[p] = [Float](repeating: 0, count: blockSize)
                }
                adaptedBlocks = 0
            }
        }
    }

    private func processBlock(_ mic: [Float]) -> [Float] {
        blocks += 1

        // Append 64-sample RMS envelopes for this delayed mic block
        var mi = 0
        while mi + envStep <= mic.count {
            var r: Float = 0
            mic.withUnsafeBufferPointer { bp in
                vDSP_rmsqv(bp.baseAddress! + mi, 1, &r, vDSP_Length(envStep))
            }
            micEnv.append(r)
            mi += envStep
        }
        if micEnv.count > 400 { micEnv.removeFirst(micEnv.count - 400) }

        let micRMS = rms(mic)
        lastMicRMS = micRMS

        guard refHistory.count >= blockSize * 2 else {
            lastOutRMS = micRMS
            return mic
        }

        refCursor = min(refHistory.count, refCursor + blockSize)
        // Default initial delay centered at lookaheadBlocks * blockSize (0ms net lag)
        if !delayLocked && delay == 0 {
            delay = min(lookaheadBlocks * blockSize, max(0, refCursor - blockSize))
        }

        // Check whether far-end has energy anywhere near the current lag window
        let centerEnd = max(blockSize, min(refHistory.count, refCursor - delay))
        guard let refNow = referenceSlice(endingAt: centerEnd) else {
            lastOutRMS = micRMS
            return mic
        }
        let refPrev = referenceSlice(endingAt: centerEnd - blockSize) ?? prevRefTail
        let refPrev2 = referenceSlice(endingAt: centerEnd - blockSize * 2)
        let refNext = referenceSlice(endingAt: min(refHistory.count, centerEnd + blockSize))

        let rNow = rms(refNow)
        let rPrev = rms(refPrev)
        let rPrev2 = refPrev2.map(rms) ?? 0
        let rNext = refNext.map(rms) ?? 0
        let refWindowRMS = max(max(rNow, rPrev), max(rPrev2, rNext))
        lastRefRMS = refWindowRMS

        // Also check recent tail energy in case delay isn't locked yet and ref is active at a different lag
        let recentTailRMS: Float = referenceSlice(endingAt: refHistory.count).map(rms) ?? 0
        let anyRefActive = max(refWindowRMS, recentTailRMS) > referenceActiveRMS

        guard anyRefActive else {
            prevRefTail = refNow
            lastOutRMS = micRMS
            return mic
        }

        if (!delayLocked && blocks % 12 == 0) || (delayLocked && blocks % 48 == 0) {
            estimateDelay(mic: mic)
        }

        // Re-fetch aligned slices after potential delay update
        let alignedEnd = max(blockSize, min(refHistory.count, refCursor - delay))
        let aNow = referenceSlice(endingAt: alignedEnd) ?? refNow
        let aPrev = referenceSlice(endingAt: alignedEnd - blockSize) ?? refPrev
        let aNext = referenceSlice(endingAt: min(refHistory.count, alignedEnd + blockSize))
        prevRefTail = aNow

        // === STAGE 1: Partitioned FD-NLMS ===
        let (xr, xi) = fft(aPrev + aNow)
        xHead = (xHead + partitions - 1) % partitions
        xRe[xHead] = xr
        xIm[xHead] = xi

        var yRe = [Float](repeating: 0, count: blockSize)
        var yIm = [Float](repeating: 0, count: blockSize)
        for p in 0..<partitions {
            let idx = (xHead + p) % partitions
            for k in 0..<blockSize {
                let a = wRe[p][k], b = wIm[p][k], c = xRe[idx][k], d = xIm[idx][k]
                yRe[k] += a * c - b * d
                yIm[k] += a * d + b * c
            }
        }
        let yFull = ifft(yRe, yIm)
        let y = Array(yFull[blockSize..<fftSize])
        var e = [Float](repeating: 0, count: blockSize)
        vDSP_vsub(y, 1, mic, 1, &e, 1, vDSP_Length(blockSize))

        let errRMS = rms(e)
        let echoRMS = rms(y)

        // === STAGE 2: Spectral Echo Suppressor & Hard Speaker-Bleed Gate ===
        // Exponentially decaying reverb envelope (~120ms tail) covers MacBook room reverb between syllables.
        let instRefRMS = max(rms(aNow), max(rms(aPrev), aNext.map(rms) ?? 0))
        reverbRefRMS = max(instRefRMS, 0.90 * reverbRefRMS)
        let activeRefRMS = reverbRefRMS
        let predEchoRMS = max(couplingGain * activeRefRMS, echoRMS)
        let excessRatio = micRMS / (predEchoRMS + 1e-6)

        // Track actual live linear NLMS ERLE with a decaying EMA (never latches permanently!).
        let instNlmsErle = 20 * log10((micRMS + 1e-9) / (errRMS + 1e-9))
        let nlmsCurrentlyEffective = nlmsErleEMA > 5.5

        // Double-talk (near-end human voice) detection:
        //  1) If linear NLMS is actively achieving >5.5 dB cancellation, a sudden residual jump >0.50*micRMS is near-end speech.
        //  2) Otherwise (real MacBook room reverb where linear NLMS is 0.5-2 dB), near-end voice is detected when
        //     mic energy clearly exceeds the calibrated speaker-bleed level (predEchoRMS).
        let nlmsDoubleTalk = nlmsCurrentlyEffective && errRMS > 0.50 * micRMS
        let couplingDoubleTalk = (couplingAdapted >= 12 && micRMS > max(predEchoRMS * 1.85, 0.020)) ||
                                 (couplingAdapted >= 12 && micRMS > max(predEchoRMS * 1.55, 0.016) && lastEnvCorr < 0.35)
        let doubleTalk = nlmsDoubleTalk || couplingDoubleTalk

        // Update rolling 1.5s (~140 block) speaker-bleed telemetry window
        recentActiveBlocks += 1
        if recentActiveBlocks > 140 {
            recentActiveBlocks = 70
            recentSuppressedBlocks /= 2
            recentGateOpenBlocks /= 2
        }

        // Adapt NLMS weights & acoustic coupling only during far-end single-talk
        if !doubleTalk {
            adaptedBlocks += 1
            nlmsErleEMA = 0.90 * nlmsErleEMA + 0.10 * max(0, instNlmsErle)
            let (er, ei) = fft([Float](repeating: 0, count: blockSize) + e)
            var norm = [Float](repeating: 1e-6, count: blockSize)
            for p in 0..<partitions {
                let idx = (xHead + p) % partitions
                for k in 0..<blockSize { norm[k] += xRe[idx][k] * xRe[idx][k] + xIm[idx][k] * xIm[idx][k] }
            }
            let mu: Float = 0.4
            for p in 0..<partitions {
                let idx = (xHead + p) % partitions
                for k in 0..<blockSize {
                    let c = xRe[idx][k], d = xIm[idx][k]
                    let gr = c * er[k] + d * ei[k]
                    let gi = c * ei[k] - d * er[k]
                    wRe[p][k] += mu * gr / norm[k]
                    wIm[p][k] += mu * gi / norm[k]
                }
            }

            if instRefRMS > referenceActiveRMS * 1.5 && instRefRMS >= 0.50 * reverbRefRMS {
                let instGain = min(1.8, max(0.05, micRMS / instRefRMS))
                let alpha: Float = instGain < couplingGain ? 0.10 : 0.06
                couplingGain = (1 - alpha) * couplingGain + alpha * instGain
                couplingAdapted += 1
            }
        } else {
            // Gently decay NLMS ERLE EMA during long double-talk so it can't stay stale
            nlmsErleEMA *= 0.98
        }

        // Compute per-bin magnitude spectrum of NLMS residual e and reverb-tolerant far-end reference
        let (eRe, eIm) = fft([Float](repeating: 0, count: blockSize) + e)
        var xMag = [Float](repeating: 0, count: blockSize)
        for k in 0..<blockSize {
            let m0 = sqrt(xr[k] * xr[k] + xi[k] * xi[k])
            let prevIdx = (xHead + 1) % partitions
            let m1 = sqrt(xRe[prevIdx][k] * xRe[prevIdx][k] + xIm[prevIdx][k] * xIm[prevIdx][k])
            let prev2Idx = (xHead + 2) % partitions
            let m2 = sqrt(xRe[prev2Idx][k] * xRe[prev2Idx][k] + xIm[prev2Idx][k] * xIm[prev2Idx][k])
            let mPeak = max(m0, max(m1 * 0.85, m2 * 0.65))
            smoothEchoMag[k] = 0.55 * smoothEchoMag[k] + 0.45 * mPeak
            xMag[k] = max(mPeak, smoothEchoMag[k])
        }

        // Update per-bin acoustic coupling during single-talk
        if !doubleTalk && activeRefRMS > referenceActiveRMS * 1.5 {
            for k in 0..<blockSize {
                let eMag = sqrt(eRe[k] * eRe[k] + eIm[k] * eIm[k])
                if xMag[k] > 1e-4 {
                    let inst = min(3.0, max(0.02, eMag / xMag[k]))
                    let a: Float = inst < binCoupling[k] ? 0.12 : 0.04
                    binCoupling[k] = (1 - a) * binCoupling[k] + a * inst
                }
            }
        }

        // Apply per-bin Wiener spectral suppression to the NLMS residual
        var outRe = eRe
        var outIm = eIm
        let overSub: Float = doubleTalk ? 0.75 : 2.2
        let minGain: Float = doubleTalk ? 0.45 : 0.01
        for k in 0..<blockSize {
            let ePow = eRe[k] * eRe[k] + eIm[k] * eIm[k]
            let echoEst = overSub * binCoupling[k] * xMag[k]
            let echoPow = echoEst * echoEst
            let g = max(minGain, 1.0 - echoPow / (ePow + 1e-10))
            outRe[k] *= g
            outIm[k] *= g
        }
        let specFull = ifft(outRe, outIm)
        var out = Array(specFull[blockSize..<fftSize])

        // Hard speaker-bleed digital-silence gate with 300ms hold:
        // When near-end voice is detected, open gate immediately and hold 28 blocks (~300ms) so words aren't clipped.
        // When only speaker bleed is present, output pure 0.0 digital silence so SFSpeechRecognizer hears NOTHING.
        if doubleTalk {
            gateHoldBlocks = 28
            recentGateOpenBlocks += 1
        } else if gateHoldBlocks > 0 {
            gateHoldBlocks -= 1
            if gateHoldBlocks < 4 {
                var ramp = Float(gateHoldBlocks) / 4.0
                vDSP_vsmul(out, 1, &ramp, &out, 1, vDSP_Length(blockSize))
            }
        } else {
            let explainedBySpeaker = instNlmsErle > 6.5 ||
                                     errRMS < 0.35 * micRMS ||
                                     (couplingAdapted >= 6 && excessRatio <= 1.75) ||
                                     (activeRefRMS > referenceActiveRMS * 2.0 && micRMS < 0.018)
            if explainedBySpeaker {
                suppressedBlocks += 1
                recentSuppressedBlocks += 1
                out = [Float](repeating: 0, count: blockSize)
            }
        }

        let outRMS = rms(out)
        lastOutRMS = outRMS
        lastERLE = 20 * log10((micRMS + 1e-9) / (outRMS + 1e-9))
        return out
    }
}
