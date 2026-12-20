import XCTest
@testable import VoicePilotMac
import VoicePilotCore

final class InstalledApplicationsTests: XCTestCase {
    func testNestedVersionsAndShortNames() {
        let installed = [2026, 2027].map { year in
            InstalledApplications.Entry(url: URL(fileURLWithPath: "/Applications/Adobe Photoshop \(year)/Adobe Photoshop \(year).app"),
                names: ["Adobe Photoshop \(year)", "Photoshop \(year)"], identifier: "com.adobe.Photoshop", version: String(year - 1999))
        }
        for name in ["Photoshop", "Adobe Photoshop", "photo shop", "Adobe Photoshop 2027"] {
            XCTAssertEqual(InstalledApplications.resolve(name, in: installed), installed[1].url, name)
        }
        XCTAssertEqual(InstalledApplications.resolve("Photoshop 2026", in: installed), installed[0].url)
        XCTAssertNil(InstalledApplications.resolve("shop", in: installed))
        let unrelated = InstalledApplications.Entry(url: URL(fileURLWithPath: "/Other.app"), names: ["Photoshop 2025"], identifier: "other", version: "80")
        XCTAssertNil(InstalledApplications.resolve("Photoshop", in: installed + [unrelated]))
    }

    func testInstalledPhotoshopWhenPresent() throws {
        let path = "/Applications/Adobe Photoshop 2027/Adobe Photoshop 2027.app"
        guard FileManager.default.fileExists(atPath: path) else { throw XCTSkip("No local Photoshop fixture") }
        XCTAssertEqual(ActionExecutor.applicationURL(named: "photoshop")?.path, path)
    }

    func testMenuBasedRouting() {
        let router = FastPathRouter()
        for (speech, title) in [("Start a new note", "New Note"), ("Create a new folder", "New Folder"),
                                 ("Open a new window", "New Window"), ("Could you show the sidebar?", "Show Sidebar"),
                                 ("make me a new project", "New Project"), ("Select all", "Select All")] {
            let action = router.match(transcript: speech)?.action
            XCTAssertEqual(action?.kind, .menuCommand, speech)
            XCTAssertEqual(action?.parameters["label"], title.lowercased())
            XCTAssertEqual(AppMenuCommand.uniqueIndex(title, in: ["Help", title + "…"]), 1)
        }
        XCTAssertNil(AppMenuCommand.uniqueIndex("New Note", in: ["New Note", "New Note…"]))
        XCTAssertNil(AppMenuCommand.uniqueIndex("Delete", in: ["Delete"]))
        XCTAssertNil(router.match(transcript: "Start a new note and type hello"))
        XCTAssertEqual(router.match(transcript: "Open Notes")?.action.kind, .openApp)
        XCTAssertEqual(router.match(transcript: "open a new tab")?.action.kind, .newTab)
        XCTAssertEqual(router.match(transcript: "type start a new note")?.action.kind, .typeText)
    }
}
