import Foundation
import VoicePilotCore

public struct VoicePilotUXSettings: Codable, Equatable {
    public var guideMeEnabled: Bool = false
    public var inputMode: InputMode = .drive
    public var preferredDisplayID: UInt32 = 0 // 0 = Auto (active window display)
    public var spokenRepliesEnabled: Bool = false
    public var micMuted: Bool = false
    public var cursorSpeed: CursorSpeed = .balanced
    public var summonHotkeyEnabled: Bool = true
    public var takeoverIdleResumeSeconds: Double = 4.0
    public var floatingBarVisible: Bool = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case guideMeEnabled, inputMode, preferredDisplayID, spokenRepliesEnabled, micMuted, cursorSpeed, summonHotkeyEnabled, takeoverIdleResumeSeconds, floatingBarVisible
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let guide = try c.decodeIfPresent(Bool.self, forKey: .guideMeEnabled) ?? false
        let mode = try c.decodeIfPresent(InputMode.self, forKey: .inputMode) ?? (guide ? .guide : .drive)
        self.inputMode = mode
        self.guideMeEnabled = (mode == .guide)
        self.preferredDisplayID = try c.decodeIfPresent(UInt32.self, forKey: .preferredDisplayID) ?? 0
        self.spokenRepliesEnabled = try c.decodeIfPresent(Bool.self, forKey: .spokenRepliesEnabled) ?? false
        self.micMuted = try c.decodeIfPresent(Bool.self, forKey: .micMuted) ?? false
        self.cursorSpeed = try c.decodeIfPresent(CursorSpeed.self, forKey: .cursorSpeed) ?? .balanced
        self.summonHotkeyEnabled = try c.decodeIfPresent(Bool.self, forKey: .summonHotkeyEnabled) ?? true
        self.takeoverIdleResumeSeconds = try c.decodeIfPresent(Double.self, forKey: .takeoverIdleResumeSeconds) ?? 4.0
        self.floatingBarVisible = try c.decodeIfPresent(Bool.self, forKey: .floatingBarVisible) ?? true
    }
}

public enum VoicePilotUXSettingsStore {
    private static let key = "voicepilot.ux.settings.v22"

    public static func load() -> VoicePilotUXSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode(VoicePilotUXSettings.self, from: data) else {
            return VoicePilotUXSettings()
        }
        return decoded
    }

    public static func save(_ settings: VoicePilotUXSettings) {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
