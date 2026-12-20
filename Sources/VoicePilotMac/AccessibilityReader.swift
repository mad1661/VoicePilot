import ApplicationServices
import AppKit
import VoicePilotCore

public final class AccessibilityReader {
    public init() {}

    static var protectedAppInFront: Bool {
        guard let app = NSWorkspace.shared.frontmostApplication else { return true }
        return protectedApplication(id: app.bundleIdentifier ?? "", name: app.localizedName ?? "")
    }

    static func protectedApplication(id: String, name: String) -> Bool {
        return ["com.apple.SecurityAgent", "com.apple.CoreServices.SecurityAgent", "com.apple.Passwords",
                "com.apple.keychainaccess", "com.apple.LocalAuthentication.UIAgent"].contains(where: { $0.caseInsensitiveCompare(id) == .orderedSame })
            || ["securityagent", "passwords", "keychain access", "password manager"].contains(name.lowercased())
    }

    func focusedRole() -> String? {
        guard !Self.protectedAppInFront, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return nil }
        return copyStringAttribute(focused as! AXUIElement, kAXRoleAttribute as CFString)
    }

    /// Check readiness without reading the current note's content.
    func emptyEditorFocused(pid: pid_t) -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        let app = AXUIElementCreateApplication(pid)
        var focus: AnyObject?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
              let focus else { return false }
        let element = focus as! AXUIElement
        var count: AnyObject?
        return copyStringAttribute(element, kAXRoleAttribute as CFString) == kAXTextAreaRole
            && !isSecureText(element)
            && AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &count) == .success
            && count as? Int == 0
    }

    // Bind insertion to the verified blank editor. Never use global key events for note bodies.
    func insertInEmptyNote(_ text: String, pid: pid_t) -> Bool {
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.Notes",
              app.processIdentifier == pid, !text.isEmpty else { return false }
        let root = AXUIElementCreateApplication(pid)
        var focus: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &focus) == .success,
              let focus else { return false }
        let editor = focus as! AXUIElement
        func length() -> Int? {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(editor, kAXNumberOfCharactersAttribute as CFString, &value) == .success else { return nil }
            return value as? Int
        }
        guard copyStringAttribute(editor, kAXRoleAttribute as CFString) == kAXTextAreaRole, !isSecureText(editor),
              length() == 0, NSWorkspace.shared.frontmostApplication == app,
              AXUIElementSetAttributeValue(editor, kAXSelectedTextAttribute as CFString, text as CFString) == .success else { return false }
        return length() == text.utf16.count
    }

    func secureFocus() -> Bool {
        guard !Self.protectedAppInFront, let app = NSWorkspace.shared.frontmostApplication else { return true }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return false }
        return isSecureText(focused as! AXUIElement)
    }

    public func frontmostAppTree(maxDepth: Int = 6) -> AXCompactTree? {
        scanBudget = AXScanBudget(maxNodes: 900, budgetMS: 450)
        guard !Self.protectedAppInFront, let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appName = app.localizedName ?? "Unknown"
        let bundleID = app.bundleIdentifier
        let appEl = AXUIElementCreateApplication(app.processIdentifier)

        var focusedWindow: AnyObject?
        AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        let windowEl = focusedWindow as! AXUIElement?

        var windowTitle: String?
        if let windowEl {
            windowTitle = copyStringAttribute(windowEl, kAXTitleAttribute as CFString)
        }

        var roots: [AXCompactNode] = []
        if let windowEl {
            roots = [buildNode(element: windowEl, depth: 0, maxDepth: maxDepth, indexSeed: 0).node]
        } else {
            roots = children(of: appEl, depth: 0, maxDepth: maxDepth).map { $0.node }
        }

        return AXCompactTree(appName: appName, bundleID: bundleID, windowTitle: windowTitle, roots: roots)
    }

    /// Caps pathological Accessibility scans (e.g. heavy Photoshop dialogs) by node count and wall time.
    final class AXScanBudget {
        private var remaining: Int
        private let deadline: ContinuousClock.Instant
        init(maxNodes: Int, budgetMS: Int) {
            remaining = maxNodes
            deadline = ContinuousClock.now + .milliseconds(budgetMS)
        }
        func take() -> Bool {
            guard remaining > 0, ContinuousClock.now < deadline else { return false }
            remaining -= 1
            return true
        }
    }
    private var scanBudget = AXScanBudget(maxNodes: 900, budgetMS: 450)

    private func buildNode(element: AXUIElement, depth: Int, maxDepth: Int, indexSeed: Int) -> (node: AXCompactNode, nextIndex: Int) {
        let role = roleString(element) ?? "unknown"
        let title = copyStringAttribute(element, kAXTitleAttribute as CFString)
            ?? copyStringAttribute(element, kAXDescriptionAttribute as CFString)
        let isSecure = isSecureText(element)
        let value = isSecure ? nil : copyStringAttribute(element, kAXValueAttribute as CFString)
        let frame = frameForElement(element)
        let enabled = isEnabled(element)

        var childNodes: [AXCompactNode] = []
        var idx = indexSeed
        if depth < maxDepth {
            for child in childElements(element) {
                guard scanBudget.take() else { break }
                let built = buildNode(element: child, depth: depth + 1, maxDepth: maxDepth, indexSeed: idx)
                childNodes.append(built.node)
                idx = built.nextIndex + 1
            }
        }

        let node = AXCompactNode(
            index: indexSeed,
            role: role,
            title: title,
            value: value,
            frame: frame,
            isSecure: isSecure,
            isEnabled: enabled,
            children: childNodes
        )
        return (node, idx)
    }

    private func children(of element: AXUIElement, depth: Int, maxDepth: Int) -> [(node: AXCompactNode, nextIndex: Int)] {
        childElements(element).map { buildNode(element: $0, depth: depth + 1, maxDepth: maxDepth, indexSeed: 0) }
    }

    private func childElements(_ element: AXUIElement) -> [AXUIElement] {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let arr = value as? [AXUIElement] else { return [] }
        return arr
    }

    private func roleString(_ element: AXUIElement) -> String? {
        var role: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role) == .success,
              let r = role as? String else { return nil }
        return r.replacingOccurrences(of: "AX", with: "").lowercased()
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attr: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attr, &value) == .success else { return nil }
        if let s = value as? String { return s }
        if let n = value as? NSNumber { return n.stringValue }
        return nil
    }

    private func frameForElement(_ element: AXUIElement) -> AXFrame? {
        var posValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue as! AXValue, .cgPoint, &point),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size) else { return nil }
        return AXFrame(x: point.x, y: point.y, width: size.width, height: size.height)
    }

    private func isSecureText(_ element: AXUIElement) -> Bool {
        var subrole: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) == .success,
           let s = subrole as? String, s.lowercased().contains("secure") {
            return true
        }
        return false
    }

    private func isEnabled(_ element: AXUIElement) -> Bool {
        var value: AnyObject?
        if AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &value) == .success,
           let enabled = value as? Bool {
            return enabled
        }
        return true
    }

    public func element(atIndex index: Int, in compact: AXCompactTree) -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        guard app.bundleIdentifier == compact.bundleID else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        var focused: AnyObject?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedWindowAttribute as CFString, &focused) == .success,
              let focused else { return nil }
        // Re-walk to map index — compact indices match depth-first interactive order stored in roots flat list
        guard index >= 0, index < compact.roots.count else { return nil }
        let target = compact.roots[index]
        return findMatching(element: focused as! AXUIElement, target: target, compactIndex: index, currentIndex: 0).element
    }

    private func findMatching(element: AXUIElement, target: AXCompactNode, compactIndex: Int, currentIndex: Int) -> (element: AXUIElement?, index: Int) {
        // Simplified: search by title+role
        let role = roleString(element)
        let title = copyStringAttribute(element, kAXTitleAttribute as CFString)
            ?? copyStringAttribute(element, kAXDescriptionAttribute as CFString)
        if role == target.role, title == target.title, !isSecureText(element), isEnabled(element),
           frameForElement(element) == target.frame,
           copyStringAttribute(element, kAXValueAttribute as CFString) == target.value {
            return (element, compactIndex)
        }
        var idx = currentIndex
        for child in childElements(element) {
            let res = findMatching(element: child, target: target, compactIndex: compactIndex, currentIndex: idx + 1)
            if res.element != nil { return res }
            idx += 1
        }
        return (nil, idx)
    }
}
