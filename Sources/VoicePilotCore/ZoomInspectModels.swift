import Foundation

public struct ZoomInspectParams: Codable, Sendable, Equatable {
    public var x1: Int
    public var y1: Int
    public var x2: Int
    public var y2: Int

    public init(x1: Int, y1: Int, x2: Int, y2: Int) {
        let box = Box999(x1: x1, y1: y1, x2: x2, y2: y2)
        self.x1 = box.x1
        self.y1 = box.y1
        self.x2 = box.x2
        self.y2 = box.y2
    }

    public var box: Box999 { Box999(x1: x1, y1: y1, x2: x2, y2: y2) }
}

public struct ZoomInspectResult: Codable, Sendable, Equatable {
    public var objectLines: [String]
    public var ocrLines: [String]
    public var cropWidth: Int
    public var cropHeight: Int
    public var jpegBase64: String?

    public init(objectLines: [String], ocrLines: [String], cropWidth: Int, cropHeight: Int, jpegBase64: String? = nil) {
        self.objectLines = objectLines
        self.ocrLines = ocrLines
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
        self.jpegBase64 = jpegBase64
    }

    public var summaryText: String {
        var lines = ["ZOOM_INSPECT \(cropWidth)x\(cropHeight)"]
        lines.append(contentsOf: objectLines.prefix(40))
        lines.append(contentsOf: ocrLines.prefix(40))
        return lines.joined(separator: "\n")
    }
}