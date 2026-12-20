import Foundation

public enum SpeculativePlannerEvent: Equatable, Sendable {
    case beginPrefetch(stablePrefix: String, generation: Int)
}

public enum SpeculativeFinalizeResult: Equatable, Sendable {
    case reusePrefetch(generation: Int)
    case cancelAndReplan(reason: String)
    case noActivePrefetch
}

/// Starts speculative world/plan prep while partial speech stabilizes (owner-verified only).
public struct SpeculativePlannerController: Sendable {
    public var minWords: Int
    public var stabilityMs: Int
    public var materialDivergenceWordDelta: Int

    private var lastPartial: String = ""
    private var stablePrefix: String?
    private var stableSince: Date?
    private var generation: Int = 0
    private var activeGeneration: Int?

    public init(minWords: Int = 4, stabilityMs: Int = 350, materialDivergenceWordDelta: Int = 2) {
        self.minWords = minWords
        self.stabilityMs = stabilityMs
        self.materialDivergenceWordDelta = materialDivergenceWordDelta
    }

    public mutating func reset() {
        lastPartial = ""
        stablePrefix = nil
        stableSince = nil
        activeGeneration = nil
    }

    public mutating func observePartial(_ text: String, now: Date, ownerVerified: Bool, isComplex: Bool) -> SpeculativePlannerEvent? {
        guard ownerVerified, isComplex else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        guard words.count >= minWords else {
            lastPartial = trimmed
            stablePrefix = nil
            stableSince = nil
            return nil
        }

        if trimmed == lastPartial, let since = stableSince {
            let ms = Int(now.timeIntervalSince(since) * 1000)
            if ms >= stabilityMs, activeGeneration == nil {
                generation += 1
                activeGeneration = generation
                stablePrefix = trimmed
                return .beginPrefetch(stablePrefix: trimmed, generation: generation)
            }
            return nil
        }

        lastPartial = trimmed
        stableSince = now
        return nil
    }

    public mutating func finalize(_ finalText: String) -> SpeculativeFinalizeResult {
        let final = finalText.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { reset() }

        guard let gen = activeGeneration, let prefix = stablePrefix else {
            return .noActivePrefetch
        }

        if materiallyDiverged(prefix: prefix, final: final) {
            return .cancelAndReplan(reason: "final transcript diverged from speculative prefix")
        }
        if final.hasPrefix(prefix) || prefix.hasPrefix(final) {
            return .reusePrefetch(generation: gen)
        }
        return .cancelAndReplan(reason: "material change in final wording")
    }

    public func cachedPrefix() -> String? { stablePrefix }

    private func materiallyDiverged(prefix: String, final: String) -> Bool {
        let p = prefix.lowercased().split(whereSeparator: { $0.isWhitespace })
        let f = final.lowercased().split(whereSeparator: { $0.isWhitespace })
        guard !p.isEmpty, !f.isEmpty else { return true }
        let common = zip(p, f).prefix(min(p.count, f.count)).filter { $0 == $1 }.count
        let denom = max(p.count, f.count)
        return Double(common) / Double(denom) < 0.55
    }
}