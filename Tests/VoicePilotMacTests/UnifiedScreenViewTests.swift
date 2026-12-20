import XCTest
import CoreGraphics
@testable import VoicePilotMac
import VoicePilotCore

final class UnifiedScreenViewTests: XCTestCase {
    func testSetOfMarksAnnotationProducesValidJPEGWithExpectedDimensions() throws {
        let width = 640
        let height = 400
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(red: 0.15, green: 0.15, blue: 0.18, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let baseImage = try XCTUnwrap(ctx.makeImage())

        let targets = [
            FusedTarget(
                id: 1, label: "Close", role: "closeButton", source: .ax,
                screenRect: FusedRect(x: 600, y: 12, width: 24, height: 24),
                imageRect: FusedRect(x: 600, y: 12, width: 24, height: 24),
                isPopup: true, isCloseButton: true, axIndex: 0
            ),
            FusedTarget(
                id: 2, label: "Next", role: "button", source: .axAndOCR,
                screenRect: FusedRect(x: 520, y: 340, width: 80, height: 32),
                imageRect: FusedRect(x: 520, y: 340, width: 80, height: 32),
                isPopup: true, isCloseButton: false, axIndex: 1
            ),
            FusedTarget(
                id: 3, label: "Learn More", role: "text", source: .ocr,
                screenRect: FusedRect(x: 380, y: 345, width: 100, height: 22),
                imageRect: FusedRect(x: 380, y: 345, width: 100, height: 22),
                isPopup: false, isCloseButton: false, axIndex: nil
            )
        ]

        let annotated = try XCTUnwrap(UnifiedScreenView.annotateImage(baseImage, targets: targets))
        XCTAssertEqual(annotated.width, width)
        XCTAssertEqual(annotated.height, height)

        let jpeg = try XCTUnwrap(VisionImageProcessing.jpegData(from: annotated, quality: 0.72))
        XCTAssertGreaterThan(jpeg.count, 1000)
        // JPEG magic bytes FF D8
        XCTAssertEqual(jpeg[0], 0xFF)
        XCTAssertEqual(jpeg[1], 0xD8)

        // Verify target lookup on UnifiedScreenView
        let shot = PlannerScreenshot(
            jpegBase64: jpeg.base64EncodedString(),
            imageWidth: width, imageHeight: height,
            windowOriginX: 0, windowOriginY: 0,
            windowWidth: Double(width), windowHeight: Double(height),
            backingScale: 1.0
        )
        let view = UnifiedScreenView(
            targets: targets,
            axElements: [],
            screenshot: shot,
            window: DialogVision.Window(id: 1, pid: 100, rect: CGRect(x: 0, y: 0, width: width, height: height)),
            visualHash: DialogVision.visualHash(of: annotated),
            tableText: UnifiedScreenFusion.renderTable(targets),
            captureMs: 45
        )
        XCTAssertEqual(view.target(id: 2)?.label, "Next")
        XCTAssertNil(view.target(id: 99))
    }
}
