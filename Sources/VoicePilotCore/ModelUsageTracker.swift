import Foundation

public struct ModelUsageStore: Codable, Sendable, Equatable {
    public var events: [ModelUsageEvent]
    public var pricing: ModelPricingTable

    public init(events: [ModelUsageEvent] = [], pricing: ModelPricingTable = ModelPricingTable()) {
        self.events = events
        self.pricing = pricing
    }
}

public final class ModelUsageTracker: @unchecked Sendable {
    public static let didChange = Notification.Name("VoicePilot.usageDidChange")
    private let lock = NSLock()
    private let writeLock = NSLock()
    private var store: ModelUsageStore
    private let fileURL: URL
    private let sessionStart: Date

    public init(fileURL: URL) {
        self.fileURL = fileURL
        self.sessionStart = Date()
        self.store = ModelUsageTracker.load(from: fileURL)
    }

    public convenience init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("VoicePilot", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.init(fileURL: dir.appendingPathComponent("usage.json"))
    }

    public func pricingTable() -> ModelPricingTable {
        lock.lock()
        defer { lock.unlock() }
        return store.pricing
    }

    public func updatePricing(_ pricing: ModelPricingTable) {
        lock.lock()
        store.pricing = pricing
        lock.unlock()
        persist()
    }

    public func record(_ event: ModelUsageEvent) {
        lock.lock()
        store.events.append(event)
        lock.unlock()
        persist()
    }

    public func record(
        provider: String,
        modelID: String,
        callKind: ModelCallKind,
        promptTokens: Int,
        completionTokens: Int,
        tokensEstimated: Bool,
        usedScreenDSL: Bool,
        usedScreenshot: Bool,
        latencyMs: Int,
        isLocal: Bool,
        cacheRead: Int = 0,
        cacheWrite: Int = 0
    ) {
        let pricing = pricingTable()
        let cost = pricing.estimatedCostUSD(
            provider: provider,
            modelID: modelID,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            isLocal: isLocal,
            cacheRead: cacheRead,
            cacheWrite: cacheWrite
        )
        let total = max(promptTokens + completionTokens, promptTokens)
        var event = ModelUsageEvent(
            provider: provider,
            modelID: modelID,
            callKind: callKind,
            promptTokens: promptTokens,
            completionTokens: completionTokens,
            totalTokens: total,
            tokensEstimated: tokensEstimated,
            usedScreenDSL: usedScreenDSL,
            usedScreenshot: usedScreenshot,
            latencyMs: latencyMs,
            estimatedCostUSD: cost,
            isLocal: isLocal
        )
        event.cacheReadTokens = cacheRead
        event.cacheWriteTokens = cacheWrite
        record(event)
    }

    public func resetAll() {
        lock.lock()
        store.events = []
        lock.unlock()
        persist()
    }

    public enum Period: String, CaseIterable, Sendable {
        case session = "Session", today = "Today", month = "This month", all = "All time"
    }

    public func apiSummary(_ period: Period, now: Date = Date(), calendar: Calendar = .current) -> ModelUsageSummary {
        let start: Date
        switch period {
        case .session: start = sessionStart
        case .today: start = calendar.startOfDay(for: now)
        case .month: start = calendar.dateInterval(of: .month, for: now)?.start ?? calendar.startOfDay(for: now)
        case .all: start = .distantPast
        }
        return summarize(filter: { !$0.isLocal && $0.timestamp >= start && $0.timestamp <= now }, scope: period.rawValue)
    }

    public func sessionSummary() -> ModelUsageSummary {
        summarize(filter: { $0.timestamp >= sessionStart }, scope: "session")
    }

    public func todaySummary(calendar: Calendar = .current) -> ModelUsageSummary {
        let start = calendar.startOfDay(for: Date())
        return summarize(filter: { $0.timestamp >= start }, scope: "today")
    }

    public func allTimeSummary() -> ModelUsageSummary {
        summarize(filter: { _ in true }, scope: "all-time")
    }

    public func exportCSV() -> String {
        lock.lock()
        let events = store.events
        lock.unlock()
        var lines = ["timestamp,provider,model,call_kind,prompt_tokens,completion_tokens,total_tokens,estimated_cost_usd,latency_ms,is_local,used_screen_dsl,used_screenshot,tokens_estimated,cache_read_tokens,cache_write_tokens"]
        let iso = ISO8601DateFormatter()
        for e in events {
            lines.append([
                iso.string(from: e.timestamp),
                csv(e.provider),
                csv(e.modelID),
                e.callKind.rawValue,
                "\(e.promptTokens)",
                "\(e.completionTokens)",
                "\(e.totalTokens)",
                String(format: "%.6f", e.estimatedCostUSD),
                "\(e.latencyMs)",
                e.isLocal ? "true" : "false",
                e.usedScreenDSL ? "true" : "false",
                e.usedScreenshot ? "true" : "false",
                e.tokensEstimated ? "true" : "false",
                e.cacheReadTokens.map(String.init) ?? "",
                e.cacheWriteTokens.map(String.init) ?? "",
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    private func summarize(filter: (ModelUsageEvent) -> Bool, scope: String) -> ModelUsageSummary {
        lock.lock()
        let events = store.events.filter(filter)
        lock.unlock()
        var bucketMap: [String: ModelUsageBucket] = [:]
        for e in events {
            let key = "\(e.provider)|\(e.modelID)"
            var b = bucketMap[key] ?? ModelUsageBucket(
                provider: e.provider,
                modelID: e.modelID,
                calls: 0,
                promptTokens: 0,
                completionTokens: 0,
                totalTokens: 0,
                estimatedCostUSD: 0,
                avgLatencyMs: 0,
                localCalls: 0,
                cloudCalls: 0
            )
            b.calls += 1
            b.promptTokens += e.promptTokens
            b.completionTokens += e.completionTokens
            b.totalTokens += e.totalTokens
            b.estimatedCostUSD += e.estimatedCostUSD
            b.avgLatencyMs += Double(e.latencyMs)
            if e.isLocal { b.localCalls += 1 } else { b.cloudCalls += 1 }
            bucketMap[key] = b
        }
        var buckets = Array(bucketMap.values)
        for i in 0..<buckets.count where buckets[i].calls > 0 {
            buckets[i].avgLatencyMs /= Double(buckets[i].calls)
        }
        buckets.sort { $0.estimatedCostUSD > $1.estimatedCostUSD }
        let totalCalls = events.count
        let totalTokens = events.reduce(0) { $0 + $1.totalTokens }
        let cost = events.reduce(0.0) { $0 + $1.estimatedCostUSD }
        let avgLat = totalCalls > 0 ? Double(events.reduce(0) { $0 + $1.latencyMs }) / Double(totalCalls) : 0
        let local = events.filter(\.isLocal).count
        let localPct = totalCalls > 0 ? 100.0 * Double(local) / Double(totalCalls) : 0
        var summary = ModelUsageSummary(
            scope: scope,
            totalCalls: totalCalls,
            totalTokens: totalTokens,
            estimatedCostUSD: cost,
            avgLatencyMs: avgLat,
            localSharePercent: localPct,
            buckets: buckets
        )
        summary.estimatedCalls = events.filter(\.tokensEstimated).count
        return summary
    }

    private func persist() {
        // Concurrent planner and follow-up requests may finish out of order.
        writeLock.lock()
        defer {
            writeLock.unlock()
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
        lock.lock()
        let snapshot = store
        lock.unlock()
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func load(from url: URL) -> ModelUsageStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(ModelUsageStore.self, from: data) else {
            return ModelUsageStore()
        }
        return store
    }

    private func csv(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }
}