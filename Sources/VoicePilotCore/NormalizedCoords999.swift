import Foundation

/// Integer spatial coordinates on a fixed 0…999 grid (tokenizer-friendly).
public struct Box999: Codable, Equatable, Sendable {
    public var x1: Int
    public var y1: Int
    public var x2: Int
    public var y2: Int

    public init(x1: Int, y1: Int, x2: Int, y2: Int) {
        self.x1 = Self.clamp(x1)
        self.y1 = Self.clamp(y1)
        self.x2 = Self.clamp(x2)
        self.y2 = Self.clamp(y2)
    }

    public var width: Int { max(0, x2 - x1) }
    public var height: Int { max(0, y2 - y1) }
    public var centerX: Int { (x1 + x2) / 2 }
    public var centerY: Int { (y1 + y2) / 2 }

    private static func clamp(_ v: Int) -> Int {
        min(999, max(0, v))
    }
}

public enum NormalizedCoords999: Sendable {
    public static let scale = 999

    public static func box999(from geometry: WorldGeometry) -> Box999 {
        let x1 = Int((geometry.x * Double(scale)).rounded())
        let y1 = Int((geometry.y * Double(scale)).rounded())
        let x2 = Int((geometry.maxX * Double(scale)).rounded())
        let y2 = Int((geometry.maxY * Double(scale)).rounded())
        return Box999(x1: x1, y1: y1, x2: max(x1 + 1, x2), y2: max(y1 + 1, y2))
    }

    public static func geometry(from box: Box999) -> WorldGeometry {
        let s = Double(scale)
        return WorldGeometry(
            x: Double(box.x1) / s,
            y: Double(box.y1) / s,
            w: Double(box.width) / s,
            h: Double(box.height) / s
        )
    }

    public static func logicalRect(box: Box999, windowWidth: Double, windowHeight: Double) -> LogicalRect {
        let s = Double(scale)
        return LogicalRect(
            minX: Double(box.x1) / s * windowWidth,
            minY: Double(box.y1) / s * windowHeight,
            width: Double(box.width) / s * windowWidth,
            height: Double(box.height) / s * windowHeight
        )
    }

    public static func logicalCenter(box: Box999, windowWidth: Double, windowHeight: Double) -> LogicalPoint {
        let s = Double(scale)
        return LogicalPoint(
            x: Double(box.centerX) / s * windowWidth,
            y: Double(box.centerY) / s * windowHeight
        )
    }

    public static func box999FromWindowRect(minX: Double, minY: Double, width: Double, height: Double, windowWidth: Double, windowHeight: Double) -> Box999 {
        let w = max(1, windowWidth)
        let h = max(1, windowHeight)
        return Box999(
            x1: Int((minX / w * Double(scale)).rounded()),
            y1: Int((minY / h * Double(scale)).rounded()),
            x2: Int(((minX + width) / w * Double(scale)).rounded()),
            y2: Int(((minY + height) / h * Double(scale)).rounded())
        )
    }

    /// Crop pixel rect for `zoom_inspect`, clamped to window and max output side.
    public static func pixelCrop(
        box: Box999,
        windowWidth: Int,
        windowHeight: Int,
        maxSide: Int = 320
    ) -> PixelRect {
        let w = max(1, windowWidth)
        let h = max(1, windowHeight)
        var x = box.x1 * w / scale
        var y = box.y1 * h / scale
        var cw = max(1, box.width * w / scale)
        var ch = max(1, box.height * h / scale)
        x = min(max(0, x), w - 1)
        y = min(max(0, y), h - 1)
        cw = min(cw, w - x)
        ch = min(ch, h - y)
        let side = max(cw, ch)
        if side > maxSide {
            let factor = Double(maxSide) / Double(side)
            cw = max(1, Int(Double(cw) * factor))
            ch = max(1, Int(Double(ch) * factor))
        }
        return PixelRect(x: x, y: y, width: cw, height: ch)
    }
}