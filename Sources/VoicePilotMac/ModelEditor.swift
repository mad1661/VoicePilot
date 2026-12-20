import Foundation
import Observation
import VoicePilotCore

enum ModelRole: String, Identifiable {
    case single = "Default", fast = "Fast", smart = "Smart"
    var id: Self { self }
    var provider: WritableKeyPath<ModelRoutingSettings, ModelProviderPreset> {
        switch self {
        case .single: \.singlePreset
        case .fast: \.fastPreset
        case .smart: \.smartPreset
        }
    }
    var model: WritableKeyPath<ModelRoutingSettings, String> {
        switch self {
        case .single: \.singleModelID
        case .fast: \.fastModelID
        case .smart: \.smartModelID
        }
    }
}

@MainActor @Observable
final class ModelEditor {
    struct Connection {
        var address: String
        var key = ""
        var models: [String] = []
        var request: UUID?
        var message = ""
        var failed = false
    }

    private(set) var routing: ModelRoutingSettings
    private(set) var connections: [ModelProviderPreset: Connection]
    private var remembered: [ModelRole: [ModelProviderPreset: String]] = [:]
    var notice = ""
    var roles: [ModelRole] { routing.useDualRouting ? [.fast, .smart] : [.single] }
    var providers: [ModelProviderPreset] {
        var result: [ModelProviderPreset] = []
        for role in roles where !result.contains(provider(role)) { result.append(provider(role)) }
        return result
    }
    var displayedProviders: [ModelProviderPreset] { [.ollama] + providers.filter { $0 != .ollama } }

    init(routing: ModelRoutingSettings = ModelSettingsStore.loadRouting()) {
        self.routing = routing
        connections = Dictionary(uniqueKeysWithValues: ModelProviderPreset.allCases.map {
            ($0, Connection(address: ModelSettingsStore.baseURL(for: $0)))
        })
    }

    func provider(_ role: ModelRole) -> ModelProviderPreset { routing[keyPath: role.provider] }
    func model(_ role: ModelRole) -> String { routing[keyPath: role.model] }
    func connection(_ preset: ModelProviderPreset) -> Connection { connections[preset]! }
    func setDual(_ active: Bool) {
        routing.useDualRouting = active
        notice = ""
    }
    func selectProvider(_ preset: ModelProviderPreset, for role: ModelRole) {
        guard provider(role) != preset else { return }
        remembered[role, default: [:]][provider(role)] = model(role)
        routing[keyPath: role.provider] = preset
        let saved = remembered[role]?[preset] ?? ""
        selectModel(saved, for: role)
    }
    func selectModel(_ name: String, for role: ModelRole) {
        routing[keyPath: role.model] = name
        notice = ""
    }
    func edit(_ preset: ModelProviderPreset, address: String? = nil, key: String? = nil) {
        var draft = connection(preset)
        if let address { draft.address = address }
        if let key { draft.key = key }
        draft.models = []
        draft.request = nil
        draft.failed = false
        draft.message = ""
        connections[preset] = draft
        notice = ""
    }
    func choices(_ preset: ModelProviderPreset) -> [String] {
        let list = connection(preset).models
        if list.isEmpty && preset == .anthropic { return ModelProviderCatalog.anthropicModels }
        return list
    }
    func selectedName(_ role: ModelRole) -> String {
        let preset = provider(role), name = model(role)
        guard preset.isLocal else { return name }
        let list = choices(preset)
        if list.contains(name) { return name }
        if preset == .ollama && list.contains(name + ":latest") { return name + ":latest" }
        return ""
    }
    var ready: Bool {
        roles.allSatisfy { !selectedName($0).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    func discover(_ preset: ModelProviderPreset, automatic: Bool = false) async {
        let draft = connection(preset)
        guard draft.request == nil else { return }
        if automatic {
            guard ModelDiscoveryService.canAutoDiscover(preset, at: draft.address) else { return }
        }
        let id = UUID()
        connections[preset]?.request = id
        let key = draft.key.isEmpty && draft.address == ModelSettingsStore.baseURL(for: preset)
            ? ModelSettingsStore.resolvedAPIKey(for: preset) : draft.key
        let result = await ModelDiscoveryService.testConnection(preset: preset, baseURL: draft.address, apiKey: key, modelID: "")
        guard connections[preset]?.request == id else { return }
        connections[preset]?.request = nil
        connections[preset]?.failed = !result.success
        connections[preset]?.models = Array(Set(result.models.filter { !$0.isEmpty })).sorted()
        if result.success {
            let count = connection(preset).models.count
            connections[preset]?.message = "\(count) model" + (count == 1 ? "" : "s") + " available"
        } else if preset == .ollama {
            connections[preset]?.message = result.message.hasPrefix("No models")
                ? "No local models installed. Download a model in Ollama and refresh."
                : "Start Ollama or check the server address, then refresh."
        } else {
            connections[preset]?.message = result.message
        }
    }

    func save() {
        guard ready else { notice = "Choose a model for each route."; return }
        var updated = routing
        for role in roles { updated[keyPath: role.model] = selectedName(role).trimmingCharacters(in: .whitespacesAndNewlines) }
        let changed = displayedProviders.filter { preset in
            let draft = connection(preset)
            return providers.contains(preset) || draft.address != ModelSettingsStore.baseURL(for: preset) || !draft.key.isEmpty
        }
        for preset in changed {
            let draft = connection(preset)
            guard (try? ModelDiscoveryService.listRequest(preset: preset, baseURL: draft.address, apiKey: nil)) != nil else {
                notice = "Check the server address for " + preset.displayName
                return
            }
            if draft.address != ModelSettingsStore.baseURL(for: preset), draft.key.isEmpty,
               ModelSettingsStore.resolvedAPIKey(for: preset) != nil {
                notice = "Enter a new key for the changed server address."
                return
            }
        }
        for preset in changed {
            let draft = connection(preset)
            if !draft.key.isEmpty {
                do { try ModelSettingsStore.saveAPIKey(draft.key, preset: preset) }
                catch { notice = "Couldn’t save the key in Keychain."; return }
                connections[preset]?.key = ""
            }
            ModelSettingsStore.saveBaseURL(draft.address, preset: preset)
        }
        routing = updated
        ModelSettingsStore.saveRouting(updated)
        notice = "Saved. The next request will use these models."
    }
}
