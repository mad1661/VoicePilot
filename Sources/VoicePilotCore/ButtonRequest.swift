import Foundation

/// A request is a hint for a live control search, never a command to press Return.
public struct ButtonRequest: Equatable, Sendable {
    public let label: String
    public let explicit: Bool
    public var navigation: Bool { Self.navigationLabels.contains(label) }
    public static let navigationLabels: Set<String> = [
        "next","learn more","continue","previous","back","skip","skip for now","get started",
        "not now","maybe later","show me","take a tour","start tour","next step","show more","more info",
        "got it","try again","retry","go back","remind me later","see more","later","finish tour","done"
    ]
    public init?(_ speech: String) {
        let text = FastPathRouter.withoutTrailingPlease(FastPathRouter.withoutPolitePrefix(FastPathRouter.normalizeTranscript(speech)))
        let prefix = text.range(of: #"^(?:(?:click|tap|press|hit|choose|select|pick|push)(?: on)? |go with )"#, options: .regularExpression)
        explicit = prefix != nil || text.hasSuffix(" button")
        var key = prefix.map { String(text[$0.upperBound...]) } ?? text
        if explicit {
            key = key.replacingOccurrences(of: #"^the | button$"#, with: "", options: .regularExpression)
        }
        if key == "go next" || key == "go to next" { key = "next" }
        guard !key.isEmpty, key.count <= 58, key.split(separator: " ").count <= 5,
              !SpeechRelevance.isStop(text),
              !["it","this","that","here","there","yes","no","okay","ok","next tab","previous tab","next page","press enter","press return"].contains(text),
              key.range(of: #"\b(and|then|except|without|instead|unless|don't|not the|do not|before|after)\b"#, options: .regularExpression) == nil,
              explicit || !key.hasPrefix("type ") && !key.hasPrefix("dictate ") && !key.hasPrefix("write ") else { return nil }
        label = key
    }
    public func matches(_ title: String) -> Bool {
        FastPathRouter.normalizeTranscript(title) == label
    }
    public var canPressDirectly: Bool {
        let action = VoiceAction(kind: .clickElement, parameters: ["label": label])
        guard !SafetyPolicy.default.requiresConfirmation(for: action) else { return false }
        return label.range(of: #"\b(agree|allow|authorize|grant|accept|subscribe|install|replace|overwrite|discard|sign|approve|enable|disable|save|confirm|quit|close|yes|no|ok|cancel|proceed|connect|disconnect)\b"#, options: .regularExpression) == nil
    }
}


/// Dedicated request for closing or dismissing a popup, dialog, modal, banner, or tour overlay.
/// Keeps safety guardrails: bare "close" requires a popup/modal/overlay context so unsaved documents aren't closed blindly.
public struct ClosePopupRequest: Equatable, Sendable {
    public let phrase: String
    /// True when the user explicitly referred to a popup, dialog, modal, tour, dismiss, or X icon.
    public let explicitPopup: Bool

    private static let bareClosePhrases: Set<String> = [
        "close", "close it", "close this", "close that",
        "click close", "press close", "tap close", "hit close",
        "click the close button", "click close button", "press the close button", "press close button"
    ]

    private static let explicitPopupPhrases: Set<String> = [
        "close popup", "close the popup", "close pop up", "close the pop up", "close this popup",
        "close dialog", "close the dialog", "close this dialog",
        "close modal", "close the modal", "close overlay", "close the overlay",
        "close banner", "close the banner", "close tour", "close the tour",
        "close prompt", "close the prompt", "close alert", "close the alert",
        "dismiss", "dismiss it", "dismiss this", "dismiss that",
        "dismiss popup", "dismiss the popup", "dismiss pop up", "dismiss the pop up",
        "dismiss dialog", "dismiss the dialog", "dismiss modal", "dismiss the modal",
        "dismiss banner", "dismiss the banner", "dismiss tour", "dismiss the tour",
        "x", "x out", "x out of it", "x out of this", "x out of that",
        "x out of the popup", "x out of popup", "x out of the pop up", "x out of pop up",
        "x out of the dialog", "x out of dialog", "x out of the modal", "x out of the tour",
        "x out of the window", "x out the popup", "x out popup", "x it out", "x this out",
        "click x", "click the x", "press x", "press the x", "tap x", "tap the x", "hit x", "hit the x",
        "click the x button", "click x button", "press the x button",
        "exit popup", "exit the popup", "exit tour", "exit the tour", "close the x",
        "get rid of the popup", "get rid of this popup", "close out", "close out of the popup"
    ]

    public init?(_ speech: String) {
        let text = FastPathRouter.withoutTrailingPlease(
            FastPathRouter.withoutPolitePrefix(
                FastPathRouter.normalizeTranscript(speech)
            )
        )
        guard !text.isEmpty else { return nil }
        if Self.explicitPopupPhrases.contains(text) {
            self.phrase = text
            self.explicitPopup = true
            return
        }
        if Self.bareClosePhrases.contains(text) {
            self.phrase = text
            self.explicitPopup = false
            return
        }
        // Catch natural variations like "click the x on the popup" or "x out of that popup"
        if text.range(of: #"^(?:please )?(?:click|tap|press|hit) (?:on )?(?:the )?(?:x|close)(?: button| icon)? (?:on|in|for|of) (?:the |this |that )?(?:popup|pop up|dialog|modal|tour|overlay|banner|box)$"#, options: .regularExpression) != nil ||
           text.range(of: #"^(?:x|close) out(?: of)? (?:the |this |that )?(?:popup|pop up|dialog|modal|tour|overlay|banner|box)$"#, options: .regularExpression) != nil {
            self.phrase = text
            self.explicitPopup = true
            return
        }
        return nil
    }
}
