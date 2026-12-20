import CoreGraphics
import Foundation
import Vision
import VoicePilotCore

@available(macOS 11.0, *)
public enum WindowVisionOCR {
    /// Fast on-device OCR; `imageToLogical` maps Vision bounding-box centers to global logical click points.
    public static func recognize(
        in image: CGImage,
        imageToLogical: @escaping @Sendable (Double, Double) -> LogicalPoint,
        maxLines: Int = 80
    ) async -> [ScreenDSLElement] {
        await withCheckedContinuation { cont in
            let request = VNRecognizeTextRequest { request, _ in
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                var elements: [ScreenDSLElement] = []
                var next = 1
                for obs in observations.prefix(maxLines) {
                    guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { continue }
                    let box = obs.boundingBox
                    let cx = (box.midX) * Double(image.width)
                    let cy = (1.0 - box.midY) * Double(image.height)
                    let logical = imageToLogical(cx, cy)
                    elements.append(
                        ScreenDSLElement(
                            index: next,
                            kind: "ocr",
                            label: text,
                            logicalX: Int(logical.x.rounded()),
                            logicalY: Int(logical.y.rounded()),
                            source: .ocr
                        )
                    )
                    next += 1
                }
                cont.resume(returning: elements)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            if #available(macOS 13.0, *) {
                request.revision = VNRecognizeTextRequestRevision3
            }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                cont.resume(returning: [])
            }
        }
    }

    /// Structured OCR with normalized top-left `[x,y,w,h]` boxes in image space.
    public static func recognizeLayout(in image: CGImage, maxLines: Int = 120) async -> [OCRLayoutLine] {
        await withCheckedContinuation { cont in
            let request = VNRecognizeTextRequest { request, _ in
                let observations = request.results as? [VNRecognizedTextObservation] ?? []
                var lines: [OCRLayoutLine] = []
                for obs in observations.prefix(maxLines) {
                    guard let text = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty else { continue }
                    let box = obs.boundingBox
                    let w = box.width
                    let h = box.height
                    let x = box.minX
                    let y = 1.0 - box.maxY
                    lines.append(OCRLayoutLine(normX: x, normY: y, normW: w, normH: h, text: text))
                }
                cont.resume(returning: lines)
            }
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            if #available(macOS 13.0, *) {
                request.revision = VNRecognizeTextRequestRevision3
            }
            let handler = VNImageRequestHandler(cgImage: image, options: [:])
            do {
                try handler.perform([request])
            } catch {
                cont.resume(returning: [])
            }
        }
    }
}