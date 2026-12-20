import AppKit
import ApplicationServices
import VoicePilotCore

/// A single focused window or sheet. AX references never persist across commands.
struct DialogButtons {
    let pid: pid_t
    let window: AXUIElement
    let scope: AXUIElement
    let modal: Bool
    let isPopupLike: Bool
    let bounds: CGRect

    struct Item {
        let title: String
        let element: AXUIElement
        let rect: CGRect
        let enabled: Bool
        let isCloseButton: Bool
        let priority: Int
    }
    struct Scan {
        var items = [Item]()
        var complete = true
        var choices: [String] {
            items.filter(\.enabled).map(\.title).filter {
                ButtonRequest.navigationLabels.contains(FastPathRouter.normalizeTranscript($0))
            }
        }
    }
    static func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &v) == .success else { return nil }
        return v
    }
    static func rect(_ element: AXUIElement) -> CGRect? {
        var point = CGPoint.zero, size = CGSize.zero
        guard let p = attribute(element, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(element, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID(),
              AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
    init?(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.09)
        guard let focused = Self.attribute(app, kAXFocusedWindowAttribute),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        window = focused as! AXUIElement
        self.pid = pid
        let children = Self.attribute(window, kAXChildrenAttribute) as? [AXUIElement] ?? []
        let sheets = children.prefix(40).filter {
            let r = Self.attribute($0, kAXRoleAttribute) as? String ?? ""
            return r == kAXSheetRole || r == "AXPopover"
        }
        guard sheets.count <= 1 else { return nil }
        scope = sheets.first ?? window
        let subrole = Self.attribute(scope, kAXSubroleAttribute) as? String ?? ""
        modal = !sheets.isEmpty || Self.attribute(scope, kAXModalAttribute) as? Bool == true ||
            ["AXDialog","AXSystemDialog","AXSheet"].contains(subrole)
        guard let box = Self.rect(scope) else { return nil }
        bounds = box
        let floatingOrPopover = ["AXFloatingWindow", "AXPopover", "AXSystemFloatingWindow", "AXUnknown"].contains(subrole)
        let currentWindow = window
        let hasBiggerSibling = (Self.attribute(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).contains { other in
            guard !CFEqual(other, currentWindow), let otherRect = Self.rect(other) else { return false }
            return otherRect.width * otherRect.height > box.width * box.height * 1.35
        }
        isPopupLike = modal || floatingOrPopover || hasBiggerSibling
    }

    func stillFocused() -> Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              !AccessibilityReader.protectedAppInFront, let fresh = DialogButtons(pid: pid) else { return false }
        return CFEqual(window, fresh.window) && CFEqual(scope, fresh.scope) &&
            abs(fresh.bounds.origin.x - bounds.origin.x) <= 4 &&
            abs(fresh.bounds.origin.y - bounds.origin.y) <= 4 &&
            abs(fresh.bounds.width - bounds.width) <= 4 &&
            abs(fresh.bounds.height - bounds.height) <= 4
    }

    /// Direct AXCloseButton lookup plus popup close/dismiss/cancel button scan.
    func closeCandidates(budgetMS: Int = 110, using existing: Scan? = nil) -> [Item] {
        var found = [Item]()
        // 1. Direct AXCloseButton attribute on scope (or window if popup-like), even when untitled.
        let containers: [AXUIElement] = CFEqual(scope, window) ? [scope] : [scope, window]
        for container in containers {
            if let raw = Self.attribute(container, kAXCloseButtonAttribute),
               CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let btn = raw as! AXUIElement
                if let frame = Self.rect(btn), Self.attribute(btn, kAXEnabledAttribute) as? Bool != false {
                    let label = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                        Self.attribute(btn, $0) as? String
                    }.first { !$0.isEmpty } ?? "Close"
                    found.append(Item(title: label, element: btn, rect: frame, enabled: true, isCloseButton: true, priority: 0))
                }
            }
        }
        // 2. Scan controls in scope for AXCloseButton subrole or close/dismiss/cancel metadata.
        let scanned = existing ?? scan(budgetMS: budgetMS, includeCloseMetadata: true)
        for item in scanned.items where item.enabled {
            if item.isCloseButton {
                if !found.contains(where: { CFEqual($0.element, item.element) }) {
                    found.append(item)
                }
                continue
            }
            let lower = FastPathRouter.normalizeTranscript(item.title)
            if lower == "close" || lower == "dismiss" || lower == "x" || lower.contains("close") || lower.contains("dismiss") {
                if !found.contains(where: { CFEqual($0.element, item.element) }) {
                    found.append(Item(title: item.title, element: item.element, rect: item.rect, enabled: true, isCloseButton: true, priority: 1))
                }
            } else if lower == "cancel" || lower == "not now" || lower == "skip" {
                if !found.contains(where: { CFEqual($0.element, item.element) }) {
                    found.append(Item(title: item.title, element: item.element, rect: item.rect, enabled: true, isCloseButton: false, priority: 2))
                }
            }
        }
        return found.sorted { $0.priority < $1.priority }
    }

    /// Batch AX attributes. Avoid downloading text field values or walking unrelated windows.
    func scan(budgetMS: Int = 110, includeCloseMetadata: Bool = false) -> Scan {
        let keys = [kAXRoleAttribute,kAXTitleAttribute,kAXDescriptionAttribute,kAXEnabledAttribute,
                    kAXChildrenAttribute,"AXHidden",kAXSubroleAttribute] as CFArray
        var result = Scan()
        let deadline = ContinuousClock.now + .milliseconds(budgetMS)
        var pending: [(AXUIElement,Int)] = [(scope,0)]
        // Like macOS-use's tree builder, visit a native control once per snapshot.
        var seen = Set<AXUIElement>()
        var cursor = 0
        while cursor < pending.count {
            guard cursor < 450, ContinuousClock.now < deadline else { result.complete = false; break }
            let (element,depth) = pending[cursor]
            cursor += 1
            guard seen.insert(element).inserted else { continue }
            var values: CFArray?
            AXUIElementSetMessagingTimeout(element, 0.06)
            guard AXUIElementCopyMultipleAttributeValues(element, keys, [], &values) == .success,
                  let v = values as? [Any], v.count == 7, let role = v[0] as? String else {
                result.complete = false
                continue
            }
            guard v[5] as? Bool != true else { continue }
            let children = v[4] as? [AXUIElement] ?? []
            let subrole = v[6] as? String ?? ""
            if ["AXButton","AXLink","AXRadioButton","AXMenuButton","AXPopUpButton"].contains(role) {
                let isClose = subrole == kAXCloseButtonSubrole
                var title = [v[1],v[2]].compactMap { $0 as? String }.first { !$0.isEmpty }
                if title == nil, children.count == 1, let child = children.first,
                   Self.attribute(child, kAXRoleAttribute) as? String == kAXStaticTextRole {
                    title = Self.attribute(child, kAXValueAttribute) as? String
                }
                if title == nil && includeCloseMetadata {
                    let meta = [kAXHelpAttribute, "AXIdentifier"].compactMap {
                        Self.attribute(element, $0) as? String
                    }.first { !$0.isEmpty }
                    if let meta, meta.lowercased().range(of: #"(close|dismiss|cancel)"#, options: .regularExpression) != nil {
                        title = meta
                    } else if isClose {
                        title = "Close"
                    }
                } else if title == nil && isClose {
                    title = "Close"
                }
                guard let title, title.count <= 90, let frame = Self.rect(element),
                      bounds.contains(CGPoint(x: frame.midX,y: frame.midY)) else { continue }
                result.items.append(Item(
                    title: title,
                    element: element,
                    rect: frame,
                    enabled: v[3] as? Bool != false,
                    isCloseButton: isClose,
                    priority: isClose ? 0 : 1
                ))
            } else if !["AXStaticText","AXImage","AXTextField","AXTextArea","AXMenuBar","AXMenu","AXScrollBar"].contains(role) {
                if !children.isEmpty && (depth >= 22 || children.count > 450) { result.complete = false; continue }
                pending.append(contentsOf: children.map { ($0,depth+1) })
            }
        }
        return result
    }
    // Recheck the original handle and the live hit path, including static text inside buttons.
    static func verifyCapturedButton(_ element: AXUIElement, target: FusedTarget, window: DialogVision.Window) -> Bool {
        let box = target.screenRect
        let expected = CGRect(x: box.x, y: box.y, width: box.width, height: box.height)
        let point = CGPoint(x: box.midX, y: box.midY)
        guard let live = rect(element), DialogVision.Window.frameMatches(live, expected, tolerance: 2),
              attribute(element, kAXEnabledAttribute) as? Bool != false,
              attribute(element, "AXHidden") as? Bool != true,
              window.unobscured(point, allowCloseControl: target.isCloseButton) else { return false }
        let title = attribute(element, kAXTitleAttribute) as? String
        let desc = attribute(element, kAXDescriptionAttribute) as? String
        if !(title ?? "").isEmpty || !(desc ?? "").isEmpty {
            guard DialogVision.Window.matchesVisibleLabel(target.label, title: title, description: desc) else { return false }
        }
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &hit)
        // Custom canvas apps may expose an AX handle but no hit-testing API.
        if result != .success { return result == .notImplemented || result == .noValue }
        for _ in 0..<7 {
            guard let current = hit else { return false }
            if CFEqual(current, element) { return true }
            guard let parent = attribute(current, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            hit = (parent as! AXUIElement)
        }
        return false
    }

    func hit(_ point: CGPoint) -> AXUIElement? {
        var element: AXUIElement?
        guard bounds.contains(point),
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y), &element) == .success,
              let element else { return nil }
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        if let parent = Self.attribute(element, kAXWindowAttribute), !CFEqual(parent, window), !CFEqual(parent, scope) { return nil }
        return element
    }
    func visible(_ item: Item) -> Bool {
        var element = hit(CGPoint(x:item.rect.midX,y:item.rect.midY))
        for _ in 0..<7 {
            guard let current = element else { return false }
            if CFEqual(current, item.element) { return true }
            guard let parent = Self.attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { return false }
            element = (parent as! AXUIElement)
        }
        return false
    }
}
