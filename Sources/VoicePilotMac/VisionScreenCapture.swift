import AppKit
import CoreGraphics
import ScreenCaptureKit
import VoicePilotCore

/// ScreenCaptureKit vision fallback: window-first crop, configurable downscale + JPEG, frame diff skip, zoom-crop helper.
@available(macOS 14.0, *)
public final class VisionScreenCapture {
    public struct SavedShot {
        public var path: String
        public var frame: VisionCaptureFrame
    }

    private var settings: VisionCaptureSettings
    private var frameDetector = FrameChangeDetector()
    public private(set) var lastFrame: VisionCaptureFrame?

    public init(settings: VisionCaptureSettings = VisionCaptureSettingsStore.load()) {
        self.settings = settings
    }

    public func updateSettings(_ settings: VisionCaptureSettings) {
        self.settings = settings
        VisionCaptureSettingsStore.save(settings)
    }

  public func resetFrameCache() {
        frameDetector.reset()
        lastFrame = nil
    }

    /// Standard vision capture for planner upload — prefers frontmost window crop, else full display.
    public func captureForVision() async -> VisionCaptureFrame? {
        await capture(preferWindow: settings.preferWindowCrop, zoomLogicalRect: nil)
    }

    /// Native-resolution crop around a logical AX bounding box, then width-downscale + JPEG.
    public func captureZoomRegion(logicalBounds: LogicalRect, displayID: CGDirectDisplayID? = nil) async -> VisionCaptureFrame? {
        await capture(preferWindow: false, zoomLogicalRect: logicalBounds, displayID: displayID)
    }

    public func captureFrontWindowJPEG() async -> SavedShot? {
        guard let frame = await captureForVision(), let data = frame.jpegData, !frame.skippedDuplicate else {
            if let last = lastFrame, last.skippedDuplicate {
                return nil
            }
            return nil
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voicepilot-vision-\(UUID().uuidString).jpg")
        try? data.write(to: url)
        return SavedShot(path: url.path, frame: frame)
    }

    private func capture(
        preferWindow: Bool,
        zoomLogicalRect: LogicalRect?,
        displayID: CGDirectDisplayID? = nil
    ) async -> VisionCaptureFrame? {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
            let display = displayID ?? screen.displayID
            let displayCtx = VisionImageProcessing.displayContext(for: display)

            let filter: SCContentFilter
            var nativeCrop: PixelRect

            if preferWindow, zoomLogicalRect == nil,
               let window = frontmostWindow(in: content) {
                filter = SCContentFilter(desktopIndependentWindow: window)
                let info = try await captureCGImage(filter: filter)
                let winDisplay = displayContext(for: window)
                nativeCrop = PixelRect(x: 0, y: 0, width: info.width, height: info.height)
                return try processCaptured(image: info.image, display: winDisplay, nativeCrop: nativeCrop)
            }

            if let zoomLogicalRect {
                guard let displayContent = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else {
                    return nil
                }
                filter = SCContentFilter(display: displayContent, excludingWindows: [])
                let info = try await captureCGImage(filter: filter)
                nativeCrop = VisionZoomCrop.nativeCropRect(logicalBounds: zoomLogicalRect, display: displayCtx)
                nativeCrop.width = min(nativeCrop.width, info.width - nativeCrop.x)
                nativeCrop.height = min(nativeCrop.height, info.height - nativeCrop.y)
                guard let cropped = VisionImageProcessing.crop(info.image, rect: nativeCrop) else { return nil }
                _ = CapturePipelineGeometry.make(
                    display: displayCtx,
                    nativeCrop: PixelRect(x: 0, y: 0, width: cropped.width, height: cropped.height),
                    maxOutputWidth: settings.maxPixelWidth
                )
                var displayForZoom = displayCtx
                if let screen = NSScreen.screens.first(where: { $0.displayID == display }) {
                    displayForZoom = VisionImageProcessing.displayContext(for: screen.displayID)
                }
                return try finalize(image: info.image, nativeCropForMapping: nativeCrop, display: displayForZoom)
            }

            guard let displayContent = content.displays.first(where: { $0.displayID == display }) ?? content.displays.first else {
                return nil
            }
            filter = SCContentFilter(display: displayContent, excludingWindows: [])
            let info = try await captureCGImage(filter: filter)
            nativeCrop = PixelRect(x: 0, y: 0, width: info.width, height: info.height)
            return try processCaptured(image: info.image, display: displayCtx, nativeCrop: nativeCrop)
        } catch {
            return nil
        }
    }

    private func processCaptured(image: CGImage, display: DisplayCaptureContext, nativeCrop: PixelRect) throws -> VisionCaptureFrame? {
        return try finalize(image: image, nativeCropForMapping: nativeCrop, display: display)
    }

    private func finalize(
        image: CGImage,
        nativeCropForMapping: PixelRect,
        display: DisplayCaptureContext
    ) throws -> VisionCaptureFrame? {
        var working = image
        if nativeCropForMapping.width != image.width || nativeCropForMapping.height != image.height ||
            nativeCropForMapping.x != 0 || nativeCropForMapping.y != 0 {
            if let cropped = VisionImageProcessing.crop(image, rect: nativeCropForMapping) {
                working = cropped
            }
        }

        /// Pixel region on the display backing buffer that `working` represents (offsets matter for zoom-crop).
        let mappingCrop: PixelRect
        if nativeCropForMapping.x == 0 && nativeCropForMapping.y == 0 &&
            nativeCropForMapping.width == working.width && nativeCropForMapping.height == working.height {
            mappingCrop = nativeCropForMapping
        } else if working.width == nativeCropForMapping.width && working.height == nativeCropForMapping.height {
            mappingCrop = nativeCropForMapping
        } else {
            mappingCrop = PixelRect(x: 0, y: 0, width: working.width, height: working.height)
        }

        let geom = CapturePipelineGeometry.make(
            display: display,
            nativeCrop: mappingCrop,
            maxOutputWidth: settings.maxPixelWidth
        )

        if settings.skipUnchangedFrames {
            let (samples, w, h) = VisionImageProcessing.luminanceSamples(from: working)
            let (fp, changed) = frameDetector.observe(samples: samples, width: w, height: h)
            if !changed {
                let skipped = VisionCaptureFrame(jpegData: nil, skippedDuplicate: true, geometry: geom, fingerprint: fp)
                lastFrame = skipped
                return skipped
            }
        }

        guard let scaled = VisionImageProcessing.downscale(working, to: geom.outputSize),
              let jpeg = VisionImageProcessing.jpegData(from: scaled, quality: settings.jpegQuality) else {
            return nil
        }

        let frame = VisionCaptureFrame(jpegData: jpeg, skippedDuplicate: false, geometry: geom, fingerprint: frameDetector.lastFingerprint)
        lastFrame = frame
        return frame
    }

    private struct CapturedImage {
        var image: CGImage
        var width: Int
        var height: Int
    }

    private func captureCGImage(filter: SCContentFilter) async throws -> CapturedImage {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.captureResolution = .best
        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return CapturedImage(image: cgImage, width: cgImage.width, height: cgImage.height)
    }

    private func frontmostWindow(in content: SCShareableContent) -> SCWindow? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let pid = app.processIdentifier
        let windows = content.windows.filter { $0.owningApplication?.processID == pid && $0.isOnScreen && $0.frame.width > 80 }
        return windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
    }

    private func displayContext(for window: SCWindow) -> DisplayCaptureContext {
        let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main ?? NSScreen.screens.first!
        return VisionImageProcessing.displayContext(forSCWindowFrame: window.frame, backingScale: screen.backingScaleFactor)
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID) ?? CGMainDisplayID()
    }
}

/// Legacy wrapper used by action executor until full planner wiring uses `VisionScreenCapture` directly.
public final class ScreenshotCapture {
    public init() {}

    public struct Shot: Sendable {
        public var path: String
        public var geometry: CapturePipelineGeometry?
    }

    public func captureFrontWindow() -> Shot? {
        if #available(macOS 14.0, *) {
            if Thread.isMainThread {
                return MainActor.assumeIsolated { Self.legacyPNG() }
            }
            let sem = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var result: Shot?
            Task { @MainActor in
                if let saved = await VisionScreenCapture().captureFrontWindowJPEG() {
                    result = Shot(path: saved.path, geometry: saved.frame.geometry)
                }
                sem.signal()
            }
            sem.wait()
            return result
        }
        return legacyPNGSync()
    }

    private func legacyPNGSync() -> Shot? {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { Self.legacyPNG() }
        }
        return DispatchQueue.main.sync { Self.legacyPNG() }
    }

    @MainActor
    private static func legacyPNG() -> Shot? {
        let rep = NSApp?.keyWindow?.contentView?.bitmapImageRepForCachingDisplay(in: NSRect(x: 0, y: 0, width: 800, height: 600))
        guard let rep else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("voicepilot-shot-\(UUID().uuidString).png")
        guard let png = NSBitmapImageRep(data: rep.tiffRepresentation!)?.representation(using: .png, properties: [:]) else {
            return nil
        }
        try? png.write(to: url)
        return Shot(path: url.path, geometry: nil)
    }
}