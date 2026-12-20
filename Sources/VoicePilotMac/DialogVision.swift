import AppKit
import ScreenCaptureKit
import Vision
import VoicePilotCore

/// Window-only, on-device Tier-2 OCR & Tier-3 screenshot capture for custom controls with sparse/no AX buttons.
struct DialogVision {
    struct Window: Equatable {
        let id: CGWindowID
        let pid: pid_t
        let rect: CGRect

        static func windows(for pid: pid_t) -> [Self] {
            guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
                return []
            }
            var result = [Self]()
            for item in list {
                guard item[kCGWindowOwnerPID as String] as? pid_t == pid,
                      let id = item[kCGWindowNumber as String] as? CGWindowID,
                      let raw = item[kCGWindowBounds as String] as? NSDictionary,
                      let frame = CGRect(dictionaryRepresentation: raw),
                      frame.width >= 120, frame.height >= 65,
                      (item[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
                result.append(Self(id: id, pid: pid, rect: frame))
            }
            return result
        }

        static func front(_ pid: pid_t) -> Self? {
            windows(for: pid).first
        }

        /// Returns the topmost on-screen window of pid that actually contains point.
        static func containing(_ point: CGPoint, pid: pid_t) -> Self? {
            windows(for: pid).first { $0.rect.contains(point) }
        }

        static func frameMatches(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 4) -> Bool {
            abs(a.origin.x - b.origin.x) <= tolerance &&
            abs(a.origin.y - b.origin.y) <= tolerance &&
            abs(a.width - b.width) <= tolerance &&
            abs(a.height - b.height) <= tolerance
        }

        // Bound by the coordinator, never selected by the model. Also checked after confirmation.
        var captureKey: String {
            "\(pid):\(id):\(rect.minX):\(rect.minY):\(rect.width):\(rect.height)"
        }

        static func matchesVisibleLabel(_ expected: String, title: String?, description: String?) -> Bool {
            // The fused target can append OCR text after the native title.
            let native = expected.components(separatedBy: " / ").first ?? expected
            let names = [title, description].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard let live = names.first(where: { !$0.isEmpty }) else { return false }
            let key = FastPathRouter.normalizeTranscript(live)
            return !key.isEmpty && (key == FastPathRouter.normalizeTranscript(native) ||
                                     key == FastPathRouter.normalizeTranscript(expected))
        }

        static func agrees(_ request: ButtonRequest, title: String?, description: String?) -> Bool {
            guard request.navigation, request.canPressDirectly else { return false }
            let names = [title, description]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return names.allSatisfy { request.matches($0) }
        }

        /// Checks on-screen CGWindowList z-order to verify this window is topmost at point (not covered by another app or window).
        func ownsPoint(_ point: CGPoint, stack: [[String: Any]]) -> Bool {
            guard rect.contains(point) else { return false }
            for row in stack {
                if (row[kCGWindowAlpha as String] as? Double ?? 1) == 0 { continue }
                guard let raw = row[kCGWindowBounds as String] as? NSDictionary,
                      let box = CGRect(dictionaryRepresentation: raw),
                      box.width > 1, box.height > 1 else { continue }
                if !box.contains(point) { continue }
                let rowID = row[kCGWindowNumber as String] as? CGWindowID
                let rowPID = row[kCGWindowOwnerPID as String] as? pid_t
                let layer = row[kCGWindowLayer as String] as? Int ?? 0
                let owner = row[kCGWindowOwnerName as String] as? String ?? ""
                // VoicePilot's own floating bar, HUD and overlays never block a click meant for the app underneath.
                if let rowPID, rowPID == getpid(), rowPID != pid { continue }
                // System click-through surfaces: the Dock's full-screen layer-20 window, the
                // screencaptureui "Screenshot" full-screen layer-24 window, menu bar / Window Server chrome.
                // (They made every clickPoint/clickTarget fail with "does not own point ... in z-order".)
                if rowPID != pid, Self.isClickThroughSystemSurface(owner: owner, layer: layer) { continue }
                // The target window itself, or another window of the same app (sheet, popover, child window) on top of it.
                if rowPID == pid { return true }
                if rowID == id && Self.frameMatches(box, rect, tolerance: 4) { return true }
                return false
            }
            return false
        }

        static func isClickThroughSystemSurface(owner: String, layer: Int) -> Bool {
            let name = owner.lowercased()
            if name == "dock" && layer >= 20 { return true }
            if (name == "screenshot" || name == "screencaptureui") && layer >= 20 { return true }
            if name == "window server" && layer > 0 { return true }
            if name == "control center" && layer > 0 { return true }
            return false
        }

        struct ValidationResult {
            let ok: Bool
            let reason: String
        }

        /// Validates that point is inside this window, topmost in z-order, and not covered by a differently named control.
        /// When AX hit-testing fails/returns nothing (common in Adobe/CEF/UXP custom UIs), falls back to CGWindowList ownsPoint.
        func validatePoint(
            _ point: CGPoint,
            request: ButtonRequest? = nil,
            allowCloseControl: Bool = false,
            expectedLabel: String? = nil,
            stackProvider: () -> [[String: Any]]? = {
                CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
            },
            axHitProvider: (CGPoint) -> (AXError, AXUIElement?) = { pt in
                var el: AXUIElement?
                let err = AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(pt.x), Float(pt.y), &el)
                return (err, el)
            }
        ) -> ValidationResult {
            guard rect.contains(point) else {
                return .init(ok: false, reason: "point (\(Int(point.x)),\(Int(point.y))) outside window \(id) \(rect)")
            }
            guard let stack = stackProvider(), ownsPoint(point, stack: stack) else {
                return .init(ok: false, reason: "window \(id) (pid \(pid)) does not own point (\(Int(point.x)),\(Int(point.y))) in z-order")
            }
            let (hit, element) = axHitProvider(point)
            if hit != .success || element == nil {
                // Adobe Photoshop / UXP / CEF / custom canvases frequently return .notImplemented / .noValue / .failure.
                // CGWindowList z-order already confirmed our target window is topmost at this point.
                return .init(ok: true, reason: "window-order verified (AX hit=\(hit.rawValue))")
            }
            guard let element else {
                return .init(ok: true, reason: "window-order verified (AX element nil)")
            }
            var hitPID: pid_t = 0
            guard AXUIElementGetPid(element, &hitPID) == .success, hitPID == pid else {
                return .init(ok: false, reason: "AX hit pid \(hitPID) != target pid \(pid) at (\(Int(point.x)),\(Int(point.y)))")
            }
            if DialogButtons.attribute(element, kAXEnabledAttribute) as? Bool == false {
                return .init(ok: false, reason: "AX control disabled at (\(Int(point.x)),\(Int(point.y)))")
            }
            let role = DialogButtons.attribute(element, kAXRoleAttribute) as? String ?? ""
            if ["AXTextArea", "AXTextField", "AXSecureTextField"].contains(role) {
                return .init(ok: false, reason: "AX hit is text input (\(role))")
            }
            if role == kAXButtonRole || role == "AXLink" {
                let title = DialogButtons.attribute(element, kAXTitleAttribute) as? String
                let desc = DialogButtons.attribute(element, kAXDescriptionAttribute) as? String
                let subrole = DialogButtons.attribute(element, kAXSubroleAttribute) as? String ?? ""
                if let expectedLabel {
                    guard Self.matchesVisibleLabel(expectedLabel, title: title, description: desc) else {
                        return .init(ok: false, reason: "visible control no longer matches requested label")
                    }
                    return .init(ok: true, reason: "verified named control")
                }
                if allowCloseControl {
                    if subrole == kAXCloseButtonSubrole { return .init(ok: true, reason: "AXCloseButton") }
                    let names = [title, desc].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    if names.isEmpty || names.allSatisfy({
                        let low = $0.lowercased()
                        return low.contains("close") || low.contains("dismiss") || low == "x" || low == "×" || low == "✕" || low.contains("cancel")
                    }) {
                        return .init(ok: true, reason: "AX close control (\(names.joined(separator: "/")))")
                    }
                    return .init(ok: false, reason: "covered by differently named control role=\(role) title=\(title ?? "") desc=\(desc ?? "")")
                }
                if let request {
                    if Self.agrees(request, title: title, description: desc) {
                        return .init(ok: true, reason: "AX control agrees (\(title ?? desc ?? "untitled"))")
                    }
                    return .init(ok: false, reason: "covered by differently named control role=\(role) title=\(title ?? "") desc=\(desc ?? "")")
                }
            }
            return .init(ok: true, reason: "AX verified role=\(role)")
        }

        func unobscured(_ point: CGPoint, request: ButtonRequest? = nil, allowCloseControl: Bool = false) -> Bool {
            let res = validatePoint(point, request: request, allowCloseControl: allowCloseControl)
            if !res.ok {
                DebugLog.shared.log("control", "unobscured failed: \(res.reason)")
            }
            return res.ok
        }
    }

    struct Line: Sendable {
        let text: String
        let rect: CGRect
        let confidence: Float
    }

    static func locate(_ request: ButtonRequest, in lines: [Line], bounds: CGRect, modal: Bool) -> CGPoint? {
        guard request.navigation, request.canPressDirectly else { return nil }
        let matches = lines.filter { request.matches($0.text) }
        guard matches.count == 1, let line = matches.first, line.confidence >= 0.60,
              line.rect.height >= 6, line.rect.height <= 52,
              bounds.contains(line.rect), line.rect.width > 8 else { return nil }
        let paired = lines.contains { other in
            let label = FastPathRouter.normalizeTranscript(other.text)
            return label != request.label && ButtonRequest.navigationLabels.contains(label) &&
                bounds.contains(other.rect) && abs(other.rect.midY - line.rect.midY) < 110
        }
        guard modal || paired else { return nil }
        return CGPoint(x: line.rect.midX, y: line.rect.midY)
    }

    /// Finds an OCR-visible corner X / × / ✕ or Close / Dismiss button inside a popup/window.
    static func locateClose(in lines: [Line], bounds: CGRect) -> CGPoint? {
        let closeSymbols: Set<String> = ["x", "×", "✕", "✖", "⨯"]
        // 1. Corner X / × icon (top 22% of bounds, right 22% or left 15% of bounds)
        let topLimit = bounds.minY + bounds.height * 0.22
        let rightStart = bounds.maxX - bounds.width * 0.22
        let leftEnd = bounds.minX + bounds.width * 0.15
        let cornerHits = lines.filter { line in
            let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard closeSymbols.contains(trimmed),
                  line.confidence >= 0.5,
                  line.rect.height >= 6, line.rect.height <= 40,
                  line.rect.width >= 4, line.rect.width <= 44,
                  bounds.contains(line.rect),
                  line.rect.midY <= topLimit,
                  (line.rect.midX >= rightStart || line.rect.midX <= leftEnd) else { return false }
            return true
        }
        if cornerHits.count == 1, let hit = cornerHits.first {
            return CGPoint(x: hit.rect.midX, y: hit.rect.midY)
        }
        if let topRight = cornerHits.filter({ $0.rect.midX >= rightStart }).min(by: { $0.rect.midY < $1.rect.midY }) {
            return CGPoint(x: topRight.rect.midX, y: topRight.rect.midY)
        }
        // 2. Explicit "Close" or "Dismiss" button text
        let textHits = lines.filter { line in
            let norm = FastPathRouter.normalizeTranscript(line.text)
            return (norm == "close" || norm == "dismiss") &&
                line.confidence >= 0.65 &&
                line.rect.height >= 6 && line.rect.height <= 48 &&
                bounds.contains(line.rect)
        }
        if textHits.count == 1, let hit = textHits.first {
            return CGPoint(x: hit.rect.midX, y: hit.rect.midY)
        }
        return nil
    }

    static func recognize(_ image: CGImage, frame: CGRect, accurate: Bool) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = accurate
        request.minimumTextHeight = 0.004
        try? VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { result in
            guard let choice = result.topCandidates(1).first else { return nil }
            let b = result.boundingBox
            let rect = CGRect(x: frame.minX + b.minX * frame.width, y: frame.minY + (1 - b.maxY) * frame.height,
                              width: b.width * frame.width, height: b.height * frame.height)
            return Line(text: choice.string, rect: rect, confidence: choice.confidence)
        }
    }

    private static func captureSCWindow(for window: Window, content: SCShareableContent, maxWidth: CGFloat = 2400) async -> CGImage? {
        guard let selected = content.windows.first(where: {
            $0.windowID == window.id && $0.owningApplication?.processID == window.pid &&
            Window.frameMatches(window.rect, $0.frame, tolerance: 4)
        }) else { return nil }
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let scale = min(2.0, maxWidth / max(1, window.rect.width))
        config.width = max(1, Int(window.rect.width * scale))
        config.height = max(1, Int(window.rect.height * scale))
        let filter = SCContentFilter(desktopIndependentWindow: selected)
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }

    /// Scans up to 3 topmost windows of pid (including floating/modal popups) for a navigation button via local OCR.
    static func find(_ request: ButtonRequest, pid: pid_t, scope: CGRect?, modal: Bool) async -> (window: Window, point: CGPoint)? {
        guard request.navigation, !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        let candidates = Array(Window.windows(for: pid).prefix(3))
        for window in candidates {
            guard !Task.isCancelled,
                  let image = await captureSCWindow(for: window, content: content, maxWidth: 2400) else { continue }
            let bounds: CGRect
            if let scope, window.rect.intersects(scope) {
                bounds = scope.intersection(window.rect)
            } else {
                bounds = window.rect
            }
            for accurate in [false, true] {
                guard !Task.isCancelled else { return nil }
                let lines = recognize(image, frame: window.rect, accurate: accurate)
                if let point = locate(request, in: lines, bounds: bounds, modal: modal) {
                    return (window, point)
                }
                if lines.filter({ request.matches($0.text) }).count > 1 { break }
            }
        }
        return nil
    }

    /// Legacy single-window overload kept for compatibility.
    static func find(_ request: ButtonRequest, window: Window, scope: CGRect?, modal: Bool) async -> CGPoint? {
        guard let found = await find(request, pid: window.pid, scope: scope, modal: modal) else { return nil }
        return found.point
    }

    /// Tier-2 local OCR search for corner X / × / Close / Dismiss in the frontmost popup/window.
    static func findCloseControl(pid: pid_t, scope: CGRect?, modal: Bool) async -> (window: Window, point: CGPoint, source: String)? {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
        let candidates = Array(Window.windows(for: pid).prefix(3))
        for window in candidates {
            guard !Task.isCancelled,
                  let image = await captureSCWindow(for: window, content: content, maxWidth: 2400) else { continue }
            let bounds = (modal ? scope.map { $0.intersection(window.rect) } : nil) ?? window.rect
            for accurate in [false, true] {
                guard !Task.isCancelled else { return nil }
                let lines = recognize(image, frame: window.rect, accurate: accurate)
                if let point = locateClose(in: lines, bounds: bounds) {
                    return (window, point, "local OCR close")
                }
            }
        }
        return nil
    }

    /// Fast 64-bit difference hash (9x8 grayscale grid) for Observe-Act-Verify visual change detection.
    static func visualHash(of image: CGImage) -> UInt64 {
        guard let small = VisionImageProcessing.downscale(image, to: PixelSize(width: 9, height: 8)) else { return 0 }
        let (samples, w, h) = VisionImageProcessing.luminanceSamples(from: small)
        guard w == 9, h == 8, samples.count == 72 else { return 0 }
        var hash: UInt64 = 0
        var bit: UInt64 = 1
        for y in 0..<8 {
            for x in 0..<8 {
                if samples[y * 9 + x] > samples[y * 9 + x + 1] {
                    hash |= bit
                }
                bit <<= 1
            }
        }
        return hash
    }

    static func hashDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    /// Tier-3 screenshot capture for the multimodal vision planner (resized to max ~1280px wide JPEG).
    static func captureWindowScreenshot(
        pid: pid_t,
        maxWidth: Int = 1280,
        quality: Double = 0.72
    ) async -> (screenshot: PlannerScreenshot, window: Window, visualHash: UInt64)? {
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let window = Window.front(pid),
              let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let captured = await captureSCWindow(for: window, content: content, maxWidth: CGFloat(maxWidth)) else {
            return nil
        }
        let finalImage: CGImage
        if captured.width > maxWidth {
            let ratio = Double(maxWidth) / Double(captured.width)
            let targetH = max(1, Int(Double(captured.height) * ratio))
            finalImage = VisionImageProcessing.downscale(captured, to: PixelSize(width: maxWidth, height: targetH)) ?? captured
        } else {
            finalImage = captured
        }
        guard let jpeg = VisionImageProcessing.jpegData(from: finalImage, quality: quality) else { return nil }
        let hash = visualHash(of: finalImage)
        let backingScale = window.rect.width > 0 ? Double(finalImage.width) / Double(window.rect.width) : 1.0
        let shot = PlannerScreenshot(
            jpegBase64: jpeg.base64EncodedString(),
            imageWidth: finalImage.width,
            imageHeight: finalImage.height,
            windowOriginX: Double(window.rect.origin.x),
            windowOriginY: Double(window.rect.origin.y),
            windowWidth: Double(window.rect.width),
            windowHeight: Double(window.rect.height),
            backingScale: backingScale,
            mediaType: "image/jpeg"
        )
        return (shot, window, hash)
    }
}
