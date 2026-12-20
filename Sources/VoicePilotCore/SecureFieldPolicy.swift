import Foundation

/// Security policy for when an autofilled password / secure text field holds keyboard focus.
/// Secure-field values are never read or logged (handled by AccessibilityReader).
/// Only actions that would enter text are blocked while a secure field is focused; explicit
/// button clicks, Return, navigation, menus and keyboard shortcuts stay allowed.
public enum SecureFieldPolicy {
    /// True when the action writes text into whatever currently has focus.
    public static func entersText(_ kind: VoiceAction.Kind) -> Bool {
        switch kind {
        case .typeText, .dictateText, .paste: return true
        default: return false
        }
    }

    /// Whether an action may run while a secure text field is focused.
    public static func allowsAction(_ kind: VoiceAction.Kind, secureFieldFocused: Bool) -> Bool {
        !(secureFieldFocused && entersText(kind))
    }
}
