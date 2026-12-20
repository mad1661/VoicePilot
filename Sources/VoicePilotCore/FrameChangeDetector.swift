import Foundation

public struct FrameFingerprint: Equatable, Sendable {
    public var hash: UInt64
}

/// Lightweight 8×8 average-hash diff to skip unchanged vision frames.
public struct FrameChangeDetector: Sendable {
  private let grid = 8
    public private(set) var lastFingerprint: FrameFingerprint?

    public init() {}

    /// `samples` are luminance values (0…255), length must be width*height.
    public mutating func observe(samples: [UInt8], width: Int, height: Int) -> (fingerprint: FrameFingerprint, changed: Bool) {
        let fp = Self.fingerprint(samples: samples, width: width, height: height, grid: grid)
        let changed: Bool
        if let last = lastFingerprint {
            changed = last.hash != fp.hash
        } else {
            changed = true
        }
        if changed { lastFingerprint = fp }
        return (fp, changed)
    }

    public mutating func reset() {
        lastFingerprint = nil
    }

    public static func fingerprint(samples: [UInt8], width: Int, height: Int, grid: Int = 8) -> FrameFingerprint {
        guard width > 0, height > 0, samples.count >= width * height, grid > 0 else {
            return FrameFingerprint(hash: 0)
        }
        var cells = [Double](repeating: 0, count: grid * grid)
        var counts = [Int](repeating: 0, count: grid * grid)
        for y in 0..<height {
            for x in 0..<width {
                let gx = min(grid - 1, x * grid / width)
                let gy = min(grid - 1, y * grid / height)
                let idx = gy * grid + gx
                cells[idx] += Double(samples[y * width + x])
                counts[idx] += 1
            }
        }
        let avg = cells.enumerated().map { i, sum in
            counts[i] > 0 ? sum / Double(counts[i]) : 0
        }
        let mean = avg.reduce(0, +) / Double(avg.count)
        var hash: UInt64 = 0
        for (i, v) in avg.enumerated() {
            if v >= mean { hash |= (1 << UInt64(i)) }
        }
        return FrameFingerprint(hash: hash)
    }
}

public struct VisionCaptureFrame: Equatable, Sendable {
    public var jpegData: Data?
    public var skippedDuplicate: Bool
    public var geometry: CapturePipelineGeometry
    public var fingerprint: FrameFingerprint?

    public init(jpegData: Data?, skippedDuplicate: Bool, geometry: CapturePipelineGeometry, fingerprint: FrameFingerprint?) {
        self.jpegData = jpegData
        self.skippedDuplicate = skippedDuplicate
        self.geometry = geometry
        self.fingerprint = fingerprint
    }

    public func mapVisionClick(imageX: Double, imageY: Double) -> LogicalPoint {
        geometry.imagePointToLogicalGlobal(LogicalPoint(x: imageX, y: imageY))
    }
}