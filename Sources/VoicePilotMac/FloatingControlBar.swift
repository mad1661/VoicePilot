import AppKit
import SwiftUI
import VoicePilotCore

enum PilotStyle {
    static let red = Color(red: 1, green: 0.29, blue: 0.30)
    static let mint = Color(red: 0.39, green: 0.92, blue: 0.72)
    static let muted = Color(white: 0.72)
    static let graphite = Color(red: 0.085, green: 0.089, blue: 0.108)
    static let surface = LinearGradient(colors: [Color(white: 0.19), graphite], startPoint: .topLeading, endPoint: .bottomTrailing)

    @MainActor static let icon: NSImage = {
        if let url = Bundle.main.url(forResource: "VoicePilot", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { return image }
        return NSApplication.shared.applicationIconImage
    }()
}

private struct PilotButtonStyle: ButtonStyle {
    @State private var hovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(width: 26, height: 26)
            .background(.white.opacity(configuration.isPressed ? 0.20 : hovered ? 0.13 : 0.055), in: Circle())
            .contentShape(Circle())
            .onHover { hovered = $0 }
    }
}

struct VoiceSignal: View {
    var level: Float
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<5, id: \.self) { i in
                let shape: [CGFloat] = [4, 9, 13, 9, 4]
                let height = shape[i] * (1 + CGFloat(level) * (i.isMultiple(of: 2) ? 0.35 : 0.6))
                Capsule()
                    .fill(PilotStyle.red)
                    .frame(width: 2.5, height: min(20, height))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.11), value: level)
        .accessibilityHidden(true)
    }
}

struct CommandEntry {
    var text = ""
    private(set) var isOpen = false
    private var generation = 0

    mutating func setOpen(_ value: Bool) {
        generation += 1
        isOpen = value
    }

    mutating func submit() -> (command: String, id: Int)? {
        let command = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isOpen, !command.isEmpty else { return nil }
        generation += 1
        text = ""
        return (command, generation)
    }

    func shouldReturnFocus(_ id: Int, reviewing: Bool, manualInput: Bool) -> Bool {
        isOpen && generation == id && !reviewing && !manualInput
    }
}

public struct FloatingControlBar: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var entry = CommandEntry()
    private var editing: Bool { entry.isOpen }
    @State private var localBotActive = false
    @State private var teaching = false
    @State private var liveStreamState: LiveStreamConnectionState = .off
    @FocusState private var commandFocused: Bool
    private let showSettings: () -> Void
    private let showActivity: () -> Void
    private let showGrok: () -> Void
    private let showLibrary: () -> Void
    private let showModels: () -> Void
    private let showSetup: () -> Void
    private let hideBar: () -> Void

    public init(coordinator: VoicePilotCoordinator, showActivity: @escaping () -> Void = {},
                showSettings: @escaping () -> Void = {}, showLibrary: @escaping () -> Void = {}, showSetup: @escaping () -> Void = {},
                showModels: @escaping () -> Void = {}, showGrok: @escaping () -> Void = {}, hideBar: @escaping () -> Void = {}) {
        self.coordinator = coordinator
        self.showSettings = showSettings
        self.showActivity = showActivity
        self.hideBar = hideBar
        self.showLibrary = showLibrary
        self.showSetup = showSetup
        self.showModels = showModels
        self.showGrok = showGrok
    }

    private var live: Bool { coordinator.isListening && !coordinator.uxSettings.micMuted }
    private var reviewing: Bool { coordinator.pendingConfirmation != nil }
    private var paused: Bool { coordinator.humanPaused && coordinator.hasActiveWork }


    private var liveStreamDotColor: Color {
        switch liveStreamState {
        case .streaming: return .red
        case .connecting: return .orange
        case .error: return .orange
        case .off: return PilotStyle.muted
        }
    }

    private var state: String {
        if reviewing { return "Review" }
        if teaching { return "Learning" }
        if localBotActive { return live ? "Bot • Mic on" : "Bot • Mic off" }
        if paused { return "Paused" }
        if coordinator.hasActiveWork { return coordinator.progressLabel.isEmpty ? "Working" : "Step " + coordinator.progressLabel }
        if coordinator.killSwitchLatched { return "Stopped" }
        if !live { return coordinator.uxSettings.micMuted ? "Muted" : "Offline" }
        return coordinator.uxSettings.inputMode == .drive ? "Listening" : coordinator.uxSettings.inputMode.displayName
    }

    private var message: String {
        if reviewing { return "Review the requested action" }
        if teaching { return "Learning app switches and menu choices" }
        if paused { return "You have control" }
        if coordinator.isHearingSpeech && live { return coordinator.liveTranscript }
        if coordinator.killSwitchLatched { return "Click the mic to restart" }
        let status = coordinator.statusLine
        if coordinator.uxSettings.micMuted && ["Mic muted", "Idle", "Stopped"].contains(status) { return "Click the mic to unmute, or type" }
        if ["Listening…", "Mic live", "Idle", "Resumed"].contains(status) {
            return live ? "Speak or type a request" : "Click the mic to listen"
        }
        if status == "Thinking…" { return coordinator.liveTranscript }
        return status
    }

    public var body: some View {
        HStack(spacing: 8) {
            Button(action: showActivity) {
                Image(nsImage: PilotStyle.icon).resizable().interpolation(.high).frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("VoicePilot activity")
            .help("Show activity and usage")

            HStack(spacing: 6) {
                Circle()
                    .fill(reviewing || paused || localBotActive || teaching || !live ? .orange : live ? PilotStyle.mint : PilotStyle.muted)
                    .frame(width: 6, height: 6)
                Text(state).font(.system(size: 11, weight: .medium)).foregroundStyle(PilotStyle.muted)
                    .lineLimit(1)
                    .fixedSize()
            }
            .help("VoicePilot status")

            if editing {
                TextField("Type a request", text: $entry.text,
                              prompt: Text(coordinator.statusLine.isEmpty || ["Idle","Mic muted","Stopped","Listening…"].contains(coordinator.statusLine) ? "Type a request" : message))
                    .accessibilityLabel("Type a request")
                    .help(message)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($commandFocused)
                    .onSubmit { submitTyped() }
                    .onExitCommand { toggleEditor() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Color(white: 0.84))
                    .lineLimit(1)
                    .truncationMode(coordinator.isHearingSpeech ? .head : .tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { if reviewing { showActivity() } else { toggleEditor() } }
                    .help(message)
            }

            Button(action: { coordinator.toggleLiveStream() }) {
                HStack(spacing: 3) {
                    Circle()
                        .fill(liveStreamDotColor)
                        .frame(width: 5, height: 5)
                    Text("Live")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(Capsule().fill(Color.white.opacity(liveStreamState.isActive ? 0.16 : 0.07)))
                .foregroundStyle(liveStreamState.isActive ? Color.white : PilotStyle.muted)
            }
            .buttonStyle(.plain)
            .help("Live Stream Mode: " + liveStreamState.shortLabel + " (click to toggle)")
            .accessibilityLabel("Toggle Live Stream Mode, " + liveStreamState.shortLabel)

            APIUsageButton(tracker: coordinator.usageTracker, compact: true)

            if reviewing {
                Button("Review", action: showActivity).buttonStyle(.borderedProminent).tint(.orange).controlSize(.small)
            } else {
                Button(action: toggleEditor) {
                    Image(systemName: editing ? "chevron.down" : "keyboard")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(PilotButtonStyle())
                .keyboardShortcut("d", modifiers: .command)
                .accessibilityLabel(editing ? "Close typing" : "Type a request")
                .help("Toggle typing (Command-D)")
            }

            Button(action: micButton) {
                Group {
                    if live { VoiceSignal(level: coordinator.micLevel) }
                    else { Image(systemName: "mic.slash.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(.orange) }
                }
                .frame(width: 32, height: 26)
                .background(Capsule().fill(live ? PilotStyle.mint.opacity(0.14) : Color.orange.opacity(0.12)))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(live ? "Mute microphone" : "Start listening")
            .help(live ? "Listening: click to mute microphone" : "Mic is off: click to start listening")

            Button(action: { coordinator.stopCurrentTask() }) {
                Image(systemName: "stop.fill")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 26, height: 26)
                    .foregroundStyle(.white)
                    .background(Color(red: 0.86, green: 0.13, blue: 0.16), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop")
            .help(localBotActive ? "Disconnect the local bot and stop work" : "Stop this task and keep listening")

            Menu {
                Button("Settings…", action: showSettings).keyboardShortcut(",", modifiers: .command)
                Button("Show Activity…", action: showActivity)
                Button("Models & Usage…", action: showModels)
                Button("App Index & Learning…", action: showLibrary)
                Button("Setup Wizard…", action: showSetup)
                Button("Connect Grok Bot…", action: showGrok)
                Picker("Input Mode", selection: Binding(get: { coordinator.uxSettings.inputMode }, set: { coordinator.setInputMode($0) })) {
                    ForEach(InputMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                Toggle("Spoken Replies", isOn: Binding(get: { coordinator.uxSettings.spokenRepliesEnabled }, set: { coordinator.setSpokenReplies($0) }))
                Picker("Action Speed", selection: Binding(get: { coordinator.uxSettings.cursorSpeed }, set: { coordinator.setCursorSpeed($0) })) {
                    ForEach(CursorSpeed.allCases, id: \.self) { speed in
                        Text(speed.rawValue.capitalized).tag(speed)
                    }
                }
                Divider()
                Button("Clear Annotations") { coordinator.clearScreenAnnotations() }
                Button("Hide Bar", action: hideBar)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13, weight: .bold))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 20)
            .accessibilityLabel("More controls")
            .help("Guide Me, action speed and more")
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(width: 540, height: 40)
        .background(PilotStyle.graphite, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.8))
        .environment(\.colorScheme, .dark)
        .onReceive(coordinator.grok.$target) { localBotActive = $0 != nil }
        .onReceive(coordinator.learning.$recording) { teaching = $0 }
        .onReceive(coordinator.liveStream.$state) { liveStreamState = $0 }
        .onChange(of: coordinator.pendingConfirmation) { _, pending in
            if pending != nil { commandFocused = false; entry.setOpen(false) }
        }
    }

    private func micButton() {
        if coordinator.uxSettings.micMuted || coordinator.isListening {
            coordinator.toggleMicMute()
        } else {
            Task { await coordinator.startListeningRequestingPermissions(reason: "floating bar") }
        }
    }

    private func toggleEditor() {
        entry.setOpen(!editing)
        commandFocused = editing
        if editing {
            coordinator.pauseListeningForTyping()
            DispatchQueue.main.async { if editing && !reviewing { commandFocused = true } }
        } else {
            coordinator.resumeListeningAfterTyping()
            if let panel = NSApp.keyWindow as? NSPanel, panel.styleMask.contains(.nonactivatingPanel) {
                panel.resignKey()
            }
        }
    }

    private func submitTyped() {
        guard let submission = entry.submit() else { return }
        let panel = NSApp.keyWindow as? NSPanel
        // Give shortcuts and text input to the target app while VoicePilot acts.
        commandFocused = false
        panel?.resignKey()
        Task { @MainActor [weak panel] in
            await coordinator.ingestInstruction(submission.command, channel: .typed)
            // Allow posted keystrokes to reach the other app before taking focus back.
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            guard entry.shouldReturnFocus(submission.id, reviewing: reviewing, manualInput: coordinator.humanPaused),
                  let panel, panel.isVisible, panel.styleMask.contains(.nonactivatingPanel),
                  NSApp.keyWindow == nil || NSApp.keyWindow === panel else { return }
            panel.makeKey()
            commandFocused = true
        }
    }
}

