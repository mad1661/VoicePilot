import CoreGraphics
import Foundation
import Vision
import VoicePilotCore

@available(macOS 11.0, *)
public enum VisionContourRegions {
    public struct Region: Sendable {
        public var normX: Double
        public var normY: Double
        public var normW: Double
        public var normH: Double
        public var pointCount: Int
    }

    public static func detect(in image: CGImage, maxRegions: Int = 24) async -> [Region] {
        await withCheckedContinuation { cont in
            let request = VNDetectContoursRequest()
            request.contrastAdjustment = 1.0
            request.detectsDarkOnLight = true
            request.maximumImageDimension = 512

            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                cont.resume(returning: [])
                return
            }

            guard let obs = request.results?.first else {
                cont.resume(returning: [])
                return
            }

            var regions: [Region] = []
            let count = min(obs.contourCount, maxRegions * 2)
            for i in 0..<count {
                guard let contour = try? obs.contour(at: i) else { continue }
                let points = contour.normalizedPoints
                guard !points.isEmpty else { continue }
                var minX = 1.0, minY = 1.0, maxX = 0.0, maxY = 0.0
                for p in points {
                    minX = min(minX, Double(p.x))
                    maxX = max(maxX, Double(p.x))
                    minY = min(minY, Double(p.y))
                    maxY = max(maxY, Double(p.y))
                }
                let bw = maxX - minX
                let bh = maxY - minY
                if bw < 0.01 || bh < 0.01 { continue }
                let x = minX
                let y = 1.0 - maxY
                regions.append(
                    Region(
                        normX: x,
                        normY: y,
                        normW: bw,
                        normH: bh,
                        pointCount: contour.pointCount
                    )
                )
            }

            regions.sort { $0.normW * $0.normH > $1.normW * $1.normH }
            cont.resume(returning: Array(regions.prefix(maxRegions)))
        }
    }
}