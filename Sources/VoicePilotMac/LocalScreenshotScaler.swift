import Foundation
import ImageIO
import CoreGraphics
import VoicePilotCore

/// Shrinks the annotated screenshot sent to local vision models (768px, or 512px for compact windows).
/// Returns the scale (sent / original) so clickPoint coordinates can be mapped back.
enum LocalScreenshotScaler {
    static func scaled(_ shot: PlannerScreenshot) -> (shot: PlannerScreenshot, scale: Double) {
        let plan = LocalScreenshotScaling.plan(imageWidth: shot.imageWidth, imageHeight: shot.imageHeight,
                                               windowWidth: shot.windowWidth, windowHeight: shot.windowHeight)
        guard plan.resized,
              let data = Data(base64Encoded: shot.jpegBase64),
              let src = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil),
              let small = VisionImageProcessing.downscale(image, to: PixelSize(width: plan.width, height: plan.height)),
              let jpeg = VisionImageProcessing.jpegData(from: small, quality: 0.75) else { return (shot, 1) }
        var out = shot
        out.jpegBase64 = jpeg.base64EncodedString()
        out.imageWidth = small.width
        out.imageHeight = small.height
        if shot.windowWidth > 0 { out.backingScale = Double(small.width) / shot.windowWidth }
        return (out, Double(small.width) / Double(shot.imageWidth))
    }
}
