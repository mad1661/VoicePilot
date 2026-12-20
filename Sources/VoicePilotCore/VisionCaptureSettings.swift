import Foundation

public enum VisionMaxWidth: Int, Codable, Sendable, CaseIterable {
    case w1024 = 1024
    case w1280 = 1280
    case w1600 = 1600

    public var label: String { "\(rawValue) px" }
}

public struct VisionCaptureSettings: Codable, Equatable, Sendable {
    public var maxWidth: VisionMaxWidth
    public var jpegQuality: Double
    public var preferWindowCrop: Bool
    public var skipUnchangedFrames: Bool

    public init(
        maxWidth: VisionMaxWidth = .w1280,
        jpegQuality: Double = 0.75,
        preferWindowCrop: Bool = true,
        skipUnchangedFrames: Bool = true
    ) {
        self.maxWidth = maxWidth
        self.jpegQuality = min(1, max(0.1, jpegQuality))
        self.preferWindowCrop = preferWindowCrop
        self.skipUnchangedFrames = skipUnchangedFrames
    }

    public static let `default` = VisionCaptureSettings()

    public var maxPixelWidth: Int { maxWidth.rawValue }
}