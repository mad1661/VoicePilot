import XCTest
import VoicePilotCore
@testable import VoicePilotMac

final class SecureFieldGuardTests: XCTestCase {
    func testClicksReturnNavigationAndShortcutsAllowedWhilePasswordFieldFocused() {
        for kind: VoiceAction.Kind in [.clickElement, .clickTarget, .clickPoint, .doubleClick, .pressReturn,
                                       .menuCommand, .hotkey, .openURL, .switchApp, .openApp, .newTab, .closeTab,
                                       .scrollDown, .copy, .undo] {
            XCTAssertTrue(SecureFieldPolicy.allowsAction(kind, secureFieldFocused: true), "\(kind) should be allowed")
        }
    }

    func testTextEntryIntoSecureFieldStaysBlocked() {
        for kind: VoiceAction.Kind in [.typeText, .dictateText, .paste] {
            XCTAssertFalse(SecureFieldPolicy.allowsAction(kind, secureFieldFocused: true), "\(kind) must stay blocked")
            XCTAssertTrue(SecureFieldPolicy.allowsAction(kind, secureFieldFocused: false), "\(kind) allowed in normal fields")
        }
    }

    func testButtonResolversNoLongerRefuseOnSecureFocus() throws {
        let src = try String(contentsOfFile: #filePath.replacingOccurrences(of: "Tests/VoicePilotMacTests/SecureFieldGuardTests.swift", with: "Sources/VoicePilotMac/ButtonControl.swift"), encoding: .utf8)
        XCTAssertFalse(src.contains("secureFocus"), "button click resolution must not be blocked by a focused password field")
    }
}
