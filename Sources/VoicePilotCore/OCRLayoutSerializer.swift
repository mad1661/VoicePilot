import Foundation

public struct OCRLayoutLine: Codable, Equatable, Sendable {
    /// Normalized top-left origin (0…1) in capture image space.
    public var normX: Double
    public var normY: Double
    public var normW: Double
    public var normH: Double
    public var text: String

    public init(normX: Double, normY: Double, normW: Double, normH: Double, text: String) {
        self.normX = normX
        self.normY = normY
        self.normW = normW
        self.normH = normH
        self.text = text
    }
}

public struct OCRLayoutSerializer: Sendable {
    public init() {}

    public func render(header: String, lines: [OCRLayoutLine], maxLines: Int = 120) -> String {
        var out = [header, "OCR_LAYOUT"]
        for (i, line) in lines.prefix(maxLines).enumerated() {
            let safe = ScreenDSLSerializer.escapeQuoted(line.text)
            let bbox = String(format: "[%.3f,%.3f,%.3f,%.3f]", line.normX, line.normY, line.normW, line.normH)
            out.append("[\(i + 1)] \"\(safe)\" \(bbox)")
        }
        return out.joined(separator: "\n")
    }
}