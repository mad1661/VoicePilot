
import XCTest
@testable import VoicePilotCore

final class LenientPlannerParsingTests: XCTestCase {
    let parser = PlannerJSONParser()

    func testSnakeCaseKindsAndNumericParameters() throws {
        let plan = try parser.parse(#"Here is the plan: {"actions":[{"kind":"click_target","parameters":{"target_id":12}},{"kind":"scroll_down"}]}"#)
        XCTAssertEqual(plan.actions.map(\.kind), [.clickTarget, .scrollDown])
        XCTAssertEqual(plan.actions[0].parameters["targetId"], "12")
    }

    func testFlattenedClickPointAndFencedJSON() throws {
        let plan = try parser.parse("json fence removed\n{\"actions\":[{\"action\":\"click_point\",\"x\":401.5,\"y\":962,\"label\":\"The Chant\"}]}")
        XCTAssertEqual(plan.actions[0].kind, .clickPoint)
        XCTAssertEqual(plan.actions[0].parameters["x"], "401.5")
        XCTAssertEqual(plan.actions[0].parameters["y"], "962")
    }

    func testBareArrayAndSingleActionObject() throws {
        XCTAssertEqual(try parser.parse(#"[{"type":"clickTarget","targetId":3}]"#).actions[0].parameters["targetId"], "3")
        XCTAssertEqual(try parser.parse(#"{"kind":"newTab"}"#).actions[0].kind, .newTab)
    }

    func testBooleanInspectAfterAndStrictBehaviorKept() throws {
        let plan = try parser.parse(#"{"actions":[{"kind":"open_app","parameters":{"name":"Safari"}}],"inspect_after":true}"#)
        XCTAssertEqual(plan.actions[0].kind, .openApp)
        XCTAssertEqual(plan.inspectAfter, true)
        XCTAssertThrowsError(try parser.parse(#"{"actions":[{"kind":"unknown"},{"kind":"pressReturn"}]}"#))
        XCTAssertThrowsError(try parser.parse("I cannot help with that."))
    }
}
