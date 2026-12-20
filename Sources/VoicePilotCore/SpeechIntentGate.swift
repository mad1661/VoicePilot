import Foundation

/// Fast local "is this for me?" gate that filters out obvious YouTube/TV/background chatter,
/// filler words, and half-sentence fragments before hitting the vision planner.
public enum SpeechIntentGate {
    public enum Decision: Equatable, Sendable {
        case allow
        case drop(reason: String)

        public var isAllowed: Bool {
            if case .allow = self { return true }
            return false
        }
    }

    private static let fillerPhrases: Set<String> = [
        "uh", "um", "umm", "hmm", "hm", "ah", "oh", "ooh", "eh", "er",
        "yeah", "yep", "yup", "nah", "nope", "uh huh", "mm hmm", "mhm",
        "haha", "hahaha", "lol", "wow", "whoa", "nice", "cool", "neat",
        "okay", "ok", "alright", "all right", "sure", "right", "well", "so",
        "like", "you know", "i mean", "anyway", "anyways", "thanks", "thank you",
        "excuse me", "sorry", "bless you", "hello", "hey", "hi", "bye", "goodbye",
    ]

    private static let broadcastNoisePatterns: [String] = [
        #"\b(?:subscribe to (?:my|the|our) channel|hit the (?:bell|subscribe|like) button|like and subscribe|don't forget to subscribe|smash that like)\b"#,
        #"\b(?:welcome back (?:guys|everyone|to the channel)|in today's video|thanks for watching|see you in the next (?:video|one))\b"#,
        #"\b(?:sponsored by|link in the description|promo code|use code)\b"#,
        #"\b(?:quarterback|touchdown|first down|line of scrimmage|wide receiver|free throw|three pointer|home run|strikeout|innings)\b"#,
    ]

    private static let trailingFragments: Set<String> = [
        "and", "or", "but", "so", "if", "because", "that", "the", "a", "an",
        "to", "of", "in", "on", "for", "with", "about", "like", "just", "really",
        "and then", "so if", "if you", "you know what", "i think that", "i guess",
        "wait a", "hold on a", "kind of", "sort of",
    ]

    private static let commandVerbs: Set<String> = [
        "click", "tap", "press", "hit", "push", "select", "choose", "pick",
        "open", "close", "quit", "hide", "show", "minimize", "maximize", "fullscreen",
        "switch", "go", "goto", "navigate", "visit", "browse", "back", "forward",
        "scroll", "swipe", "zoom", "pan", "drag", "move",
        "type", "dictate", "write", "enter", "insert", "paste", "copy", "cut", "undo", "redo", "delete", "clear", "save", "print",
        "search", "find", "look", "check", "read", "summarize", "explain", "tell",
        "play", "pause", "mute", "unmute", "skip", "next", "previous", "reload", "refresh",
        "new", "create", "make", "add", "start", "stop", "cancel", "abort", "continue", "resume", "retry", "repeat",
        "up", "down", "left", "right", "top", "bottom", "space", "escape", "tab", "return",
        "note", "reminder", "calendar", "email", "mail", "draft", "clipboard", "shortcut", "music", "spotlight", "finder",
        "command", "cmd", "shift", "option", "control", "ctrl",
    ]

    private static let questionStarts: Set<String> = [
        "what", "where", "who", "when", "why", "how", "which", "is", "are", "can", "could", "would", "do", "does", "did",
    ]

    public static func evaluate(_ transcript: String, activeIntent: String = "") -> Decision {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .drop(reason: "empty") }

        let normalized = FastPathRouter.normalizeTranscript(trimmed)
        guard normalized.count >= 2 else { return .drop(reason: "too short") }

        // Explicit wake word always passes.
        if normalized.contains("voicepilot") || normalized.contains("voice pilot") {
            return .allow
        }

        // Known stop/cancel/shortcut phrases always pass.
        if SpeechRelevance.isStop(normalized) || SpokenShortcut.match(trimmed) != nil {
            return .allow
        }

        // Pure filler words.
        if fillerPhrases.contains(normalized) {
            return .drop(reason: "conversational filler")
        }

        // Obvious YouTube / TV / sports broadcast speech.
        for pattern in broadcastNoisePatterns {
            if normalized.range(of: pattern, options: .regularExpression) != nil {
                return .drop(reason: "broadcast/media chatter")
            }
        }

        let words = normalized.split(separator: " ").map(String.init)
        let hasCommandVerb = words.contains { commandVerbs.contains($0) }
        let isQuestion = trimmed.hasSuffix("?") || (words.first.map { questionStarts.contains($0) } ?? false)

        // Short trailing fragments with no command intent.
        if !hasCommandVerb && !isQuestion {
            if trailingFragments.contains(normalized) {
                return .drop(reason: "incomplete fragment")
            }
            if let last = words.last, words.count <= 3, ["and", "or", "but", "the", "a", "an", "to", "of", "if", "because"].contains(last) {
                return .drop(reason: "trailing fragment")
            }
        }

        // Long rambling chatter (typical of YouTube/TV audio) with no command verb, UI noun, or question.
        if words.count >= 14 && !hasCommandVerb && !isQuestion {
            return .drop(reason: "long non-command chatter")
        }

        // Single non-command word when there is no active task (e.g. stray TV word).
        if words.count == 1 && activeIntent.isEmpty && !hasCommandVerb && !isQuestion {
            // Allow known app/website-like words only if capitalized or >= 4 chars? Keep conservative:
            // let words >= 4 chars pass if they might be a button/app name (e.g. "YouTube", "Safari", "Podcasts"),
            // drop 2-3 char noise words like "the", "and", "yes", "now", "hey".
            if normalized.count <= 3 {
                return .drop(reason: "short stray word")
            }
        }

        return .allow
    }
}
