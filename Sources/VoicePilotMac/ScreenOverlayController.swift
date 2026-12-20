import AppKit
import VoicePilotCore

/// Full-screen click-through overlay for Skydive-style teaching annotations.
@MainActor
public final class ScreenOverlayController {
    private var window: NSWindow?
    private let overlayView = OverlayAnnotationsView()

    private var cursorPanel: NSPanel?
    private var hideCursor: Task<Void, Never>?

    public init() {}

    /// Quartz uses a top-left origin on display zero. NSPanel uses global AppKit points.
    public func showTarget(_ target: CGPoint, speed: CursorSpeed, hold: Double = 0.48, label: String? = nil) {
        guard let primary = NSScreen.screens.first else { return }
        let tip = CGPoint(x: target.x, y: primary.frame.maxY - target.y)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(tip) }) else { return }
        let frame = screen.frame
        let panel = cursorPanel ?? NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                          backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.hasShadow = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.setFrame(frame, display: false)
        cursorPanel = panel
        guard let view = panel.contentView else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        let end = CGPoint(x: tip.x - frame.minX, y: tip.y - frame.minY)
        let mouse = NSEvent.mouseLocation
        var start = layer.sublayers?.last?.presentation()?.position ??
            CGPoint(x: mouse.x - frame.minX, y: mouse.y - frame.minY)
        if hypot(end.x - start.x, end.y - start.y) < 12 { start = CGPoint(x: end.x + 36, y: end.y - 36) }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration = reduced ? 0.0 : Double(speed.preMoveDelayMs + speed.clickDelayMs) / 1000
        let red = NSColor(calibratedRed: 0.94, green: 0.09, blue: 0.12, alpha: 1).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.sublayers = nil
        let ring = CAShapeLayer()
        ring.path = CGPath(ellipseIn: CGRect(x: -16, y: -16, width: 32, height: 32), transform: nil)
        ring.position = end
        ring.strokeColor = red
        ring.fillColor = nil
        ring.lineWidth = 3
        layer.addSublayer(ring)
        let arrow = CAShapeLayer()
        let path = CGMutablePath()
        path.move(to: .zero)
        for point in [CGPoint(x: 5, y: -26), CGPoint(x: 12, y: -16), CGPoint(x: 24, y: -14)] {
            path.addLine(to: point)
        }
        path.closeSubpath()
        arrow.path = path
        arrow.position = end
        arrow.fillColor = red
        arrow.strokeColor = NSColor.white.cgColor
        arrow.lineWidth = 2
        arrow.lineJoin = .round
        arrow.shadowOpacity = 0.55
        arrow.shadowRadius = 3
        arrow.shadowOffset = CGSize(width: 0, height: -1)
        layer.addSublayer(arrow)
        if let label = label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            let trimmed = String(label.prefix(36))
            let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            let attrs: [NSAttributedString.Key: Any] = [.font: font]
            let size = (trimmed as NSString).size(withAttributes: attrs)
            let pillW = ceil(size.width) + 16
            let pillH = ceil(size.height) + 8
            let pillX = min(max(8, end.x + 22), frame.width - pillW - 8)
            let pillY = min(max(8, end.y - pillH / 2), frame.height - pillH - 8)
            let pillRect = CGRect(x: pillX, y: pillY, width: pillW, height: pillH)
            let bg = CAShapeLayer()
            bg.path = CGPath(roundedRect: pillRect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
            bg.fillColor = NSColor(white: 0.1, alpha: 0.92).cgColor
            bg.strokeColor = red
            bg.lineWidth = 1.2
            layer.addSublayer(bg)
            let textLayer = CATextLayer()
            textLayer.string = trimmed
            textLayer.font = font
            textLayer.fontSize = 12
            textLayer.foregroundColor = NSColor.white.cgColor
            textLayer.alignmentMode = .center
            textLayer.contentsScale = screen.backingScaleFactor
            textLayer.frame = CGRect(x: pillX, y: pillY + 3, width: pillW, height: pillH - 4)
            layer.addSublayer(textLayer)
        }
        if !reduced {
            let glide = CABasicAnimation(keyPath: "position")
            glide.fromValue = start
            glide.toValue = end
            glide.duration = duration
            glide.timingFunction = CAMediaTimingFunction(name: .easeOut)
            arrow.add(glide, forKey: "glide")
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 0.05
            pulse.toValue = 1
            pulse.beginTime = CACurrentMediaTime() + duration
            pulse.fillMode = .backwards
            pulse.duration = 0.22
            ring.add(pulse, forKey: "pulse")
        }
        CATransaction.commit()
        panel.orderFrontRegardless()
        hideCursor?.cancel()
        hideCursor = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(duration + hold)) } catch { return }
            self?.cursorPanel?.orderOut(nil)
            self?.cursorPanel?.contentView?.layer?.sublayers = nil
        }
    }

    public func present() {
        guard let screen = NSScreen.main else { return }
        if window == nil {
            let frame = screen.frame
            let panel = NSWindow(
                contentRect: frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.contentView = overlayView
            panel.isReleasedWhenClosed = false
            window = panel
        }
        window?.setFrame(screen.frame, display: true)
        window?.orderFrontRegardless()
    }

    public func update(annotations: [AnnotationSpec], windowBounds: LogicalRect) {
        present()
        overlayView.annotations = annotations
        overlayView.anchorBounds = windowBounds
        overlayView.needsDisplay = true
    }

    public func clear() {
        hideCursor?.cancel()
        cursorPanel?.orderOut(nil)
        overlayView.annotations = []
        overlayView.needsDisplay = true
    }

    public func dismiss() {
        clear()
        window?.orderOut(nil)
    }
}

private final class OverlayAnnotationsView: NSView {
    var annotations: [AnnotationSpec] = []
    var anchorBounds = LogicalRect(minX: 0, minY: 0, width: 1, height: 1)

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        for spec in annotations {
            guard let rect = screenRect(for: spec) else { continue }
            let color = nsColor(spec.color)
            switch spec.kind {
            case .pointer:
                drawPointer(in: ctx, tip: CGPoint(x: rect.midX, y: rect.midY), color: color)
            case .circle:
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(3)
                let pad: CGFloat = 8
                ctx.strokeEllipse(in: rect.insetBy(dx: -pad, dy: -pad))
            case .box:
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(3)
                ctx.stroke(rect)
            case .callout:
                ctx.setStrokeColor(color.cgColor)
                ctx.setLineWidth(2)
                ctx.stroke(rect)
                if let label = spec.label, !label.isEmpty {
                    drawCalloutLabel(label, near: rect, color: color)
                }
            }
        }
    }

    private func screenRect(for spec: AnnotationSpec) -> CGRect? {
        guard let box = spec.box999 else { return nil }
        let w = max(1, anchorBounds.width)
        let h = max(1, anchorBounds.height)
        let logical = NormalizedCoords999.logicalRect(box: box, windowWidth: w, windowHeight: h)
        // Flip Y into screen coordinates (origin bottom-left for NSView).
        let x = CGFloat(logical.minX + anchorBounds.minX)
        let y = CGFloat(anchorBounds.minY + (h - logical.minY - logical.height))
        return CGRect(x: x, y: y, width: CGFloat(logical.width), height: CGFloat(logical.height))
    }

    private func nsColor(_ c: AnnotationColor) -> NSColor {
        switch c {
        case .nhraRed: return NSColor(calibratedRed: 0.8, green: 0, blue: 0, alpha: 1)
        case .black: return .black
        case .white: return .white
        }
    }

    private func drawPointer(in ctx: CGContext, tip: CGPoint, color: NSColor) {
        let shaft = CGMutablePath()
        let base = CGPoint(x: tip.x + 40, y: tip.y + 40)
        shaft.move(to: base)
        shaft.addLine(to: tip)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(4)
        ctx.addPath(shaft)
        ctx.strokePath()
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: tip.x - 5, y: tip.y - 5, width: 10, height: 10))
    }

    private func drawCalloutLabel(_ text: String, near rect: CGRect, color: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pad: CGFloat = 8
        let bg = CGRect(x: rect.maxX + 6, y: rect.midY - size.height / 2 - pad, width: size.width + pad * 2, height: size.height + pad * 2)
        color.setFill()
        NSBezierPath(roundedRect: bg, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: CGPoint(x: bg.minX + pad, y: bg.minY + pad), withAttributes: attrs)
    }
}
