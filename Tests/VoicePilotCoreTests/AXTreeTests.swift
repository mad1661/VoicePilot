import XCTest
@testable import VoicePilotCore

final class AXTreeTests: XCTestCase {
    func testCompactAndFind() throws {
        let tree = AXCompactTree(
            appName: "Safari",
            roots: [
                AXCompactNode(index: 0, role: "group", title: "container", children: [
                    AXCompactNode(index: 0, role: "button", title: "Submit", isEnabled: true),
                    AXCompactNode(index: 0, role: "text field", title: "Search", isSecure: true, isEnabled: true),
                ]),
            ]
        )
        let compactor = AXTreeCompactor()
        let compact = compactor.compact(tree: tree)
        XCTAssertEqual(compact.roots.count, 2)
        let idx = compactor.findBestIndex(forLabel: "submit", in: compact)
        XCTAssertEqual(idx, 0)
        let json = try compactor.serializeJSON(compact)
        XCTAssertTrue(json.contains("Safari"))
    }
}