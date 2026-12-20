import AppKit
import AVFoundation
import Foundation
import VoicePilotCore

/// Captures continuous changed screen frames (~1 fps) + live PCM16 mono audio chunks for Live Stream Mode.
@MainActor
final class LiveMediaStreamer {
    private var frameTask: Task<Void, Never>?
    private var deduplicator = LiveFrameDeduplicator(minHammingDistance: 2)
    private var audioEngine: AVAudioEngine?
    private var isRunning = false

    var isAudioPaused: () -> Bool = { false }
    var onScreenFrame: ((UnifiedScreenView) -> Void)?
    var onAudioChunk: ((String) -> Void)?

    func start(fps: Double, sampleRate: Int) {
        stop()
        isRunning = true
        deduplicator.reset()
        startFrameLoop(fps: fps)
        startAudioTap(targetSampleRate: sampleRate)
    }

    func stop() {
        isRunning = false
        frameTask?.cancel()
        frameTask = nil
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
        }
    }

    func forceNextFrame() {
        deduplicator.reset()
    }

    private func startFrameLoop(fps: Double) {
        let intervalNs = UInt64((1.0 / max(0.25, min(4.0, fps))) * 1_000_000_000)
        frameTask = Task { [weak self] in
            while let self, self.isRunning, !Task.isCancelled {
                if let app = NSWorkspace.shared.frontmostApplication,
                   app.processIdentifier != getpid(),
                   !AccessibilityReader.protectedAppInFront,
                   !AccessibilityReader().secureFocus() {
                    if let view = await UnifiedScreenView.capture(pid: app.processIdentifier, maxWidth: 1024, quality: 0.68) {
                        if self.deduplicator.shouldEmit(hash: view.visualHash) {
                            self.onScreenFrame?(view)
                        }
                    }
                }
                do { try await Task.sleep(nanoseconds: intervalNs) } catch { break }
            }
        }
    }

    private func startAudioTap(targetSampleRate: Int) {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            DebugLog.shared.log("voice", "LiveMediaStreamer: microphone permission not authorized")
            return
        }
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: Double(targetSampleRate),
                channels: 1,
                interleaved: true
              ),
              let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            DebugLog.shared.log("voice", "LiveMediaStreamer: unable to initialize PCM16 converter")
            return
        }

        SystemAudioReference.shared.start(micSampleRate: inputFormat.sampleRate)
        let needsDownmix = inputFormat.channelCount > 1
        let monoInputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputFormat.sampleRate, channels: 1, interleaved: false)
        let cleanConverter = monoInputFormat.flatMap { AVAudioConverter(from: $0, to: targetFormat) } ?? converter
        let bufferSize = AVAudioFrameCount(inputFormat.sampleRate * 0.16) // ~160ms chunks
        inputNode.installTap(onBus: 0, bufferSize: max(1024, bufferSize), format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let monoBuf = needsDownmix ? (MicrophoneCapture.downmixToMono(buffer) ?? buffer) : buffer
            let cleanBuf = SystemAudioReference.shared.clean(monoBuf)
            let ratio = targetFormat.sampleRate / inputFormat.sampleRate
            let outCapacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else { return }
            var error: NSError?
            var consumed = false
            cleanConverter.convert(to: outBuffer, error: &error) { _, outStatus in
                if consumed {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                consumed = true
                outStatus.pointee = .haveData
                return cleanBuf
            }
            guard error == nil, outBuffer.frameLength > 0, let int16Ptr = outBuffer.int16ChannelData else { return }
            let byteCount = Int(outBuffer.frameLength) * MemoryLayout<Int16>.size
            let data = Data(bytes: int16Ptr[0], count: byteCount)
            let b64 = data.base64EncodedString()
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, !self.isAudioPaused() else { return }
                self.onAudioChunk?(b64)
            }
        }

        do {
            try engine.start()
            self.audioEngine = engine
        } catch {
            DebugLog.shared.log("voice", "LiveMediaStreamer: AVAudioEngine start failed: \(error.localizedDescription)")
        }
    }
}
