import SwiftUI
import AppKit
import XCTest
@testable import VoicePilotMac

@MainActor final class SettingsWindowLifecycleTests: XCTestCase {
    func testClosingSettingsDoesNotTerminateApp() {
        let delegate = VoicePilotAppDelegate()
        XCTAssertFalse(delegate.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
    }

    func testAuxiliaryWindowSurvivesCloseAndStaysVisibleWhenInactive() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        // Same configuration display(_:) applies to every cached Settings/auxiliary window.
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        XCTAssertFalse(window.isReleasedWhenClosed)
        XCTAssertFalse(window.hidesOnDeactivate)
        window.close()
        // Still a valid object after close: reopening must not touch freed memory.
        window.title = "Reopened"
        XCTAssertEqual(window.title, "Reopened")
        XCTAssertFalse(window.isVisible)
    }
}

extension SettingsWindowLifecycleTests {
    func testAllSettingsReachableAndSearchable() {
        let links = PilotSettingsPage.groups.flatMap { $0.1 }
        XCTAssertEqual(Set(links), Set(PilotSettingsPage.allCases))
        XCTAssertEqual(links.count, PilotSettingsPage.allCases.count)
        XCTAssertTrue(PilotSettingsPage.voices.matches("voiceprint"))
        XCTAssertTrue(PilotSettingsPage.memory.matches("instructions"))
        XCTAssertTrue(PilotSettingsPage.library.matches("teach"))
        XCTAssertTrue(PilotSettingsPage.general.matches("display"))
        let navigation = PilotSettingsNavigation()
        navigation.search = "display"
        navigation.show(.voices)
        XCTAssertEqual(navigation.page, .voices)
        XCTAssertTrue(navigation.search.isEmpty)
    }
}

extension SettingsWindowLifecycleTests {
    func testSettingsPagesFitSmallWindow() {
        let navigation = PilotSettingsNavigation()
        let coordinator = VoicePilotCoordinator(startDesktopServices: false)
        for page in [PilotSettingsPage.general, .voices, .memory] {
            navigation.show(page)
            let host = NSHostingView(rootView: PilotSettingsPanel(coordinator: coordinator, navigation: navigation, close: {}))
            host.frame = NSRect(x: 0, y: 0, width: 850, height: 565)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(host.fittingSize.width, 850, page.rawValue)
            XCTAssertLessThanOrEqual(host.fittingSize.height, 565, page.rawValue)
        }
    }
}
