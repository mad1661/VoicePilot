import AppKit
import ApplicationServices
import VoicePilotCore

/// Live inspection of the frontmost app's menu bar. Works for any Mac app without hardcoding:
/// lists every enabled leaf menu command with its keyboard shortcut, and presses a command by name.
enum LiveMenuBar {
    struct Entry {
        let path: String
        let title: String
        let shortcut: String
        let element: AXUIElement
    }

    private static func attr(_ el: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success else { return nil }
        return v
    }
    private static func children(_ el: AXUIElement) -> [AXUIElement] { attr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    private static func title(_ el: AXUIElement) -> String { (attr(el, kAXTitleAttribute) as? String ?? "").trimmingCharacters(in: .whitespaces) }
    private static func enabled(_ el: AXUIElement) -> Bool { (attr(el, kAXEnabledAttribute) as? Bool) ?? true }

    private static let keyNames: [Int: String] = [
        0x0D: "↩", 0x1B: "⎋", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x75: "⌦",
        0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
    ]

    private static func shortcut(_ item: AXUIElement) -> String {
        let flags = attr(item, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0
        var key = attr(item, kAXMenuItemCmdCharAttribute) as? String ?? ""
        if key.isEmpty, let glyph = attr(item, "AXMenuItemCmdGlyph") as? Int, let name = keyNames[glyph] { key = name }
        guard !key.isEmpty else { return "" }
        var s = ""
        if flags & 4 != 0 { s += "⌃" }
        if flags & 2 != 0 { s += "⌥" }
        if flags & 1 != 0 { s += "⇧" }
        if flags & 8 == 0 { s += "⌘" }
        return s + key.uppercased()
    }

    /// All enabled leaf commands of the frontmost app. Skips the Apple menu and dynamic lists (recent items, windows list).
    static func entries(pid: pid_t? = nil, budgetMs: Int = 450) -> [Entry] {
        guard let targetPID = pid ?? NSWorkspace.shared.frontmostApplication?.processIdentifier, targetPID != getpid() else { return [] }
        let root = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(root, 0.15)
        var barRef: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &barRef) == .success, let bar = barRef else { return [] }
        let deadline = ContinuousClock.now + .milliseconds(budgetMs)
        var out: [Entry] = []
        func walk(_ menu: AXUIElement, path: [String], depth: Int) {
            guard depth <= 3 else { return }
            for item in children(menu).prefix(120) {
                guard ContinuousClock.now < deadline else { return }
                let t = title(item)
                guard !t.isEmpty, enabled(item) else { continue }
                if let sub = children(item).first, (attr(sub, kAXRoleAttribute) as? String) == kAXMenuRole {
                    let key = t.lowercased()
                    if key.hasPrefix("open recent") || key == "recent items" { continue }
                    walk(sub, path: path + [t], depth: depth + 1)
                    continue
                }
                out.append(Entry(path: (path + [t]).joined(separator: " > "), title: t, shortcut: shortcut(item), element: item))
            }
        }
        let tops = children(bar as! AXUIElement)
        for (i, top) in tops.enumerated() where i > 0 {
            guard let menu = children(top).first else { continue }
            let name = title(top)
            // The Window menu is mostly dynamic window names; keep only its commands by limiting depth.
            walk(menu, path: [name.isEmpty ? "App" : name], depth: name == "Window" ? 3 : 0)
        }
        return out
    }

    /// Compact text for the planner: "File > Close Tab (⌘W) | ...".
    static func summary(pid: pid_t? = nil, limit: Int = 140) -> String {
        let list = entries(pid: pid)
        guard !list.isEmpty else { return "" }
        return list.prefix(limit).map { $0.shortcut.isEmpty ? $0.path : "\($0.path) (\($0.shortcut))" }.joined(separator: " | ")
    }

    static func normalize(_ s: String) -> String {
        var t = s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
        t = t.replacingOccurrences(of: #"[^\w\s]"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("the ") { t = String(t.dropFirst(4)) }
        return t
    }

    /// Finds a unique enabled menu command matching the spoken/planned label (exact title, path, or containment).
    static func find(_ label: String, in list: [Entry]) -> Entry? {
        let want = normalize(label)
        guard !want.isEmpty else { return nil }
        let exact = list.filter { normalize($0.title) == want || normalize($0.path) == want }
        if exact.count == 1 { return exact[0] }
        if exact.count > 1 { return exact.first }
        let prefix = list.filter { normalize($0.title).hasPrefix(want + " ") || normalize($0.title) == want }
        if prefix.count == 1 { return prefix[0] }
        let contains = list.filter { (" " + normalize($0.title) + " ").contains(" " + want + " ") }
        if contains.count == 1 { return contains[0] }
        return nil
    }

    static func press(_ entry: Entry) -> Bool {
        AXUIElementPerformAction(entry.element, kAXPressAction as CFString) == .success
    }
}
