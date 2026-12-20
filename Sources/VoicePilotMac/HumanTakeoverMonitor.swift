import AppKit
import CoreGraphics
import Foundation
import VoicePilotCore

@MainActor
public final class HumanTakeoverMonitor {
    private var mouseMonitor: Any?
    private var keyMonitor: Any?
    private var localKeyMonitor: Any?
    private var doubleEsc = DoubleEscapeDetector()
    public var onEmergencyStop: (() -> Void)?
    private var resumeTimer: Timer?
    private var paused = false
    private var lastInput = ContinuousClock.now
    var idleForButton: Bool { paused && ContinuousClock.now - lastInput >= .milliseconds(320) && NSEvent.pressedMouseButtons == 0 }
    private var onPause: (() -> Void)?
    private var onResume: (() -> Void)?
    public private(set) var idleResumeSeconds: Double = 4
    public var shouldIgnoreTakeover: (() -> Bool)?

    public init() {}

    public func configure(idleResumeSeconds: Double, onPause: @escaping () -> Void, onResume: @escaping () -> Void) {
        self.idleResumeSeconds = idleResumeSeconds
        self.onPause = onPause
        self.onResume = onResume
    }

    func changeDelay(_ seconds: Double) {
        idleResumeSeconds = max(1, min(15, seconds))
        if paused { scheduleResume() }
    }

    public func start() {
        stop()
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            self?.handleHumanEvent(event)
        }
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            self?.handleHumanEvent(event)
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event)
            return event
        }
    }

    public func stop() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let localKeyMonitor { NSEvent.removeMonitor(localKeyMonitor) }
        localKeyMonitor = nil
        mouseMonitor = nil
        keyMonitor = nil
        resumeTimer?.invalidate()
        resumeTimer = nil
    }

    public func notifySyntheticInput() {
        // Synthetic CGEvents are tagged; global NSEvent monitors won't see them reliably.
    }

    public func resumeNow() {
        resumeTimer?.invalidate()
        resumeTimer = nil
        guard paused else { return }
        paused = false
        onResume?()
    }

    private func handleKeyDown(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != SyntheticInputTag.userData else { return }
        if doubleEsc.recordKeyDown(keyCode: event.keyCode, at: ProcessInfo.processInfo.systemUptime) {
            onEmergencyStop?()
        }
    }

    private func handleHumanEvent(_ event: NSEvent) {
        guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != SyntheticInputTag.userData else { return }
        if shouldIgnoreTakeover?() == true { return }
        lastInput = .now
        guard !paused else {
            scheduleResume()
            return
        }
        paused = true
        onPause?()
        scheduleResume()
    }

    private func scheduleResume() {
        resumeTimer?.invalidate()
        resumeTimer = Timer.scheduledTimer(withTimeInterval: idleResumeSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.resumeNow() }
        }
    }
}
