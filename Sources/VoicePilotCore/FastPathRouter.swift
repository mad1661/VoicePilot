import Foundation

/// Sub-150ms deterministic router for high-frequency desktop navigation commands.
/// Supports incremental matching on streaming partial transcripts.
public struct FastPathRouter: Sendable {
    public struct Match: Equatable, Sendable {
        public var action: VoiceAction
        public var matchedPhrase: String
        public var consumedThrough: String.Index?
    }

    private struct Rule: Sendable {
        var patterns: [String]
        var kind: VoiceAction.Kind
        var parameterKeys: [String]
        var buildParams: (@Sendable ([String]) -> [String: String])?
        /// "go to" / "navigate to": a site name is as likely as an app name.
        var isNavigation: Bool = false
    }

    private let rules: [Rule]
    private let appAliases: [String: String]

    private let installedApps: [String: String]

    public init(appAliases: [String: String] = FastPathRouter.defaultAppAliases, installedApps: [String: String] = [:]) {
        self.installedApps = installedApps
        self.appAliases = appAliases
        self.rules = FastPathRouter.buildRules()
    }

    /// Returns the best match for the full transcript (normalized).
    public func match(transcript: String) -> Match? {
        let normalized = Self.normalize(transcript)
        guard !normalized.isEmpty else { return nil }
        var existing = firstMatch(in: normalized, fullText: normalized)
        // Existing routes win; the shortcut library only fills gaps (e.g. "close the tab", "hit command W").
        if existing == nil, let shortcut = SpokenShortcut.match(transcript) {
            return Match(action: shortcut, matchedPhrase: normalized, consumedThrough: normalized.endIndex)
        }
        guard var match = existing else { return nil }
        existing = nil
        if shouldEscalateToPlanner(normalized: normalized, match: match) { return nil }
        if match.action.kind == .typeText || match.action.kind == .dictateText,
           let original = Self.originalTypedText(in: transcript) {
            match.action.parameters["text"] = original
        }
        return match
    }

    /// Incremental: fires when a complete phrase is detected at the end of a partial stream.
    public func matchIncremental(partialTranscript: String, alreadyConsumed: inout String) -> Match? {
        let normalized = Self.normalize(partialTranscript)
        guard !normalized.isEmpty else { return nil }

        let search = Self.unconsumedTail(partial: partialTranscript, consumed: alreadyConsumed)
        guard !search.isEmpty else { return nil }

        if let m = firstMatch(in: search, fullText: normalized) {
            if shouldEscalateToPlanner(normalized: normalized, match: m) { return nil }
            // Partials grow word by word ("go to you" -> "go to youtube dot com", "type hel" -> "type hello").
            // Only fire commands whose meaning cannot change as more words arrive; the final transcript
            // handles everything else.
            if !Self.isSafeForIncremental(m.action, appAliases: appAliases) { return nil }
            alreadyConsumed = normalized
            return m
        }
        return nil
    }

    /// Multi-step phrasing or oversized captures should use the Smart Planner.
    public func shouldEscalateToPlanner(normalized: String, match: Match) -> Bool {
        let kind = match.action.kind
        if kind == .typeText || kind == .dictateText { return false }

        if let app = match.action.parameters["app"], installedApps[Self.normalize(app)] == app {
            // A complete installed name can itself contain words like "My" or "After".
            return false
        }
        if normalized.range(of: #"\b(and|then|after|before|instead|except|unless|but|without)\b"#, options: .regularExpression) != nil {
            return true
        }
        let params = match.action.parameters
        if let target = params["label"] ?? params["app"] ?? params["query"] ?? params["target"] {
            let tokens = target.split(separator: " ")
            if params["query"] == nil && tokens.count > 5 { return true }
            if target.range(of: #"\b(this|that|it|these|those|there|here|same|again|earlier|current|previous|next|last|first|second|other|my|above|below|one on|in the|in a|on the|for me)\b"#, options: .regularExpression) != nil {
                return true
            }
            if params["urlFallback"] != nil && target.hasPrefix("the ") { return true }
        }
        return false
    }

    /// Give short commands a chance to grow before committing an action. Never
    /// shorten a dictated sentence or an unfinished multi-step request.
    public func pauseMilliseconds(for transcript: String) -> Int {
        if let button = ButtonRequest(transcript), button.navigation { return 340 }
        guard let action = match(transcript: transcript)?.action else { return 900 }
        switch action.kind {
        case .stop, .cancel: return 0
        case .typeText, .dictateText: return 900
        case .menuCommand, .clickElement, .focusElement: return 650
        case .openURL: return action.parameters["query"] == nil ? 560 : 760
        case .switchApp, .openApp:
            if let name = action.parameters["app"], installedApps[Self.normalize(name)] != nil { return 480 }
            return Self.isSafeForIncremental(action, appAliases: appAliases) ? 480 : 900
        default: return 360
        }
    }

    private func firstMatch(in segment: String, fullText: String) -> Match? {
        let bare = Self.withoutPolitePrefix(segment)
        let command = Self.withoutTrailingPlease(bare)
        if let title = AppMenuCommand.requestedTitle(segment), AppMenuCommand.permits(title) {
            return Match(action: VoiceAction(kind: .menuCommand, parameters: ["label": title]),
                         matchedPhrase: title, consumedThrough: fullText.endIndex)
        }
        for rule in rules {
            for pattern in rule.patterns {
                let captures: [String]
                if let brace = pattern.firstIndex(of: "{") {
                    // All argument rules have a single trailing capture.
                    let prefix = pattern[..<brace]
                    let literal = rule.kind == .typeText || rule.kind == .dictateText
                    let input = literal ? bare : command
                    guard input.hasPrefix(prefix), input.count > prefix.count else { continue }
                    let argument = String(input.dropFirst(prefix.count))
                    if literal && Self.needsWritingContext(verb: String(prefix), argument: argument) { return nil }
                    captures = [argument]
                } else {
                    guard command == pattern else { continue }
                    captures = []
                }
                var params = rule.buildParams?(captures) ?? Dictionary(uniqueKeysWithValues: zip(rule.parameterKeys, captures))
                var kind = rule.kind
                if let name = params["app"] {
                    let cleaned = name.replacingOccurrences(of: #"^(?:the |my )|(?: for me| application| app)$"#, with: "", options: .regularExpression)
                    let installed = installedApps[name] ?? installedApps[cleaned] ?? installedApps[cleaned.replacingOccurrences(of: " ", with: "")]
                    if let installed, !rule.isNavigation || Self.urlTarget(from: name) == nil {
                        params["app"] = installed
                    } else if appAliases[name] == nil, let url = Self.urlTarget(from: name) {
                        kind = .openURL
                        params = ["url": url, "target": name]
                    } else {
                        params["app"] = resolveAppAlias(name)
                        if rule.isNavigation, appAliases[name] == nil, let url = Self.guessedURL(for: name) {
                            params["urlFallback"] = url
                        }
                    }
                }
                return Match(action: VoiceAction(kind: kind, parameters: params, confidence: 0.98, source: .fastPath),
                             matchedPhrase: pattern, consumedThrough: fullText.endIndex)
            }
        }
        return nil
    }

    private static let politePrefix = #"(?i)^(?:(?:please|hey|voice ?pilot|(?:can|could|would|will) you)[\s,]+)+"#

    static func withoutPolitePrefix(_ text: String) -> String {
        text.replacingOccurrences(of: politePrefix, with: "", options: .regularExpression)
    }

    static func withoutTrailingPlease(_ text: String) -> String {
        text.hasSuffix(" please") ? String(text.dropLast(7)) : text
    }

    private static func needsWritingContext(verb: String, argument: String) -> Bool {
        if verb == "dictate " { return false }
        if argument.range(of: #"\b(?:and then|then|and) (?:press|click|open|hit|submit|send|switch|go to|new tab|search for)\b"#, options: .regularExpression) != nil { return true }
        if argument.range(of: #"^(?:it|this|that|the same thing)(?: |$)|\b(?:into|in) (?:the |that |this )?(?:search|field|box|document|textedit|text edit)\b"#, options: .regularExpression) != nil { return true }
        return verb == "write " && argument.range(of: #"^(?:(?:me|a|an|the|another|short|quick|new) )*(?:note|message|email|letter|reply|paragraph|draft|summary|list|story|poem)\b"#, options: .regularExpression) != nil
    }

    private func resolveAppAlias(_ name: String) -> String {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        return appAliases[key] ?? name
    }

    public static func normalizeTranscript(_ text: String) -> String { normalize(text) }

    /// The words of a running transcript that come after what was already handled. The recognizer keeps one
    /// growing transcript for the whole listening session ("open safari go to google com"), and may rewrite
    /// earlier words, so when the prefix no longer matches, drop the same number of words instead.
    public static func unconsumedTail(partial: String, consumed: String) -> String {
        normalize(unconsumedRawTail(partial: partial, consumed: consumed))
    }

    /// Same as unconsumedTail but keeps the speaker's original capitals and punctuation, for typing.
    public static func unconsumedRawTail(partial: String, consumed: String) -> String {
        let previous = normalize(consumed)
        let consumedWords = previous.split(separator: " ").count
        guard consumedWords > 0 else { return partial.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Speech can expand an immediate command after it already ran. Its
        // closing words ("that", "please") aren't instructions for the planner.
        let current = normalize(partial)
        if current == previous || current == previous + " please" { return "" }
        if SpeechRelevance.isStop(previous) && SpeechRelevance.isStop(current) { return "" }
        let tokens = partial.split(whereSeparator: { $0.isWhitespace })
        var seen = 0
        var index = 0
        while index < tokens.count, seen < consumedWords {
            seen += normalize(String(tokens[index])).split(separator: " ").count
            index += 1
        }
        return tokens.dropFirst(index).joined(separator: " ")
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"[^\w\s']+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildRules() -> [Rule] {
        [
            Rule(patterns: ["stop", "cancel that", "never mind", "abort"], kind: .stop, parameterKeys: []),
            Rule(patterns: ["cancel"], kind: .cancel, parameterKeys: []),
            Rule(patterns: ["open a new tab", "open new tab", "start a new tab", "make a new tab", "create a new tab", "new tab"], kind: .newTab, parameterKeys: []),
            Rule(patterns: ["next tab"], kind: .nextTab, parameterKeys: []),
            Rule(patterns: ["press enter", "press return", "hit enter", "hit return"], kind: .pressReturn, parameterKeys: []),
            Rule(patterns: ["previous tab", "prior tab", "last tab"], kind: .previousTab, parameterKeys: []),
            Rule(patterns: ["close tab"], kind: .closeTab, parameterKeys: []),
            Rule(patterns: ["scroll up", "page up"], kind: .scrollUp, parameterKeys: []),
            Rule(patterns: ["scroll down", "page down"], kind: .scrollDown, parameterKeys: []),
            Rule(patterns: ["scroll to top", "scroll to the top", "top of page"], kind: .scrollTop, parameterKeys: []),
            Rule(patterns: ["scroll to bottom", "scroll to the bottom", "bottom of page"], kind: .scrollBottom, parameterKeys: []),
            Rule(patterns: ["go back", "back"], kind: .back, parameterKeys: []),
            Rule(patterns: ["go forward", "forward"], kind: .forward, parameterKeys: []),
            Rule(patterns: ["zoom in"], kind: .zoomIn, parameterKeys: []),
            Rule(patterns: ["zoom out"], kind: .zoomOut, parameterKeys: []),
            Rule(patterns: ["tile left", "snap left"], kind: .tileLeft, parameterKeys: []),
            Rule(patterns: ["tile right", "snap right"], kind: .tileRight, parameterKeys: []),
            Rule(patterns: ["minimize", "minimize window"], kind: .minimizeWindow, parameterKeys: []),
            Rule(patterns: ["fullscreen", "full screen"], kind: .fullscreen, parameterKeys: []),
            Rule(patterns: ["copy", "copy that"], kind: .copy, parameterKeys: []),
            Rule(patterns: ["paste", "paste that"], kind: .paste, parameterKeys: []),
            Rule(patterns: ["undo"], kind: .undo, parameterKeys: []),
            Rule(
                patterns: ["go to {app}", "goto {app}", "navigate to {app}", "browse to {app}", "visit {app}"],
                kind: .switchApp,
                parameterKeys: ["app"],
                isNavigation: true
            ),
            Rule(
                patterns: ["switch to {app}", "focus {app}"],
                kind: .switchApp,
                parameterKeys: ["app"]
            ),
            Rule(
                patterns: ["open up {app}", "bring up {app}", "pull up {app}", "open {app}", "launch {app}", "start {app}"],
                kind: .openApp,
                parameterKeys: ["app"]
            ),
            Rule(
                patterns: ["click {label}", "press {label}", "tap {label}"],
                kind: .clickElement,
                parameterKeys: ["label"]
            ),
            Rule(
                patterns: ["focus {label}", "select {label}"],
                kind: .focusElement,
                parameterKeys: ["label"]
            ),
            Rule(
                patterns: ["type {text}", "enter {text}", "write {text}"],
                kind: .typeText,
                parameterKeys: ["text"]
            ),
            Rule(
                patterns: ["dictate {text}"],
                kind: .dictateText,
                parameterKeys: ["text"]
            ),
            Rule(
                patterns: ["search google for {q}", "search the web for {q}", "search for {q}", "look up {q}", "google {q}"],
                kind: .openURL,
                parameterKeys: ["q"],
                buildParams: { caps in
                    let q = caps.first ?? ""
                    let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
                    return ["url": "https://www.google.com/search?q=" + encoded, "query": q]
                }
            ),
        ]
    }

    /// Typing verbs: the words after them are typed as spoken, keeping capitals and punctuation.
    private static let typingVerbs = ["type", "enter", "write", "dictate"]

    /// Recovers the original-case text after a typing verb ("Type Hello, World." -> "Hello, World.").
    static func originalTypedText(in raw: String) -> String? {
        let pattern = #"(?i)^\W*(?:(?:please|hey|voice ?pilot|(?:can|could|would|will) you)[\s,]+)*(?:"# + typingVerbs.joined(separator: "|") + #")\s+(.+)$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        guard let m = re.firstMatch(in: raw, range: range), let r = Range(m.range(at: 1), in: raw) else { return nil }
        let text = String(raw[r]).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    public static let defaultAppAliases: [String: String] = [
        "chrome": "Google Chrome",
        "google chrome": "Google Chrome",
        "safari": "Safari",
        "firefox": "Firefox",
        "mail": "Mail",
        "messages": "Messages",
        "notes": "Notes",
        "calendar": "Calendar",
        "finder": "Finder",
        "terminal": "Terminal",
        "xcode": "Xcode",
        "slack": "Slack",
        "zoom": "zoom.us",
        "calculator": "Calculator",
        "textedit": "TextEdit",
        "text edit": "TextEdit",
        "system settings": "System Settings",
        "settings": "System Settings",
    ]

    /// Site names people say without a domain. Checked only when the name is not an app alias.
    public static let knownSites: [String: String] = [
        "google": "https://www.google.com",
        "youtube": "https://www.youtube.com",
        "you tube": "https://www.youtube.com",
        "gmail": "https://mail.google.com",
        "google maps": "https://maps.google.com",
        "google drive": "https://drive.google.com",
        "facebook": "https://www.facebook.com",
        "amazon": "https://www.amazon.com",
        "netflix": "https://www.netflix.com",
        "reddit": "https://www.reddit.com",
        "wikipedia": "https://www.wikipedia.org",
        "github": "https://github.com",
        "linkedin": "https://www.linkedin.com",
        "instagram": "https://www.instagram.com",
        "twitter": "https://x.com",
        "espn": "https://www.espn.com",
        "nhra": "https://www.nhra.com",
        "weather": "https://weather.com",
        "chatgpt": "https://chatgpt.com",
        "claude": "https://claude.ai",
    ]

    private static let spokenTLDs: Set<String> = [
        "com", "org", "net", "io", "gov", "edu", "app", "dev", "ai", "co", "us", "tv", "me", "info", "biz",
    ]

    /// A URL when the spoken target is clearly a website: a domain ("nhra.com", "nhra dot com",
    /// "nhra com" after punctuation is stripped), an explicit http(s) URL, or a known site name.
    public static func urlTarget(from rawTarget: String) -> String? {
        var t = rawTarget.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if let known = knownSites[t] { return known }

        t = t.replacingOccurrences(of: " dot ", with: ".")
            .replacingOccurrences(of: " slash ", with: "/")
        for prefix in ["https://", "http://", "https ", "http ", "www.", "www "] where t.hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count))
        }
        t = t.trimmingCharacters(in: .whitespaces)
        if let known = knownSites[t] { return known }

        // "nhra com" / "news nhra com" (punctuation already stripped by normalize)
        let tokens = t.split(separator: " ").map(String.init)
        if tokens.count >= 2, tokens.count <= 4, let last = tokens.last, spokenTLDs.contains(last),
           tokens.allSatisfy({ $0.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil }) {
            t = tokens.joined(separator: ".")
        }

        let domainPattern = #"^[a-z0-9-]+(\.[a-z0-9-]+)*\.[a-z]{2,}(/\S*)?$"#
        guard t.range(of: domainPattern, options: .regularExpression) != nil else { return nil }
        if let tld = t.split(separator: "/").first?.split(separator: ".").last, !spokenTLDs.contains(String(tld)),
           tld.count > 4 {
            return nil
        }
        return "https://" + t
    }

    /// Best guess for "go to <name>" when no app by that name exists: https://<name>.com.
    public static func guessedURL(for rawName: String) -> String? {
        let tokens = rawName.lowercased().split(separator: " ").map(String.init)
        guard (1...2).contains(tokens.count),
              tokens.allSatisfy({ $0.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil })
        else { return nil }
        return "https://www." + tokens.joined() + ".com"
    }

    /// Commands that mean the same thing however the sentence continues.
    static func isSafeForIncremental(_ action: VoiceAction, appAliases: [String: String]) -> Bool {
        switch action.kind {
        case .openApp, .switchApp:
            guard let app = action.parameters["app"] else { return false }
            return action.parameters["urlFallback"] == nil && appAliases.values.contains(app)
        case .openURL, .clickElement, .focusElement, .typeText, .dictateText, .runShortcut, .hotkey, .planner:
            return false
        case .stop, .cancel, .scrollUp, .scrollDown, .scrollTop, .scrollBottom,
             .nextTab, .previousTab, .newTab, .back, .forward, .zoomIn, .zoomOut:
            return true
        default:
            return false
        }
    }
}
