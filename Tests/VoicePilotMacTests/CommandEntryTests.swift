import XCTest
@testable import VoicePilotMac

final class CommandEntryTests: XCTestCase {
    func testRepeatedReturnClearsTextAndKeepsEditorOpen() throws {
        var entry = CommandEntry()
        entry.setOpen(true)
        for command in ["Open Photoshop", "Next", "Done"] {
            entry.text = "  " + command + " "
            let sent = try XCTUnwrap(entry.submit())
            XCTAssertEqual(sent.command, command)
            XCTAssertEqual(entry.text, "")
            XCTAssertTrue(entry.isOpen)
            XCTAssertTrue(entry.shouldReturnFocus(sent.id, reviewing:false, manualInput:false))
            XCTAssertNil(entry.submit())
        }
    }

    func testLateCompletionDoesNotStealFocus() throws {
        var entry = CommandEntry()
        entry.setOpen(true)
        entry.text = "Next"
        let first = try XCTUnwrap(entry.submit())
        entry.text = "Done"
        let second = try XCTUnwrap(entry.submit())
        XCTAssertFalse(entry.shouldReturnFocus(first.id, reviewing:false, manualInput:false))
        XCTAssertFalse(entry.shouldReturnFocus(second.id, reviewing:true, manualInput:false))
        XCTAssertFalse(entry.shouldReturnFocus(second.id, reviewing:false, manualInput:true))
        entry.setOpen(false)
        entry.setOpen(true)
        XCTAssertFalse(entry.shouldReturnFocus(second.id, reviewing:false, manualInput:false))
    }
}
