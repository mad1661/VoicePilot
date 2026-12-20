import SwiftUI
import VoicePilotCore

public enum LiveStreamSettingsStore {
    private static let key = "voicepilot.livestream.config.v1"

    public static func load() -> LiveStreamConfig {
        guard let data = UserDefaults.standard.data(forKey: key),
              let cfg = try? JSONDecoder().decode(LiveStreamConfig.self, from: data) else {
            return LiveStreamConfig()
        }
        return cfg
    }

    public static func save(_ config: LiveStreamConfig) {
        if let data = try? JSONEncoder().encode(config) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    public static func apiKey(for backend: LiveStreamBackend) -> String? {
        switch backend {
        case .localRealtime:
            return nil
        case .openAIRealtime:
            return ModelSettingsStore.resolvedAPIKey(for: .openAI)
        case .geminiLive:
            return ModelSettingsStore.resolvedAPIKey(for: .gemini)
        }
    }

    public static func saveAPIKey(_ value: String, for backend: LiveStreamBackend) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch backend {
        case .localRealtime: break
        case .openAIRealtime: try ModelSettingsStore.saveAPIKey(trimmed, preset: .openAI)
        case .geminiLive: try ModelSettingsStore.saveAPIKey(trimmed, preset: .gemini)
        }
    }
}

public struct LiveStreamSettingsView: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var config = LiveStreamSettingsStore.load()
    @State private var openAIKeyInput = ""
    @State private var geminiKeyInput = ""
    @State private var statusNote = ""

    public init(coordinator: VoicePilotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        Form {
            Section("Live Stream Mode (Real-Time Audio + Video)") {
                Toggle("Enable Live Stream Mode", isOn: $config.enabled)
                Picker("Backend", selection: $config.backend) {
                    ForEach(LiveStreamBackend.allCases, id: \.self) { backend in
                        Text(backend.displayName).tag(backend)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("Frame rate cap")
                    Slider(value: $config.frameRateFPS, in: 0.5...2.0, step: 0.5)
                    Text(String(format: "%.1f fps", config.frameRateFPS)).monospacedDigit().frame(width: 54, alignment: .trailing)
                }
                Toggle("Attach fused AX + OCR target tags (#1..#N)", isOn: $config.includeFusedTargets)
                Text("Audio sample rate: \(config.audioSampleRate) Hz PCM16 mono • Unchanged frames skipped automatically")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if config.backend == .localRealtime {
                Section("Local /v1/realtime Server (dmlx / Qwen3-Omni / MiniCPM-o)") {
                    TextField("WebSocket URL", text: $config.localURL)
                    TextField("Model name", text: $config.localModel)
                    Text("Default: ws://127.0.0.1:8080/v1/realtime")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if config.backend == .openAIRealtime {
                Section("OpenAI Realtime (/v1/realtime)") {
                    TextField("Model", text: $config.openAIModel)
                    SecureField(
                        LiveStreamSettingsStore.apiKey(for: .openAIRealtime) != nil ? "OpenAI API key saved in Keychain (leave blank to keep)" : "OpenAI API key",
                        text: $openAIKeyInput
                    )
                }
            } else if config.backend == .geminiLive {
                Section("Gemini Live (BidiGenerateContent)") {
                    TextField("Model", text: $config.geminiModel)
                    SecureField(
                        LiveStreamSettingsStore.apiKey(for: .geminiLive) != nil ? "Gemini API key saved in Keychain (leave blank to keep)" : "Gemini API key",
                        text: $geminiKeyInput
                    )
                }
            }

            HStack {
                Button("Save Settings") {
                    save()
                }
                .buttonStyle(.borderedProminent)

                Button(coordinator.liveStream.state.isActive ? "Stop Live Stream" : "Start Live Stream") {
                    save()
                    coordinator.toggleLiveStream()
                }
                Spacer()
                Text(statusNote.isEmpty ? coordinator.liveStream.lastMessage : statusNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520, height: 420)
        .padding(8)
    }

    private func save() {
        LiveStreamSettingsStore.save(config)
        do {
            if !openAIKeyInput.isEmpty {
                try LiveStreamSettingsStore.saveAPIKey(openAIKeyInput, for: .openAIRealtime)
                openAIKeyInput = ""
            }
            if !geminiKeyInput.isEmpty {
                try LiveStreamSettingsStore.saveAPIKey(geminiKeyInput, for: .geminiLive)
                geminiKeyInput = ""
            }
            statusNote = "Saved (\(config.backend.displayName))"
            coordinator.reloadLiveStreamConfig()
        } catch {
            statusNote = "Keychain save failed: \(error.localizedDescription)"
        }
    }
}
