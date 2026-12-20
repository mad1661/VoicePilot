import AppKit
import SwiftUI
import VoicePilotCore

struct ModelsAndUsageSettingsView: View {
    let coordinator: VoicePilotCoordinator
    @State private var tab = 0
    @State private var editor = ModelEditor()

    var body: some View {
        VStack(spacing: 0) {
            Picker("Settings", selection: $tab) {
                Label("Models", systemImage: "cpu").tag(0)
                Label("Usage", systemImage: "chart.bar").tag(1)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 240).padding(.vertical, 14)
            Divider()
            if tab == 0 { ModelSettingsTab(editor: editor) }
            else { UsageSettingsTab(tracker: coordinator.usageTracker).padding(22) }
        }
        .frame(minWidth: 600, idealWidth: 700, maxWidth: .infinity,
               minHeight: 420, idealHeight: 575, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct ModelSettingsTab: View {
    let editor: ModelEditor

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Model routing").font(.title2.bold())
                        Spacer()
                        Toggle("Fast + Smart", isOn: Binding(get: { editor.routing.useDualRouting }, set: { editor.setDual($0) }))
                            .toggleStyle(.switch).controlSize(.small)
                    }
                    Text(editor.routing.useDualRouting
                         ? "Fast handles quick requests. Smart handles longer, multi-step tasks."
                         : "Use one model for every request that needs planning.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            Text("Route").frame(width: 62, alignment: .leading)
                            Text("Provider").frame(width: 196, alignment: .leading)
                            Text("Model").frame(maxWidth: .infinity, alignment: .leading)
                        }.font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(editor.roles) { role in route(role) }
                    }.padding(15).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    Text("Connections").font(.headline).padding(.top, 3)
                    VStack(spacing: 0) {
                        ForEach(editor.displayedProviders, id: \.self) { preset in
                            if preset != .ollama { Divider() }
                            ProviderConnectionView(editor: editor, preset: preset)
                        }
                    }.padding(.horizontal, 14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
                    Text("Expand a provider to edit its server address or API key. Refresh checks the model list without sending a prompt.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 24).padding(.vertical, 20)
            }
            Divider()
            HStack(spacing: 16) {
                Text(editor.notice.isEmpty ? (editor.ready ? "Changes apply when you save." : "Choose a model for each route.") : editor.notice)
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Save Changes") { editor.save() }
                    .keyboardShortcut("s", modifiers: .command).buttonStyle(.borderedProminent)
                    .disabled(!editor.ready)
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
    }

    private func route(_ role: ModelRole) -> some View {
        let preset = editor.provider(role)
        let list = editor.choices(preset)
        let selected = editor.selectedName(role)
        let loading = editor.connection(preset).request != nil
        return HStack(spacing: 12) {
            Text(role.rawValue).fontWeight(.medium).frame(width: 62, alignment: .leading)
            Picker(role.rawValue + " provider", selection: Binding(get: { editor.provider(role) }, set: { provider in
                editor.selectProvider(provider, for: role)
                if provider == .ollama { Task { await editor.discover(provider, automatic: true) } }
            })) {
                ForEach(ModelProviderPreset.allCases, id: \.self) { p in
                    Text(p == .custom ? "Custom" : p.displayName).tag(p)
                }
            }.labelsHidden().frame(width: 196, alignment: .leading)
            if preset.isLocal {
                let prompt = loading ? "Loading models…" : (list.isEmpty ? "No models available" : "Choose a model")
                Menu {
                    ForEach(list, id: \.self) { name in
                        Button { editor.selectModel(name, for: role) } label: {
                            if selected == name { Label(name, systemImage: "checkmark") }
                            else { Text(name) }
                        }
                    }
                } label: {
                    Text(selected.isEmpty ? prompt : selected).lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .menuStyle(.borderlessButton)
                .padding(.horizontal, 9).frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                .disabled(list.isEmpty || loading)
                .accessibilityLabel(role.rawValue + " model")
                .accessibilityValue(selected.isEmpty ? prompt : selected)
                .help(selected.isEmpty ? prompt : selected)
            } else {
                HStack(spacing: 5) {
                    TextField("Model ID", text: Binding(get: { editor.model(role) }, set: { editor.selectModel($0, for: role) }))
                        .textFieldStyle(.roundedBorder).accessibilityLabel(role.rawValue + " model")
                    if !list.isEmpty {
                        Menu {
                            ForEach(list, id: \.self) { name in
                                Button(name) { editor.selectModel(name, for: role) }
                            }
                        } label: { Image(systemName: "list.bullet") }
                            .frame(width: 48).help("Choose a model").accessibilityLabel("Choose " + role.rawValue + " model")
                    }
                }
            }
        }
    }
}

private struct ProviderConnectionView: View {
    let editor: ModelEditor
    let preset: ModelProviderPreset
    @State private var expanded = false

    var body: some View {
        let draft = editor.connection(preset)
        let loading = draft.request != nil
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 9) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 12)
                        Image(systemName: preset.isLocal ? "desktopcomputer" : "cloud").foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(preset.displayName).fontWeight(.medium)
                            Text(loading ? "Checking models…" : subtitle(draft))
                                .font(.callout).foregroundStyle(draft.failed ? Color.orange : .secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help("Edit connection")
                if preset == .ollama && !editor.providers.contains(.ollama) && !draft.models.isEmpty {
                    Button("Use Ollama") {
                        for role in editor.roles { editor.selectProvider(.ollama, for: role) }
                    }.help("Switch the displayed routes to Ollama, then choose your models")
                }
                if loading { ProgressView().controlSize(.small) }
                Button(preset.isLocal ? "Refresh" : "Test Connection") {
                    Task { await editor.discover(preset) }
                }.disabled(loading)
            }
            if expanded {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Server address").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    TextField("Server address", text: Binding(get: { editor.connection(preset).address },
                                                              set: { editor.edit(preset, address: $0) }))
                    if preset.keychainAccount != nil {
                        Text("API key").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                        SecureField("Leave blank to keep the saved key", text: Binding(get: { editor.connection(preset).key },
                                                                                       set: { editor.edit(preset, key: $0) }))
                    }
                }.textFieldStyle(.roundedBorder).padding(.leading, 22)
            }
        }.padding(.vertical, 13)
        .task { await editor.discover(preset, automatic: true) }
    }

    private func subtitle(_ draft: ModelEditor.Connection) -> String {
        if !draft.message.isEmpty { return draft.message }
        if preset.isLocal { return "Refresh to list models" }
        return "Test to load available models"
    }
}

struct UsageSettingsTab: View {
    let tracker: ModelUsageTracker
    @State private var session = ModelUsageSummary(scope: "session", totalCalls: 0, totalTokens: 0, estimatedCostUSD: 0, avgLatencyMs: 0, localSharePercent: 0, buckets: [])
    @State private var today = ModelUsageSummary(scope: "today", totalCalls: 0, totalTokens: 0, estimatedCostUSD: 0, avgLatencyMs: 0, localSharePercent: 0, buckets: [])
    @State private var allTime = ModelUsageSummary(scope: "all", totalCalls: 0, totalTokens: 0, estimatedCostUSD: 0, avgLatencyMs: 0, localSharePercent: 0, buckets: [])

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            summaryRow("Session", session)
            summaryRow("Today", today)
            summaryRow("All-Time", allTime)
            List(allTime.buckets, id: \.modelID) { b in
                VStack(alignment: .leading) {
                    Text("\(b.provider) / \(b.modelID)").font(.headline)
                    Text("\(b.calls) calls · \(b.totalTokens) tok · est. $\(String(format: "%.4f", b.estimatedCostUSD)) · \(Int(b.avgLatencyMs))ms avg · \(Int(b.localSharePercent))% local")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Export CSV") { exportCSV() }
                Button("Reset Usage", role: .destructive) {
                    tracker.resetAll()
                    reload()
                }
            }
        }
        .onAppear { reload() }
        .onReceive(usageUpdates) { _ in reload() }
    }

    private func summaryRow(_ title: String, _ s: ModelUsageSummary) -> some View {
        HStack {
            Text(title).bold()
            Spacer()
            Text("\(s.totalCalls) calls · \(s.totalTokens) tok · est. $\(String(format: "%.4f", s.estimatedCostUSD)) · \(Int(s.localSharePercent))% local")
                .font(.caption)
        }
    }

    private func reload() {
        session = tracker.sessionSummary()
        today = tracker.todaySummary()
        allTime = tracker.allTimeSummary()
    }

    private func exportCSV() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "voicepilot-usage.csv"
        if panel.runModal() == .OK, let url = panel.url {
            try? tracker.exportCSV().write(to: url, atomically: true, encoding: .utf8)
        }
    }
}