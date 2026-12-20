import SwiftUI
import VoicePilotCore

public struct MatrixInspectorView: View {
    @ObservedObject var coordinator: VoicePilotCoordinator
    @State private var modeSelection: VisualRepresentationMode = .auto
    @State private var detailSelection: DetailLevel = .standard
    @State private var tierSelection: PlannerModelTier = .smart
    @State private var frameText: String = ""
    @State private var resolvedMode: String = "—"
    @State private var streamBadge: String = "—"
    @State private var byteEstimate: Int = 0
    @State private var tokenEstimate: Int = 0
    @State private var cacheHitRate: Double = 0
    @State private var isRefreshing = false

    public init(coordinator: VoicePilotCoordinator) {
        self.coordinator = coordinator
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Matrix View")
                .font(.title3)
            Text("Speed & Accuracy world model (stable IDs, I/P-frames, object list, cache).")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Text("Mode")
                Picker("", selection: $modeSelection) {
                    ForEach(VisualRepresentationMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)

                Text("Detail")
                Picker("", selection: $detailSelection) {
                    ForEach(DetailLevel.allCases, id: \.self) { level in
                        Text(level.displayName).tag(level)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 140)
            }

            HStack {
                Text("Planner tier")
                Picker("", selection: $tierSelection) {
                    Text("Fast").tag(PlannerModelTier.fast)
                    Text("Smart").tag(PlannerModelTier.smart)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)
                Spacer()
                Button(isRefreshing ? "Refreshing…" : "Refresh") {
                    Task { await refresh() }
                }
                .disabled(isRefreshing)
            }

            HStack(spacing: 16) {
                stat("Resolved", resolvedMode)
                stat("Stream", streamBadge)
                stat("Bytes", "\(byteEstimate)")
                stat("Tokens", "\(tokenEstimate)")
                stat("Cache hit", String(format: "%.0f%%", cacheHitRate * 100))
            }
            .font(.caption)

            TextEditor(text: $frameText)
                .font(.system(.caption, design: .monospaced))
                .scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
        }
        .padding()
        .onAppear {
            modeSelection = MatrixModeSettingsStore.inspectorOverride()
            Task { await refresh() }
        }
        .onChange(of: modeSelection) { _, newValue in
            MatrixModeSettingsStore.setInspectorOverride(newValue)
            Task { await refresh() }
        }
        .onChange(of: detailSelection) { _, _ in Task { await refresh() } }
        .onChange(of: tierSelection) { _, _ in Task { await refresh() } }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            Text(value).fontWeight(.medium)
        }
    }

    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let params = ScreenDSLQueryParams(
                mode: .full,
                includeOCRFallback: true,
                representationMode: modeSelection,
                detailLevel: detailSelection,
                plannerTier: tierSelection
            )
            let result = try await coordinator.refreshMatrixInspector(params: params, modeOverride: modeSelection)
            frameText = result.dsl
            resolvedMode = result.representationMode
            byteEstimate = result.byteEstimate
            tokenEstimate = result.tokenEstimate
            cacheHitRate = result.cacheHitRate
            if result.worldStreamKind == WorldStreamKind.keyframe.rawValue {
                streamBadge = "KEYFRAME seq=\(result.worldSequence)"
            } else {
                let base = result.worldBaseSequence.map { "\($0)" } ?? "?"
                streamBadge = "DELTA seq=\(result.worldSequence) base=\(base)"
            }
        } catch {
            frameText = "Error: \(error.localizedDescription)"
        }
    }
}