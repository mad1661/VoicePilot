import XCTest
import VoicePilotCore

final class ButtonRequestTests: XCTestCase {
    func testFastLabelsAndExcludedPhrases() throws {
        for prompt in ["Next","Next.","Please click on the Next button","press Next please","go to next"] {
            let request = try XCTUnwrap(ButtonRequest(prompt),prompt)
            XCTAssertTrue(request.matches("Next"),prompt)
            XCTAssertLessThanOrEqual(FastPathRouter().pauseMilliseconds(for:prompt),400,prompt)
        }
        for text in ["type Next","Stop","Next tab","next and then continue","Click next unless disabled",
                     "Click the Delete button", "Buy now","Allow","Send","Authorize","Install"] {
            XCTAssertNotEqual(ButtonRequest(text)?.canPressDirectly,true,text)
        }
    }
    func testInspectionOnlyForTransitions() throws {
        for kind in ["clickElement","menuCommand","openApp","typeText","noop","stop"] {
            let plan = try PlannerJSONParser().parse(#"{"actions":[{"kind":"\#(kind)"}],"inspectAfter":true}"#)
            XCTAssertEqual(plan.mayInspectChange,["clickElement","menuCommand","openApp"].contains(kind))
        }
        XCTAssertFalse(try PlannerJSONParser().parse(#"{"actions":[{"kind":"clickElement"}]}"#).mayInspectChange)
    }
}
