import SwiftUI
import Combine
import VoicePilotCore

/// Cloud calls only. Local speech, shortcuts and screen captures are free.
struct APIUsageButton: View {
    let tracker: ModelUsageTracker
    var compact = false
    @State private var today: ModelUsageSummary?
    @State private var expanded = false

    var body: some View {
        Button { expanded.toggle() } label: {
            if compact {
                HStack(spacing: 4) {
                    Image(systemName: "chart.bar.fill").font(.system(size: 10, weight: .medium))
                    Text(cost(today?.estimatedCostUSD ?? 0))
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(PilotStyle.muted)
                .padding(.horizontal, 6)
                .frame(height: 20)
                .background(.white.opacity(0.07), in: Capsule())
                .contentShape(Capsule())
            } else {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Image(systemName: "chart.bar.fill")
                        Text("API today")
                    }.font(.system(size: 11, weight: .medium)).foregroundStyle(PilotStyle.muted)
                    Text("\(today?.totalCalls ?? 0) calls · \(cost(today?.estimatedCostUSD ?? 0))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                .frame(width: 127, alignment: .leading)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .help("Estimated API cost and token usage for VoicePilot")
        .popover(isPresented: $expanded, arrowEdge: .bottom) {
            APIUsageDetails(tracker: tracker)
        }
        .onAppear { today = tracker.apiSummary(.today) }
        .onReceive(usageUpdates) { _ in today = tracker.apiSummary(.today) }
    }
}

private func cost(_ amount: Double) -> String {
    amount.formatted(.currency(code: "USD").precision(.fractionLength(4)))
}

var usageUpdates: some Publisher<Notification, Never> {
    let center = NotificationCenter.default
    return center.publisher(for: ModelUsageTracker.didChange)
        .merge(with: center.publisher(for: .NSCalendarDayChanged))
        .receive(on: DispatchQueue.main)
}

private struct APIUsageDetails: View {
    let tracker: ModelUsageTracker
    @State private var period = ModelUsageTracker.Period.today
    @State private var summary: ModelUsageSummary?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("VoicePilot API usage").font(.title3.bold())
            Picker("Time period", selection: $period) {
                ForEach(ModelUsageTracker.Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
            if let summary {
                HStack {
                    metric("Calls", summary.totalCalls.formatted())
                    Spacer()
                    metric("Tokens", summary.totalTokens.formatted())
                    Spacer()
                    metric("Est. cost", cost(summary.estimatedCostUSD))
                }
                Divider()
                if summary.buckets.isEmpty {
                    Text("No API calls in this period.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(spacing: 12) {
                            ForEach(summary.buckets, id: \.selfKey) { bucket in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(bucket.modelID).fontWeight(.medium)
                                        Spacer()
                                        Text(cost(bucket.estimatedCostUSD)).monospacedDigit()
                                    }
                                    Text("\(bucket.calls) calls · \(bucket.promptTokens.formatted()) in · \(bucket.completionTokens.formatted()) out")
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }.frame(height: min(CGFloat(summary.buckets.count) * 52, 210))
                }
                Text("Cloud planner calls on this Mac. Local commands are excluded. Costs are estimates.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let count = summary.estimatedCalls, count > 0 {
                    Text("Token counts estimated for \(count) of \(summary.totalCalls) calls.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(18).frame(width: 380)
        .onAppear { reload() }
        .onChange(of: period) { _, _ in reload() }
        .onReceive(usageUpdates) { _ in reload() }
    }

    private func reload() { summary = tracker.apiSummary(period) }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold)).monospacedDigit()
        }
    }
}

private extension ModelUsageBucket {
    var selfKey: String { provider + ":" + modelID }
}
