import XCTest
@testable import VoicePilotCore

final class EchoCancellerTests: XCTestCase {
    func noise(_ n: Int, seed: inout UInt64, amp: Float) -> [Float] {
        (0..<n).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return (Float(seed >> 40) / Float(1 << 24) - 0.5) * 2 * amp
        }
    }

    func rms(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        return sqrt(x.reduce(0) { $0 + $1 * $1 } / Float(x.count))
    }

    func db(_ a: Float, _ b: Float) -> Float { 20 * log10((a + 1e-9) / (b + 1e-9)) }

    /// Room echo: delayed, attenuated, with a couple of reflections.
    func echo(_ ref: [Float], delay: Int) -> [Float] {
        var out = [Float](repeating: 0, count: ref.count)
        for n in 0..<ref.count {
            if n - delay >= 0 { out[n] += 0.6 * ref[n - delay] }
            if n - delay - 180 >= 0 { out[n] += 0.25 * ref[n - delay - 180] }
            if n - delay - 530 >= 0 { out[n] -= 0.12 * ref[n - delay - 530] }
        }
        return out
    }

    func run(_ mic: [Float], ref: [Float], chunk: Int = 2048) -> [Float] {
        let aec = EchoCanceller()
        var out: [Float] = []
        var i = 0
        while i < mic.count {
            let end = min(mic.count, i + chunk)
            aec.pushReference(Array(ref[i..<end]))
            out.append(contentsOf: aec.process(mic: Array(mic[i..<end])))
            i = end
        }
        return out
    }

    func testPureSystemAudioIsSuppressedBelowRecognitionThreshold() {
        var seed: UInt64 = 7
        let n = 48000 * 6
        let ref = noise(n, seed: &seed, amp: 0.3)
        let mic = echo(ref, delay: 960)
        let out = run(mic, ref: ref)
        XCTAssertEqual(out.count, mic.count)
        let tail = (n - 48000 * 2)..<n
        let reduction = db(rms(mic[tail]), rms(out[tail]))
        print("pure echo reduction dB:", reduction)
        XCTAssertGreaterThan(reduction, 20, "system audio should be suppressed by >20 dB")
        XCTAssertLessThan(rms(out[tail]), 0.007, "residual should be below the speech activity threshold")
    }

    func testNearEndVoiceIsPreservedWhileEchoIsReduced() {
        var seed: UInt64 = 11
        let n = 48000 * 8
        let ref = noise(n, seed: &seed, amp: 0.3)
        var voice = [Float](repeating: 0, count: n)
        // Near-end "voice": harmonic tone bursts during seconds 5-7 only.
        for i in (48000 * 5)..<(48000 * 7) {
            let t = Float(i) / 48000
            voice[i] = 0.18 * sin(2 * .pi * 180 * t) + 0.08 * sin(2 * .pi * 540 * t) + 0.04 * sin(2 * .pi * 1250 * t)
        }
        let echoSig = echo(ref, delay: 1200)
        let mic = zip(echoSig, voice).map(+)
        let out = run(mic, ref: ref)
        let echoOnly = (48000 * 3)..<(48000 * 5)
        let reduction = db(rms(echoSig[echoOnly]), rms(out[echoOnly]))
        print("echo-only reduction dB:", reduction)
        XCTAssertGreaterThan(reduction, 15)
        let talk = (48000 * 5 + 12000)..<(48000 * 7)
        let voiceKept = db(rms(out[talk]), rms(voice[talk]))
        print("near-end level change dB:", voiceKept)
        XCTAssertGreaterThan(voiceKept, -6, "near-end voice should stay audible")
    }


    func testNegativeLagAndReverberantSpeakerEchoIsCrushed() {
        // Simulate real-world MacBook YouTube audio: speech-like modulated bursts + heavy room reverb +
        // negative lag (-50ms: SCStream reference arrives 2400 samples AFTER AVAudioEngine mic callback).
        var seed: UInt64 = 42
        let n = 48000 * 6
        var ref = noise(n, seed: &seed, amp: 0.35)
        // Modulate ref into syllable-like bursts (3 Hz speech envelope)
        for i in 0..<n {
            let env = 0.5 + 0.5 * sin(2 * .pi * 3.2 * Float(i) / 48000)
            ref[i] *= env
        }
        // Heavy reverberant room path (multiple reflections spanning 80ms + polarity inversion)
        var mic = [Float](repeating: 0, count: n)
        let negLag = 2400 // -50ms: mic receives acoustic signal 50ms BEFORE SCStream delivers ref
        for i in 0..<n {
            if i + negLag < n { mic[i] += -0.45 * ref[i + negLag] }
            if i + negLag - 420 >= 0 && i + negLag - 420 < n { mic[i] += 0.28 * ref[i + negLag - 420] }
            if i + negLag - 1350 >= 0 && i + negLag - 1350 < n { mic[i] += -0.18 * ref[i + negLag - 1350] }
            if i + negLag - 2900 >= 0 && i + negLag - 2900 < n { mic[i] += 0.12 * ref[i + negLag - 2900] }
        }
        let out = run(mic, ref: ref, chunk: 1920)
        let tail = (n - 48000 * 2)..<n
        let reduction = db(rms(mic[tail]), rms(out[tail]))
        print("negative-lag reverb echo reduction dB:", reduction, "outRMS:", rms(out[tail]))
        XCTAssertGreaterThan(reduction, 18, "negative-lag reverberant speaker echo must be crushed >18 dB")
        XCTAssertLessThan(rms(out[tail]), 0.007, "residual must stay below speech activity threshold")
    }


    func testMacBookRealTelemetryYouTubeBleedOutputsPureZeroSilence() {
        // Reproduces Mark's exact 5:44 PM ET MacBook Pro telemetry:
        // refRMS ≈ 0.030, micRMS ≈ 0.009 (coupling ~0.30), lag ≈ -20ms, room reverb where linear NLMS gets ~1 dB.
        var seed: UInt64 = 99
        let n = 48000 * 6
        var ref = noise(n, seed: &seed, amp: 0.055) // RMS ≈ 0.031
        for i in 0..<n {
            let speechEnv = 0.6 + 0.4 * sin(2 * .pi * 2.8 * Float(i) / 48000)
            ref[i] *= speechEnv
        }
        // Uncorrelated phase-scrambled room bleed at ~0.30 coupling (micRMS ≈ 0.009)
        var mic = [Float](repeating: 0, count: n)
        var roomSeed: UInt64 = 1234
        let roomCarrier = noise(n, seed: &roomSeed, amp: 1.0)
        for i in 0..<n {
            // Envelope follows ref (same speaker energy) but waveform is heavily phase-scrambled by room reverb
            let refEnv = abs(ref[min(n - 1, i + 960)])
            mic[i] = refEnv * 0.45 * roomCarrier[i]
        }
        // Seconds 4..5: Mark speaks over YouTube at his real MacBook Pro voice level (~0.08 RMS)
        for i in (48000 * 4)..<(48000 * 5) {
            let t = Float(i) / 48000
            mic[i] += 0.11 * sin(2 * .pi * 175 * t) + 0.05 * sin(2 * .pi * 525 * t)
        }
        let out = run(mic, ref: ref, chunk: 4800) // real AVAudioEngine 100ms chunk size!
        let youtubeOnly = (48000 * 2)..<(48000 * 4)
        let ytOutRMS = rms(out[youtubeOnly])
        print("MacBook YouTube-only outRMS:", ytOutRMS)
        XCTAssertLessThan(ytOutRMS, 0.0005, "YouTube-only bleed must be gated to pure digital silence (0.0)")

        let markTalking = (48000 * 4 + 9600)..<(48000 * 5)
        let markOutRMS = rms(out[markTalking])
        print("MacBook Mark-over-YouTube outRMS:", markOutRMS)
        XCTAssertGreaterThan(markOutRMS, 0.04, "Mark speaking over YouTube must open the gate cleanly")
    }

    func testNoReferenceLeavesMicUntouched() {
        var seed: UInt64 = 3
        let mic = noise(48000, seed: &seed, amp: 0.2)
        let aec = EchoCanceller()
        var out: [Float] = []
        var i = 0
        while i < mic.count {
            let end = min(mic.count, i + 1024)
            out.append(contentsOf: aec.process(mic: Array(mic[i..<end])))
            i = end
        }
        XCTAssertEqual(out.count, mic.count)
        // Only the initial latency zeros differ.
        XCTAssertEqual(rms(out[(4096)...]), rms(mic[(4096 - 1024)..<(mic.count - 1024)]), accuracy: 0.002)
    }
}

final class SpokenShortcutTests: XCTestCase {
    func testCloseTabPhrases() {
        for p in ["close tab", "Close the tab", "close this tab", "Please close the tab"] {
            XCTAssertEqual(SpokenShortcut.match(p)?.kind, .closeTab, p)
        }
    }

    func testLiteralShortcuts() throws {
        let w = try XCTUnwrap(SpokenShortcut.match("hit command W"))
        XCTAssertEqual(w.kind, .hotkey)
        XCTAssertEqual(w.parameters["keyCode"], "13")
        XCTAssertEqual(w.parameters["command"], "true")
        let t = try XCTUnwrap(SpokenShortcut.parseLiteral("press shift command T"))
        XCTAssertEqual(t.keyCode, 17)
        XCTAssertTrue(t.shift && t.command)
        let esc = try XCTUnwrap(SpokenShortcut.parseLiteral("command option escape"))
        XCTAssertEqual(esc.keyCode, 53)
        XCTAssertTrue(esc.command && esc.option)
        XCTAssertEqual(SpokenShortcut.parseLiteral("hit enter")?.keyCode, 36)
        XCTAssertEqual(SpokenShortcut.parseLiteral("press space")?.keyCode, 49)
    }

    func testBareDirectionsAreLeftToContext() {
        for p in ["up", "down", "left", "right"] {
            XCTAssertNil(SpokenShortcut.match(p), p)
        }
        XCTAssertEqual(SpokenShortcut.parseLiteral("press left")?.keyCode, 123)
    }


    func testOrdinalTabAndCloseOutShortcuts() {
        XCTAssertEqual(SpokenShortcut.match("Click on the first tab")?.parameters["label"], "Cmd+1")
        XCTAssertEqual(SpokenShortcut.match("Open the second tab")?.parameters["label"], "Cmd+2")
        XCTAssertEqual(SpokenShortcut.match("switch to the third tab")?.parameters["label"], "Cmd+3")
        XCTAssertEqual(SpokenShortcut.match("go to last tab")?.parameters["label"], "Cmd+9")
        XCTAssertEqual(SpokenShortcut.match("close out of this tab")?.kind, .closeTab)
    }

    func testLibraryPhrases() {
        XCTAssertEqual(SpokenShortcut.match("reopen closed tab")?.parameters["label"], "Shift+Cmd+T")
        XCTAssertEqual(SpokenShortcut.match("save")?.kind, .hotkey)
        XCTAssertEqual(SpokenShortcut.match("select all")?.parameters["keyCode"], "0")
        XCTAssertNil(SpokenShortcut.match("open safari"))
    }
}
