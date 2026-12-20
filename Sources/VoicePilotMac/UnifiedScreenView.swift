import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit
import Vision
import VoicePilotCore

/// One unified screen view combining Accessibility + Apple Vision OCR + Set-of-Marks annotated window screenshot.
/// Captured in parallel so every planner turn always sees everything at once.
struct UnifiedScreenView {
    let targets: [FusedTarget]
    let axElements: [AXUIElement]
    let screenshot: PlannerScreenshot
    let window: DialogVision.Window
    let visualHash: UInt64
    let tableText: String
    let captureMs: Int

    func target(id: Int) -> FusedTarget? {
        targets.first { $0.id == id }
    }

    func axElement(for target: FusedTarget) -> AXUIElement? {
        guard let idx = target.axIndex, idx >= 0, idx < axElements.count else { return nil }
        return axElements[idx]
    }

    /// Captures Accessibility targets, window screenshot, and fast on-device Vision OCR in parallel,
    /// then fuses them into one numbered Set-of-Marks composite image and target table.
    @MainActor
    static func capture(
        pid: pid_t,
        compactTree: AXCompactTree? = nil,
        maxWidth: Int = 1280,
        quality: Double = 0.72
    ) async -> UnifiedScreenView? {
        let start = CFAbsoluteTimeGetCurrent()
        guard !Task.isCancelled, CGPreflightScreenCaptureAccess(),
              let window = DialogVision.Window.front(pid) else { return nil }

        struct AXTargetsBox: @unchecked Sendable {
            let raw: [RawAXTarget]
            let elements: [AXUIElement]
        }

        // Run AX target scan and ScreenCaptureKit + Vision OCR in parallel!
        async let axResult: AXTargetsBox = Task.detached(priority: .userInitiated) {
            let res = Self.collectAXTargets(pid: pid, fallbackTree: compactTree)
            return AXTargetsBox(raw: res.0, elements: res.1)
        }.value

        async let visualResult: (CGImage, [RawOCRTarget], UInt64)? = Self.captureImageAndOCR(
            window: window,
            maxWidth: maxWidth
        )

        let (axBox, visual) = await (axResult, visualResult)
        let rawAX = axBox.raw
        let axElements = axBox.elements
        guard let (image, rawOCR, hash) = visual else { return nil }

        let fused = UnifiedScreenFusion.fuse(
            axTargets: rawAX,
            ocrTargets: rawOCR,
            windowOriginX: Double(window.rect.origin.x),
            windowOriginY: Double(window.rect.origin.y),
            windowWidth: Double(window.rect.width),
            windowHeight: Double(window.rect.height),
            imageWidth: image.width,
            imageHeight: image.height,
            maxTargets: 90
        )

        let annotated = Self.annotateImage(image, targets: fused) ?? image
        guard let jpeg = VisionImageProcessing.jpegData(from: annotated, quality: quality) else { return nil }

        let backingScale = window.rect.width > 0 ? Double(annotated.width) / Double(window.rect.width) : 1.0
        let shot = PlannerScreenshot(
            jpegBase64: jpeg.base64EncodedString(),
            imageWidth: annotated.width,
            imageHeight: annotated.height,
            windowOriginX: Double(window.rect.origin.x),
            windowOriginY: Double(window.rect.origin.y),
            windowWidth: Double(window.rect.width),
            windowHeight: Double(window.rect.height),
            backingScale: backingScale,
            mediaType: "image/jpeg"
        )
        let table = UnifiedScreenFusion.renderTable(fused)
        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)

        return UnifiedScreenView(
            targets: fused,
            axElements: axElements,
            screenshot: shot,
            window: window,
            visualHash: hash,
            tableText: table,
            captureMs: elapsedMs
        )
    }

    private static func collectAXTargets(pid: pid_t, fallbackTree: AXCompactTree?) -> ([RawAXTarget], [AXUIElement]) {
        var rawTargets = [RawAXTarget]()
        var elements = [AXUIElement]()

        if let dialog = DialogButtons(pid: pid) {
            let isPopup = dialog.isPopupLike
            // Include close candidates first (catches untitled AXCloseButton!)
            let scan = dialog.scan(budgetMS: 110, includeCloseMetadata: true)
            var seen = Set<AXUIElement>()
            for item in dialog.closeCandidates(using: scan) where item.enabled && seen.insert(item.element).inserted {
                let idx = elements.count
                elements.append(item.element)
                rawTargets.append(RawAXTarget(
                    label: item.title,
                    role: item.isCloseButton ? "closeButton" : "button",
                    screenRect: FusedRect(x: Double(item.rect.origin.x), y: Double(item.rect.origin.y), width: Double(item.rect.width), height: Double(item.rect.height)),
                    isPopup: isPopup,
                    isCloseButton: item.isCloseButton,
                    axIndex: idx
                ))
            }
            // Scan all interactive controls in focused window/sheet
            for item in scan.items where item.enabled && seen.insert(item.element).inserted {
                let idx = elements.count
                elements.append(item.element)
                rawTargets.append(RawAXTarget(
                    label: item.title,
                    role: item.isCloseButton ? "closeButton" : "button",
                    screenRect: FusedRect(x: Double(item.rect.origin.x), y: Double(item.rect.origin.y), width: Double(item.rect.width), height: Double(item.rect.height)),
                    isPopup: isPopup,
                    isCloseButton: item.isCloseButton,
                    axIndex: idx
                ))
            }
        }

        // Supplement with compact AX tree nodes (e.g. text fields, tabs, checkboxes) if available
        if let tree = fallbackTree {
            for node in tree.roots where node.isEnabled && !node.isSecure {
                guard let f = node.frame, f.width > 2, f.height > 2 else { continue }
                let roleLow = node.role.lowercased()
                guard ["button", "close button", "link", "radiobutton", "checkbox", "textfield", "textarea", "tab", "popupbutton", "menubutton"].contains(roleLow) else { continue }
                let rect = FusedRect(x: f.x, y: f.y, width: f.width, height: f.height)
                if rawTargets.contains(where: { $0.screenRect.iou(with: rect) >= 0.75 }) { continue }
                rawTargets.append(RawAXTarget(
                    label: node.title ?? node.value ?? "",
                    role: node.role,
                    screenRect: rect,
                    isPopup: false,
                    isCloseButton: roleLow == "close button",
                    axIndex: -1
                ))
            }
        }

        return (rawTargets, elements)
    }

    private static func captureImageAndOCR(window: DialogVision.Window, maxWidth: Int) async -> (CGImage, [RawOCRTarget], UInt64)? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let selected = content.windows.first(where: {
                  $0.windowID == window.id && $0.owningApplication?.processID == window.pid &&
                  DialogVision.Window.frameMatches(window.rect, $0.frame, tolerance: 4)
              }) else { return nil }

        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        let scale = min(2.0, CGFloat(maxWidth) / max(1, window.rect.width))
        config.width = max(1, Int(window.rect.width * scale))
        config.height = max(1, Int(window.rect.height * scale))
        let filter = SCContentFilter(desktopIndependentWindow: selected)
        guard let captured = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else { return nil }

        let finalImage: CGImage
        if captured.width > maxWidth {
            let ratio = Double(maxWidth) / Double(captured.width)
            let targetH = max(1, Int(Double(captured.height) * ratio))
            finalImage = VisionImageProcessing.downscale(captured, to: PixelSize(width: maxWidth, height: targetH)) ?? captured
        } else {
            finalImage = captured
        }

        let hash = DialogVision.visualHash(of: finalImage)
        // Run fast on-device Apple Vision OCR on the captured image
        // Accurate OCR + language correction so stylized thumbnail text is read reliably.
        let lines = DialogVision.recognize(finalImage, frame: window.rect, accurate: true)
        let ocrTargets = lines.map { line in
            RawOCRTarget(
                text: line.text,
                screenRect: FusedRect(
                    x: Double(line.rect.origin.x),
                    y: Double(line.rect.origin.y),
                    width: Double(line.rect.width),
                    height: Double(line.rect.height)
                ),
                confidence: line.confidence
            )
        }
        // Multi-line thumbnail/card clusters: stacked OCR lines inside one card become one combined
        // target (union box) in addition to the individual lines.
        var withClusters = ocrTargets
        let boxes = ocrTargets.map { o -> OCRThumbnailCluster.Box in
            let r = o.screenRect
            return OCRThumbnailCluster.Box(text: o.text,
                x: (r.x - Double(window.rect.minX)) / max(1, Double(window.rect.width)),
                y: (r.y - Double(window.rect.minY)) / max(1, Double(window.rect.height)),
                w: r.width / max(1, Double(window.rect.width)),
                h: r.height / max(1, Double(window.rect.height)))
        }
        for group in OCRThumbnailCluster.clusters(boxes) {
            let u = OCRThumbnailCluster.union(boxes, group)
            let conf = group.map { ocrTargets[$0].confidence }.min() ?? 0.5
            withClusters.append(RawOCRTarget(text: String(u.text.prefix(120)),
                screenRect: FusedRect(x: Double(window.rect.minX) + u.x * Double(window.rect.width),
                                      y: Double(window.rect.minY) + u.y * Double(window.rect.height),
                                      width: u.w * Double(window.rect.width), height: u.h * Double(window.rect.height)),
                confidence: max(conf, 0.5)))
        }
        return (finalImage, withClusters, hash)
    }

    /// Draws compact, high-contrast Set-of-Marks numbered tags (1, 2, 3, ...) onto a copy of the screenshot.
    static func annotateImage(_ image: CGImage, targets: [FusedTarget]) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Draw original screenshot upright
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Flip to top-left origin so target.imageRect coordinates map 1:1
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white
        ]

        for t in targets {
            let r = CGRect(x: t.imageRect.x, y: t.imageRect.y, width: t.imageRect.width, height: t.imageRect.height)
            guard r.width >= 2, r.height >= 2 else { continue }

            // Subtle 1px outline around target box
            let strokeColor: CGColor
            if t.isCloseButton {
                strokeColor = CGColor(red: 1.0, green: 0.23, blue: 0.19, alpha: 0.85)
            } else if t.source == .ocr {
                strokeColor = CGColor(red: 1.0, green: 0.62, blue: 0.04, alpha: 0.70)
            } else {
                strokeColor = CGColor(red: 0.04, green: 0.52, blue: 1.0, alpha: 0.78)
            }
            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(1.2)
            ctx.stroke(r.insetBy(dx: -0.5, dy: -0.5))

            // Compact numbered pill tag placed just at top-left corner so it doesn't obscure small icons/labels
            let tagText = "\(t.id)" as NSString
            let textSize = tagText.size(withAttributes: attrs)
            let pillW = max(14, ceil(textSize.width) + 6)
            let pillH: CGFloat = 14
            let rawX = max(1, min(CGFloat(width) - pillW - 1, r.minX - 2))
            let rawY = max(1, min(CGFloat(height) - pillH - 1, r.minY - pillH + 3))
            let pillRect = CGRect(x: rawX, y: rawY, width: pillW, height: pillH)

            let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            ctx.setFillColor(CGColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 0.88))
            ctx.addPath(pillPath)
            ctx.fillPath()
            ctx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
            ctx.setLineWidth(0.9)
            ctx.addPath(pillPath)
            ctx.strokePath()

            let drawPt = CGPoint(
                x: pillRect.minX + (pillW - textSize.width) / 2.0,
                y: pillRect.minY + (pillH - textSize.height) / 2.0 - 0.5
            )
            tagText.draw(at: drawPt, withAttributes: attrs)
        }

        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
        return ctx.makeImage()
    }
}
