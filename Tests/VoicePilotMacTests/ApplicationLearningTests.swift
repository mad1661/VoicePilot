import XCTest
import AppKit
import VoicePilotCore
@testable import VoicePilotMac

final class ApplicationLearningTests: XCTestCase {
    private var index: InstalledApplications.Index {
        let apps = [
            ("Safari","com.apple.Safari"), ("Notes","com.apple.Notes"), ("Claude","ai.claude"),
            ("ChatGPT","test.chat"), ("Find My","test.find"), ("Adobe Photoshop 2027","com.adobe.photoshop"),
            ("Numbers","numbers"), ("Numbers Creator Studio","numbers.studio")
        ]
        return .init(apps.map { name,id in
            InstalledApplications.Entry(url: URL(fileURLWithPath:"/Applications/\(name).app"),
                names: name.contains("Creator") ? [name,"Numbers"] : [name], identifier: id, version: "1")
        })
    }
    func testInstalledAppOrSite() {
        let router = index.router
        for (phrase, target) in [("Could you open up Safari for me?", "Safari"), ("Hey Voice Pilot, launch Safari", "Safari"), ("open Claude", "Claude"),
                                 ("launch Chat GPT", "ChatGPT"), ("switch to Find My", "Find My"),
                                 ("open my photo shop app", "Adobe Photoshop 2027"), ("Open Numbers", "Numbers"),
                                 ("open Numbers Creator Studio", "Numbers Creator Studio")] {
            XCTAssertEqual(router.match(transcript: phrase)?.action.parameters["app"], target, phrase)
        }
        XCTAssertEqual(router.match(transcript:"go to Claude")?.action.kind, .openURL)
        XCTAssertNil(router.match(transcript:"open Safari and delete history"))
    }

    func testSafariLinkIsIndexed() throws {
        guard let safari = NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.apple.Safari") else { throw XCTSkip("Safari missing") }
        let installed = ApplicationLibrary.shared.index
        XCTAssertEqual(installed.entry("Safari")?.url.path,safari.path)
        XCTAssertEqual(installed.entry("Safari")?.url,safari)
        XCTAssertEqual(installed.entry("Safari")?.identifier,"com.apple.Safari")
    }

    func testOfflineProfileAndIncompleteUpdate() {
        XCTAssertGreaterThan(ApplicationLibrary.bundled()?.profiles.count ?? 0, 1000)
        XCTAssertThrowsError(try PublicAppCatalog.parse(Data("[]".utf8)))
        XCTAssertThrowsError(try PublicAppCatalog.parse(Data("garbage".utf8)))
    }

    func testExplicitAppTasks() {
        let installed = index
        for (phrase, title) in [("open up Safari and start a new tab","New Tab"),
                                ("Open Notes and then start a new note","New Note"),
                                ("in Photoshop, create a new layer","New Layer"),
                                ("make a new note in Notes","New Note"),
                                ("Show the sidebar in Safari","Show Sidebar")] {
            XCTAssertEqual(AppTask.parse(phrase, in: installed)?.title, title, phrase)
        }
        let note = AppTask.parse("Could you start a new note that says Race at 5:30!", in: installed)
        XCTAssertEqual(note?.noteBody, "Race at 5:30!")
        XCTAssertEqual(note?.entry.identifier, "com.apple.Notes")
        for text in ["open Notes and send", "open Notes and delete everything", "make a new note and send it",
                     "open a new tab in MissingApp", "type start a new note saying hello", "start a new note saying hello then open Safari"] {
            XCTAssertNil(AppTask.parse(text, in: installed),text)
        }
    }

    func testOnlyStandardCommandsShareAndRank() throws {
        XCTAssertNil(StandardCommand.canonical("Show Private Document.pdf"))
        XCTAssertNil(StandardCommand.canonical("New Note for Pat"))
        XCTAssertNil(StandardCommand.canonical("Delete"))
        XCTAssertEqual(StandardCommand.canonical("New Note…"),"New Note")
        let titles = ["New Note", "New Window", "Show Private Document.pdf"]
        XCTAssertEqual(ApplicationLibrary.rank(titles, local:[:], global:["new_window":4]), ["New Note","New Window"])
        XCTAssertEqual(ApplicationLibrary.rank(titles, local:[:], global:["new_window":10]), ["New Window","New Note"])
        XCTAssertEqual(ApplicationLibrary.rank(titles, local:["New Note":1], global:["new_window":99999]), ["New Note","New Window"])
        let path = URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let rules = try String(contentsOf:path.appendingPathComponent("community/database.rules.json"), encoding:.utf8)
        for code in StandardCommand.codes.values { XCTAssertTrue(rules.contains("|" + code)) }
    }

    func testLocalRoutineRoundTripAndSafety() throws {
        let step = LearnedRoutine.Step(bundleID:"com.apple.Notes",command:"New Note")
        let routine = LearnedRoutine(phrase:"My daily note",steps:[step])
        XCTAssertTrue(routine.valid)
        XCTAssertEqual(try JSONDecoder().decode(LearnedRoutine.self,from:JSONEncoder().encode(routine)),routine)
        XCTAssertFalse(LearnedRoutine(phrase:"stop that",steps:[step]).valid)
        XCTAssertFalse(LearnedRoutine(phrase:"My daily note",steps:Array(repeating:step,count:21)).valid)
        XCTAssertFalse(LearnedRoutine.Step(bundleID:"test",command:"Send").isValid)
        XCTAssertFalse(LearnedRoutine.Step(bundleID:"test",command:"Show Jane's project").isValid)
    }

    func testProviderDiscoveryDoesNotSendPromptsOrExposeKeysInURLs() throws {
        for preset in ModelProviderPreset.allCases {
            let request = try ModelDiscoveryService.listRequest(preset:preset,baseURL:preset.defaultBaseURL,apiKey:"test-placeholder")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.httpMethod,"GET")
            XCTAssertFalse(request.url!.absoluteString.contains("test-placeholder"))
            if preset == .anthropic {
                XCTAssertEqual(request.value(forHTTPHeaderField:"x-api-key"),"test-placeholder")
                XCTAssertNil(request.value(forHTTPHeaderField:"Authorization"))
            } else if !preset.isLocal {
                XCTAssertEqual(request.value(forHTTPHeaderField:"Authorization"),"Bearer test-placeholder")
            }
            if preset == .gemini { XCTAssertEqual(request.url?.path,"/v1beta/openai/models") }
        }
        for address in ["bogus","http://untrusted.example","https://u:p@host","https://example.com?token=abc"] {
            XCTAssertThrowsError(try ModelDiscoveryService.listRequest(preset:.custom,baseURL:address,apiKey:"example"))
        }
    }
}

extension ApplicationLearningTests {
    private var routineApps: InstalledApplications.Index {
        .init(["Safari","Notes","Passwords"].map { name in
            .init(url: URL(fileURLWithPath: "/Applications/\(name).app"), names: [name], identifier: "com.apple." + name, version: "1")
        })
    }

    func testNamedRoutineCompilesAndSurvivesReload() throws {
        let command = "Remember routine race setup as open Safari then new tab and then open Notes then new note"
        let routine = try XCTUnwrap(LearnedRoutine.definition(command, in: routineApps))
        let saved = try JSONEncoder().encode(routine)
        let restored = try JSONDecoder().decode(LearnedRoutine.self, from: saved)
        XCTAssertTrue(restored.valid)
        XCTAssertEqual(restored.id, "run routine race setup")
        XCTAssertEqual(restored.steps.map(\.bundleID), ["com.apple.Safari","com.apple.Safari","com.apple.Notes","com.apple.Notes"])
        XCTAssertEqual(restored.steps.map(\.command), [nil,"New Tab",nil,"New Note"])
    }

    func testRoutineRejectsEntireUnsafeOrUnknownDefinition() {
        for fragment in ["send", "delete", "pay", "type hello", "open Passwords", "open missing", "quit", "new tab then send", "paste"] {
            XCTAssertNil(LearnedRoutine.definition("Remember routine race setup as open Safari then " + fragment, in: routineApps), fragment)
        }
    }

    func testLocalPreferenceRetrievalAfterRestart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AgentMemoryStore(baseDirectory: folder)
        try store.save((0..<30).map { AgentMemoryNote(text: "Old Safari preference \($0)") })
        XCTAssertTrue(try store.rememberPreference("Use Safari for race results"))
        XCTAssertTrue(try store.rememberPreference("Use Safari for race results"))
        let reloaded = AgentMemoryStore(baseDirectory: folder)
        XCTAssertEqual(reloaded.load().count, 31)
        let result = reloaded.renderForPlanner(query: "Show race results in Safari")
        XCTAssertTrue(result.split(separator: "\n")[1].contains("race results"))
        XCTAssertEqual(result.split(separator: "\n").count, 7)
        XCTAssertEqual(reloaded.renderForPlanner(query: "Photoshop"), "")
        try reloaded.reset()
        XCTAssertTrue(store.load().isEmpty)
    }

    func testRejectSensitivePreferenceAndPreserveCorruptFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = AgentMemoryStore(baseDirectory: folder)
        for s in ["my password is apple", "my PIN is 1234", "a\nb c", "api_key=test"] {
            XCTAssertFalse(try store.rememberPreference(s))
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = VoicePilotFileLocations.agentMemoryURL(base: folder)
        try Data("bad".utf8).write(to: url)
        XCTAssertThrowsError(try store.rememberPreference("I prefer Notes"))
        XCTAssertEqual(try Data(contentsOf: url), Data("bad".utf8))
    }
}

extension ApplicationLearningTests {
    @MainActor func testRoutineRetriesDiscoveryButNeverRepeatsAPress() async throws {
        var reads = 0
        var attempts = [String]()
        let success = try await LearnedRoutine.performWhenReady(delays: [0,0,0,0], lookup: { () -> String? in
            reads += 1
            return reads < 3 ? nil : "New Tab"
        }, perform: { attempts.append($0); return false })
        XCTAssertFalse(success)
        XCTAssertEqual(reads, 3)
        XCTAssertEqual(attempts, ["New Tab"])
    }

    @MainActor func testRoutineStopsAtFocusLoss() async {
        var presses = 0
        do {
            _ = try await LearnedRoutine.performWhenReady(delays: [0,0], lookup: { () throws -> String? in
                throw CancellationError()
            }, perform: { _ in presses += 1; return true })
            XCTFail("Focus change should interrupt the routine")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(presses, 0)
    }
}
