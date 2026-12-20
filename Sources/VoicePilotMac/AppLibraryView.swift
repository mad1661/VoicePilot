import SwiftUI
import VoicePilotCore

struct AppLibraryView: View {
    let coordinator: VoicePilotCoordinator
    @ObservedObject var learning: LearningController
    @State private var apps = ApplicationLibrary.shared.index.apps
    @State private var info = ApplicationLibrary.shared.info
    @State private var search = ""
    @State private var selected: URL?
    @State private var phrase = ""
    @State private var app: URL?
    @State private var command = ""
    @AppStorage(ApplicationLibrary.sharing) private var sharing = false

    private var filtered: [InstalledApplications.Entry] {
        guard !search.isEmpty else { return apps }
        return apps.filter { entry in
            let labels = entry.names + entry.details.aliases + entry.details.extensions + Array(entry.details.dictionary.keys) + Array(entry.details.shortcuts.keys)
            return entry.details.summary.localizedCaseInsensitiveContains(search) || labels.contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        TabView {
            HStack(spacing: 0) {
                VStack(alignment: .leading) {
                    TextField("Search apps, formats, actions", text: $search).textFieldStyle(.roundedBorder)
                    List(filtered, id: \.url, selection: $selected) { entry in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path)).resizable().frame(width: 22, height: 22)
                            Text(entry.title).lineLimit(1)
                        }.tag(entry.url)
                    }
                    Text("\(filtered.count) of \(apps.count) installed apps").font(.caption).foregroundStyle(.secondary)
                }.padding(14).frame(width: 252)
                Divider()
                if let item = filtered.first(where: { $0.url == selected }) ?? filtered.first {
                    details(item)
                } else { ContentUnavailableView.search(text: search) }
            }.tabItem { Label("App Index", systemImage: "square.grid.2x2") }
            teach.tabItem { Label(learning.recording ? "Recording…" : "Teach VoicePilot", systemImage: "hand.point.up.left") }
            community.tabItem { Label("Community", systemImage: "globe") }
        }
        .frame(minWidth: 585, maxWidth: .infinity, minHeight: 450, maxHeight: .infinity).padding(16)
        .onReceive(NotificationCenter.default.publisher(for: ApplicationLibrary.changed)) { _ in
            apps = ApplicationLibrary.shared.index.apps
            info = ApplicationLibrary.shared.info
        }
        .onDisappear { learning.discard() }
    }

    private func details(_ entry: InstalledApplications.Entry) -> some View {
        let data = entry.details
        let aliases = Array(Set(entry.names.dropFirst() + data.aliases)).sorted()
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: entry.url.path)).resizable().frame(width: 50, height: 50)
                    VStack(alignment: .leading) {
                        Text(entry.title).font(.title2.bold())
                        Text("Version \(entry.version)").foregroundStyle(.secondary)
                    }
                }
                if !data.summary.isEmpty { Text(data.summary) }
                GroupBox {
                    Text("Try saying “Open \(entry.title)”").frame(maxWidth: .infinity, alignment: .leading).padding(5)
                }
                if !aliases.isEmpty { Text("Also known as " + aliases.joined(separator: ", ")) }
                if !data.extensions.isEmpty { DisclosureGroup("File formats (\(data.extensions.count))") { Text(data.extensions.joined(separator: ", ")) } }
                Divider()
                Text("Learned menu actions").font(.headline)
                let commands = Set(data.shortcuts.keys).union(data.successes.keys).sorted()
                if commands.isEmpty { Text("Switch to this app with Accessibility enabled to learn supported menu actions.").foregroundStyle(.secondary) }
                ForEach(commands, id: \.self) { key in
                    HStack {
                        Text(key)
                        Spacer()
                        if let count = data.successes[key] { Text("Used \(count)×").foregroundStyle(.secondary) }
                        Text(data.shortcuts[key] ?? "").monospaced()
                    }
                }
                if !data.dictionary.isEmpty {
                    DisclosureGroup("Scripting commands (\(data.dictionary.count))") {
                        ForEach(data.dictionary.keys.sorted(), id: \.self) { key in
                            VStack(alignment: .leading) {
                                Text(key).bold()
                                Text(data.dictionary[key] ?? "").foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Text("Scripting commands are reference information only.").font(.caption)
                }
                if !data.objects.isEmpty { DisclosureGroup("Scriptable objects") { Text(data.objects.joined(separator: ", ")) } }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(20)
        }.id(entry.url)
    }

    private var teach: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(learning.recording ? "Learning • Microphone paused" : "Teach a routine").font(.title2.bold())
                Spacer()
                if learning.recording {
                    Button("Stop & Review") { learning.stop() }.buttonStyle(.borderedProminent)
                } else {
                    Button("Start Demonstration") { learning.begin(coordinator) }.disabled(!learning.steps.isEmpty || coordinator.killSwitchLatched)
                }
            }
            Text("Captures app switches and supported menu choices for up to 3 minutes. Keystrokes, document text and clicks on the screen are excluded.").foregroundStyle(.secondary)
            if !learning.message.isEmpty { Text(learning.message).foregroundStyle(Color.accentColor) }
            if !learning.recording {
                HStack {
                    Picker("App", selection: $app) {
                        Text("Choose app").tag(URL?.none)
                        ForEach(apps, id: \.url) { item in Text(item.title).tag(Optional(item.url)) }
                    }
                    Picker("Action", selection: $command) {
                        Text("Open app").tag("")
                        ForEach(StandardCommand.titles.filter(AppMenuCommand.permits), id: \.self) { title in Text(title).tag(title) }
                    }
                    Button("Add Step") {
                        if let entry = apps.first(where: { $0.url == app }) { learning.append(entry.identifier, command.isEmpty ? nil : command) }
                    }.disabled(app == nil || learning.steps.count >= 20)
                }
            }
            if !learning.steps.isEmpty || learning.recording {
                List(learning.steps.indices, id: \.self) { i in
                    let step = learning.steps[i]
                    HStack {
                        let appName = apps.first(where: { $0.identifier == step.bundleID })?.title ?? "Missing app"
                        let action = step.command ?? "Open"
                        Text("\(i + 1).  \(appName)  →  \(action)")
                        Spacer()
                        if !learning.recording { Button("Remove") { learning.removeStep(i) } }
                    }
                }
                HStack {
                    TextField("Phrase, such as “Start my writing session”", text: $phrase).disabled(learning.recording)
                    Button("Discard") { learning.discard(); phrase = "" }
                    Button("Save Routine") { if learning.save(phrase) { phrase = "" } }
                        .disabled(learning.recording || phrase.isEmpty).buttonStyle(.borderedProminent)
                }
            } else {
                Divider()
                Text("Saved on this Mac").font(.headline)
                if learning.routines.isEmpty { Text("Start a demonstration or add a step above.").foregroundStyle(.secondary); Spacer() }
                else {
                    List(learning.routines) { routine in
                        HStack {
                            Text(routine.phrase).bold()
                            Text("\(routine.steps.count) steps").foregroundStyle(.secondary)
                            Spacer()
                            Button("Delete", role: .destructive) { learning.delete(routine.id) }
                        }
                    }
                }
            }
        }.padding(22)
    }

    private var community: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Shared app knowledge").font(.title2.bold())
            Text("\(info.0.formatted()) public app profiles • \(apps.count) installed on this Mac").font(.headline)
            Text("VoicePilot downloads the public Homebrew catalog and shared action counts daily. It checks this Mac for changes every three minutes. The installed app list stays here.")
            HStack {
                Button(info.2 ? "Checking…" : "Refresh Now") { ApplicationLibrary.shared.refresh() }.disabled(info.2)
                Text("Catalog from " + info.1.formatted()).foregroundStyle(.secondary)
                Spacer()
                Link("Homebrew data", destination: URL(string: "https://formulae.brew.sh/docs/api/")!)
            }
            Divider()
            Toggle("Help everyone by sharing standard action counts", isOn: $sharing).toggleStyle(.switch)
            Text("After a successful menu command, send one count per action per day, such as New Window. These counts help rank available commands. App names, phrases, routines, screen content and device IDs are excluded.")
            Text("Counts are public and unverified. Like other internet services, Firebase and Homebrew can see your network address. Your chosen model has separate data settings.").font(.callout).foregroundStyle(.secondary)
            Spacer()
        }.padding(26)
    }
}
