import Foundation

public enum TokenEstimator: Sendable {
    /// Rough heuristic: ~4 characters per token for English-ish text.
    public static func estimateTokens(text: String) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return 0 }
        return max(1, Int(ceil(Double(trimmed.count) / 4.0)))
    }

    public static func estimatePromptCompletion(
        prompt: String,
        completion: String
    ) -> (prompt: Int, completion: Int, total: Int) {
        let p = estimateTokens(text: prompt)
        let c = estimateTokens(text: completion)
        return (p, c, p + c)
    }
}