import AppKit
import VoicePilotCore

@MainActor struct ButtonControl {
    struct Target {
        let title: String
        let point: CGPoint
        let source: String
        let valid: () -> Bool
        let press: () -> Bool
    }
    enum Result {
        case found(Target)
        case blocked(String)
        case missing
    }

    static func choose(_ request: ButtonRequest, from targets: [Target], disabled: Bool = false) -> Result {
        let matches = targets.filter { request.matches($0.title) }
        guard matches.count <= 1 else { return .blocked("More than one button matches. Which one?") }
        guard let match = matches.first else {
            return disabled ? .blocked("That button is disabled") : .missing
        }
        guard request.canPressDirectly else { return .blocked("Review this action in the app") }
        return .found(match)
    }

    // Retry discovery only, never an attempted press. Bind the retry to the original window.
    static func refreshed(_ original: Target, permitted: () -> Bool,
                          lookup: () async -> Result) async -> Result {
        guard permitted(), !Task.isCancelled else { return .blocked("The active window changed") }
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return .blocked("Stopped") }
        guard permitted(), !Task.isCancelled else { return .blocked("The active window changed") }
        let fresh = await lookup()
        guard permitted(), !Task.isCancelled else { return .blocked("The active window changed") }
        guard case .found(let candidate) = fresh else {
            if case .blocked = fresh { return fresh }
            return .blocked("The button is no longer visible")
        }
        guard FastPathRouter.normalizeTranscript(original.title) == FastPathRouter.normalizeTranscript(candidate.title) else {
            return .blocked("The button label changed")
        }
        return fresh
    }

    static func resolve(_ request: ButtonRequest, executor: ActionExecutor) async -> Result {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !AccessibilityReader.protectedAppInFront else { return .missing }
        guard AXIsProcessTrusted() else {
            return request.navigation || request.explicit ? .blocked("Allow Accessibility in Setup Wizard") : .missing
        }
        let pid = app.processIdentifier
        // Tier 1: Accessibility (instant, ~ms)
        let dialog = DialogButtons(pid: pid)
        if let dialog {
            let scan = dialog.scan()
            let candidates = scan.items.filter { request.matches($0.title) }
            var targets = [Target]()
            for item in candidates where item.enabled && dialog.visible(item) {
                let point = CGPoint(x: item.rect.midX, y: item.rect.midY)
                let valid = {
                    guard dialog.stillFocused(), dialog.visible(item),
                          let liveRect = DialogButtons.rect(item.element),
                          DialogVision.Window.frameMatches(liveRect, item.rect, tolerance: 4),
                          DialogButtons.attribute(item.element, kAXEnabledAttribute) as? Bool != false else { return false }
                    let current = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap {
                        DialogButtons.attribute(item.element, $0) as? String
                    }.first { !$0.isEmpty }
                    if let current { return request.matches(current) }
                    guard let children = DialogButtons.attribute(item.element, kAXChildrenAttribute) as? [AXUIElement],
                          children.count == 1, let child = children.first,
                          DialogButtons.attribute(child, kAXRoleAttribute) as? String == kAXStaticTextRole,
                          let label = DialogButtons.attribute(child, kAXValueAttribute) as? String else { return false }
                    return request.matches(label)
                }
                targets.append(Target(title: item.title, point: point, source: "accessibility", valid: valid) {
                    let result = AXUIElementPerformAction(item.element, kAXPressAction as CFString)
                    if result == .success { return true }
                    // An app can time out after accepting the press. Never issue a second click on timeout.
                    guard [.actionUnsupported, .notImplemented].contains(result), valid() else { return false }
                    return executor.clickLogical(point: LogicalPoint(x: point.x, y: point.y))
                })
            }
            let selected = choose(request, from: targets, disabled: candidates.contains { !$0.enabled })
            if case .blocked = selected { return selected }
            if scan.complete, case .found = selected { return selected }
            if !scan.complete, case .found(let target) = selected {
                // A large app can exceed the AX budget. Require visual corroboration
                // at the same native control before using its original AX handle.
                guard request.navigation,
                      let found = await DialogVision.find(request, pid: pid, scope: dialog.bounds, modal: dialog.modal),
                      candidates.contains(where: { $0.rect.contains(found.point) && $0.rect.contains(target.point) && $0.enabled })
                else { return .blocked("Couldn’t verify a unique button") }
                return selected
            }
            if !candidates.isEmpty { return .blocked("That button is covered or unavailable") }
        }
        // Tier 2: Fast local Apple Vision OCR + CGWindowList window-order verification
        guard request.navigation, request.canPressDirectly else { return .missing }
        let modal = dialog?.modal == true
        guard let found = await DialogVision.find(request, pid: pid, scope: modal ? dialog?.bounds : nil, modal: modal) else {
            return .missing
        }
        let targetWindow = DialogVision.Window.containing(found.point, pid: pid) ?? found.window
        return .found(Target(title: request.label, point: found.point, source: "local OCR", valid: {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
            !AccessibilityReader.protectedAppInFront &&
            targetWindow.unobscured(found.point, request: request)
        }, press: {
            executor.clickLogical(point: LogicalPoint(x: found.point.x, y: found.point.y))
        }))
    }

    /// Resolves a Close / Dismiss / X-out popup request across Tier 1 (AXCloseButton + popup buttons) and Tier 2 (local OCR).
    /// Returns .missing if both miss so the coordinator can escalate to Tier 3 (Vision Planner with screenshot).
    static func resolveClose(_ request: ClosePopupRequest, executor: ActionExecutor) async -> Result {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !AccessibilityReader.protectedAppInFront else { return .missing }
        guard AXIsProcessTrusted() else { return .blocked("Allow Accessibility in Setup Wizard") }
        let pid = app.processIdentifier

        let dialog = DialogButtons(pid: pid)
        let hasPopup = dialog?.isPopupLike == true || (DialogVision.Window.windows(for: pid).count > 1)
        // Safety guardrail: bare "close" / "close it" must not blindly close an unsaved document window.
        if !request.explicitPopup && !hasPopup {
            return .blocked("No popup detected to close")
        }

        // Tier 1: AXCloseButton (even untitled) or close/dismiss/cancel button in popup
        if let dialog, hasPopup || request.explicitPopup {
            let candidates = dialog.closeCandidates()
            for item in candidates where item.enabled {
                let point = CGPoint(x: item.rect.midX, y: item.rect.midY)
                let win = DialogVision.Window.containing(point, pid: pid)
                let valid = {
                    NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
                    !AccessibilityReader.protectedAppInFront &&
                            (win?.unobscured(point, allowCloseControl: true) ?? dialog.stillFocused())
                }
                if valid() {
                    return .found(Target(title: item.title, point: point, source: "accessibility close", valid: valid) {
                        let res = AXUIElementPerformAction(item.element, kAXPressAction as CFString)
                        if res == .success { return true }
                        guard [.actionUnsupported, .notImplemented, .cannotComplete].contains(res), valid() else { return false }
                        return executor.clickLogical(point: LogicalPoint(x: point.x, y: point.y))
                    })
                }
            }
        }

        // Tier 2: Local OCR for corner X / × / ✕ or Close / Dismiss button
        let modal = dialog?.modal == true
        if let found = await DialogVision.findCloseControl(pid: pid, scope: modal ? dialog?.bounds : nil, modal: modal) {
            let targetWindow = DialogVision.Window.containing(found.point, pid: pid) ?? found.window
            return .found(Target(title: "Close", point: found.point, source: found.source, valid: {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid &&
                !AccessibilityReader.protectedAppInFront &&
                    targetWindow.unobscured(found.point, allowCloseControl: true)
            }, press: {
                executor.clickLogical(point: LogicalPoint(x: found.point.x, y: found.point.y))
            }))
        }

        return .missing
    }
}
