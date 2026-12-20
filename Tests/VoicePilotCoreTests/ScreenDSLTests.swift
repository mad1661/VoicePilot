import XCTest
@testable import VoicePilotCore

final class ScreenDSLTests: XCTestCase {
    func testSerializationAndRedaction() {
        let serializer = ScreenDSLSerializer()
        let nodes = [
            AXCompactNode(index: 0, role: "button", title: "New mail", frame: AXFrame(x: 10, y: 100, width: 64, height: 36), isEnabled: true),
            AXCompactNode(
                index: 1, role: "text field", title: "Password", value: "secret", frame: AXFrame(x: 0, y: 0, width: 100, height: 24),
                isSecure: true, isEnabled: true
            ),
        ]
        let snap = serializer.build(appName: "Safari", windowTitle: "Inbox", windowSize: (1440, 900), axNodes: nodes)
        let text = snap.dslText
        XCTAssertTrue(text.contains("APP Safari"))
        XCTAssertTrue(text.contains("[1] btn \"New mail\" @42,118"))
        XCTAssertTrue(text.contains("val=\"[REDACTED]\""))
        XCTAssertFalse(text.contains("secret"))
    }

    func testOCRMergeWhenSparse() {
        let serializer = ScreenDSLSerializer(sparseElementThreshold: 3)
        let ocr = [
            ScreenDSLElement(index: 0, kind: "ocr", label: "Submit", logicalX: 640, logicalY: 420, source: .ocr),
        ]
        let snap = serializer.build(appName: "Canvas", windowTitle: "Draw", windowSize: (800, 600), axNodes: [], ocrLines: ocr)
        XCTAssertEqual(snap.elements.count, 1)
        XCTAssertEqual(snap.elements.first?.kind, "ocr")
        XCTAssertTrue(snap.dslText.contains("ocr \"Submit\""))
    }

    func testRegistryLookup() {
        let snap = ScreenDSLSnapshot(
            header: "APP Test | WIN \"\" | 100x100",
            elements: [ScreenDSLElement(index: 7, kind: "btn", label: "Go", logicalX: 10, logicalY: 20, source: .ax)]
        )
        let reg = ScreenDSLRegistry(snapshot: snap)
        XCTAssertEqual(reg.logicalPoint(forIndex: 7)?.x, 10)
        XCTAssertNil(reg.logicalPoint(forIndex: 1))
    }

    func testParseLineRoundTrip() {
        let line = #"[12] ocr "Submit" @640,420"#
        let el = ScreenDSLRegistry.parseLine(line)
        XCTAssertEqual(el?.index, 12)
        XCTAssertEqual(el?.kind, "ocr")
        XCTAssertEqual(el?.label, "Submit")
    }

    func testDiffGeneration() {
        let differ = ScreenDSLDiffer()
        let old = ScreenDSLSnapshot(
            header: "APP A | WIN \"W\" | 10x10",
            elements: [
                ScreenDSLElement(index: 1, kind: "btn", label: "One", logicalX: 1, logicalY: 2, source: .ax),
                ScreenDSLElement(index: 2, kind: "btn", label: "Two", logicalX: 3, logicalY: 4, source: .ax),
            ]
        )
        var new = old
        new.elements = [
            ScreenDSLElement(index: 1, kind: "btn", label: "One", logicalX: 1, logicalY: 2, source: .ax),
            ScreenDSLElement(index: 2, kind: "btn", label: "Two changed", logicalX: 3, logicalY: 4, source: .ax),
            ScreenDSLElement(index: 3, kind: "link", label: "New", logicalX: 8, logicalY: 9, source: .ax),
        ]
        let delta = differ.diff(previous: old, current: new)
        XCTAssertTrue(delta.contains("- [2]"))
        XCTAssertTrue(delta.contains("+ [2]"))
        XCTAssertTrue(delta.contains("+ [3]"))
    }
}