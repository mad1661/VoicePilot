import AppKit
import SwiftUI
import VoicePilotCore

enum PilotSettingsPage: String, CaseIterable, Identifiable {
    case general = "General", voices = "Voice Profiles", memory = "Memory & Instructions"
    case library = "Apps & Routines", models = "Models & Usage", vision = "Vision Capture"
    case live = "Live Stream", grok = "Grok Bot", bridge = "Bot & MCP Bridge"
    case matrix = "Matrix View", permissions = "Permissions", setup = "Setup Wizard", log = "Debug Log"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .voices: "person.wave.2"
        case .memory: "brain"
        case .library: "square.grid.2x2"
        case .models: "cpu"
        case .vision: "viewfinder"
        case .live: "waveform"
        case .grok: "desktopcomputer"
        case .bridge: "point.3.connected.trianglepath.dotted"
        case .permissions: "lock.shield"
        case .setup: "wand.and.stars"
        case .matrix: "rectangle.3.group"
        case .log: "text.alignleft"
        }
    }
    static let groups: [(String,[Self])] = [
        ("VoicePilot", [.general,.voices,.memory,.library]),
        ("Intelligence", [.models,.vision,.live]),
        ("Connections", [.grok,.bridge]),
        ("System", [.permissions,.setup,.matrix,.log])
    ]
    func matches(_ query: String) -> Bool {
        let keywords: String = switch self {
        case .general: "microphone input mode display guide cursor speed spoken replies mute"
        case .voices: "speaker enroll voiceprint only my voice filter threshold"
        case .memory: "personalization preferences remember prompt"
        case .library: "index learning teach commands community automation"
        case .models: "ollama provider routing gemma costs api key"
        case .vision: "screenshot display jpeg quality"
        case .permissions: "accessibility speech recording"
        default: ""
        }
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty || (rawValue + " " + keywords).localizedCaseInsensitiveContains(key)
    }
}

@MainActor final class PilotSettingsNavigation: ObservableObject {
    @Published var page: PilotSettingsPage = .general
    @Published var search = ""
    func show(_ target: PilotSettingsPage) { search = ""; page = target }
}

struct PilotSettingsPanel: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @ObservedObject var navigation: PilotSettingsNavigation
    let close: () -> Void
    @State private var screens = NSScreen.screens

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 6) {
                TextField("Search settings", text: $navigation.search)
                    .textFieldStyle(.roundedBorder).padding(.horizontal,12).padding(.top,14)
                    .onSubmit {
                        if let first = PilotSettingsPage.allCases.first(where: { $0.matches(navigation.search) }) {
                            navigation.show(first)
                        }
                    }
                List(selection: $navigation.page) {
                    ForEach(PilotSettingsPage.groups, id: \.0) { title, pages in
                        let visible = pages.filter { $0.matches(navigation.search) }
                        if !visible.isEmpty {
                            Section(title) {
                                ForEach(visible) { page in
                                    Label(page.rawValue, systemImage: page.icon).tag(page)
                                }
                            }
                        }
                    }
                    if !PilotSettingsPage.allCases.contains(where: { $0.matches(navigation.search) }) {
                        Text("No matching settings").foregroundStyle(.secondary)
                    }
                }.listStyle(.sidebar)
                Divider()
                HStack {
                    Circle().fill(coordinator.isListening ? Color.green : Color.secondary).frame(width: 7,height: 7)
                    Text(coordinator.isListening ? "Listening" : "Microphone off")
                    Spacer()
                }.font(.caption).padding(.horizontal,16).padding(.bottom,10)
            }.frame(width: 222)
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(navigation.page.rawValue).font(.title2.bold()).padding(.horizontal,24).padding(.vertical,17)
                Divider()
                GeometryReader { area in
                    detail.frame(width: area.size.width, height: area.size.height)
                }
            }
        }.frame(minWidth: 850, minHeight: 565)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    @ViewBuilder private var detail: some View {
        switch navigation.page {
        case .general:
            Form {
                Section("Voice control") {
                    Toggle("Microphone", isOn: Binding(get: { !coordinator.uxSettings.micMuted }, set: { isOn in
                        if isOn == coordinator.uxSettings.micMuted { coordinator.toggleMicMute() }
                    }))
                    Toggle("Spoken replies", isOn: Binding(get: { coordinator.uxSettings.spokenRepliesEnabled }, set: { coordinator.setSpokenReplies($0) }))
                    LabeledContent("Who can give commands") {
                        Button(coordinator.onlyMyVoice ? "Allowed profiles (\(coordinator.speakers.people.filter(\.allowed).count))" : "All speakers") {
                            navigation.show(.voices)
                        }
                    }
                }
                Section("Control") {
                    Picker("Input mode", selection: Binding(get: { coordinator.uxSettings.inputMode }, set: { coordinator.setInputMode($0) })) {
                        ForEach(InputMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.pickerStyle(.segmented)
                    Picker("Action speed", selection: Binding(get: { coordinator.uxSettings.cursorSpeed }, set: { coordinator.setCursorSpeed($0) })) {
                        ForEach(CursorSpeed.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }.pickerStyle(.segmented)
                    Stepper("Resume after manual input · \(Int(coordinator.uxSettings.takeoverIdleResumeSeconds)) seconds",
                            value: Binding(get: { coordinator.uxSettings.takeoverIdleResumeSeconds },
                                           set: { coordinator.setTakeoverDelay($0) }), in: 1...15, step: 1)
                    Picker("Display", selection: Binding(get: { coordinator.uxSettings.preferredDisplayID }, set: { coordinator.setPreferredDisplay($0) })) {
                        Text("Automatic · Active window").tag(UInt32(0))
                        ForEach(screens, id: \.self) { screen in
                            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                            Text(screen.localizedName).tag(number?.uint32Value ?? 0)
                        }
                    }
                }
                Section("Keyboard shortcuts") {
                    LabeledContent("Show or hide the floating bar", value: "Option + Space")
                    LabeledContent("Emergency stop", value: "Escape twice")
                }
            }.formStyle(.grouped)
        case .voices: EnrollmentView(coordinator: coordinator)
        case .memory: VoicePilotUXSettingsView(coordinator: coordinator)
        case .library: AppLibraryView(coordinator: coordinator, learning: coordinator.learning)
        case .models: ModelsAndUsageSettingsView(coordinator: coordinator)
        case .vision: VisionCaptureSettingsView().formStyle(.grouped)
        case .live: LiveStreamSettingsView(coordinator: coordinator)
        case .grok: ScrollView { GrokConnectionView(coordinator: coordinator, link: coordinator.grok) }
        case .bridge: BotBridgeSettingsView(coordinator: coordinator).padding()
        case .permissions: PermissionsView().padding()
        case .setup: SetupWizard(coordinator: coordinator, close: close)
        case .matrix: MatrixInspectorView(coordinator: coordinator)
        case .log: DebugLogViewer()
        }
    }
}
