import AVFoundation
import CoreAudio
import Speech
import VoicePilotCore

public protocol SpeechTranscribing: AnyObject {
    var onPartial: ((String) -> Void)? { get set }
    var onFinal: ((String) -> Void)? { get set }
    func start() throws
    func stop()
}

/// Delivers transcripts and session changes on main. Rotating discards the
/// previous session's pending results without shutting down audio capture.
protocol SessionSpeechTranscribing: SpeechTranscribing {
    var onSessionRestart: ((String) -> Void)? { get set }
    func rotateSession(reason: String)
}

/// Streaming capture with voice processing / isolation when available.
public final class MicrophoneCapture {
    public private(set) var engine = AVAudioEngine()
    public var onBuffer: ((AVAudioPCMBuffer, Double) -> Void)?
    private var tapInstalled = false

    public init() {}

    /// Mic buffers captured before this time are dropped (set while VoicePilot speaks TTS, plus a short tail).
    nonisolated(unsafe) static var ttsSpeakingUntil = Date.distantPast

    // A bypassed VoiceProcessingIO unit still runs the downlink and can fault
    // continuously on a muted device. Use a plain input graph in that case.
    static func outputMuted() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var mute: UInt32 = 0
        address.mSelector = kAudioDevicePropertyMute
        address.mScope = kAudioDevicePropertyScopeOutput
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &mute) == noErr && mute != 0
    }

    public func start() throws {
        try start(processVoice: false) // plain input: voice processing ducks speaker audio and yields 9 channels
    }

    func start(processVoice: Bool) throws {
        stop()
        engine = AVAudioEngine()
        let input = engine.inputNode
        // Never enable AVAudioEngine voice processing: on macOS it switches CoreAudio into
        // call mode and ducks/lowers all other speaker audio. Always use plain mic input.
        _ = processVoice
        if input.isVoiceProcessingEnabled { try? input.setVoiceProcessingEnabled(false) }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw SpeechPipelineError.noInput }
        let needsDownmix = format.channelCount > 1
        if needsDownmix {
            DebugLog.shared.log("voice", "mic delivers \(format.channelCount) channels (voice processing); downmixing to mono for speech recognition")
        }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            if MicrophoneCapture.ttsSpeakingUntil > Date() { return } // don't hear VoicePilot's own spoken replies
            let mono = needsDownmix ? (Self.downmixToMono(buffer) ?? buffer) : buffer
            self?.onBuffer?(SystemAudioReference.shared.clean(mono), format.sampleRate)
        }
        tapInstalled = true
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
        DebugLog.shared.log("voice", "mic started: \(Int(format.sampleRate)) Hz, \(format.channelCount) ch, echo processing=\(input.isVoiceProcessingEnabled)")
        SystemAudioReference.shared.start(micSampleRate: format.sampleRate)
    }

    public func stop() {
        guard tapInstalled else { return }
        engine.inputNode.removeTap(onBus: 0)
        tapInstalled = false
        engine.stop()
        SystemAudioReference.shared.stop()
    }


    /// Voice processing can expose a multi-channel (e.g. 9 ch) input format. SFSpeechRecognizer and the
    /// level meter read channel 0 only, which can be silent. Average every channel into one mono buffer.
    static func downmixToMono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let channels = Int(buffer.format.channelCount)
        guard channels > 1, let src = buffer.floatChannelData else { return nil }
        guard let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: max(1, buffer.frameLength)),
              let dst = out.floatChannelData?[0] else { return nil }
        let frames = Int(buffer.frameLength)
        out.frameLength = buffer.frameLength
        guard frames > 0 else { return out }
        let interleaved = buffer.format.isInterleaved
        let stride = interleaved ? channels : 1
        let scale = 1 / Float(channels)
        for i in 0..<frames {
            var sum: Float = 0
            for c in 0..<channels {
                sum += interleaved ? src[0][i * stride + c] : src[c][i]
            }
            dst[i] = sum * scale
        }
        return out
    }

    public static func pcmToFloat(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let channel = buffer.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
    }
}

public final class OnDeviceSpeechRecognizer: SessionSpeechTranscribing, @unchecked Sendable {
    public var onPartial: ((String) -> Void)?
    public var onFinal: ((String) -> Void)?
    public var onAudioBuffer: ((AVAudioPCMBuffer, Double) -> Void)?
    public var onError: ((String) -> Void)?

    private let recognizer: SFSpeechRecognizer?
    var requiresOwner = false
    private var segment: VoiceSegment?
    func takeOwnerAudio() -> ([Float], Double) {
        lock.lock()
        let current = segment
        segment = nil
        lock.unlock()
        return current?.take() ?? ([], 0)
    }
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let capture: MicrophoneCapture

    public init(locale: Locale = .current, capture: MicrophoneCapture) {
        self.recognizer = SFSpeechRecognizer(locale: locale)
        self.capture = capture
    }

    /// Called when a recognition session ends and a fresh one begins (new, empty transcript).
    public var onSessionRestart: ((String) -> Void)?

    private var running = false
    private var generation = 0
    private var consecutiveFailures = 0
    private let lock = NSLock()
    private var monitor: DispatchSourceTimer?
    private var mutedOutput = false
    private var sessionStarted = ContinuousClock.now
    private var lastLoudBuffer = ContinuousClock.now
    var speechStillActive: Bool { ContinuousClock.now - lastLoudBuffer < .milliseconds(180) }
    private var hasTranscript = false
    private var lastAudio = ContinuousClock.now
    private var lastSignal = ContinuousClock.now
    private var lastReport = ContinuousClock.now
    private var peakRMS: Float = 0
    private var received = 0
    private var retries = 0
    private var signalMissing = false
    var onSignalMissing: ((Bool) -> Void)?

    // Called on main alongside the meter. Keep only aggregate levels, never audio.
    func observedAudio(rms: Float) {
        lastAudio = .now
        received += 1
        peakRMS = max(peakRMS, rms)
        if rms >= 0.007 { lastLoudBuffer = lastAudio }
        if rms > 0 {
            lastSignal = lastAudio
            retries = 0
            if signalMissing {
                signalMissing = false
                onSignalMissing?(false)
            }
        }
    }

    private func monitorInput() {
        guard running else { return }
        let now = ContinuousClock.now
        let muted = MicrophoneCapture.outputMuted()
        let stalled = now - lastAudio >= .seconds(3) || !capture.engine.isRunning
        let silent = now - lastSignal >= .seconds(6)
        if now - lastReport >= .seconds(30) {
            reportInput()
        }
        if (stalled || silent) && !signalMissing {
            signalMissing = true
            onSignalMissing?(true)
            DebugLog.shared.log("voice", stalled ? "mic buffers stopped" : "mic sending digital silence")
        }
        guard muted != mutedOutput || stalled || (silent && retries == 0) else {
            // Renew idle recognition before a long-running task can go stale.
            // Keep the audio engine running and never interrupt ongoing speech.
            if !hasTranscript, now - sessionStarted >= .seconds(45),
               now - lastLoudBuffer >= .seconds(1), !silent {
                rotateSession(reason: "idle refresh")
            }
            return
        }
        if stalled && retries >= 3 {
            stop()
            onError?("No mic input. Check the input device and click the mic to retry.")
            return
        }
        if muted != mutedOutput { retries = 0 } else { retries += 1 }
        mutedOutput = muted
        capture.stop()
        rotateSession(reason: stalled || silent ? "mic recovery" : "output mute changed")
        lastAudio = now
        lastSignal = now
        do { try capture.start(processVoice: false) }
        catch { DebugLog.shared.log("voice", "mic recovery failed: \(error)") }
    }

    private func reportInput() {
        DebugLog.shared.log("voice", "mic buffers=\(received) peakRMS=\(String(format: "%.6f", peakRMS))")
        lastReport = .now
        received = 0
        peakRMS = 0
    }

    public func start() throws {
        guard let recognizer, recognizer.isAvailable, !requiresOwner || recognizer.supportsOnDeviceRecognition else { throw SpeechPipelineError.recognizerUnavailable }
        running = true
        consecutiveFailures = 0
        // The audio engine runs for the whole listening period; recognition sessions rotate underneath it.
        capture.onBuffer = { [weak self] buffer, rate in
            guard let self else { return }
            self.lock.lock(); let req = self.request; let audio = self.segment; self.lock.unlock()
            audio?.append(buffer, rate: rate)
            req?.append(buffer)
            self.onAudioBuffer?(buffer, rate)
        }
        beginSession()
        do {
            mutedOutput = MicrophoneCapture.outputMuted()
            try capture.start(processVoice: false)
            lastAudio = .now
            lastSignal = lastAudio
            lastReport = lastAudio - .seconds(28)
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + .seconds(1), repeating: .seconds(1))
            timer.setEventHandler { [weak self] in self?.monitorInput() }
            monitor = timer
            timer.resume()
        } catch {
            stop()
            throw error
        }
    }

    /// Ends the current recognition session and starts a clean one, keeping the microphone open.
    /// Used after each handled sentence so transcripts stay short (faster, more accurate, less CPU).
    public func rotateSession(reason: String) {
        guard running else { return }
        endSession()
        beginSession()
        onSessionRestart?(reason)
    }

    private func beginSession() {
        guard let recognizer else { return }
        sessionStarted = .now
        hasTranscript = false
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.contextualStrings = recognizer.supportsOnDeviceRecognition ? ApplicationLibrary.shared.index.hints : ["Safari", "Finder", "VoicePilot", "Photoshop", "Notes"]
        if #available(macOS 13.0, *) {
            req.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
        }
        if #available(macOS 13.0, *) { req.addsPunctuation = false }
        lock.lock(); segment = requiresOwner ? VoiceSegment() : nil; request = req; lock.unlock()
        generation += 1
        let myGeneration = generation

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            // Copy plain values out before hopping to the main thread (Swift 6 data-race rules).
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let errDomain = (error as NSError?)?.domain
            let errCode = (error as NSError?)?.code
            let errText = (error as NSError?)?.localizedDescription ?? ""
            DispatchQueue.main.async { [weak self] in
                guard let self, self.running, myGeneration == self.generation else { return }
                if let text {
                    if !text.isEmpty { self.hasTranscript = true }
                    self.consecutiveFailures = 0
                    if isFinal { self.onFinal?(text) } else { self.onPartial?(text) }
                }
                guard isFinal || errCode != nil else { return }
                if let errCode, let errDomain {
                    // 1110 = no speech detected, 203/216/301 = cancelled/ended: normal end of a session.
                    let benign = (errDomain == "kAFAssistantErrorDomain" && [1110, 203, 216, 301].contains(errCode)) || errCode == 301
                    if !benign {
                        self.consecutiveFailures += 1
                        if self.consecutiveFailures >= 5 {
                            self.onError?("\(errDomain) \(errCode): \(errText)")
                            self.stop()
                            return
                        }
                    }
                }
                // Session ended on its own (pause, time limit, error): start a new one so listening never dies.
                let delay = self.consecutiveFailures == 0 ? 0.05 : min(2.0, 0.25 * Double(self.consecutiveFailures))
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, self.running, myGeneration == self.generation else { return }
                    self.rotateSession(reason: errCode.map { "session ended (\($0))" } ?? "session final")
                }
            }
        }
    }

    private func endSession() {
        lock.lock(); let req = request; request = nil; segment = nil; lock.unlock()
        req?.endAudio()
        task?.cancel()
        task = nil
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
        running = false
        generation += 1
        endSession()
        capture.stop()
    }
}

public enum SpeechPipelineError: Error {
    case recognizerUnavailable, noInput, enrollYourVoiceFirst
}

/// OpenAI Realtime / Whisper adapter stub — plug in WebSocket URL + API key from Keychain.
public final class OpenAIRealtimeSpeechAdapter: SpeechTranscribing {
    public var onPartial: ((String) -> Void)?
    public var onFinal: ((String) -> Void)?
    private let endpoint: URL

    public init(endpoint: URL) {
        self.endpoint = endpoint
    }

    public func start() throws {
        // Adapter intentionally minimal; user supplies realtime bridge.
        _ = endpoint
    }

    public func stop() {}
}
