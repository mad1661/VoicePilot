import Foundation
import VoicePilotCore

@MainActor
public enum MatrixModeSettingsStore {
    private static let globalKey = "voicepilot.matrix.representationMode"
    private static let perAppPrefix = "voicepilot.matrix.appMode."

    public static func inspectorOverride() -> VisualRepresentationMode {
        let raw = UserDefaults.standard.string(forKey: globalKey) ?? VisualRepresentationMode.auto.rawValue
        return VisualRepresentationMode(rawValue: raw) ?? .auto
    }

    public static func setInspectorOverride(_ mode: VisualRepresentationMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: globalKey)
    }

    public static func perAppOverride(bundleID: String?) -> VisualRepresentationMode? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = perAppPrefix + bundleID
        guard let raw = UserDefaults.standard.string(forKey: key) else { return nil }
        let mode = VisualRepresentationMode(rawValue: raw) ?? .auto
        return mode == .auto ? nil : mode
    }

    public static func setPerAppOverride(bundleID: String, mode: VisualRepresentationMode) {
        let key = perAppPrefix + bundleID
        if mode == .auto {
            UserDefaults.standard.removeObject(forKey: key)
        } else {
            UserDefaults.standard.set(mode.rawValue, forKey: key)
        }
    }
}