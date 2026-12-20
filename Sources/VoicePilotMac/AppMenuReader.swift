import AppKit
import ApplicationServices
import VoicePilotCore

/// Short-lived handles only. Never reuse menu items across requests or apps.
struct AppMenuReader {
    struct Item {
        let title: String
        let element: AXUIElement
        let rawTitle: String
    }
    let pid: pid_t
    let items: [Item]
    private let notesShortcut: Bool
    private let bundleID: String

    init?() {
        guard !AccessibilityReader.protectedAppInFront, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        pid = app.processIdentifier
        bundleID = app.bundleIdentifier ?? ""
        var canUseShortcut = app.bundleIdentifier == "com.apple.Notes"
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.15)
        var found = [Item]()
        var bar: AnyObject?
        if AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &bar) == .success, let bar {
            let deadline = ContinuousClock.now + .milliseconds(350)
            // Skip Apple, application and recent-item submenus. Never enumerate
            // document names or use a disabled or ambiguous command.
            for parent in Self.children(bar as! AXUIElement).dropFirst(2) {
                guard ContinuousClock.now < deadline else { break }
                guard let menu = Self.children(parent).first else { continue }
                for item in Self.children(menu).prefix(60) {
                    guard ContinuousClock.now < deadline else { break }
                    guard let title = Self.attribute(item, kAXTitleAttribute) as? String,
                          (AppMenuCommand.permits(title) || FastPathRouter.normalizeTranscript(title) == "insert") else { continue }
                    if FastPathRouter.normalizeTranscript(title) == "new note" { canUseShortcut = false }
                    guard Self.enabled(item) else { continue }
                    // Some apps put the action in a submenu, e.g. Layer > New > Layer…
                    // Only expand these containers. Do not scan document or recents lists.
                    let key = FastPathRouter.normalizeTranscript(title)
                    if ["new","insert"].contains(key), let submenu = Self.children(item).first,
                       Self.attribute(submenu,kAXRoleAttribute) as? String == kAXMenuRole {
                        for child in Self.children(submenu).prefix(30) {
                            guard ContinuousClock.now < deadline else { break }
                            guard let raw = Self.attribute(child,kAXTitleAttribute) as? String,
                                  let command = Self.subcommand(parent:key,child:raw), Self.enabled(child) else { continue }
                            found.append(Item(title:command,element:child,rawTitle:raw))
                        }
                        continue
                    }
                    if key != "insert" { found.append(Item(title:title,element:item,rawTitle:title)) }
                }
            }
        }
        items = found
        notesShortcut = canUseShortcut
    }

    static func subcommand(parent: String, child: String) -> String? {
        guard ["new","insert"].contains(parent) else { return nil }
        let label = FastPathRouter.normalizeTranscript(child)
        return StandardCommand.canonical(label.hasPrefix(parent + " ") ? label : parent + " " + label)
    }

    // Only accept a generic New command when the current app establishes the object type.
    static func index(for title:String, in titles:[String], bundleID:String) -> Int? {
        let key = FastPathRouter.normalizeTranscript(title)
        if titles.contains(where: { FastPathRouter.normalizeTranscript($0) == key }) {
            return AppMenuCommand.uniqueIndex(title,in:titles)
        }
        let object: String? = switch bundleID.lowercased() {
        case "com.apple.textedit", "com.apple.iwork.pages", "com.microsoft.word",
             "com.adobe.illustrator", "com.adobe.photoshop": "new document"
        case "com.apple.iwork.keynote", "com.microsoft.powerpoint": "new presentation"
        case "com.microsoft.excel": "new workbook"
        default: nil
        }
        guard key == object || (key == "new file" && object == "new document") else { return nil }
        return AppMenuCommand.uniqueIndex("New",in:titles)
    }

    func supports(_ title:String) -> Bool {
        Self.index(for:title,in:titles,bundleID:bundleID) != nil
    }

    private static func attribute(_ item: AXUIElement, _ key: String) -> AnyObject? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private static func children(_ item: AXUIElement) -> [AXUIElement] {
        attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func enabled(_ item: AXUIElement) -> Bool {
        attribute(item, kAXEnabledAttribute) as? Bool == true
    }

    var titles: [String] {
        var labels = items.map(\.title)
        if notesShortcut && !labels.contains(where: { FastPathRouter.normalizeTranscript($0) == "new note" }) {
            labels.append("New Note")
        }
        return labels
    }

    func standardShortcuts() -> [String:String] {
        var result = [String:String]()
        for item in items {
            guard let name = StandardCommand.canonical(item.title) else { continue }
            let flags = Self.attribute(item.element, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
            let key = Self.attribute(item.element, kAXMenuItemCmdCharAttribute) as? String ?? ""
            var shortcut = ""
            if key.count == 1 {
                if flags & 4 != 0 { shortcut += "⌃" }
                if flags & 2 != 0 { shortcut += "⌥" }
                if flags & 1 != 0 { shortcut += "⇧" }
                if flags & 8 == 0 { shortcut += "⌘" }
                shortcut += key
            }
            result[name] = shortcut
        }
        return result
    }

    func perform(_ label: String, executor: ActionExecutor) -> ActionExecutionResult {
        let failure = ActionExecutionResult(success: false, detail: "Couldn’t use \(label) in this app", usedFallback: false)
        guard let index = Self.index(for:label,in:titles,bundleID:bundleID),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier == pid,
              !AccessibilityReader.protectedAppInFront else { return failure }
        if index == items.count, notesShortcut, app.bundleIdentifier == "com.apple.Notes" {
            return executor.sendNewItem(to: pid)
        }
        let item = items[index]
        guard Self.enabled(item.element), Self.attribute(item.element, kAXTitleAttribute) as? String == item.rawTitle,
              AXUIElementPerformAction(item.element, kAXPressAction as CFString) == .success else { return failure }
        return .init(success: true, detail: "Selected " + item.title, usedFallback: false)
    }
}
