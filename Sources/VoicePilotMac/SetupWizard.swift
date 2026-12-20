import SwiftUI
import AVFoundation
import Speech
import VoicePilotCore

struct SetupWizard: View {
    let coordinator: VoicePilotCoordinator
    let close: () -> Void
    @State private var step = 0
    @State private var provider = ModelSettingsStore.loadRouting().singlePreset
    @State private var address = ""
    @State private var secret = ""
    @State private var useStored = false
    @State private var available = [String]()
    @State private var selection = ""
    @State private var status = ""
    @State private var busy = false
    @State private var permissions = PermissionsOnboarding.checklist()
    @State private var keep = false
    private let pages = ["Provider", "Model", "Permissions", "Finish"]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                ForEach(pages.indices, id: \.self) { i in
                    Label(pages[i], systemImage: step > i ? "checkmark.circle.fill" : "\(i+1).circle.fill")
                        .foregroundStyle(i == step ? Color.accentColor : .secondary)
                        .font(.headline)
                    if i < 3 { Divider().frame(height: 14) }
                }
            }
            Divider()
            Group {
                switch step {
                case 0: providerPage
                case 1: modelPage
                case 2: accessPage
                default: reviewPage
                }
            }.disabled(busy)
            Spacer(minLength: 0)
            if !status.isEmpty { Text(status).foregroundStyle(.secondary).lineLimit(3) }
            Divider()
            HStack {
                Button("Cancel", action: close)
                Spacer()
                if step > 0 {
                    Button("Back") { status = ""; step = keep && step == 2 ? 0 : step - 1 }
                }
                Button(step == 3 ? "Finish Setup" : "Continue") {
                    status = ""
                    if step == 3 { finish() }
                    else { step = keep && step == 0 ? 2 : step + 1 }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(step == 1 && !available.contains(selection))
            }.disabled(busy)
        }
        .padding(26).frame(width: 590, height: 475, alignment: .topLeading)
        .onAppear { resetProvider() }
        .onChange(of: provider) { _,_ in resetProvider() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshPermissions() }
    }

    private var providerPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose how VoicePilot plans tasks").font(.title2.bold())
            Text("Opening apps and running learned routines work without a model. A model helps with more complex requests.")
            Picker("Plan tasks with", selection: $provider) {
                ForEach(ModelProviderPreset.allCases, id: \.self) { p in Text(p.displayName).tag(p) }
            }.disabled(keep)
            Text(provider.isLocal ? "Start the local server and load a chat model on this Mac. Local servers need no API key." :
                    "A remote model receives your requests and relevant app or screen context. The provider may charge for usage.")
                .foregroundStyle(.secondary)
            Toggle("Keep current model settings and just set up permissions", isOn: $keep)
        }
    }

    private var modelPage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to \(provider.displayName)").font(.title2.bold())
                .task {
                    if ModelDiscoveryService.canAutoDiscover(provider, at: address) && available.isEmpty {
                        await connect()
                    }
                }
            if provider.isLocal || provider == .custom {
                TextField("Server URL", text: $address).onChange(of: address) { _,_ in invalidate() }
            } else { Text(address).foregroundStyle(.secondary) }
            if provider.keychainAccount != nil {
                SecureField(useStored ? "Using saved key • enter a replacement if needed" : "API key", text: $secret)
                    .onChange(of: secret) { _,_ in invalidate() }
                Text("New keys are saved to macOS Keychain only when you finish.").font(.caption)
            }
            HStack {
                Button(provider.isLocal ? "Refresh Models" : "Connect & List Models") { Task { await connect() } }
                if busy { ProgressView().controlSize(.small) }
                Text("Checks the model list without sending a prompt.").font(.caption).foregroundStyle(.secondary)
            }
            if !available.isEmpty {
                Picker("Chat model", selection: $selection) {
                    Text("Select a model").tag("")
                    ForEach(available, id: \.self) { model in Text(model).tag(model) }
                }
                Text("Choose a chat model that supports JSON responses. Some providers also list image and embedding models.").font(.caption)
            }
        }
    }

    private var accessPage: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Allow VoicePilot on this Mac").font(.title2.bold())
            Text("Approve access in macOS. You can skip permissions and return later.")
            ForEach(permissions) { item in
                HStack {
                    Image(systemName: item.granted ? "checkmark.circle.fill" : "circle").foregroundStyle(item.granted ? Color.green : .secondary)
                    VStack(alignment: .leading) {
                        Text(item.name).bold()
                        Text(reason(item)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if item.granted { Text("Allowed").foregroundStyle(.secondary) }
                    else { Button("Request Access") { Task { await request(item) } } }
                    Button("Settings") { NSWorkspace.shared.open(item.settingsURL) }
                }
            }
            Button("Check Again") { refreshPermissions() }
        }
    }

    private var reviewPage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review your setup").font(.title2.bold())
            if keep { Text("Your existing model settings will stay in place.") }
            else {
                Text("\(provider.displayName)  •  \(selection)").bold()
                Text("Use this model for all planning. You can set up separate fast and smart models in Models & Usage.")
            }
            let missing = permissions.filter { !$0.granted }.map(\.name)
            Text(missing.isEmpty ? "All permissions granted." : "Still off — " + missing.joined(separator: ", "))
            Text("Check calls, tokens and estimated costs in Models & Usage → Usage.").foregroundStyle(.secondary)
            Text("If macOS asks for a restart, quit and reopen VoicePilot after setup.").font(.caption)
        }
    }
    private func reason(_ item: PermissionItem) -> String {
        switch item.name {
        case "Microphone": return "Hear voice commands"
        case "Speech Recognition": return "Turn speech into commands"
        case "Accessibility": return "Use controls and learn menu commands"
        default: return "Optional for visual screen analysis"
        }
    }
    private func refreshPermissions() { permissions = PermissionsOnboarding.checklist() }
    private func request(_ item: PermissionItem) async {
        busy = true
        defer { busy = false; refreshPermissions() }
        switch item.name {
        case "Microphone": _ = await PermissionsOnboarding.requestMicrophone()
        case "Speech Recognition": _ = await PermissionsOnboarding.requestSpeech()
        case "Accessibility": PermissionsOnboarding.promptAccessibility()
        default: _ = CGRequestScreenCaptureAccess()
        }
    }

    private func invalidate() { available = []; selection = ""; status = "" }
    private func resetProvider() {
        invalidate()
        secret = ""
        address = provider.isLocal || provider == .custom ? ModelSettingsStore.baseURL(for: provider) : provider.defaultBaseURL
        useStored = provider.keychainAccount != nil && ModelSettingsStore.resolvedAPIKey(for: provider) != nil &&
            ModelSettingsStore.baseURL(for: provider) == address
    }
    private func connect() async {
        busy = true
        defer { busy = false }
        invalidate()
        let key = secret.isEmpty ? (useStored && address == ModelSettingsStore.baseURL(for: provider) ? ModelSettingsStore.resolvedAPIKey(for: provider) : nil) : secret
        if provider.keychainAccount != nil && provider != .custom && key == nil { status = "Enter your provider API key."; return }
        let result = await ModelDiscoveryService.testConnection(preset: provider, baseURL: address, apiKey: key, modelID: "")
        status = result.message
        available = Array(Set(result.models.filter { !$0.isEmpty })).sorted()
        let current = ModelSettingsStore.loadRouting()
        if current.singlePreset == provider && available.contains(current.singleModelID) { selection = current.singleModelID }
        else if available.count == 1 { selection = available[0] }
    }
    private func finish() {
        if !keep {
            guard available.contains(selection) else { return }
            if provider == .custom && address != ModelSettingsStore.baseURL(for: provider) && secret.isEmpty &&
                ModelSettingsStore.apiKey(for: provider) != nil {
                status = "Changing servers requires a new key. Go back and enter one."
                return
            }
            do { if !secret.isEmpty { try ModelSettingsStore.saveAPIKey(secret, preset: provider) } }
            catch { status = "Couldn’t save the key in Keychain. Check access and retry."; return }
            ModelSettingsStore.saveBaseURL(address, preset: provider)
            var settings = ModelSettingsStore.loadRouting()
            settings.useDualRouting = false
            settings.singlePreset = provider
            settings.singleModelID = selection
            ModelSettingsStore.saveRouting(settings)
        }
        refreshPermissions()
        let voiceReady = permissions.prefix(2).allSatisfy(\.granted)
        if voiceReady && !coordinator.killSwitchLatched && !coordinator.uxSettings.micMuted {
            Task { await coordinator.startListeningRequestingPermissions(reason: "setup") }
        }
        close()
    }
}
