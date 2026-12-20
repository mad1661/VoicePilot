import Accelerate
import AVFoundation
import Foundation
import VoicePilotCore

// One short-lived mono buffer per recognition request. Never write PCM to disk.
final class VoiceSegment: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Float]()
    private var rate = 0.0
    private var invalid = false

    func append(_ pcm: AVAudioPCMBuffer, rate hz: Double) {
        guard let channel = pcm.floatChannelData?[0] else { return }
        let count = Int(pcm.frameLength)
        lock.lock()
        defer { lock.unlock() }
        guard !invalid, (8000...192000).contains(hz), rate == 0 || hz == rate,
              samples.count + count <= Int(65 * hz) else { invalid = true; return }
        rate = hz
        samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: count))
    }

    func take() -> ([Float], Double) {
        lock.lock()
        defer { samples = []; invalid = false; rate = 0; lock.unlock() }
        return invalid ? ([], 0) : (samples, rate)
    }
}

// Local acoustic heuristic. Not biometric authentication or replay detection.
// Use voiced-frame pitch and spectral shape rather than cosine over raw Hz and energy.
enum OwnerVoice {
    static let bands = 16
    static let width = bands + 1
    static let phrases = [
        "Open Safari and show me the latest race results.",
        "Switch to Photoshop and create a new document.",
        "Go back to Notes and add the next item to my list."
    ]

    /// 4 quick clips for Neural Voice ID (3 real short commands + 1 natural sentence at normal sitting distance).
    static let neuralPrompts: [(phrase: String, seconds: Int)] = [
        ("Scroll down", 3),
        ("Click that", 3),
        ("Pause", 3),
        ("Open Safari and check YouTube", 4),
    ]

    static func valid(_ profile: Voiceprint) -> Bool {
        if profile.isNeural, let clips = profile.clipEmbeddings {
            return (1...6).contains(clips.count) && clips.allSatisfy {
                $0.count == NeuralSpeakerEngine.embeddingDim && $0.allSatisfy { $0.isFinite && abs($0) <= 2 }
            }
        }
        return profile.sampleRate == 8000 && profile.features.count == width * phrases.count &&
        profile.features.allSatisfy { $0.isFinite && abs($0) < 10 } &&
        (0..<phrases.count).allSatisfy { (5.8...8.6).contains(profile.features[$0 * width]) }
    }

    static func frames(_ raw: [Float], rate: Double) -> [[Double]] {
        guard (8000...192000).contains(rate), raw.count >= Int(rate * 0.18),
              raw.count <= Int(rate * 65), raw.allSatisfy(\.isFinite) else { return [] }
        let ratio = rate / 8000
        let n = Int(Double(raw.count) / ratio)
        var x = [Float](repeating: 0, count: n)
        var start = 0
        for i in 0..<n {
            let end = min(raw.count, Int(Double(i + 1) * ratio))
            var v: Float = 0
            for j in start..<end { v += raw[j] }
            x[i] = v / Float(max(1, end - start))
            start = end
        }
        guard let fft = vDSP_DFT_zop_CreateSetup(nil, 256, .FORWARD) else { return [] }
        defer { vDSP_DFT_DestroySetup(fft) }
        let zero = [Float](repeating: 0, count: 256)
        var window = zero, re = zero, im = zero, block = zero
        vDSP_hann_window(&window, 256, Int32(vDSP_HANN_NORM))
        var result = [[Double]]()
        let edges = [2,5,8,11,15,19,24,29,35,42,50,59,69,81,94,109,127]
        for offset in stride(from: 0, through: n - 384, by: 160) {
            let pitch: Int = x.withUnsafeBufferPointer { buffer in
                let p = buffer.baseAddress! + offset
                var a: Float = 0
                vDSP_dotpr(p, 1, p, 1, &a, 256)
                guard a > 0.0004 else { return 0 }
                var best: Float = 0.47
                var lag = 0
                for l in 24...120 {
                    var cross: Float = 0, b: Float = 0
                    vDSP_dotpr(p, 1, p+l, 1, &cross, 256)
                    vDSP_dotpr(p+l, 1, p+l, 1, &b, 256)
                    let value = cross / max(1e-10, sqrt(a*b)) - Float(l) * 0.00065
                    if value > best { best = value; lag = l }
                }
                return lag
            }
            guard pitch > 0 else { continue }
            for j in 0..<256 { block[j] = window[j] * x[offset+j] }
            vDSP_DFT_Execute(fft, block, zero, &re, &im)
            var energy = [Double](repeating: 0, count: bands)
            for b in 0..<bands {
                for i in edges[b]..<edges[b+1] { energy[b] += Double(re[i]*re[i] + im[i]*im[i]) }
                energy[b] /= Double(edges[b+1] - edges[b])
            }
            let peak = energy.max() ?? 0
            guard peak > 1e-8, peak.isFinite else { continue }
            let shape = energy.map { log10(max(1e-5, $0 / peak)) }
            let mean = shape.reduce(0,+) / Double(bands)
            result.append([log2(8000 / Double(pitch))] + shape.map { $0 - mean })
        }
        return result
    }

    /// Minimum voiced frames (20 ms hop) needed to score an utterance: 5 frames ~= 0.13 s of voicing,
    /// so short commands ("Close", "Stop") still get a real score instead of 0.
    static let minVoicedFrames = 5

    static func summary(_ rows: [[Double]]) -> [Double]? {
        guard rows.count >= minVoicedFrames, rows.allSatisfy({ $0.count == width }) else { return nil }
        var out = [Double](repeating: 0, count: width)
        out[0] = rows.map { $0[0] }.sorted()[rows.count / 2]
        for row in rows { for i in 1..<width { out[i] += row[i] / Double(rows.count) } }
        return out
    }

    static func enrollmentSample(_ raw: [Float], rate: Double) -> [Double]? {
        let rows = frames(raw, rate: rate)
        guard rows.count >= 40, let center = summary(rows) else { return nil }
        // Reject constant test tones and very short recordings.
        let variation = rows.reduce(0.0) { $0 + abs($1[0] - center[0]) } / Double(rows.count)
        guard variation > 0.015 else { return nil }
        return center
    }

    static func similarity(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == width, b.count == width else { return 0 }
        let pitch = abs(a[0] - b[0])
        let delta = (1..<width).reduce(0.0) { sum, i in
            let d = a[i] - b[i]
            return sum + d*d
        }
        return max(0, 1 - 0.70 * pitch - 0.36 * sqrt(delta / Double(bands)))
    }

    static func score(_ raw: [Float], rate: Double, profile: Voiceprint) -> Double {
        score(rows: frames(raw, rate: rate), profile: profile)
    }

    /// Scores the whole utterance and returns the voiced-frame count and voiced span (seconds) for logging.
    static func evaluate(_ raw: [Float], rate: Double, profile: Voiceprint) -> (score: Double, voicedFrames: Int, voicedSeconds: Double) {
        let rows = frames(raw, rate: rate)
        let span = rows.isEmpty ? 0 : Double(rows.count - 1) * 0.02 + 0.032
        return (score(rows: rows, profile: profile), rows.count, span)
    }

    /// Multi-window check: a matching speaker at the start must not mask a different voice at the end.
    /// Windows are 0.48 s (24 frames) normally, 0.32 s for short utterances (< 0.9 s of voicing), so a short
    /// command isn't penalized by windows dominated by syllable edges or trailing room noise.
    static func score(rows allRows: [[Double]], profile: Voiceprint) -> Double {
        guard valid(profile) else { return 0 }
        // With fewer than 24 voiced frames the old code used the median of per-frame scores, so a brief
        // command with a few odd frames (plosives, word edges) could be rejected. Use the utterance summary
        // down to minVoicedFrames instead.
        let rows = allRows
        guard let whole = summary(rows) else {
            return 0
        }
        let refs = (0..<phrases.count).map { Array(profile.features[($0*width)..<(($0+1)*width)]) }
        func scoreOne(_ row: [Double]) -> Double {
            let scores = refs.map { similarity(row, $0) }.sorted()
            return scores[1]
        }
        var score = scoreOne(whole)
        // A matching speaker at the start must not mask a different voice at the end.
        // Short commands (<= ~1.1 s of voicing) are scored as a whole: there isn't enough audio for a
        // different speaker to hide inside, and small windows are noisy.
        if rows.count > 56 {
            let win = 24
            for end in stride(from: rows.count, through: win, by: -12) {
                if let part = summary(Array(rows[(end-win)..<end])) { score = min(score, scoreOne(part) + 0.07) }
            }
            if let first = summary(Array(rows.prefix(win))) { score = min(score, scoreOne(first) + 0.07) }
        }
        return score
    }
}

struct SpeakerProfile: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    let print: Voiceprint
    var allowed: Bool
}

struct SpeakerRoster: Codable, Equatable, Sendable {
    private(set) var people: [SpeakerProfile] = []
    var hasAllowed: Bool { people.contains(where: \.allowed) }
    var hasLegacyProfiles: Bool { people.contains(where: { $0.print.isLegacy }) }
    var hasNeuralProfiles: Bool { people.contains(where: { $0.print.isNeural }) }
    enum Issue: LocalizedError {
        case invalidName, duplicate, unreadable, inconsistent
        var errorDescription: String? {
            switch self {
            case .invalidName: "Enter a name between 1 and 40 characters."
            case .duplicate: "That name already exists. Choose another."
            case .unreadable: "Couldn’t read the saved profiles. Voice access is blocked."
            case .inconsistent: "The samples don’t match closely enough. Record all three again."
            }
        }
    }

    mutating func add(_ name: String, print: Voiceprint) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 40, !cleaned.contains(where: { $0.isNewline }) else { throw Issue.invalidName }
        guard !people.contains(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) else { throw Issue.duplicate }
        guard OwnerVoice.valid(print) else { throw Issue.inconsistent }
        people.append(.init(id: UUID(), name: cleaned, print: print, allowed: people.isEmpty))
    }

    mutating func allow(_ id: UUID, enabled: Bool, exclusive: Bool = false) {
        guard people.contains(where: { $0.id == id }) else { return }
        for i in people.indices {
            if people[i].id == id { people[i].allowed = enabled }
            else if exclusive { people[i].allowed = false }
        }
    }
    mutating func remove(_ id: UUID) { people.removeAll { $0.id == id } }

    /// Replaces an existing profile (e.g. legacy -> neural re-enroll) or adds a new one.
    mutating func upsert(_ name: String, print: Voiceprint, replacing id: UUID? = nil) throws {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 40, !cleaned.contains(where: { $0.isNewline }) else { throw Issue.invalidName }
        guard OwnerVoice.valid(print) else { throw Issue.inconsistent }
        if let id, let idx = people.firstIndex(where: { $0.id == id }) {
            let wasAllowed = people[idx].allowed
            people[idx] = SpeakerProfile(id: id, name: cleaned, print: print, allowed: wasAllowed)
            return
        }
        if let idx = people.firstIndex(where: { $0.name.localizedCaseInsensitiveCompare(cleaned) == .orderedSame }) {
            let existing = people[idx]
            people[idx] = SpeakerProfile(id: existing.id, name: cleaned, print: print, allowed: existing.allowed)
            return
        }
        people.append(.init(id: UUID(), name: cleaned, print: print, allowed: people.isEmpty))
    }

    struct Match: Sendable {
        let person: SpeakerProfile?
        let score: Double
        let ambiguous: Bool
        let backend: String
        let bestClip: Int
        let latencyMs: Double

        init(person: SpeakerProfile?, score: Double, ambiguous: Bool, backend: String = "mfcc", bestClip: Int = 0, latencyMs: Double = 0) {
            self.person = person
            self.score = score
            self.ambiguous = ambiguous
            self.backend = backend
            self.bestClip = bestClip
            self.latencyMs = latencyMs
        }

        func accepted(at threshold: Double) -> Bool {
            person?.allowed == true && !ambiguous && score >= threshold
        }
    }

    func match(_ samples: [Float], rate: Double) -> Match {
        // Layer 2 & 3: Prefer native CoreML WeSpeaker CAM++ neural embeddings when neural profiles exist.
        if hasNeuralProfiles, let live = NeuralSpeakerEngine.shared.embed(samples, sampleRate: rate) {
            let neuralScores: [(SpeakerProfile, Double, Int)] = people.compactMap { person in
                guard person.print.isNeural, let clips = person.print.clipEmbeddings else { return nil }
                let m = MultiClipMatcher.score(live: live.embedding, prototypes: clips)
                return (person, m.score, m.bestClipIndex + 1)
            }.sorted { $0.1 > $1.1 }
            if let best = neuralScores.first, best.1 > 0 {
                let amb = neuralScores.count > 1 && best.1 - neuralScores[1].1 < 0.04
                return Match(person: best.0, score: best.1, ambiguous: amb, backend: "neural", bestClip: best.2, latencyMs: live.latencyMs)
            }
            return Match(person: nil, score: 0, ambiguous: true, backend: "neural", bestClip: 0, latencyMs: live.latencyMs)
        }
        // Fallback: legacy acoustic MFCC/pitch scorer.
        let t0 = CFAbsoluteTimeGetCurrent()
        let rows = OwnerVoice.frames(samples, rate: rate)
        let scores = people.map { ($0, OwnerVoice.score(rows: rows, profile: $0.print)) }.sorted { $0.1 > $1.1 }
        let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
        guard let best = scores.first, best.1 > 0 else { return .init(person: nil, score: 0, ambiguous: true, backend: "mfcc", bestClip: 0, latencyMs: ms) }
        return Match(person: best.0, score: best.1, ambiguous: scores.count > 1 && best.1 - scores[1].1 < 0.04, backend: "mfcc", bestClip: 0, latencyMs: ms)
    }

    static func read(at url: URL) throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        let bytes = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        if let result = try? decoder.decode(Self.self, from: bytes),
           Set(result.people.map(\.id)).count == result.people.count,
           result.people.allSatisfy({ OwnerVoice.valid($0.print) }) { return result }
        if let legacy = try? decoder.decode(Voiceprint.self, from: bytes) {
            var roster = Self()
            if OwnerVoice.valid(legacy) { try roster.add("My voice", print: legacy) }
            return roster
        }
        throw Issue.unreadable
    }

    func save(at url: URL) throws {
        let fm = FileManager.default
        let folder = url.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        guard fm.createFile(atPath: temp.path, contents: try JSONEncoder().encode(self),
                            attributes: [.posixPermissions: 0o600]),
              rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
