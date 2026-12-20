import XCTest
@testable import VoicePilotCore

final class CaptureCoordinateTransformTests: XCTestCase {
    func testRetinaRoundTrip() {
        // 13" logical 1440×900 @2x → 2880×1800 buffer
        let display = DisplayCaptureContext(
            logicalFrame: LogicalRect(minX: 0, minY: 0, width: 1440, height: 900),
            backingScale: 2
        )
        let native = PixelRect(x: 0, y: 0, width: 2880, height: 1800)
        let geom = CapturePipelineGeometry.make(display: display, nativeCrop: native, maxOutputWidth: 1280)
        XCTAssertEqual(geom.outputSize.width, 1280)
        XCTAssertEqual(geom.outputSize.height, 800)

        let logicalTarget = LogicalPoint(x: 720, y: 450)
        let img = geom.logicalGlobalToImagePoint(logicalTarget)
        let back = geom.imagePointToLogicalGlobal(img)
        XCTAssertEqual(back.x, logicalTarget.x, accuracy: 0.5)
        XCTAssertEqual(back.y, logicalTarget.y, accuracy: 0.5)
    }

    func testWindowCropOffset() {
        let display = DisplayCaptureContext(
            logicalFrame: LogicalRect(minX: 0, minY: 0, width: 1920, height: 1080),
            backingScale: 2
        )
        let crop = PixelRect(x: 400, y: 200, width: 1600, height: 1200)
        let geom = CapturePipelineGeometry.make(display: display, nativeCrop: crop, maxOutputWidth: 1600)
        XCTAssertEqual(geom.outputSize.width, 1600)

        let logical = display.pixelTopLeftToLogicalGlobal(px: 400 + 800, py: 200 + 600)
        let image = geom.logicalGlobalToImagePoint(logical)
        XCTAssertEqual(image.x, 800, accuracy: 1)
        XCTAssertEqual(image.y, 600, accuracy: 1)
    }

    func testSecondaryDisplayOrigin() {
        let display = DisplayCaptureContext(
            logicalFrame: LogicalRect(minX: 1920, minY: 0, width: 1440, height: 900),
            backingScale: 2
        )
        let geom = CapturePipelineGeometry.make(
            display: display,
            nativeCrop: PixelRect(x: 0, y: 0, width: 2880, height: 1800),
            maxOutputWidth: 1280
        )
        let logical = LogicalPoint(x: 1920 + 100, y: 800)
        let img = geom.logicalGlobalToImagePoint(logical)
        let back = geom.imagePointToLogicalGlobal(img)
        XCTAssertEqual(back.x, logical.x, accuracy: 0.6)
        XCTAssertEqual(back.y, logical.y, accuracy: 0.6)
    }

    func testZoomCropNativeRect() {
        let display = DisplayCaptureContext(
            logicalFrame: LogicalRect(minX: 0, minY: 0, width: 1440, height: 900),
            backingScale: 2
        )
        let logicalBox = LogicalRect(minX: 200, minY: 300, width: 120, height: 40)
        let native = VisionZoomCrop.nativeCropRect(logicalBounds: logicalBox, display: display, paddingPixels: 0)
        XCTAssertEqual(native.width, 240)
        XCTAssertEqual(native.height, 80)
    }

    func testFrameFingerprintChanges() {
        var detector = FrameChangeDetector()
        let w = 32, h = 32
        let a = [UInt8](repeating: 10, count: w * h)
        var b = a
        b[w * h - 1] = 255
        let (_, changed1) = detector.observe(samples: a, width: w, height: h)
        XCTAssertTrue(changed1)
        let (_, changed2) = detector.observe(samples: a, width: w, height: h)
        XCTAssertFalse(changed2)
        let (_, changed3) = detector.observe(samples: b, width: w, height: h)
        XCTAssertTrue(changed3)
    }
}