import Foundation
import VoicePilotCore

public enum ModelSettingsStore {
    private static let routingKey = "modelRoutingSettings"
    private static let customBaseKey = "modelCustomBaseURL"

    public static func loadRouting() -> ModelRoutingSettings {
        guard let data = UserDefaults.standard.data(forKey: routingKey),
              let routing = try? JSONDecoder().decode(ModelRoutingSettings.self, from: data) else {
            return ModelRoutingSettings()
        }
        return routing
    }

    public static func saveRouting(_ routing: ModelRoutingSettings) {
        if let data = try? JSONEncoder().encode(routing) {
            UserDefaults.standard.set(data, forKey: routingKey)
        }
    }

    public static func baseURL(for preset: ModelProviderPreset) -> String {
        let key = "modelBase.\(preset.rawValue)"
        return UserDefaults.standard.string(forKey: key) ?? preset.defaultBaseURL
    }

    public static func saveBaseURL(_ url: String, preset: ModelProviderPreset) {
        UserDefaults.standard.set(url, forKey: "modelBase.\(preset.rawValue)")
    }

    public static func apiKey(for preset: ModelProviderPreset) -> String? {
        guard let account = preset.keychainAccount else { return nil }
        return KeychainSecrets.load(key: account)
    }

    /// Keychain first; for Anthropic also accepts `ANTHROPIC_API_KEY` in the process environment.
    public static func resolvedAPIKey(for preset: ModelProviderPreset) -> String? {
        if let stored = apiKey(for: preset), !stored.isEmpty { return stored }
        if preset == .anthropic {
            let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"] ?? ""
            if !env.isEmpty { return env }
        }
        return nil
    }

    public static func saveAPIKey(_ key: String?, preset: ModelProviderPreset) throws {
        guard let account = preset.keychainAccount else { return }
        if let key, !key.isEmpty {
            try KeychainSecrets.save(key: account, value: key)
        }
    }

    public static func endpoint(for preset: ModelProviderPreset, modelID: String) -> ModelEndpointConfig {
        ModelEndpointConfig(preset: preset, baseURL: baseURL(for: preset), customModelID: modelID)
    }
}