import Foundation

/// How VoicePilot interacts with the Mac.
public enum InputMode: String, Codable, CaseIterable, Sendable {
    /// Default: drives the real mouse and keyboard.
    case drive
    /// Acts inside the target app via Accessibility (AXPress, AXSetValue, AXMenuBar) without moving the user's real mouse pointer.
    case background
    /// Highlights and labels where to click on screen without actually clicking.
    case guide

    public var displayName: String {
        switch self {
        case .drive: return "Drive"
        case .background: return "Background"
        case .guide: return "Guide"
        }
    }

    public var shortLabel: String {
        switch self {
        case .drive: return "Drive"
        case .background: return "BG"
        case .guide: return "Guide"
        }
    }

    public var symbolName: String {
        switch self {
        case .drive: return "cursorarrow.click"
        case .background: return "macwindow.on.rectangle"
        case .guide: return "hand.point.up.left"
        }
    }

    public var helpText: String {
        switch self {
        case .drive: return "Drive: moves mouse and types directly"
        case .background: return "Background: uses Accessibility without moving your mouse"
        case .guide: return "Guide: highlights where to click without clicking"
        }
    }
}
