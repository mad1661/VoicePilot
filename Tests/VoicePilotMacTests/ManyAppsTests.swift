import XCTest
import VoicePilotCore
@testable import VoicePilotMac

final class ManyAppsTests: XCTestCase {
    func testAppAndActionAcrossApplications() throws {
        let cases = [
            ("Notes","com.apple.Notes","Open Notes and create a new note saying Hello world","New Note"),
            ("Finder","com.apple.finder","make a new folder in Finder","New Folder"),
            ("Adobe Photoshop 2027","com.adobe.Photoshop","open Photoshop and create a new layer","New Layer"),
            ("Safari","com.apple.Safari","Open Safari and make a new tab","New Tab"),
            ("Google Chrome","com.google.Chrome","open chrome and start a new window","New Window"),
            ("TextEdit","com.apple.TextEdit","In TextEdit start a new document","New Document"),
            ("Keynote","com.apple.iWork.Keynote","make a new presentation in Keynote","New Presentation"),
            ("Pages","com.apple.iWork.Pages","in Pages make a new document","New Document"),
            ("Numbers","com.apple.iWork.Numbers","in Numbers add a new sheet","New Sheet"),
            ("Preview","com.apple.Preview","open Preview and show the sidebar","Show Sidebar"),
            ("Microsoft Excel","com.microsoft.Excel","In Excel make a new workbook","New Workbook"),
            ("Calendar","com.apple.iCal","in Calendar start a new event","New Event"),
            ("Reminders","com.apple.reminders","In Reminders start a new reminder","New Reminder"),
            ("Xcode","com.apple.dt.Xcode","in Xcode make a new project","New Project"),
            ("Adobe Illustrator 2027","com.adobe.illustrator","in Illustrator make a new document","New Document")
        ]
        let index = InstalledApplications.Index(cases.map { name,id,_,_ in
            .init(url: URL(fileURLWithPath:"/Applications/\(name).app"),names:[name],identifier:id,version:"1")
        })
        for (_,id,query,title) in cases {
            let task = try XCTUnwrap(AppTask.parse(query,in:index),query)
            XCTAssertEqual(task.entry.identifier,id,query)
            XCTAssertEqual(task.title,title,query)
        }
        XCTAssertNil(AppTask.parse("open Safari and make a new workbook",in:index))
    }

    func testOnlyUseNewInCorrespondingApps() {
        let menus = ["New…","Show Toolbar"]
        XCTAssertEqual(AppMenuReader.index(for:"New Workbook",in:menus,bundleID:"com.microsoft.Excel"),0)
        XCTAssertEqual(AppMenuReader.index(for:"New Document",in:menus,bundleID:"com.apple.TextEdit"),0)
        XCTAssertNil(AppMenuReader.index(for:"New Layer",in:menus,bundleID:"com.adobe.Photoshop"))
        XCTAssertNil(AppMenuReader.index(for:"New Note",in:menus,bundleID:"com.apple.Notes"))
        XCTAssertNil(AppMenuReader.index(for:"New Document",in:menus+["New"],bundleID:"com.apple.TextEdit"))
        XCTAssertEqual(AppMenuReader.index(for:"New Document",in:menus+["New Document"],bundleID:"com.apple.TextEdit"),2)
        XCTAssertEqual(AppMenuReader.subcommand(parent:"new",child:"Layer…"),"New Layer")
        XCTAssertEqual(AppMenuReader.subcommand(parent:"insert",child:"Table"),"Insert Table")
        XCTAssertNil(AppMenuReader.subcommand(parent:"new",child:"From private file"))
    }
}

@MainActor final class LocalPlannerScenarios: XCTestCase {
    // Optional integration run with a local model. No live windows, saved provider keys or actions.
    func testLocalPlannerWithSampleWindows() async throws {
        guard let model = ProcessInfo.processInfo.environment["VOICEPILOT_TEST_OLLAMA_MODEL"], !model.isEmpty else {
            throw XCTSkip("Set VOICEPILOT_TEST_OLLAMA_MODEL to run local integration scenarios")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let planner = TrackedHTTPPlannerBackend(config:.init(preset:.ollama,baseURL:"http://127.0.0.1:11434/v1"),
            apiKey:nil,modelID:model,tracker:.init(fileURL:folder.appendingPathComponent("usage.json")))
        let goal = "Move through the tutorial until you get to Done, then press Done"
        let cases = [
            ("Photoshop","Next",["Next","Learn more"],"Next",false),
            ("Photoshop",goal,["Next","Learn more"],"Next",true),
            ("Photoshop",goal,["Back","Done"],"Done",false),
            ("Safari","show me the rest of the results",["Show more","Help"],"Show more",false),
            ("Notes","start a new note",["New Note","Search"],"New Note",false),
            ("Calculator","press the number seven",["6","7","8"],"7",false),
            ("Preview","make this larger",["Zoom In","Zoom Out"],"Zoom In",false),
            ("Finder","can you bring up the info for this?",["Get Info","Share"],"Get Info",false),
            ("TextEdit","make the selection bold",["Bold","Italic"],"Bold",false),
            ("Keynote","add another slide",["Add Slide","Play"],"Add Slide",false),
            ("Numbers","add a table",["Table","Chart"],"Table",false),
            ("Pages","insert a shape",["Shape","Media"],"Shape",false),
            ("Chrome","close that pop up for now",["Not Now","Subscribe"],"Not Now",false)
        ]
        for (app,command,labels,expected,inspect) in cases {
            let tree = AXCompactTree(appName:app,roots:labels.enumerated().map {
                .init(index:$0.offset,role:"button",title:$0.element)
            })
            let request = PlannerRequest(spokenCommand:command,frontmostApp:app,compactAXJSON:try AXTreeCompactor().serializeJSON(tree),
                recentHistory:expected == "Done" ? "Selected button Next\nFresh screen. Continue only the unfinished part of the request." : nil)
            let plan = try await planner.plan(request:request)
            XCTAssertEqual(plan.actions.count,1,app)
            XCTAssertEqual(plan.actions.first?.kind,.clickElement,app)
            XCTAssertEqual(plan.actions.first?.parameters["label"],expected,app)
            XCTAssertEqual(plan.mayInspectChange,inspect,app)
        }
    }
}

extension ManyAppsTests {
    func testPhotoshopNewFileUsesUniqueLiveMenuOnly() throws {
        let action = try XCTUnwrap(FastPathRouter().match(transcript: "open new file")?.action)
        XCTAssertEqual(action.kind, .menuCommand)
        let title = try XCTUnwrap(action.parameters["label"])
        let app = "com.adobe.Photoshop"
        XCTAssertEqual(AppMenuReader.index(for: title, in: ["New..."], bundleID: app), 0)
        XCTAssertEqual(AppMenuReader.index(for: title, in: ["New…", "New File"], bundleID: app), 1)
        XCTAssertNil(AppMenuReader.index(for: title, in: ["New…","New"], bundleID: app))
        XCTAssertNil(AppMenuReader.index(for: title, in: ["New…"], bundleID: "com.apple.Safari"))
    }
}
