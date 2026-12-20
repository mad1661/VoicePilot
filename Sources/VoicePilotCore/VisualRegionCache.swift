import Foundation

public struct CachedVisualRegion: Equatable, Sendable {
    public var label: String?
    public var kind: String
    public var confidence: Double

    public init(label: String?, kind: String, confidence: Double) {
        self.label = label
        self.kind = kind
        self.confidence = confidence
    }
}

/// Bounded LRU cache keyed by 64-bit perceptual hashes.
public struct VisualRegionCache: Sendable {
    public var capacity: Int
    private var order: [UInt64] = []
    private var storage: [UInt64: CachedVisualRegion] = [:]
    public private(set) var hits: Int = 0
    public private(set) var misses: Int = 0

    public init(capacity: Int = 256) {
        self.capacity = max(8, capacity)
    }

    public var hitRate: Double {
        let total = hits + misses
        guard total > 0 else { return 0 }
        return Double(hits) / Double(total)
    }

    public mutating func lookup(hash: UInt64) -> CachedVisualRegion? {
        guard let value = storage[hash] else {
            misses += 1
            return nil
        }
        hits += 1
        touch(hash)
        return value
    }

    public mutating func store(hash: UInt64, region: CachedVisualRegion) {
        storage[hash] = region
        touch(hash)
        while storage.count > capacity, let first = order.first {
            order.removeFirst()
            storage.removeValue(forKey: first)
        }
    }

    public static func hash(samples: [UInt8], width: Int, height: Int) -> UInt64 {
        FrameChangeDetector.fingerprint(samples: samples, width: width, height: height, grid: 8).hash
    }

    private mutating func touch(_ hash: UInt64) {
        order.removeAll { $0 == hash }
        order.append(hash)
    }
}