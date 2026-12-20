import Foundation

public struct SafetyPolicy: Sendable, Equatable {
    public var confirmDestructive: Bool
    public var confirmExternalSend: Bool
    public var confirmPayment: Bool
    public var passwordFieldRequiresConfirmation: Bool
    public var destructiveKeywords: Set<String>
    public var sendKeywords: Set<String>
    public var paymentKeywords: Set<String>

    public init(
        confirmDestructive: Bool = true,
        confirmExternalSend: Bool = true,
        confirmPayment: Bool = true,
        passwordFieldRequiresConfirmation: Bool = true,
        destructiveKeywords: Set<String> = SafetyPolicy.defaultDestructive,
        sendKeywords: Set<String> = SafetyPolicy.defaultSend,
        paymentKeywords: Set<String> = SafetyPolicy.defaultPayment
    ) {
        self.confirmDestructive = confirmDestructive
        self.confirmExternalSend = confirmExternalSend
        self.confirmPayment = confirmPayment
        self.passwordFieldRequiresConfirmation = passwordFieldRequiresConfirmation
        self.destructiveKeywords = destructiveKeywords
        self.sendKeywords = sendKeywords
        self.paymentKeywords = paymentKeywords
    }

    public static let `default` = SafetyPolicy()

    public func requiresConfirmation(for action: VoiceAction) -> Bool {
        switch action.kind {
        case .stop, .cancel, .scrollUp, .scrollDown, .scrollTop, .scrollBottom,
             .nextTab, .previousTab, .newTab, .pressReturn, .copy, .undo, .back, .forward, .zoomIn, .zoomOut,
             .tileLeft, .tileRight, .minimizeWindow, .fullscreen, .noop:
            return false
        case .typeText, .dictateText:
            return textRequiresConfirmation(action.parameters["text"] ?? "")
        case .planner:
            return true
        case .nativeTool:
            let tool = (action.parameters["tool"] ?? action.parameters["name"] ?? "").lowercased()
            let combined = (tool + " " + (action.parameters["title"] ?? "") + " " + (action.parameters["body"] ?? "") + " " + (action.parameters["path"] ?? "")).lowercased()
            // Draft-only mail creation is safe (never sends); explicit send/delete/pay always confirms.
            if tool.contains("draft") { return false }
            if matchesAny(combined, in: destructiveKeywords) { return confirmDestructive }
            if matchesAny(combined, in: sendKeywords) { return confirmExternalSend }
            if matchesAny(combined, in: paymentKeywords) { return confirmPayment }
            return false
        case .hotkey:
            // Quitting an app or moving items to the Trash via shortcut asks first.
            let label = action.parameters["label"] ?? ""
            if ["Cmd+Q", "Cmd+Delete", "Option+Cmd+Esc", "Shift+Cmd+Delete"].contains(label) { return confirmDestructive }
            return false
        default:
            if let label = action.parameters["label"]?.lowercased() {
                if matchesAny(label, in: destructiveKeywords) { return confirmDestructive }
                if matchesAny(label, in: sendKeywords) { return confirmExternalSend }
                if matchesAny(label, in: paymentKeywords) { return confirmPayment }
            }
            return false
        }
    }

    /// Preserve a risk signal from either the planner or the actual control.
    public func resolvedTarget(_ action: VoiceAction, label: String) -> VoiceAction {
        var resolved = action
        if !label.isEmpty { resolved.parameters["label"] = label }
        if requiresConfirmation(for: action) && !requiresConfirmation(for: resolved) {
            resolved.parameters["label"] = label + " (" + (action.parameters["label"] ?? "") + ")"
        }
        return resolved
    }

    public func focusedElementRequiresConfirmation(role: String?, isSecure: Bool, title: String?) -> Bool {
        if isSecure, passwordFieldRequiresConfirmation { return true }
        let rl = role?.lowercased() ?? ""
        if rl.contains("secure") { return passwordFieldRequiresConfirmation }
        if let title, matchesAny(title.lowercased(), in: paymentKeywords) { return confirmPayment }
        return false
    }

    private func textRequiresConfirmation(_ text: String) -> Bool {
        let lower = text.lowercased()
        if matchesAny(lower, in: destructiveKeywords) { return confirmDestructive }
        if matchesAny(lower, in: sendKeywords) { return confirmExternalSend }
        if matchesAny(lower, in: paymentKeywords) { return confirmPayment }
        return false
    }

    private func matchesAny(_ haystack: String, in needles: Set<String>) -> Bool {
        needles.contains { haystack.contains($0) }
    }

    public static let defaultDestructive: Set<String> = [
        "delete", "remove", "erase", "wipe", "trash", "uninstall", "format",
    ]
    public static let defaultSend: Set<String> = [
        "send", "submit", "post", "publish", "share", "email", "reply",
    ]
    public static let defaultPayment: Set<String> = [
        "pay", "purchase", "buy", "checkout", "confirm order", "credit card",
    ]
}