import Foundation
import VoicePilotCore

public enum VisionCaptureSettingsStore {
    private static let maxWidthKey = "visionMaxWidth"
    private static let jpegQualityKey = "visionJpegQuality"
    private static let preferWindowKey = "visionPreferWindowCrop"
    private static let skipUnchangedKey = "visionSkipUnchangedFrames"

    public static func load() -> VisionCaptureSettings {
        let raw = UserDefaults.standard.integer(forKey: maxWidthKey)
        let maxWidth = VisionMaxWidth(rawValue: raw) ?? .w1280
        let quality = UserDefaults.standard.object(forKey: jpegQualityKey) as? Double ?? 0.75
        let preferWindow = UserDefaults.standard.object(forKey: preferWindowKey) as? Bool ?? true
        let skip = UserDefaults.standard.object(forKey: skipUnchangedKey) as? Bool ?? true
        return VisionCaptureSettings(
            maxWidth: maxWidth,
            jpegQuality: quality,
            preferWindowCrop: preferWindow,
            skipUnchangedFrames: skip
        )
    }

    public static func save(_ settings: VisionCaptureSettings) {
        UserDefaults.standard.set(settings.maxWidth.rawValue, forKey: maxWidthKey)
        UserDefaults.standard.set(settings.jpegQuality, forKey: jpegQualityKey)
        UserDefaults.standard.set(settings.preferWindowCrop, forKey: preferWindowKey)
        UserDefaults.standard.set(settings.skipUnchangedFrames, forKey: skipUnchangedKey)
    }
}