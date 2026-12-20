import Foundation

/// "more" / "keep scrolling" style follow-ups repeat the last scroll once, and single-step
/// scroll/navigation requests never continue into the autonomous planner loop.
public enum ScrollRepeat {
    static let repeatPhrases: Set<String> = [
        "more", "scroll more", "a little more", "little more", "a bit more", "bit more",
        "keep scrolling", "keep going", "further", "go further", "continue scrolling", "some more", "more please"
    ]
    static let singleStepPhrases: Set<String> = [
        "scroll down", "scroll up", "page down", "page up", "go back", "go forward", "back", "forward",
        "scroll to top", "scroll to bottom", "scroll left", "scroll right"
    ]

    public static func normalize(_ s: String) -> String {
        s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public static func isRepeatPhrase(_ s: String) -> Bool { repeatPhrases.contains(normalize(s)) }

    /// The scroll to run for a repeat phrase, given the last scroll direction (nil if none recent).
    public static func repeatScroll(for s: String, lastScroll: VoiceAction.Kind?) -> VoiceAction.Kind? {
        guard isRepeatPhrase(s), let last = lastScroll, last == .scrollDown || last == .scrollUp else { return nil }
        return last
    }

    public static func isSingleStepRequest(_ s: String) -> Bool {
        let n = normalize(s)
        return singleStepPhrases.contains(n) || repeatPhrases.contains(n)
    }
}
