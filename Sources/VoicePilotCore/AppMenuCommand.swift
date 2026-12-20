import Foundation

/// Resolve an intention against what the current application actually offers.
/// Keep arguments (e.g. "called Friday") and multi-step requests for the planner.
public enum AppMenuCommand {
    public static func requestedTitle(_ speech: String) -> String? {
        let text = FastPathRouter.withoutTrailingPlease(
            FastPathRouter.withoutPolitePrefix(FastPathRouter.normalizeTranscript(speech)))
        if text.range(of: #"\b(and|then|without|instead|except|unless|but|before|after|called|named|saying|with|in|for|to|about|containing)\b"#, options: .regularExpression) != nil { return nil }
        if ["zoom in", "zoom out"].contains(text) { return nil }
        let creation = #"^(?:(?:start|create|make|add|open|give me|write) (?:me )?(?:a |an )?new |(?:start|create|make|add) (?:me )?(?:a |an )|new )"#
        if let prefix = text.range(of: creation, options: .regularExpression) {
            let object = String(text[prefix.upperBound...])
            guard !object.isEmpty, object != "tab", object.split(separator: " ").count <= 4 else { return nil }
            return "new " + object
        }
        let label = text.replacingOccurrences(of: #"^(show|hide|toggle|insert) the "#, with: "$1 ", options: .regularExpression)
        return permits(label) ? label : nil
    }

    public static func permits(_ title: String) -> Bool {
        let key = FastPathRouter.normalizeTranscript(title)
        guard !key.isEmpty, key.count <= 65, !title.contains("\n") else { return false }
        let action = VoiceAction(kind: .clickElement, parameters: ["label": title])
        guard !SafetyPolicy.default.requiresConfirmation(for: action) else { return false }
        return ["new ", "show ", "hide ", "toggle ", "insert ", "sort by ", "zoom ", "arrange by "].contains { key.hasPrefix($0) }
            || ["new", "select all", "find", "find next", "find previous", "redo", "bold", "italic", "underline",
                "actual size", "bring all to front", "enter full screen", "exit full screen"].contains(key)
    }

    public static func uniqueIndex(_ title: String, in titles: [String]) -> Int? {
        guard permits(title) else { return nil }
        let key = FastPathRouter.normalizeTranscript(title)
        let matches = titles.indices.filter { FastPathRouter.normalizeTranscript(titles[$0]) == key }
        return matches.count == 1 ? matches.first : nil
    }
}
