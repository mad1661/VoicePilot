import AppKit
import CoreGraphics
import VoicePilotCore

enum VisionImageProcessing {
    static func luminanceSamples(from cgImage: CGImage) -> ([UInt8], Int, Int) {
        let width = cgImage.width
        let height = cgImage.height
        var samples = [UInt8](repeating: 0, count: width * height)
        guard let ctx = CGContext(
            data: &samples,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return ([], 0, 0)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (samples, width, height)
    }

    static func crop(_ image: CGImage, rect: PixelRect) -> CGImage? {
        let bounds = CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)
        return image.cropping(to: bounds)
    }

    static func downscale(_ image: CGImage, to size: PixelSize) -> CGImage? {
        guard size.width > 0, size.height > 0 else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size.width,
            height: size.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
        return ctx.makeImage()
    }

    static func jpegData(from image: CGImage, quality: Double) -> Data? {
        let rep = NSBitmapImageRep(cgImage: image)
        return rep.representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    static func displayContext(for displayID: CGDirectDisplayID) -> DisplayCaptureContext {
        let bounds = CGDisplayBounds(displayID)
        let scale = NSScreen.screens.first(where: { $0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? UInt32 == displayID })?.backingScaleFactor ?? 2.0
        let logical = LogicalRect(minX: bounds.origin.x, minY: bounds.origin.y, width: bounds.width, height: bounds.height)
        return DisplayCaptureContext(logicalFrame: logical, backingScale: scale)
    }

    /// ScreenCaptureKit window frames use a top-left global origin; map to Cocoa logical coordinates.
    static func displayContext(forSCWindowFrame frame: CGRect, backingScale: Double) -> DisplayCaptureContext {
        let canvasHeight = NSScreen.screens.map(\.frame.maxY).max() ?? NSScreen.main?.frame.maxY ?? frame.maxY
        let logical = LogicalRect(
            minX: frame.origin.x,
            minY: canvasHeight - frame.origin.y - frame.height,
            width: frame.width,
            height: frame.height
        )
        return DisplayCaptureContext(logicalFrame: logical, backingScale: backingScale)
    }
}