import SwiftUI
import ApplicationServices
import VoicePilotCore

/// Only registered while the owner has explicitly started a session.
@MainActor final class LocalBotChannel {
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private var handler: ((LocalBotCommand) -> String)?
    func listen(name: String, handler: @escaping (LocalBotCommand) -> String) throws {
        close()
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: CFMessagePortCallBack = { _, _, payload, pointer in
            guard let pointer, let payload, CFDataGetLength(payload) < 1024,
                  let command = try? JSONDecoder().decode(LocalBotCommand.self, from: payload as Data), command.valid else { return nil }
            let reply = MainActor.assumeIsolated {
                Unmanaged<LocalBotChannel>.fromOpaque(pointer).takeUnretainedValue().handler?(command) ?? "Error • inactive"
            }
            return Unmanaged.passRetained(Data(reply.utf8) as CFData)
        }
        guard let port = CFMessagePortCreateLocal(nil, name as CFString, callback, &context, nil),
              let source = CFMessagePortCreateRunLoopSource(nil, port, 0) else { throw CocoaError(.featureUnsupported) }
        self.handler = handler
        self.port = port
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    func close() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let port { CFMessagePortInvalidate(port) }
        source = nil; port = nil; handler = nil
    }
}

enum BotDuration: String, CaseIterable {
    case quarter = "15 minutes"
    case hour = "1 hour"
    case fourHours = "4 hours"
    case custom = "Custom"
    case manual = "Until I disconnect"

    func deadline(from start: Date, minutes: Int) -> Date? {
        let length: Int
        switch self {
        case .quarter: length = 15
        case .hour: length = 60
        case .fourHours: length = 240
        case .custom: length = max(1, min(525600, minutes))
        case .manual: return nil
        }
        return start.addingTimeInterval(TimeInterval(length * 60))
    }
}

@MainActor final class GrokConnection: ObservableObject {
    @Published private(set) var target: InstalledApplications.Entry?
    @Published private(set) var expires: Date?
    @Published var status = "Disconnected"
    private let channel = LocalBotChannel()
    private var timeout: Task<Void,Never>?
    private weak var owner: VoicePilotCoordinator?
    private let executor = ActionExecutor()

    func start(_ entry: InstalledApplications.Entry, owner: VoicePilotCoordinator, duration: BotDuration, minutes: Int) {
        stop()
        guard !owner.killSwitchLatched, !owner.learning.recording, AXIsProcessTrusted() else {
            status = "Check Accessibility, exit learning mode and clear the kill switch before starting."
            return
        }
        let name = "com.voicepilot.bot." + UUID().uuidString
        do {
            try channel.listen(name: name) { [weak self] command in self?.handle(command) ?? "Error • disconnected" }
            try LibraryFiles.save(name, LocalBotCommand.file)
            self.owner = owner
            target = entry
            setDuration(duration, minutes: minutes)
            status = "Ready for Grok Bot"
        } catch { channel.close(); status = "Couldn’t start local session" }
    }
    func setDuration(_ duration: BotDuration, minutes: Int) {
        guard target != nil else { return }
        timeout?.cancel()
        timeout = nil
        expires = duration.deadline(from: Date(), minutes: minutes)
        guard let deadline = expires else { return }
        timeout = Task { [weak self] in
            while deadline > Date() {
                do { try await Task.sleep(for: .seconds(min(30, max(0, deadline.timeIntervalSinceNow)))) }
                catch { return }
            }
            guard !Task.isCancelled, self?.expires == deadline else { return }
            self?.stop()
        }
    }
    func stop() {
        timeout?.cancel()
        timeout = nil
        expires = nil
        if target != nil { try? FileManager.default.removeItem(at: LocalBotCommand.url) }
        target = nil
        channel.close()
        status = "Disconnected"
    }
    private func handle(_ command: LocalBotCommand) -> String {
        guard let owner, let target, expires.map({ Date() < $0 }) ?? true, !owner.killSwitchLatched else { return "Error • session expired" }
        if command.verb == .stop { Task { self.stop() }; return "Disconnected" }
        if command.verb == .status {
            status = "Local client connected"
            return "Connected to VoicePilot. Target " + target.title + ". Use open, then controls."
        }
        guard !owner.learning.recording, !owner.hasActiveWork, owner.pendingConfirmation == nil, !owner.humanPaused,
              !owner.uxSettings.guideMeEnabled, !AccessibilityReader.protectedAppInFront else { return "Error • paused or busy. Wait for the owner." }
        guard Bundle(url: target.url)?.bundleIdentifier == target.identifier else { return "Error • app changed" }
        if command.verb == .open {
            let options = NSWorkspace.OpenConfiguration()
            options.activates = true
            NSWorkspace.shared.openApplication(at: target.url, configuration: options) { _,_ in }
            return "Requested activation. Verify with controls."
        }
        guard let front = NSWorkspace.shared.frontmostApplication, front.bundleURL == target.url,
              front.bundleIdentifier == target.identifier, !AccessibilityReader().secureFocus() else { return "Error • selected app must be in front with no secure field" }
        switch command.verb {
        case .controls:
            guard let menu = AppMenuReader(), menu.pid == front.processIdentifier else { return "Error • focus changed" }
            let names = ApplicationLibrary.shared.ranked(menu.titles, in: target.url).compactMap(StandardCommand.canonical)
            let buttons = owner.localBotButtons(pid: menu.pid).map(\.0)
            return "Menus: " + names.joined(separator: " | ") + "\nButtons: " + buttons.joined(separator: " | ")
        case .menu:
            guard let title = StandardCommand.canonical(command.label), let menu = AppMenuReader(),
                  menu.pid == front.processIdentifier, menu.perform(title, executor: executor).success else { return "Error • menu unavailable" }
            owner.statusLine = "Local bot • " + title
            return "Selected " + title
        case .point, .click:
            return owner.localBotSelect(command, pid: front.processIdentifier)
        default: return "Error • unsupported action"
        }
    }

    var instructions: String {
        let directory = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/voicepilot-mcp").path
        let home = NSHomeDirectory()
        let path = directory.hasPrefix(home + "/") ? "$HOME" + directory.dropFirst(home.count) : directory
        return """
        Use this Mac’s local terminal for the VoicePilot session. Run "\(path)" --local status and report the result. Wait for my task. For subsequent tasks use that same executable with --local open to activate the authorized app, --local controls to list commands, --local menu 'New Note' or --local point 'New Note' and --local click 'New Note' for listed buttons. Verify after each action. Stop if blocked. Never request keys, read session files or use other computer tools for this connection.
        """
    }
}

struct GrokConnectionView: View {
    let coordinator: VoicePilotCoordinator
    @ObservedObject var link: GrokConnection
    @State private var selection: URL?
    @State private var copied = false
    @AppStorage("localBotDuration") private var duration: BotDuration = .quarter
    @AppStorage("localBotMinutes") private var minutes = 30
    private var validDuration: Bool { duration != .custom || (1...525600).contains(minutes) }
    private var apps: [InstalledApplications.Entry] {
        ApplicationLibrary.shared.index.apps.filter { $0.identifier != Bundle.main.bundleIdentifier && !["com.apple.Passwords","com.apple.keychainaccess"].contains($0.identifier) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Connect Grok Bot", systemImage: "link").font(.title2.bold())
            Text("Choose one app and how long to allow access. Models used directly in VoicePilot have no session timer.").fixedSize(horizontal: false, vertical: true)
            Picker("Allow access to", selection: $selection) {
                Text("Choose an app").tag(URL?.none)
                ForEach(apps, id: \.url) { app in Text(app.title).tag(Optional(app.url)) }
            }.disabled(link.target != nil)
            HStack {
                Picker("Session length", selection: $duration) {
                    ForEach(BotDuration.allCases, id: \.self) { choice in Text(choice.rawValue).tag(choice) }
                }
                if duration == .custom {
                    TextField("Minutes", value: $minutes, format: .number.grouping(.never)).frame(width: 75)
                    Text("minutes")
                }
                if link.target != nil {
                    Button("Apply from Now") { link.setDuration(duration, minutes: minutes) }.disabled(!validDuration)
                }
            }
            if !validDuration { Text("Choose 1 to 525,600 minutes, or Until I disconnect.").foregroundStyle(.orange) }
            Text("Any process running as you can use this session. It can open the selected app, list supported menu and button labels, and invoke those controls. It cannot request screenshots, private text or arbitrary keystrokes through this connection.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                if link.target == nil {
                    Button("Start Session") {
                        if let entry = apps.first(where: { $0.url == selection }) { link.start(entry, owner: coordinator, duration: duration, minutes: minutes); copied = false }
                    }.disabled(selection == nil || !validDuration).buttonStyle(.borderedProminent)
                } else {
                    Button("Disconnect") { link.stop() }
                    if let end = link.expires {
                        Text("Ends " + end.formatted(date: Calendar.current.isDateInToday(end) ? .omitted : .abbreviated, time: .shortened))
                    } else { Text("No timer") }
                }
                Spacer()
                Text(link.status).font(.callout)
            }
            Divider()
            Text("In Grok Bot, choose this Mac in Settings → Computer. Paste the setup message in the bot chat and approve local execution only for this task.")
            HStack {
                Button(copied ? "Copied" : "Copy Setup Message") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(link.instructions, forType: .string)
                }.disabled(link.target == nil)
                Button("Open Grok Bot") {
                    NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/Applications/Grok Bot.app"), configuration: .init())
                }
            }
            Text("Your duration is remembered. Stop or quit VoicePilot to disconnect. Sessions never restart automatically.").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width: 560).fixedSize(horizontal: false, vertical: true)
    }
}
