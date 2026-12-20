import AppKit
import SwiftUI
import Combine
import VoicePilotCore

private extension Double {
    func nonZeroOr(_ fallback: Double) -> Double { self == 0 ? fallback : self }
}

private final class PilotPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class VoicePilotAppDelegate: NSObject, NSApplicationDelegate {
    public let coordinator = VoicePilotCoordinator()
    private var listeningObserver: AnyCancellable?
    private var statusItem: NSStatusItem?
    private var hudPanel: NSPanel?
    private var floatingBarPanel: NSPanel?
    private var escapeMonitor: Any?
    private let globalHotkey = GlobalHotkeyManager()

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        ApplicationLibrary.shared.start()
        setupStatusItem()
        setupHUD()
        setupFloatingBar()
        setupKillSwitch()
        DebugLog.shared.log("app", "VoicePilot launched")
        coordinator.logPermissionSnapshot(context: "launch")
        if PermissionsOnboarding.firstLaunch {
            openSetup()
        } else {
            Task { @MainActor in await self.coordinator.startListeningRequestingPermissions(reason: "launch") }
        }
        globalHotkey.registerOptionSpace { [weak self] in
            Task { @MainActor in
                self?.toggleFloatingBar()
                self?.coordinator.summonFloatingBar()
            }
        }
    }

    private func setupStatusItem() {
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength) }
        if let button = statusItem?.button {
            let icon = NSApplication.shared.applicationIconImage.copy() as? NSImage
            icon?.size = NSSize(width: 21, height: 21)
            button.image = icon ?? NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "VoicePilot")
            button.toolTip = "VoicePilot"
        }
        let menu = NSMenu()
        let listening = NSMenuItem(title: "Start Listening", action: #selector(toggleListen), keyEquivalent: "")
        menu.addItem(listening)
        listeningObserver = coordinator.$isListening.sink { [weak listening] live in
            listening?.title = live ? "Stop Listening" : "Start Listening"
        }
        menu.addItem(NSMenuItem(title: "Show or Hide Bar", action: #selector(toggleFloatingBar), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Show Activity…", action: #selector(showHUD), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Matrix View…", action: #selector(openMatrixInspector), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit VoicePilot", action: #selector(quit), keyEquivalent: "q"))
        for item in menu.items where item.action != nil { item.target = self }
        statusItem?.menu = menu
    }

    private func setupHUD() {
        let panel = NSPanel(
            contentRect: NSRect(x: 200, y: 200, width: 414, height: 500),
            styleMask: [.nonactivatingPanel, .titled, .closable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "VoicePilot Activity"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.center()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.contentView = NSHostingView(rootView: StatusHUDView(coordinator: coordinator))
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        hudPanel = panel
    }

    private func setupFloatingBar() {
        let panel = PilotPanel(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 40),
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .borderless],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.contentView = NSHostingView(rootView: FloatingControlBar(
            coordinator: coordinator,
            showActivity: { [weak self] in self?.showHUD() },
            showSettings: { [weak self] in self?.openSettings() },
            showLibrary: { [weak self] in self?.showSettings(.library) },
            showSetup: { [weak self] in self?.openSetup() },
            showModels: { [weak self] in self?.showSettings(.models) },
            showGrok: { [weak self] in self?.showSettings(.grok) },
            hideBar: { [weak self] in self?.floatingBarPanel?.orderOut(nil) }
        ))
        panel.setContentSize(NSSize(width: 540, height: 40))
        positionFloatingBar(panel)
        floatingBarPanel = panel
        panel.orderFrontRegardless()
    }

    private func positionFloatingBar(_ panel: NSPanel) {
        guard let screen = NSScreen.main else { return }
        let frame = screen.visibleFrame
        let size = panel.frame.size
        let x = frame.midX - size.width / 2
        let y = frame.maxY - size.height - 14
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    @objc private func toggleFloatingBar() {
        guard let floatingBarPanel else { return }
        if floatingBarPanel.isVisible {
            floatingBarPanel.orderOut(nil)
        } else {
            positionFloatingBar(floatingBarPanel)
            floatingBarPanel.orderFrontRegardless()
        }
    }

    private func setupKillSwitch() {
        var escCount = 0
        var lastEsc = Date.distantPast
        escapeMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            let now = Date()
            if now.timeIntervalSince(lastEsc) < 1.0 { escCount += 1 } else { escCount = 1 }
            lastEsc = now
            if escCount >= 2 {
                Task { @MainActor in
                    self?.coordinator.clearScreenAnnotations()
                    self?.coordinator.killSwitch()
                }
                escCount = 0
            }
        }
    }

    @objc private func toggleListen() {
        if coordinator.uxSettings.micMuted {
            coordinator.toggleMicMute()
        } else if coordinator.isListening {
            coordinator.stopListening()
        } else {
            Task { @MainActor in await coordinator.startListeningRequestingPermissions(reason: "menu Start Listening") }
        }
    }

    @objc private func showHUD() {
        hudPanel?.orderFrontRegardless()
    }

    @objc private func openMatrixInspector() { showSettings(.matrix) }

    public func applicationWillTerminate(_ notification: Notification) { coordinator.grok.stop() }
    private var settingsWindow: NSWindow?
    private let navigation = PilotSettingsNavigation()
    private var closeObserver: NSObjectProtocol?

    @objc private func openSettings() { showSettings(navigation.page) }
    private func openSetup() { showSettings(.setup) }

    private func showSettings(_ page: PilotSettingsPage) {
        navigation.show(page)
        if let settingsWindow {
            if settingsWindow.isMiniaturized { settingsWindow.deminiaturize(nil) }
            display(settingsWindow)
            return
        }
        let available = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1100, height: 800)
        let size = NSSize(width: min(1040, max(850, available.width - 64)),
                          height: min(690, max(565, available.height - 90)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "VoicePilot Settings"
        window.contentMinSize = NSSize(width: 850, height: 565)
        window.contentView = NSHostingView(rootView: PilotSettingsPanel(
            coordinator: coordinator, navigation: navigation, close: { [weak window] in window?.close() }))
        window.center()
        window.setFrameAutosaveName("VoicePilotSettingsPanel")
        settingsWindow = window
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.coordinator.learning.recording { self.coordinator.learning.stop() }
                if [.setup, .matrix, .bridge, .log].contains(self.navigation.page) { self.navigation.show(.general) }
            }
        }
        display(window)
    }

    private func display(_ window: NSWindow) {
        // Closing (red ×, Cmd+W, or code) must never free a window the delegate still holds.
        window.isReleasedWhenClosed = false
        // Accessory apps deactivate when another app is clicked; keep Settings/auxiliary windows on screen.
        window.hidesOnDeactivate = false
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

struct PermissionsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("VoicePilot needs these permissions for Accessibility-first control.")
                .foregroundStyle(.secondary)
            ForEach(PermissionsOnboarding.checklist()) { item in
                HStack {
                    Image(systemName: item.granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                        .foregroundStyle(item.granted ? .green : .orange)
                    Text(item.name)
                    Spacer()
                    Button("Open Settings") {
                        NSWorkspace.shared.open(item.settingsURL)
                    }
                }
            }
            Button("Request Accessibility Prompt") {
                PermissionsOnboarding.promptAccessibility()
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct BotBridgeSettingsView: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var settings = BotBridgeSettingsStore.load()
    @State private var revealToken: String?
    @State private var statusMessage = "Disabled by default. Loopback-only (127.0.0.1)."

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Local Bot / MCP Bridge").font(.headline)
            Text(statusMessage).foregroundStyle(.secondary).font(.caption)
            Toggle("Enable local bridge", isOn: $settings.isEnabled)
            HStack {
                Text("Port")
                TextField("Port", value: Binding(get: { Int(settings.port) }, set: { if let port = UInt16(exactly: $0), port > 0 { settings.port = port } }), formatter: NumberFormatter())
                    .frame(width: 80)
            }
            HStack {
                Button("Regenerate bearer token") {
                    if let token = try? BotBridgeTokenStore.regenerateToken() {
                        revealToken = token
                        statusMessage = "Token generated — copy now; it won't be shown again."
                    }
                }
                Button("Save") {
                    BotBridgeSettingsStore.save(settings)
                    Task { await coordinator.refreshBotBridge() }
                    statusMessage = settings.isEnabled ? "Bridge active on 127.0.0.1:\(settings.port)" : "Bridge disabled"
                }
            }
            if let token = revealToken {
                Text("Bearer token (copy-once):")
                TextField("token", text: .constant(token))
                    .textSelection(.enabled)
            }
            Text("Use `voicepilot-mcp` stdio wrapper or POST JSON-RPC to http://127.0.0.1:\(settings.port)/mcp")
                .font(.caption)
        }
        .padding()
    }
}

struct VisionCaptureSettingsView: View {
    @State private var settings = VisionCaptureSettingsStore.load()

    var body: some View {
        Form {
            Picker("Max width", selection: $settings.maxWidth) {
                ForEach(VisionMaxWidth.allCases, id: \.self) { w in
                    Text(w.label).tag(w)
                }
            }
            HStack {
                Text("JPEG quality")
                Slider(value: $settings.jpegQuality, in: 0.5...0.95)
                Text(String(format: "%.0f%%", settings.jpegQuality * 100)).monospacedDigit()
            }
            Toggle("Crop to frontmost window", isOn: $settings.preferWindowCrop)
            Toggle("Skip unchanged frames", isOn: $settings.skipUnchangedFrames)
            Button("Save") {
                VisionCaptureSettingsStore.save(settings)
            }
        }
        .padding()
    }
}

struct EnrollmentView: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var name = ""
    @State private var replacingID: UUID?
    @State private var message = ""
    @State private var neuralClips = [[Float]]()
    @State private var legacySamples = [[Double]]()
    @State private var recording: Task<Void, Never>?
    @State private var remove: SpeakerProfile?
    @State private var confirmAll = false

    private var neuralReady: Bool { NeuralSpeakerEngine.shared.isAvailable }
    private var totalClips: Int { neuralReady ? OwnerVoice.neuralPrompts.count : OwnerVoice.phrases.count }
    private var recordedCount: Int { neuralReady ? neuralClips.count : legacySamples.count }

    private func update(_ change: (inout SpeakerRoster) -> Void) {
        do { try coordinator.changeProfiles(change); message = "Voice access updated." }
        catch { message = error.localizedDescription }
    }

    private func beginReenroll(_ person: SpeakerProfile) {
        recording?.cancel()
        neuralClips = []
        legacySamples = []
        name = person.name
        replacingID = person.id
        message = "Re-enrolling \(person.name) with Neural Voice ID. Record 4 quick clips below."
    }

    private func record(test: Bool) {
        if test {
            message = "Speak now (5 seconds). No commands will run."
        } else if neuralReady {
            let prompt = OwnerVoice.neuralPrompts[min(neuralClips.count, OwnerVoice.neuralPrompts.count - 1)]
            message = "Say: “\(prompt.phrase)” (\(prompt.seconds)s) at your normal sitting distance."
        } else {
            message = "Read the phrase aloud now."
        }
        recording = Task { @MainActor in
            defer { recording = nil }
            do {
                if test {
                    _ = try await coordinator.recordVoiceSample(test: true)
                    try Task.checkCancellation()
                    message = coordinator.sampleResult
                } else if neuralReady {
                    let prompt = OwnerVoice.neuralPrompts[min(neuralClips.count, OwnerVoice.neuralPrompts.count - 1)]
                    let emb = try await coordinator.recordNeuralClip(seconds: prompt.seconds)
                    try Task.checkCancellation()
                    neuralClips.append(emb)
                    message = neuralClips.count == totalClips
                        ? "All \(totalClips) clips captured. Click Save profile."
                        : "Clip \(neuralClips.count) of \(totalClips) saved. Record the next clip."
                } else {
                    let data = try await coordinator.recordVoiceSample(test: false)
                    try Task.checkCancellation()
                    legacySamples.append(data)
                    message = legacySamples.count == 3 ? "Ready to save." : "Sample recorded. Continue with the next phrase."
                }
            } catch is CancellationError { message = "Recording cancelled." }
            catch { message = "Check microphone access, stop any task and try again in a quiet room." }
        }
    }

    private func endSession() {
        recording?.cancel()
        neuralClips = []
        legacySamples = []
        name = ""
        replacingID = nil
        message = ""
        if recording == nil { coordinator.finishRecordingSession() }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Only allow selected voices", isOn: Binding(get: { coordinator.onlyMyVoice },
                    set: { if $0 { coordinator.setOnlyMyVoice(true) } else { confirmAll = true } }))
                    .disabled(recording != nil || coordinator.profileError != nil)
                    .confirmationDialog("Allow anyone near this Mac to give voice commands?", isPresented: $confirmAll) {
                        Button("Allow all voices", role: .destructive) { coordinator.setOnlyMyVoice(false) }
                    }
                if let error = coordinator.profileError { Text(error).foregroundStyle(.red) }
                else if !coordinator.onlyMyVoice { Text("All speakers can give commands.").foregroundStyle(.orange) }
                else if !coordinator.enrolledVoice { Text("Voice commands are blocked. Add or select a profile, then start listening.").foregroundStyle(.orange) }
                if coordinator.speakers.hasLegacyProfiles && neuralReady {
                    Text("Legacy voiceprint detected — click Re-enroll below to upgrade to Neural Voice ID (4 quick clips).")
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(coordinator.speakers.people) { person in
                    HStack {
                        Toggle(person.name, isOn: Binding(get: { person.allowed }, set: { allowed in
                            update { $0.allow(person.id, enabled: allowed) }
                        })).toggleStyle(.checkbox)
                        if person.print.isNeural {
                            Text("Neural").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.green.opacity(0.18)).cornerRadius(4)
                        } else {
                            Text("Legacy").font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Color.orange.opacity(0.22)).cornerRadius(4)
                        }
                        Spacer()
                        Button("Re-enroll") { beginReenroll(person) }
                        Button("Only this voice") { update { $0.allow(person.id, enabled: true, exclusive: true) } }
                        Button(role: .destructive) { remove = person } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete " + person.name)
                    }.disabled(recording != nil || recordedCount > 0)
                }
            } header: { Text("Voice access") } footer: {
                Text("Allowed speakers share this Mac’s apps, routines and memory. Neural Voice ID runs 100% locally on Apple Silicon. Live Stream is unavailable when filtering.")
            }
            Section(replacingID == nil ? "Add a voice" : "Re-enroll \(name)") {
                TextField("Profile name", text: $name, prompt: Text("Name")).disabled(recording != nil || replacingID != nil)
                if recordedCount < totalClips {
                    if neuralReady {
                        let prompt = OwnerVoice.neuralPrompts[recordedCount]
                        Text("“\(prompt.phrase)”").font(.headline)
                    } else {
                        Text(OwnerVoice.phrases[recordedCount]).font(.headline)
                    }
                }
                HStack {
                    if recording != nil {
                        ProgressView().controlSize(.small)
                        Button("Cancel recording") { recording?.cancel() }
                    } else {
                        if recordedCount < totalClips {
                            let secs = neuralReady ? OwnerVoice.neuralPrompts[recordedCount].seconds : 5
                            Button("Record clip \(recordedCount + 1) of \(totalClips) · \(secs)s") { record(test: false) }
                                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else {
                            Button("Save profile") {
                                do {
                                    let first = coordinator.speakers.people.isEmpty
                                    if neuralReady {
                                        try coordinator.enrollNeuralVoice(neuralClips, name: name, replacing: replacingID)
                                        neuralClips = []
                                    } else {
                                        try coordinator.enrollVoice(legacySamples, name: name)
                                        legacySamples = []
                                    }
                                    let wasReplace = replacingID != nil
                                    replacingID = nil
                                    name = ""
                                    message = wasReplace
                                        ? "Upgraded to Neural Voice ID and enabled. Test your voice below."
                                        : (first ? "Saved and enabled. Test your voice below." : "Saved. Select the new profile above to allow commands.")
                                } catch { message = error.localizedDescription }
                            }.buttonStyle(.borderedProminent)
                        }
                        if recordedCount > 0 || replacingID != nil { Button("Start over") { endSession() } }
                    }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
                Text("Sit at your normal distance in a quiet room. Only local embeddings are saved on this Mac; raw audio is discarded.").font(.caption)
            }.disabled(coordinator.profileError != nil)
            Section("Test without taking action") {
                HStack {
                    let range: ClosedRange<Double> = coordinator.usesNeuralVoiceID ? 0.30...0.75 : 0.60...0.90
                    Slider(value: Binding(get: { coordinator.activeSpeakerThreshold }, set: { coordinator.setSpeakerThreshold($0) }),
                           in: range, step: 0.01) { Text("Strictness") }
                    Text(String(format: "%.2f", coordinator.activeSpeakerThreshold)).monospacedDigit()
                    Button("Test voice") { record(test: true) }
                        .disabled(recording != nil || recordedCount > 0 || coordinator.speakers.people.isEmpty)
                }
            }
        }.formStyle(.grouped)
        .confirmationDialog("Delete the voice profile for \(remove?.name ?? "")?",
                            isPresented: Binding(get: { remove != nil }, set: { if !$0 { remove = nil } }),
                            presenting: remove) { person in
            Button("Delete profile", role: .destructive) { update { $0.remove(person.id) } }
        }
        .onDisappear { endSession() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
            if (event.object as? NSWindow)?.title == "VoicePilot Settings" { endSession() }
        }
    }
}
struct DebugLogViewer: View {
    @State private var text: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Debug Log").font(.headline)
                Spacer()
                Button("Refresh") { reload() }
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Open File") { NSWorkspace.shared.open(DebugLog.shared.fileURL) }
                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([DebugLog.shared.fileURL]) }
            }
            Text(DebugLog.shared.fileURL.path).font(.caption).foregroundStyle(.secondary)
            ScrollView {
                Text(text.isEmpty ? "(log is empty)" : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
        .padding()
        .onAppear { reload() }
    }

    private func reload() {
        text = DebugLog.shared.tail(lines: 1000)
    }
}
