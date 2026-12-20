import XCTest
@testable import VoicePilotCore

final class AdaptiveScreenTests: XCTestCase {
    func testASCIIGridRendererSynthetic() {
        let renderer = ASCIIGridRenderer()
        var samples = [UInt8](repeating: 0, count: 16 * 8)
        for y in 0..<8 {
            for x in 0..<16 {
                samples[y * 16 + x] = UInt8((x + y) * 8)
            }
        }
        let grid = renderer.render(samples: samples, width: 16, height: 8, config: ASCIIGridConfig(columns: 8, rows: 8))
        XCTAssertEqual(grid.columns, 8)
        XCTAssertEqual(grid.rows, 8)
        XCTAssertEqual(grid.lines.count, 8)
        XCTAssertEqual(grid.lines[0].count, 8)
        XCTAssertFalse(grid.regionTags.isEmpty)
    }

    func testASCIIGridDifferRowChanges() {
        let differ = ASCIIGridDiffer()
        let a = ASCIIGridSnapshot(columns: 4, rows: 2, lines: ["....", "####"])
        let b = ASCIIGridSnapshot(columns: 4, rows: 2, lines: ["....", "****"])
        let d = differ.diff(previous: a, current: b, header: "HDR")
        XCTAssertTrue(d.text.contains("~r01:"))
        XCTAssertTrue(d.text.contains("****"))
    }

    func testAdaptiveModeSelector() {
        let selector = AdaptiveScreenModeSelector()
        let rich = AdaptiveScreenSignals(axInteractiveCount: 12)
        XCTAssertEqual(selector.resolve(requested: .auto, signals: rich, perAppOverride: nil), .accessibility)

        let pdf = AdaptiveScreenSignals(axInteractiveCount: 1, ocrLineCount: 20, ocrCharacterCount: 400)
        XCTAssertEqual(selector.resolve(requested: .auto, signals: pdf, perAppOverride: nil), .ocrLayout)

        let game = AdaptiveScreenSignals(axInteractiveCount: 0, visualVariance: 80)
        XCTAssertEqual(selector.resolve(requested: .auto, signals: game, perAppOverride: nil), .asciiSpatial)

        let hybrid = AdaptiveScreenSignals(axInteractiveCount: 5, ocrLineCount: 4, ocrCharacterCount: 80)
        XCTAssertEqual(selector.resolve(requested: .auto, signals: hybrid, perAppOverride: nil), .hybrid)

        let canvas = AdaptiveScreenSignals(axInteractiveCount: 1, ocrCharacterCount: 5, visualVariance: 10)
        XCTAssertEqual(selector.resolve(requested: .auto, signals: canvas, perAppOverride: nil), .objectList)
    }

    func testHybridSerialization() {
        let grid = ASCIIGridSnapshot(columns: 4, rows: 2, lines: ["+---+", "|   |"])
        let composer = HybridScreenComposer()
        let out = composer.compose(
            header: "HDR",
            controlsDSL: "[1] btn \"OK\" @10,20",
            grid: grid,
            labels: [ASCIIPlacedLabel(col: 2, row: 1, text: "OK")],
            previousGrid: nil,
            useGridDiff: false
        )
        XCTAssertTrue(out.text.contains("MODE hybrid"))
        XCTAssertTrue(out.text.contains("CONTROLS"))
        XCTAssertTrue(out.text.contains("@2,1"))
    }

    func testMatrixAssemblerAccessibility() {
        let assembler = MatrixFrameAssembler()
        let nodes = [
            AXCompactNode(index: 0, role: "button", title: "Go", isEnabled: true),
        ]
        let input = MatrixFrameAssembler.Input(
            requestedMode: .accessibility,
            signals: AdaptiveScreenSignals(axInteractiveCount: 10),
            appName: "Test",
            windowTitle: "Win",
            windowSize: (800, 600),
            axNodes: nodes
        )
        let out = assembler.assemble(input)
        XCTAssertEqual(out.resolvedMode, .accessibility)
        XCTAssertTrue(out.textFrame.contains("Go"))
    }
}