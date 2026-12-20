import Foundation
import VoicePilotCore

enum StandardCommand {
    // Stable public vocabulary. Never derive network keys from user or AX strings.
    static let titles = [
        "New", "New Note", "New Document", "New Window", "New Tab", "New Folder", "New Project",
        "New File", "New Layer", "New Group", "New Playlist", "New Reminder", "New Event", "New Message",
        "New Sheet", "New Presentation", "New Slide", "New Page", "New Section", "New Recording",
        "Show Sidebar", "Hide Sidebar", "Show Toolbar", "Hide Toolbar", "Show Inspector", "Hide Inspector",
        "Show All Tabs", "Show Bookmarks", "Show Downloads", "Show Tab Bar", "Hide Tab Bar",
        "Show Status Bar", "Hide Status Bar", "Show Rulers", "Hide Rulers", "Show Grid", "Hide Grid",
        "Zoom In", "Zoom Out", "Actual Size", "Enter Full Screen", "Exit Full Screen", "Select All",
        "Bold", "Italic", "Underline", "Find", "Find Next", "Find Previous", "Insert Table", "Insert Link",
        "Bring All to Front", "Show Colors", "Show Fonts", "Show Layers", "Show Navigator", "Show Preview"
    ]
    static let codes = Dictionary(uniqueKeysWithValues: titles.map { ($0, $0.lowercased().replacingOccurrences(of: " ", with: "_")) })
    private static let lookup = Dictionary(uniqueKeysWithValues: titles.filter(AppMenuCommand.permits).map { (FastPathRouter.normalizeTranscript($0), $0) })
    static func title(for kind: VoiceAction.Kind) -> String? {
        switch kind {
        case .newTab: "New Tab"
        case .zoomIn: "Zoom In"
        case .zoomOut: "Zoom Out"
        default: nil
        }
    }
    static func canonical(_ raw: String) -> String? { lookup[FastPathRouter.normalizeTranscript(raw)] }
}
