import SwiftUI
import VoicePilotCore

public struct StatusHUDView: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var usage: ModelUsageSummary?

    public init(coordinator: VoicePilotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 9) {
                Image(nsImage: PilotStyle.icon).resizable().frame(width: 42, height: 42)
                VStack(alignment: .leading, spacing: 2) {
                    Text("VoicePilot").font(.system(size: 17, weight: .semibold))
                    Text(coordinator.isListening ? "Microphone on" : "Microphone off")
                        .font(.callout).foregroundStyle(PilotStyle.muted)
                }
                Spacer()
                if coordinator.isListening { VoiceSignal(level: coordinator.micLevel) }
                Button("Stop") { coordinator.stopCurrentTask() }
                    .buttonStyle(.bordered).tint(PilotStyle.red)
            }

            VStack(alignment: .leading, spacing: 7) {
                if !coordinator.liveTranscript.isEmpty {
                    Text(coordinator.liveTranscript).font(.body).foregroundStyle(PilotStyle.muted).lineLimit(2)
                }
                ScrollView {
                    Text(coordinator.statusLine).font(.system(size: 14, weight: .medium))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 54)
            }
            .padding(14)
            .background(.white.opacity(0.065), in: RoundedRectangle(cornerRadius: 14))

            if let pending = coordinator.pendingConfirmation {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Review before continuing", systemImage: "exclamationmark.shield")
                        .foregroundStyle(.orange).font(.headline)
                    ScrollView {
                        Text(SecurityScrubber().scrubSecrets(in: pending.kind.rawValue + "  " +
                             pending.parameters.sorted(by: { $0.key < $1.key }).map { $0.value }.joined(separator: " ")))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 54)
                    HStack {
                        Button("Cancel") { coordinator.stopCurrentTask() }
                        Spacer()
                        Button("Confirm") { coordinator.confirmPending() }.buttonStyle(.borderedProminent)
                    }
                }.padding(12).background(.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }

            HStack {
                Text("Recent activity").font(.headline)
                Spacer()
                if coordinator.ownerMatch > 0 {
                    Label(coordinator.ownerMatch.formatted(.percent.precision(.fractionLength(0))) + " voice match",
                          systemImage: "person.wave.2")
                        .font(.caption).foregroundStyle(PilotStyle.muted)
                }
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(coordinator.actionLog.enumerated()), id: \.offset) { index, line in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: symbol(line))
                                .frame(width: 16).foregroundStyle(index == 0 ? PilotStyle.red : PilotStyle.muted)
                            Text(line.components(separatedBy: " | ").first ?? line)
                                .font(.system(size: 12)).textSelection(.enabled)
                                .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .help(line).padding(.vertical, 8)
                        Divider().opacity(0.35)
                    }
                }
            }.frame(maxHeight: .infinity)
            if let usage {
                HStack {
                    Text("API today").fontWeight(.medium)
                    Spacer()
                    Text("\(usage.totalCalls) calls")
                    Divider().frame(height: 11)
                    Text("\(usage.totalTokens) tokens")
                    Divider().frame(height: 11)
                    Text(usage.estimatedCostUSD.formatted(.currency(code: "USD").precision(.fractionLength(3))) + " est.")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(PilotStyle.muted)
                .padding(.top, 10).overlay(alignment: .top) { Divider() }
            }
        }
        .padding(20).frame(width: 414, height: 500)
        .foregroundStyle(.white).background(PilotStyle.graphite)
        .environment(\.colorScheme, .dark)
        .onAppear { usage = coordinator.usageTracker.apiSummary(.today) }
        .onReceive(usageUpdates) { _ in usage = coordinator.usageTracker.apiSummary(.today) }
    }

    private func symbol(_ line: String) -> String {
        if line.contains("failed") || line.contains("stopped") { return "exclamationmark.triangle" }
        if line.hasPrefix("openURL") { return "globe" }
        if line.hasPrefix("openApp") { return "macwindow" }
        if line.hasPrefix("typeText") { return "keyboard" }
        if line.contains("Listening") { return "waveform" }
        return "cursorarrow"
    }
}

