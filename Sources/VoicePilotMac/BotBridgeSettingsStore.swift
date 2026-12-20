import Foundation
import VoicePilotCore

public enum BotBridgeSettingsStore {
    private static let enabledKey = "botBridgeEnabled"
    private static let portKey = "botBridgePort"

    public static func load() -> BotBridgeSettings {
        let enabled = UserDefaults.standard.bool(forKey: enabledKey)
        let port = UInt16(UserDefaults.standard.integer(forKey: portKey).nonZeroOr(Int(BotBridgeSettings.default.port)))
        return BotBridgeSettings(isEnabled: enabled, port: port, bindAddress: "127.0.0.1")
    }

    public static func save(_ settings: BotBridgeSettings) {
        precondition(LoopbackPolicy.isAllowedBindAddress(settings.bindAddress))
        UserDefaults.standard.set(settings.isEnabled, forKey: enabledKey)
        UserDefaults.standard.set(Int(settings.port), forKey: portKey)
    }
}

private extension Int {
    func nonZeroOr(_ fallback: Int) -> Int { self == 0 ? fallback : self }
}