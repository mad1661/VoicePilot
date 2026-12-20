import XCTest
@testable import VoicePilotCore

final class SafetyPolicyTests: XCTestCase {
    func testSendRequiresConfirmation() {
        let policy = SafetyPolicy.default
        let action = VoiceAction(kind: .clickElement, parameters: ["label": "Send Message"])
        XCTAssertTrue(policy.requiresConfirmation(for: action))
    }

    func testScrollDoesNot() {
        let policy = SafetyPolicy.default
        XCTAssertFalse(policy.requiresConfirmation(for: VoiceAction(kind: .scrollDown)))
    }

    func testSecureField() {
        let policy = SafetyPolicy.default
        XCTAssertTrue(policy.focusedElementRequiresConfirmation(role: "text field", isSecure: true, title: "Password"))
    }
}