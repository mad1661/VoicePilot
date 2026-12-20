import Foundation

public struct ASCIIGridConfig: Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var includeRegionTags: Bool

    public init(columns: Int = 80, rows: Int = 40, includeRegionTags: Bool = true) {
        self.columns = max(8, columns)
        self.rows = max(8, rows)
        self.includeRegionTags = includeRegionTags
    }

    public static let `default` = ASCIIGridConfig(columns: 80, rows: 40)
}

public struct ASCIIGridSnapshot: Codable, Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    public var lines: [String]
    public var regionTags: [String]

    public init(columns: Int, rows: Int, lines: [String], regionTags: [String] = []) {
        self.columns = columns
        self.rows = rows
        self.lines = lines
        self.regionTags = regionTags
    }
}

/// Fast luminance + edge grid renderer for spatial “Matrix” frames.
public struct ASCIIGridRenderer: Sendable {
    private static let ramp: [Character] = Array(" .:-=+*#%@")

    public init() {}

    public func render(samples: [UInt8], width: Int, height: Int, config: ASCIIGridConfig = .default) -> ASCIIGridSnapshot {
        guard width > 0, height > 0, samples.count >= width * height else {
            return ASCIIGridSnapshot(columns: config.columns, rows: config.rows, lines: [])
        }

        var grid = [UInt8](repeating: 0, count: config.columns * config.rows)
        var edge = [UInt8](repeating: 0, count: config.columns * config.rows)

        for row in 0..<config.rows {
            let y0 = row * height / config.rows
            let y1 = max(y0 + 1, (row + 1) * height / config.rows)
            for col in 0..<config.columns {
                let x0 = col * width / config.columns
                let x1 = max(x0 + 1, (col + 1) * width / config.columns)
                var sum = 0
                var count = 0
                var gx = 0
                var gy = 0
                for y in y0..<y1 {
                    for x in x0..<x1 {
                        let idx = y * width + x
                        let v = Int(samples[idx])
                        sum += v
                        count += 1
                        if x + 1 < x1 {
                            let r = Int(samples[y * width + (x + 1)])
                            gx += abs(v - r)
                        }
                        if y + 1 < y1 {
                            let d = Int(samples[(y + 1) * width + x])
                            gy += abs(v - d)
                        }
                    }
                }
                let avg = count > 0 ? UInt8(min(255, sum / count)) : 0
                let e = count > 0 ? UInt8(min(255, (gx + gy) / max(1, count))) : 0
                let cell = row * config.columns + col
                grid[cell] = avg
                edge[cell] = e
            }
        }

        var lines: [String] = []
        lines.reserveCapacity(config.rows)
        for row in 0..<config.rows {
            var chars = ""
            chars.reserveCapacity(config.columns)
            for col in 0..<config.columns {
                let cell = row * config.columns + col
                let lum = grid[cell]
                let ed = edge[cell]
                let pick: Character
                if ed > 48 {
                    pick = "#"
                } else {
                    let rampIdx = Int(Double(lum) / 255.0 * Double(Self.ramp.count - 1))
                    pick = Self.ramp[min(Self.ramp.count - 1, max(0, rampIdx))]
                }
                chars.append(pick)
            }
            lines.append(chars)
        }

        let tags = config.includeRegionTags ? Self.regionTags(from: grid, columns: config.columns, rows: config.rows) : []
        return ASCIIGridSnapshot(columns: config.columns, rows: config.rows, lines: lines, regionTags: tags)
    }

    /// Population variance of luminance samples (0…255 scale).
    public static func visualVariance(samples: [UInt8]) -> Double {
        guard !samples.isEmpty else { return 0 }
        let mean = Double(samples.reduce(0) { $0 + Int($1) }) / Double(samples.count)
        let varSum = samples.reduce(0.0) { $0 + pow(Double($1) - mean, 2) }
        return varSum / Double(samples.count)
    }

    public func mapImagePointToGrid(
        imageX: Double,
        imageY: Double,
        imageWidth: Int,
        imageHeight: Int,
        config: ASCIIGridConfig
    ) -> (col: Int, row: Int) {
        guard imageWidth > 0, imageHeight > 0 else { return (0, 0) }
        let col = min(config.columns - 1, max(0, Int((imageX / Double(imageWidth)) * Double(config.columns))))
        let row = min(config.rows - 1, max(0, Int((imageY / Double(imageHeight)) * Double(config.rows))))
        return (col, row)
    }

    private static func regionTags(from grid: [UInt8], columns: Int, rows: Int) -> [String] {
        func quadrant(_ c0: Int, _ c1: Int, _ r0: Int, _ r1: Int) -> String {
            var sum = 0
            var n = 0
            for r in r0..<r1 {
                for c in c0..<c1 {
                    sum += Int(grid[r * columns + c])
                    n += 1
                }
            }
            guard n > 0 else { return "empty" }
            let avg = Double(sum) / Double(n)
            if avg < 64 { return "dark" }
            if avg > 192 { return "bright" }
            return "mid"
        }
        let hc = columns / 2
        let hr = rows / 2
        return [
            "TL:\(quadrant(0, hc, 0, hr))",
            "TR:\(quadrant(hc, columns, 0, hr))",
            "BL:\(quadrant(0, hc, hr, rows))",
            "BR:\(quadrant(hc, columns, hr, rows))",
        ]
    }
}