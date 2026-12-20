import Foundation
import AVFoundation
import CoreMedia
import ScreenCaptureKit
import Accelerate
import VoicePilotCore

/// Captures the Mac's system audio output with ScreenCaptureKit as the far-end reference for software echo cancellation.
/// Read-only capture: it never changes output volume, routing, or audio quality.
final class SystemAudioReference: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = SystemAudioReference()

    private var stream: SCStream?
    private let queue = DispatchQueue(label: "voicepilot.systemaudio", qos: .userInteractive)
    private let lock = NSLock()
    private var canceller = EchoCanceller()
    private var micRate: Double = 48000
    private(set) var active = false
    private var starting = false
    private var lastLevelLog = Date.distantPast
    private var refCallbacks: Int = 0
    private var loggedFirstFormat = false
    // Rolling 8 kHz ring history (~8s) for Layer 1 utterance-level system-audio bleed gate.
    private let gateRate: Double = 8000
    private let gateCapacity = 64000
    private var refRing: [Float] = []
    private var rawMicRing: [Float] = []
    private var cleanMicRing: [Float] = []

    let enabled = UserDefaults.standard.object(forKey: "voicepilot.softwareAEC") as? Bool ?? true

    func start(micSampleRate: Double) {
        guard enabled, stream == nil, !starting else { return }
        guard CGPreflightScreenCaptureAccess() else {
            DebugLog.shared.log("voice", "system-audio reference tap not started: Screen Recording permission missing")
            return
        }
        starting = true
        lock.lock()
        micRate = micSampleRate
        canceller = EchoCanceller(sampleRate: Float(micSampleRate))
        refCallbacks = 0
        loggedFirstFormat = false
        lastLevelLog = Date.distantPast
        lock.unlock()
        Task.detached { [weak self] in
            guard let self else { return }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                let prefID = VoicePilotUXSettingsStore.load().preferredDisplayID
                guard let display = (prefID != 0 ? content.displays.first(where: { $0.displayID == prefID }) : nil) ?? content.displays.first else {
                    throw NSError(domain: "VoicePilot", code: 1)
                }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.capturesAudio = true
                config.excludesCurrentProcessAudio = true
                config.sampleRate = Int(micSampleRate)
                config.channelCount = 1
                config.width = 16
                config.height = 16
                config.minimumFrameInterval = CMTime(value: 1, timescale: 2)
                config.showsCursor = false
                let s = SCStream(filter: filter, configuration: config, delegate: self)
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.queue)
                try await s.startCapture()
                self.stream = s
                self.active = true
                DebugLog.shared.log("voice", "system-audio reference tap active (ScreenCaptureKit, \(Int(micSampleRate)) Hz mono)")
            } catch {
                DebugLog.shared.log("voice", "system-audio reference tap failed: \(error.localizedDescription)")
            }
            self.starting = false
        }
    }

    func stop() {
        guard let s = stream else { return }
        stream = nil
        active = false
        Task.detached { try? await s.stopCapture() }
        lock.lock()
        canceller.reset()
        refCallbacks = 0
        loggedFirstFormat = false
        refRing.removeAll(keepingCapacity: true)
        rawMicRing.removeAll(keepingCapacity: true)
        cleanMicRing.removeAll(keepingCapacity: true)
        lock.unlock()
        DebugLog.shared.log("voice", "system-audio reference tap stopped")
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DebugLog.shared.log("voice", "system-audio reference tap stopped with error: \(error.localizedDescription)")
        self.stream = nil
        active = false
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        guard let desc = sampleBuffer.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee else { return }
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frames > 0 else { return }

        var samples = [Float](repeating: 0, count: frames)
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let bits = Int(asbd.mBitsPerChannel)
        let nonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        do {
            try sampleBuffer.withAudioBufferList { list, _ in
                if isFloat && bits == 32 {
                    if nonInterleaved {
                        let chCount = min(channels, list.count)
                        guard chCount > 0 else { return }
                        for c in 0..<chCount {
                            guard let raw = list[c].mData else { continue }
                            let maxSamples = Int(list[c].mDataByteSize) / MemoryLayout<Float>.size
                            let count = min(frames, maxSamples)
                            let p = raw.assumingMemoryBound(to: Float.self)
                            for n in 0..<count { samples[n] += p[n] }
                        }
                        if chCount > 1 {
                            var inv = Float(1.0) / Float(chCount)
                            vDSP_vsmul(samples, 1, &inv, &samples, 1, vDSP_Length(frames))
                        }
                    } else if let raw = list.first?.mData {
                        let maxFloats = Int(list[0].mDataByteSize) / MemoryLayout<Float>.size
                        let count = min(frames, maxFloats / channels)
                        let p = raw.assumingMemoryBound(to: Float.self)
                        let inv = Float(1.0) / Float(channels)
                        for n in 0..<count {
                            var sum: Float = 0
                            for c in 0..<channels { sum += p[n * channels + c] }
                            samples[n] = sum * inv
                        }
                    }
                } else if isSignedInt && bits == 16 {
                    let scale: Float = 1.0 / 32768.0
                    if nonInterleaved {
                        let chCount = min(channels, list.count)
                        for c in 0..<chCount {
                            guard let raw = list[c].mData else { continue }
                            let count = min(frames, Int(list[c].mDataByteSize) / MemoryLayout<Int16>.size)
                            let p = raw.assumingMemoryBound(to: Int16.self)
                            for n in 0..<count { samples[n] += Float(p[n]) * scale / Float(max(1, chCount)) }
                        }
                    } else if let raw = list.first?.mData {
                        let count = min(frames, Int(list[0].mDataByteSize) / (MemoryLayout<Int16>.size * channels))
                        let p = raw.assumingMemoryBound(to: Int16.self)
                        for n in 0..<count {
                            var sum: Float = 0
                            for c in 0..<channels { sum += Float(p[n * channels + c]) }
                            samples[n] = sum * scale / Float(channels)
                        }
                    }
                }
            }
        } catch {
            DebugLog.shared.log("voice", "system-audio buffer read error: \(error.localizedDescription)")
            return
        }

        let rate = asbd.mSampleRate
        lock.lock()
        let target = micRate
        lock.unlock()
        if abs(rate - target) > 1, rate > 0 {
            let ratio = target / rate
            let outCount = max(1, Int(Double(samples.count) * ratio))
            var out = [Float](repeating: 0, count: outCount)
            for i in 0..<outCount {
                let pos = Double(i) / ratio
                let j = Int(pos)
                let f = Float(pos - Double(j))
                let a = samples[min(j, samples.count - 1)]
                let b = samples[min(j + 1, samples.count - 1)]
                out[i] = a + (b - a) * f
            }
            samples = out
        }

        var cbRMS: Float = 0
        vDSP_rmsqv(samples, 1, &cbRMS, vDSP_Length(samples.count))

        lock.lock()
        refCallbacks += 1
        let shouldLogFirst = !loggedFirstFormat
        if shouldLogFirst { loggedFirstFormat = true }
        canceller.pushReference(samples)
        Self.appendDownsampled(samples, fromRate: target, toRate: gateRate, into: &refRing, cap: gateCapacity)
        lock.unlock()

        if shouldLogFirst {
            DebugLog.shared.log("voice", String(format: "system-audio first buffer: %.0f Hz ch=%d %@ %@ frames=%d refRMS=%.5f", rate, channels, isFloat ? "float" : "int", nonInterleaved ? "planar" : "interleaved", frames, cbRMS))
        }
    }

    /// True when ScreenCaptureKit has been actively receiving speaker audio and suppressing >85% of blocks with zero near-end openings.
    var isPureSpeakerBleedRecently: Bool {
        guard enabled, active else { return false }
        lock.lock()
        let v = canceller.isPureSpeakerBleedRecently
        lock.unlock()
        return v
    }

    /// Layer 1: Evaluates whether the last durationSeconds of captured audio is system-audio speaker bleed.
    func evaluateBleedGate(durationSeconds: Double) -> SystemAudioBleedGate.Result {
        guard enabled, active else {
            return SystemAudioBleedGate.Result(isBleed: false, correlation: 0, residualRatio: 1, refRMS: 0, cleanedRMS: 0)
        }
        let wanted = max(Int(gateRate * 0.25), min(gateCapacity, Int(gateRate * min(max(durationSeconds, 0.3), 6.0))))
        lock.lock()
        let rN = min(wanted, refRing.count)
        let mN = min(wanted, rawMicRing.count)
        let cN = min(wanted, cleanMicRing.count)
        let count = min(rN, min(mN, cN))
        let refSlice = count > 0 ? Array(refRing.suffix(count)) : []
        let rawSlice = count > 0 ? Array(rawMicRing.suffix(count)) : []
        let cleanSlice = count > 0 ? Array(cleanMicRing.suffix(count)) : []
        let rate = gateRate
        lock.unlock()
        return SystemAudioBleedGate.evaluate(rawMic: rawSlice, cleanedMic: cleanSlice, reference: refSlice, sampleRate: rate)
    }

    private static func appendDownsampled(_ samples: [Float], fromRate: Double, toRate: Double, into ring: inout [Float], cap: Int) {
        guard !samples.isEmpty, fromRate > 0 else { return }
        let step = max(1, Int((fromRate / toRate).rounded()))
        var out: [Float] = []
        out.reserveCapacity(samples.count / step + 1)
        var i = 0
        while i < samples.count {
            let end = min(samples.count, i + step)
            var sum: Float = 0
            for j in i..<end { sum += samples[j] }
            out.append(sum / Float(end - i))
            i = end
        }
        ring.append(contentsOf: out)
        if ring.count > cap {
            ring.removeFirst(ring.count - cap)
        }
    }

    /// Removes system speaker audio from a mono mic buffer. Returns the same buffer when the tap is inactive.
    func clean(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        guard enabled, active, let ch = buffer.floatChannelData?[0], buffer.frameLength > 0 else { return buffer }
        let n = Int(buffer.frameLength)
        let mic = Array(UnsafeBufferPointer(start: ch, count: n))
        lock.lock()
        let cleaned = canceller.process(mic: mic)
        Self.appendDownsampled(mic, fromRate: micRate, toRate: gateRate, into: &rawMicRing, cap: gateCapacity)
        Self.appendDownsampled(cleaned, fromRate: micRate, toRate: gateRate, into: &cleanMicRing, cap: gateCapacity)
        let erle = canceller.lastERLE
        let refRMS = canceller.lastRefRMS
        let micRMS = canceller.lastMicRMS
        let outRMS = canceller.lastOutRMS
        let lagMs = canceller.estimatedLagMs
        let corr = canceller.lastEnvCorr
        let suppressed = canceller.suppressedBlocks
        let cbs = refCallbacks
        let shouldLog = Date().timeIntervalSince(lastLevelLog) >= 10
        if shouldLog { lastLevelLog = Date() }
        lock.unlock()
        guard cleaned.count == n else { return buffer }
        if shouldLog {
            DebugLog.shared.log("voice", String(format: "AEC stats: refCB=%d refRMS=%.4f micRMS=%.4f outRMS=%.4f lag=%.1fms corr=%.2f ERLE=%.1fdB suppressed=%d", cbs, refRMS, micRMS, outRMS, lagMs, corr, erle, suppressed))
        }
        return Self.buffer(like: buffer, samples: cleaned)
    }

    static func buffer(like buffer: AVAudioPCMBuffer, samples: [Float]) -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, samples.count))),
              let dst = out.floatChannelData?[0] else { return buffer }
        out.frameLength = AVAudioFrameCount(samples.count)
        for i in 0..<samples.count { dst[i] = samples[i] }
        return out
    }
}
