import AppKit
import ApplicationServices
import CoreGraphics
import VoicePilotCore

public struct ActionExecutionResult: Sendable {
    public var success: Bool
    public var detail: String
    public var usedFallback: Bool
}

public final class ActionExecutor {
    private let axReader: AccessibilityReader
    private let screenshotFallback: ScreenshotCapture?
    public var cursorSpeed: CursorSpeed = .balanced
    public var inputMode: InputMode = .drive

    public init(axReader: AccessibilityReader = AccessibilityReader(), screenshotFallback: ScreenshotCapture? = ScreenshotCapture()) {
        self.axReader = axReader
        self.screenshotFallback = screenshotFallback
    }

    public var onTarget: ((CGPoint, CursorSpeed) -> Void)?
    public var onFailure: (@Sendable (String) -> Void)?

    public func execute(_ action: VoiceAction, compactTree: AXCompactTree?) -> ActionExecutionResult {
        switch action.kind {
        case .openURL:
            return openURL(action.parameters["url"] ?? "")
        case .switchApp, .openApp:
            return launchOrActivate(appName: action.parameters["app"] ?? "")
        case .nextTab:
            return sendHotkey(keyCode: 0x30, flags: .maskControl) // Ctrl+Tab (was Cmd+Tab, the app switcher)
        case .previousTab:
            return sendHotkey(keyCode: 0x30, flags: [.maskControl, .maskShift]) // Ctrl+Shift+Tab
        case .newTab:
            return sendHotkey(keyCode: 0x11, flags: .maskCommand) // Cmd+T
        case .back:
            return sendHotkey(keyCode: 0x21, flags: .maskCommand) // Cmd+[
        case .forward:
            return sendHotkey(keyCode: 0x1E, flags: .maskCommand) // Cmd+]
        case .scrollTop:
            return sendHotkey(keyCode: 0x7E, flags: .maskCommand) // Cmd+Up
        case .scrollBottom:
            return sendHotkey(keyCode: 0x7D, flags: .maskCommand) // Cmd+Down
        case .pressReturn:
            return sendHotkey(keyCode: 0x24, flags: []) // Return
        case .closeTab:
            return closeTab()
        case .scrollUp:
            postScrollLine(delta: 3)
            return .init(success: true, detail: "scroll up", usedFallback: true)
        case .scrollDown:
            postScrollLine(delta: -3)
            return .init(success: true, detail: "scroll down", usedFallback: true)
        case .copy:
            return sendHotkey(keyCode: 0x08, flags: .maskCommand)
        case .paste:
            return sendHotkey(keyCode: 0x09, flags: .maskCommand)
        case .undo:
            return sendHotkey(keyCode: 0x06, flags: .maskCommand)
        case .zoomIn:
            return sendHotkey(keyCode: 0x18, flags: .maskCommand)
        case .zoomOut:
            return sendHotkey(keyCode: 0x1B, flags: .maskCommand)
        case .minimizeWindow:
            return sendHotkey(keyCode: 0x2E, flags: .maskCommand)
        case .fullscreen:
            if let tree = compactTree, let _ = screenshotFallback {
                _ = tree // AX fullscreen attempt
            }
            return sendHotkey(keyCode: 0x03, flags: [.maskCommand, .maskControl]) // Ctrl+Cmd+F
        case .clickElement, .focusElement, .doubleClick:
            return axClickOrFocus(action: action, tree: compactTree)
        case .clickPoint, .clickTarget:
            return clickVerifiedPoint(action: action)
        case .typeText, .dictateText:
            let text = action.parameters["text"] ?? ""
            guard !text.isEmpty, SecureFieldPolicy.allowsAction(action.kind, secureFieldFocused: axReader.secureFocus()) else {
                return .init(success: false, detail: "Choose an editable, non-secure field", usedFallback: false)
            }
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.TextEdit",
               axReader.focusedRole() == kAXTextAreaRole {
                return insertInTextEdit(text)
            }
            typeUnicode(text)
            return .init(success: true, detail: "typed \(text.count) chars", usedFallback: true)
        case .stop, .cancel:
            return .init(success: true, detail: "stopped", usedFallback: false)
        case .screenshot:
            if let shot = screenshotFallback?.captureFrontWindow() {
                return .init(success: true, detail: "saved \(shot.path)", usedFallback: true)
            }
            return .init(success: false, detail: "screenshot failed", usedFallback: true)
        case .runShortcut:
            let name = action.parameters["name"] ?? ""
            return runAppleScript("tell application \"Shortcuts Events\" to run the shortcut named \"\(name)\"")
        case .nativeTool:
            let res = MainActor.assumeIsolated { NativeMacTools.execute(action: action) }
            return .init(success: res.success, detail: res.detail, usedFallback: false)
        case .hotkey:
            guard let code = action.parameters["keyCode"].flatMap({ UInt16($0) }) else {
                return .init(success: false, detail: "hotkey missing key", usedFallback: false)
            }
            var flags: CGEventFlags = []
            if action.parameters["command"] == "true" { flags.insert(.maskCommand) }
            if action.parameters["shift"] == "true" { flags.insert(.maskShift) }
            if action.parameters["option"] == "true" { flags.insert(.maskAlternate) }
            if action.parameters["control"] == "true" { flags.insert(.maskControl) }
            var result = sendHotkey(keyCode: CGKeyCode(code), flags: flags)
            if result.success { result.detail = "pressed \(action.parameters["label"] ?? String(code))" }
            return result
        default:
            return .init(success: false, detail: "unhandled \(action.kind)", usedFallback: false)
        }
    }

    private func launchOrActivate(appName: String) -> ActionExecutionResult {
        let workspace = NSWorkspace.shared
        let indexed = Self.applicationURL(named: appName)
        if indexed == nil, let app = workspace.runningApplications.first(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(appName) == .orderedSame
        }) {
            guard app.isActive || app.activate() else {
                return .init(success: false, detail: "Could not activate " + appName, usedFallback: false)
            }
            rememberIfBrowser(bundleURL: app.bundleURL)
            return .init(success: true, detail: "activated \(appName)", usedFallback: false)
        }
        guard let url = indexed else {
            DebugLog.shared.log("action", "openApp: could not find app named \(appName)")
            return .init(success: false, detail: "app not found: \(appName)", usedFallback: false)
        }
        rememberIfBrowser(bundleURL: url)
        DebugLog.shared.log("action", "resolved app: " + url.lastPathComponent)
        if let running = workspace.runningApplications.first(where: { $0.bundleURL == url }) {
            guard running.isActive || running.activate() else {
                return .init(success: false, detail: "Could not activate " + appName, usedFallback: false)
            }
            return .init(success: true, detail: "activated " + appName, usedFallback: false)
        }
        let config = NSWorkspace.OpenConfiguration()
        if let id = Bundle(url: url)?.bundleIdentifier,
           workspace.runningApplications.contains(where: { $0.bundleIdentifier == id && $0.bundleURL != url }) {
            config.createsNewApplicationInstance = true
        }
        config.activates = true
        let failure = onFailure
        workspace.openApplication(at: url, configuration: config) { _, error in
            if let error {
                failure?("Could not open " + appName)
                DebugLog.shared.log("action", "openApp \(appName) failed: \(error.localizedDescription)")
            } else {
                DebugLog.shared.log("action", "openApp \(appName) launched from \(url.path)")
            }
        }
        return .init(success: true, detail: "opening \(appName)", usedFallback: false)
    }

    /// The browser the user last opened or switched to by voice, so follow-up "go to <site>" lands there.
    private var lastBrowser: (url: URL, id: String)?

    private func rememberIfBrowser(bundleURL: URL?) {
        guard let bundleURL, let bid = Bundle(url: bundleURL)?.bundleIdentifier,
              Self.browserBundleIDs.contains(bid) else { return }
        lastBrowser = (bundleURL, bid)
        DebugLog.shared.log("action", "context: last browser is now \(bid)")
    }

    /// True when an app by this name is running or installed in a standard location.
    public static func isAppAvailable(named appName: String) -> Bool {
        let name = appName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return false }
        if NSWorkspace.shared.runningApplications.contains(where: {
            ($0.localizedName ?? "").caseInsensitiveCompare(name) == .orderedSame
        }) { return true }
        return applicationURL(named: name) != nil
    }

    static func isBrowser(_ id: String?) -> Bool { browserBundleIDs.contains(id ?? "") }

    private static let browserBundleIDs: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac",
        "company.thebrowser.Browser", "com.brave.Browser", "com.operasoftware.Opera", "com.vivaldi.Vivaldi",
    ]

    /// Opens an http(s) URL in the frontmost browser if one is frontmost, otherwise the default browser.
    private func openURL(_ raw: String) -> ActionExecutionResult {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else {
            DebugLog.shared.log("action", "openURL rejected (not an http/https URL): \(raw)")
            return .init(success: false, detail: "refused URL: \(raw)", usedFallback: false)
        }
        let workspace = NSWorkspace.shared
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        // Order: the browser in front, else the browser the user last asked for ("open safari, go to google.com"),
        // else the system default browser.
        var target: (url: URL, id: String)?
        if let front = workspace.frontmostApplication, let bid = front.bundleIdentifier,
           Self.browserBundleIDs.contains(bid), let appURL = front.bundleURL {
            target = (appURL, bid)
        } else if let last = lastBrowser {
            target = (last.url, last.id)
        }
        let failure = onFailure
        if let target {
            workspace.open([url], withApplicationAt: target.url, configuration: config) { _, error in
                if error != nil { failure?("Could not open this page") }
                DebugLog.shared.log("action", "openURL \(url.absoluteString) in \(target.id)" + (error.map { " failed: \($0.localizedDescription)" } ?? ""))
            }
            return .init(success: true, detail: "opening \(url.absoluteString) in \(target.url.deletingPathExtension().lastPathComponent)", usedFallback: false)
        }
        workspace.open(url, configuration: config) { _, error in
            if error != nil { failure?("Could not open this page") }
            DebugLog.shared.log("action", "openURL \(url.absoluteString) in default browser" + (error.map { " failed: \($0.localizedDescription)" } ?? ""))
        }
        return .init(success: true, detail: "opening \(url.absoluteString)", usedFallback: false)
    }

    static func applicationURL(named appName: String) -> URL? {
        InstalledApplications.find(appName)
    }

    private func axClickOrFocus(action: VoiceAction, tree: AXCompactTree?) -> ActionExecutionResult {
        if let normalized = clickAtNormalizedCoords(action: action) {
            return normalized
        }
        guard let tree else {
            return .init(success: false, detail: "no AX tree", usedFallback: false)
        }
        let compactor = AXTreeCompactor()
        let idx: Int?
        if let indexStr = action.parameters["index"], let i = Int(indexStr) {
            idx = i
        } else if let label = action.parameters["label"] {
            idx = compactor.findBestIndex(forLabel: label, in: tree)
        } else {
            idx = nil
        }
        guard let index = idx, let el = axReader.element(atIndex: index, in: tree) else {
            return .init(success: false, detail: "Could not identify a unique control", usedFallback: false)
        }

        let frame = axFrame(el)
        if action.kind == .focusElement {
            guard AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, true as CFTypeRef) == .success else {
                return .init(success: false, detail: "Could not focus this field", usedFallback: false)
            }
        } else if action.kind == .doubleClick || AXUIElementPerformAction(el, kAXPressAction as CFString) != .success {
            guard let frame, frame.width > 0, frame.height > 0 else {
                return .init(success: false, detail: "Control has no visible target", usedFallback: false)
            }
            let x = frame.x + frame.width / 2, y = frame.y + frame.height / 2
            if action.kind == .doubleClick { doubleClickAt(x: x, y: y) } else { clickAt(x: x, y: y) }
            return .init(success: true, detail: "clicked control \(index)", usedFallback: true)
        }
        if let frame, frame.width > 0, frame.height > 0 {
            onTarget?(CGPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2), cursorSpeed)
        }
        return .init(success: true, detail: "activated control \(index)", usedFallback: false)
    }

    private func clickAtNormalizedCoords(action: VoiceAction) -> ActionExecutionResult? {
        let p = action.parameters
        let box: Box999?
        if let x1 = Int(p["x1"] ?? ""), let y1 = Int(p["y1"] ?? ""), let x2 = Int(p["x2"] ?? ""), let y2 = Int(p["y2"] ?? "") {
            box = Box999(x1: x1, y1: y1, x2: x2, y2: y2)
        } else if let x = Int(p["x"] ?? ""), let y = Int(p["y"] ?? "") {
            box = Box999(x1: x, y1: y, x2: min(999, x + 1), y2: min(999, y + 1))
        } else {
            box = nil
        }
        guard let box else { return nil }
        let screen = NSScreen.main?.frame.size ?? CGSize(width: 1920, height: 1080)
        let w = screen.width
        let h = screen.height
        let center = NormalizedCoords999.logicalCenter(box: box, windowWidth: w, windowHeight: h)
        if action.kind == .doubleClick {
            doubleClickAt(x: center.x, y: center.y)
            return .init(success: true, detail: "normalized double click", usedFallback: true)
        }
        if action.kind == .focusElement {
            clickAt(x: center.x, y: center.y)
            return .init(success: true, detail: "normalized focus click", usedFallback: true)
        }
        clickAt(x: center.x, y: center.y)
        return .init(success: true, detail: "normalized click", usedFallback: true)
    }

    private func doubleClickAt(x: Double, y: Double) {
        let loc = CGPoint(x: x, y: y)
        moveCursorToward(loc)
        for count in 1...2 {
            guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: loc, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left) else { return }
            down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            stampSynthetic(down)
            stampSynthetic(up)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func axFrame(_ element: AXUIElement) -> AXFrame? {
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


    /// Executes a verified global screen-point click (used by Tier-3 Vision grounding).
    /// Confirms the point lies inside the frontmost app's on-screen window and is not obscured by another app.
    private func clickVerifiedPoint(action: VoiceAction) -> ActionExecutionResult {
        // A focused password field must not block an explicit click on a button (e.g. Continue / Sign In).
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !AccessibilityReader.protectedAppInFront else {
            return .init(success: false, detail: "clickPoint refused: target app unavailable or protected", usedFallback: true)
        }
        guard let sx = action.parameters["screenX"].flatMap(Double.init),
              let sy = action.parameters["screenY"].flatMap(Double.init),
              sx.isFinite, sy.isFinite else {
            return .init(success: false, detail: "clickPoint missing screen coordinates", usedFallback: true)
        }
        let pt = CGPoint(x: sx, y: sy)
        let pid = app.processIdentifier
        guard let win = DialogVision.Window.containing(pt, pid: pid) else {
            DebugLog.shared.log("action", "clickPoint refused: (\(Int(sx)),\(Int(sy))) outside windows of \(app.localizedName ?? "app")")
            return .init(success: false, detail: "clickPoint outside target app window", usedFallback: true)
        }
        if let key = action.parameters["_captureKey"], key != win.captureKey {
            return .init(success: false, detail: "Target window changed. Please try again.", usedFallback: false)
        }
        let expectedLabel = action.parameters["label"] ?? ""
        let close = ["close", "dismiss", "x", "close button", "close dialog", "close popup"]
            .contains(FastPathRouter.normalizeTranscript(expectedLabel))
        let check = win.validatePoint(pt, allowCloseControl: close, expectedLabel: close ? nil : expectedLabel)
        guard check.ok else {
            DebugLog.shared.log("action", "clickPoint refused: \(check.reason)")
            return .init(success: false, detail: "clickPoint obscured: \(check.reason)", usedFallback: true)
        }
        if inputMode == .background {
            var hitEl: AXUIElement?
            if AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(sx), Float(sy), &hitEl) == .success,
               let hitEl, AXUIElementPerformAction(hitEl, kAXPressAction as CFString) == .success {
                let label = action.parameters["label"] ?? "control"
                return .init(success: true, detail: "background AXPress \(label)", usedFallback: false)
            }
            return .init(success: false, detail: "Background mode skipped moving mouse (no AX control at point)", usedFallback: true)
        }
        let ok = clickAt(x: sx, y: sy)
        let label = action.parameters["label"] ?? "point"
        return .init(success: ok, detail: ok ? "clicked \(label) at (\(Int(sx)),\(Int(sy)))" : "clickPoint failed", usedFallback: true)
    }

    @discardableResult
    public func sendEscape() -> ActionExecutionResult {
        sendHotkey(keyCode: 0x35, flags: [])
    }

    @discardableResult
    public func clickLogical(point: LogicalPoint) -> Bool {
        clickAt(x: point.x, y: point.y)
    }

    @discardableResult
    private func clickAt(x: Double, y: Double) -> Bool {
        let loc = CGPoint(x: x, y: y)
        moveCursorToward(loc)
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: loc, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left) else { return false }
        stampSynthetic(down)
        stampSynthetic(up)
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private func moveCursorToward(_ target: CGPoint) {
        onTarget?(target, cursorSpeed)
        let steps = max(1, cursorSpeed.moveSteps)
        let current = NSEvent.mouseLocation
        let screen = NSScreen.screens.first?.frame ?? .zero
        let cur = CGPoint(x: current.x, y: screen.height - current.y)
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = cur.x + (target.x - cur.x) * t
            let y = cur.y + (target.y - cur.y) * t
            let point = CGPoint(x: x, y: y)
            if let move = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
                stampSynthetic(move)
                move.post(tap: .cghidEventTap)
            }
        }
    }

    private func stampSynthetic(_ event: CGEvent) {
        event.setIntegerValueField(.eventSourceUserData, value: SyntheticInputTag.userData)
    }

    private func postScrollLine(delta: Int32) {
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0) else { return }
        stampSynthetic(e)
        e.post(tap: .cghidEventTap)
    }

    private func typeUnicode(_ text: String) {
        for scalar in text.unicodeScalars {
            var units = Array(String(scalar).utf16)
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else { continue }
            for event in [down, up] {
                event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
                stampSynthetic(event)
                event.post(tap: .cghidEventTap)
            }
        }
    }

    // Insert only at the active selection. Reading the field back avoids
    // reporting success when a new window has yet to accept keyboard input.
    private func insertInTextEdit(_ text: String) -> ActionExecutionResult {
        let failure = ActionExecutionResult(success: false, detail: "TextEdit needs a focused, editable document", usedFallback: false)
        guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.apple.TextEdit" else { return failure }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        func attribute(_ element: AXUIElement, _ key: String) -> AnyObject? {
            var value: AnyObject?
            guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
            return value
        }
        guard let focused = attribute(root, kAXFocusedUIElementAttribute) else { return failure }
        let field = focused as! AXUIElement
        guard attribute(field, kAXRoleAttribute) as? String == kAXTextAreaRole,
              let selected = attribute(field, kAXSelectedTextRangeAttribute),
              CFGetTypeID(selected) == AXValueGetTypeID() else { return failure }
        var range = CFRange()
        guard AXValueGetValue(selected as! AXValue, .cfRange, &range),
              range.location >= 0, range.length >= 0 else { return failure }
        let result = AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString)
        if result == .attributeUnsupported || result == .notImplemented {
            typeUnicode(text)
            return .init(success: true, detail: "Sent \(text.count) characters to TextEdit", usedFallback: true)
        }
        guard result == .success, let value = attribute(field, kAXValueAttribute) as? NSString,
              NSMaxRange(NSRange(location: range.location, length: text.utf16.count)) <= value.length,
              value.substring(with: NSRange(location: range.location, length: text.utf16.count)) == text else {
            return .init(success: false, detail: "Couldn’t verify the text in TextEdit", usedFallback: false)
        }
        return .init(success: true, detail: "Verified \(text.count) characters in TextEdit", usedFallback: false)
    }

    func newTextEditDocument() -> ActionExecutionResult {
        sendHotkey(keyCode: 0x2D, flags: .maskCommand)
    }

    private func runAppleScript(_ source: String) -> ActionExecutionResult {
        var error: NSDictionary?
        if let script = NSAppleScript(source: source) {
            _ = script.executeAndReturnError(&error)
            if error == nil {
                return .init(success: true, detail: "applescript ok", usedFallback: false)
            }
        }
        return .init(success: false, detail: "applescript failed", usedFallback: false)
    }

    func sendNewItem(to pid: pid_t) -> ActionExecutionResult {
        sendHotkey(keyCode: 0x2D, flags: .maskCommand, target: pid)
    }

    /// If one of VoicePilot's own panels (e.g. the typing field in the floating bar) holds keyboard focus,
    /// a posted shortcut would go to VoicePilot instead of the app. Hand focus back to the frontmost app.
    static func releaseOwnKeyboardFocus() {
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() else { return }
        let ownKeyWindow = MainActor.assumeIsolated { NSApp.keyWindow != nil && NSApp.isActive }
        if ownKeyWindow || NSApp.isActive {
            MainActor.assumeIsolated {
                NSApp.keyWindow?.resignKey()
                NSApp.deactivate()
            }
            front.activate()
            usleep(60_000)
        }
    }

    private func post(_ event: CGEvent?, to target: pid_t?) {
        guard let event else { return }
        stampSynthetic(event)
        if let target { event.postToPid(target) } else { event.post(tap: .cghidEventTap) }
    }

    /// Posts a full shortcut sequence: modifier key-downs (flagsChanged), key down/up with the modifier flags,
    /// then modifier key-ups. Some apps and menu key-equivalents only honor shortcuts when the modifier
    /// keys themselves change state, so setting .flags alone can be delivered as a plain letter.
    private func sendHotkey(keyCode: CGKeyCode, flags: CGEventFlags, target: pid_t? = nil) -> ActionExecutionResult {
        Self.releaseOwnKeyboardFocus()
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.setLocalEventsFilterDuringSuppressionState([.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents], state: .eventSuppressionStateSuppressionInterval)
        let modifiers: [(CGEventFlags, CGKeyCode)] = [(.maskControl, 0x3B), (.maskAlternate, 0x3A), (.maskShift, 0x38), (.maskCommand, 0x37)]
        var active: CGEventFlags = []
        for (flag, code) in modifiers where flags.contains(flag) {
            active.insert(flag)
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: true)
            e?.type = .flagsChanged
            e?.flags = active
            post(e, to: target)
            usleep(8_000)
        }
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return .init(success: false, detail: "hotkey failed", usedFallback: true)
        }
        down.flags = active
        up.flags = active
        post(down, to: target)
        usleep(12_000)
        post(up, to: target)
        usleep(8_000)
        for (flag, code) in modifiers.reversed() where flags.contains(flag) {
            active.remove(flag)
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: false)
            e?.type = .flagsChanged
            e?.flags = active
            post(e, to: target)
            usleep(8_000)
        }
        let front = NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"
        DebugLog.shared.log("action", "shortcut key=\(keyCode) flags=\(flags.rawValue) delivered to frontmost app \(front)")
        return .init(success: true, detail: "hotkey \(keyCode)", usedFallback: true)
    }

    /// Closes the current tab. Prefers pressing the frontmost app's own "Close Tab" menu item through
    /// Accessibility (focus-independent, works for Safari/Chrome/Arc/Brave/Edge/Finder windows with tabs).
    /// Falls back to a full Cmd+W key sequence.
    private func closeTab() -> ActionExecutionResult {
        Self.releaseOwnKeyboardFocus()
        if let item = Self.menuItem(titles: ["Close Tab", "Close tab"]) {
            var v: AnyObject?
            let enabled = AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &v) == .success ? (v as? Bool ?? true) : true
            if enabled, AXUIElementPerformAction(item, kAXPressAction as CFString) == .success {
                return .init(success: true, detail: "closed tab via File > Close Tab", usedFallback: false)
            }
        }
        let sent = sendHotkey(keyCode: 0x0D, flags: .maskCommand)
        guard sent.success else { return sent }
        return .init(success: true, detail: "closed tab (Cmd+W)", usedFallback: true)
    }

    static func menuItem(titles: [String]) -> AXUIElement? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.2)
        var barRef: AnyObject?
        guard AXUIElementCopyAttributeValue(root, kAXMenuBarAttribute as CFString, &barRef) == .success, let bar = barRef else { return nil }
        func children(_ el: AXUIElement) -> [AXUIElement] {
            var v: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &v) == .success else { return [] }
            return v as? [AXUIElement] ?? []
        }
        func title(_ el: AXUIElement) -> String {
            var v: AnyObject?
            guard AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &v) == .success else { return "" }
            return v as? String ?? ""
        }
        for parent in children(bar as! AXUIElement).dropFirst(1) {
            guard let menu = children(parent).first else { continue }
            for item in children(menu).prefix(80) where titles.contains(title(item)) {
                return item
            }
        }
        return nil
    }

    static func menuItemEnabled(titles: [String]) -> Bool? {
        guard let item = menuItem(titles: titles) else { return nil }
        var v: AnyObject?
        guard AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &v) == .success else { return nil }
        return v as? Bool
    }

    /// Returns a description if it pressed the menu item, nil if it left things alone.
    static func pressMenuItem(titles: [String], onlyIfShortcutIneffective before: Bool?) -> String? {
        // Only fall back when we cannot tell whether the shortcut worked AND the menu item is still enabled
        // in a state identical to before. We cannot observe tab count cheaply, so rely on menu fallback only
        // when the shortcut could not be delivered to a real app.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() else { return nil }
        guard let item = menuItem(titles: titles) else { return nil }
        return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success ? "closed tab via menu" : nil
    }
}
