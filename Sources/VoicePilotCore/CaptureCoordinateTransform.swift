import Foundation

public struct LogicalRect: Codable, Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var width: Double
    public var height: Double

    public init(minX: Double, minY: Double, width: Double, height: Double) {
        self.minX = minX
        self.minY = minY
        self.width = width
        self.height = height
    }

    public var maxX: Double { minX + width }
    public var maxY: Double { minY + height }
}

public struct LogicalPoint: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct PixelSize: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

public struct PixelRect: Codable, Equatable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// Display context for converting between capture-buffer pixels (top-left) and Cocoa logical points (bottom-left global).
public struct DisplayCaptureContext: Codable, Equatable, Sendable {
    /// Global logical display bounds (Quartz/Cocoa: origin at bottom-left of primary display space).
    public var logicalFrame: LogicalRect
    public var backingScale: Double

    public init(logicalFrame: LogicalRect, backingScale: Double) {
        self.logicalFrame = logicalFrame
        self.backingScale = max(1, backingScale)
    }

    public func pixelTopLeftToLogicalGlobal(px: Double, py: Double) -> LogicalPoint {
        let logicalX = logicalFrame.minX + px / backingScale
        let logicalY = logicalFrame.maxY - py / backingScale
        return LogicalPoint(x: logicalX, y: logicalY)
    }

    public func logicalGlobalToPixelTopLeft(_ point: LogicalPoint) -> LogicalPoint {
        let px = (point.x - logicalFrame.minX) * backingScale
        let py = (logicalFrame.maxY - point.y) * backingScale
        return LogicalPoint(x: px, y: py)
    }
}

/// Geometry for a vision frame after optional native crop, optional zoom-crop, and width downscale.
public struct CapturePipelineGeometry: Codable, Equatable, Sendable {
    public var display: DisplayCaptureContext
    /// Region of the native capture bitmap (top-left pixel origin) represented by the output image.
    public var nativeCrop: PixelRect
    public var outputSize: PixelSize

    public init(display: DisplayCaptureContext, nativeCrop: PixelRect, outputSize: PixelSize) {
        self.display = display
        self.nativeCrop = nativeCrop
        self.outputSize = outputSize
    }

    public static func downscaleSize(cropWidth: Int, cropHeight: Int, maxWidth: Int) -> (size: PixelSize, scale: Double) {
        guard cropWidth > 0, cropHeight > 0 else {
            return (PixelSize(width: 0, height: 0), 1)
        }
        guard cropWidth > maxWidth else {
            return (PixelSize(width: cropWidth, height: cropHeight), 1)
        }
        let scale = Double(maxWidth) / Double(cropWidth)
        let height = max(1, Int((Double(cropHeight) * scale).rounded()))
        return (PixelSize(width: maxWidth, height: height), scale)
    }

    public static func make(
        display: DisplayCaptureContext,
        nativeCrop: PixelRect,
        maxOutputWidth: Int
    ) -> CapturePipelineGeometry {
        let (out, _) = downscaleSize(cropWidth: nativeCrop.width, cropHeight: nativeCrop.height, maxWidth: maxOutputWidth)
        return CapturePipelineGeometry(display: display, nativeCrop: nativeCrop, outputSize: out)
    }

    /// Map a point in the encoded JPEG/bitmap (top-left pixel origin) to global logical Cocoa coordinates for clicking.
    public func imagePointToLogicalGlobal(_ imagePoint: LogicalPoint) -> LogicalPoint {
        let fw = max(1, outputSize.width)
        let fh = max(1, outputSize.height)
        let nx = Double(nativeCrop.x) + (imagePoint.x / Double(fw)) * Double(nativeCrop.width)
        let ny = Double(nativeCrop.y) + (imagePoint.y / Double(fh)) * Double(nativeCrop.height)
        return display.pixelTopLeftToLogicalGlobal(px: nx, py: ny)
    }

    /// Inverse mapping: global logical click target → coordinates in the vision image.
    public func logicalGlobalToImagePoint(_ logical: LogicalPoint) -> LogicalPoint {
        let local = display.logicalGlobalToPixelTopLeft(logical)
        let cw = max(1, nativeCrop.width)
        let ch = max(1, nativeCrop.height)
        let ix = (local.x - Double(nativeCrop.x)) / Double(cw) * Double(outputSize.width)
        let iy = (local.y - Double(nativeCrop.y)) / Double(ch) * Double(outputSize.height)
        return LogicalPoint(x: ix, y: iy)
    }
}

/// Builds geometry for a full-resolution zoom-crop around a logical AX bounding box.
public enum VisionZoomCrop {
    public static func nativeCropRect(
        logicalBounds: LogicalRect,
        display: DisplayCaptureContext,
        paddingPixels: Int = 8
    ) -> PixelRect {
        let topLeft = display.logicalGlobalToPixelTopLeft(LogicalPoint(x: logicalBounds.minX, y: logicalBounds.maxY))
        let bottomRight = display.logicalGlobalToPixelTopLeft(LogicalPoint(x: logicalBounds.maxX, y: logicalBounds.minY))
        let x = Int(floor(min(topLeft.x, bottomRight.x))) - paddingPixels
        let y = Int(floor(min(topLeft.y, bottomRight.y))) - paddingPixels
        let w = Int(ceil(abs(bottomRight.x - topLeft.x))) + paddingPixels * 2
        let h = Int(ceil(abs(bottomRight.y - topLeft.y))) + paddingPixels * 2
        return PixelRect(x: max(0, x), y: max(0, y), width: max(1, w), height: max(1, h))
    }
}