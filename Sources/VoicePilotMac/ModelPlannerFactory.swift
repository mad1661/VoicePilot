import Foundation
import VoicePilotCore

public enum ModelPlannerFactory {
    public static func makePlanner(tracker: ModelUsageTracker, routing: ModelRoutingSettings, complex: Bool) -> TrackedHTTPPlannerBackend? {
        let useSmart = routing.useDualRouting && complex
        let preset = useSmart ? routing.smartPreset : (routing.useDualRouting ? routing.fastPreset : routing.singlePreset)
        let model = useSmart ? routing.smartModelID : (routing.useDualRouting ? routing.fastModelID : routing.singleModelID)
        let base = ModelSettingsStore.baseURL(for: preset)
        let config = ModelEndpointConfig(preset: preset, baseURL: base, customModelID: model)
        guard !model.isEmpty || preset.isLocal else { return nil }
        let key = ModelSettingsStore.resolvedAPIKey(for: preset)
        return TrackedHTTPPlannerBackend(config: config, apiKey: key, modelID: model, tracker: tracker)
    }

    public static func isComplexUtterance(_ text: String) -> Bool {
        let words = text.split(separator: " ").count
        if words >= 12 { return true }
        let cues = [" and ", " then ", "and then", "after that", "workflow", "multi", "plan", "steps"]
        let lower = text.lowercased()
        return cues.contains { lower.contains($0) }
    }
}
