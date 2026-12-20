import AppKit
import AVFoundation
import Accelerate
import ApplicationServices
import CoreGraphics
import Speech
import Foundation
import VoicePilotCore

@MainActor
public final class VoicePilotCoordinator: ObservableObject {
    @Published public var liveTranscript: String = ""
    @Published public var ownerMatch: Double = 0
    @Published public var ownerAccepted: Bool = false
    @Published public var micLevel: Float = 0
    @Published public var actionLog: [String] = []
    @Published var progressLabel = ""
    @Published public var isListening: Bool = false
    @Published public var traceRecordingEnabled: Bool = false
    @Published public var pendingConfirmation: VoiceAction?
    @Published public var killSwitchLatched: Bool = false
    @Published public var uxSettings: VoicePilotUXSettings = VoicePilotUXSettingsStore.load()
    @Published public var statusLine: String = "Idle"
    @Published public var humanPaused: Bool = false

    let learning = LearningController()
    let grok = GrokConnection()
    public let liveStream = LiveStreamSessionController()
    private var router: FastPathRouter { ApplicationLibrary.shared.index.router }
    private let safety = SafetyPolicy.default
    private let axReader = AccessibilityReader()
    private let executor = ActionExecutor()
    var buttonResolver: @MainActor (ButtonRequest, ActionExecutor) async -> ButtonControl.Result = ButtonControl.resolve
    var closePopupResolver: @MainActor (ClosePopupRequest, ActionExecutor) async -> ButtonControl.Result = ButtonControl.resolveClose
    private let desktopServices: Bool
    private var buttonFeedback: Task<Void,Never>?
    private let compactor = AXTreeCompactor()
    @Published private(set) var onlyMyVoice = false
    @Published private(set) var enrollingVoice = false
    /// Default voice-match strictness (was 0.72, which rejected Mark's own short follow-up commands).
    static let defaultSpeakerThreshold = 0.64
    static let defaultNeuralThreshold = MultiClipMatcher.defaultNeuralThreshold
    @Published private(set) var speakerThreshold = VoicePilotCoordinator.defaultSpeakerThreshold
    @Published private(set) var neuralSpeakerThreshold = VoicePilotCoordinator.defaultNeuralThreshold
    var usesNeuralVoiceID: Bool { speakers.hasNeuralProfiles && NeuralSpeakerEngine.shared.isAvailable }
    var activeSpeakerThreshold: Double { usesNeuralVoiceID ? neuralSpeakerThreshold : speakerThreshold }
    private var voiceEpoch = 0
    private var voiceCheck: Task<Void, Never>?
    private var lastFilteredPartial = ""
    private var enrollmentMic: MicrophoneCapture?
    private var recordingSession = false
    private var resumeAfterEnrollment = false
    @Published private(set) var speakers = SpeakerRoster()
    @Published private(set) var profileError: String?
    @Published private(set) var sampleResult = ""
    var enrolledVoice: Bool { speakers.hasAllowed }
    private var consumedPartial = ""
    public let usageTracker = ModelUsageTracker()
    private var traceWriter: TraceJSONLWriter
    private var speech: SpeechTranscribing?
    private let capture = MicrophoneCapture()
    private var botBridgeServer: BotBridgeHTTPServer?
    private let screenDSLService = ScreenDSLService()
    private let snapshotLock = SnapshotClickLock()
    private var steering = LiveSteeringController()
    private var planTask: Task<Void, Never>?
    private let injectionGuard = PromptInjectionGuard()
    private let customInstructionsStore = CustomInstructionsStore()
    private let agentMemoryStore = AgentMemoryStore()
    private let annotationBoard = AnnotationBoard()
    private let screenOverlay = ScreenOverlayController()
    private let spokenReplies = SpokenRepliesController()
    private let humanTakeover = HumanTakeoverMonitor()
    private var incrementalTask: Task<Void, Never>?
    public var isAgentDriving = false
    private var speculativePlanner = SpeculativePlannerController()
    private var speculativePrefetchTask: Task<Void, Never>?
    private var prefetched: (tree: AXCompactTree, time: Date, pid: pid_t)?
    private var queuedInputID = 0
    private var workID = 0
    private var candidateID = 0
    private var candidateTask: Task<Void, Never>?
    @Published private var activeIntent = ""
    @Published public private(set) var isHearingSpeech = false
    public var hasActiveWork: Bool { !activeIntent.isEmpty }
    private var plannerScreen = AdaptiveScreenService()
    private var plannerFrames: [String] = []

    public convenience init() {
        self.init(startDesktopServices: true)
    }

    init(startDesktopServices: Bool) {
        desktopServices = startDesktopServices
        speakerThreshold = min(0.90, max(0.60, UserDefaults.standard.double(forKey: "ownerThresholdV2").nonZeroOr(Self.defaultSpeakerThreshold)))
        neuralSpeakerThreshold = min(0.75, max(0.30, UserDefaults.standard.double(forKey: "ownerNeuralThresholdV1").nonZeroOr(Self.defaultNeuralThreshold)))
        let tracesURL = VoicePilotPaths.appSupport.appendingPathComponent("traces.jsonl")
        traceWriter = TraceJSONLWriter(url: tracesURL)
        if startDesktopServices {
            do { speakers = try SpeakerRoster.read(at: VoicePilotPaths.voiceprintURL) }
            catch { profileError = SpeakerRoster.Issue.unreadable.localizedDescription }
        }
        onlyMyVoice = startDesktopServices && (UserDefaults.standard.object(forKey: "onlyMyVoice") as? Bool ??
            FileManager.default.fileExists(atPath: VoicePilotPaths.voiceprintURL.path))
        if profileError != nil { onlyMyVoice = true }
        liveStream.ownerFilterActive = { [weak self] in
            guard let self else { return true }
            return self.onlyMyVoice || self.enrollingVoice || self.recordingSession
        }
        executor.cursorSpeed = uxSettings.cursorSpeed
        executor.inputMode = uxSettings.inputMode
        humanTakeover.onEmergencyStop = { [weak self] in
            Task { @MainActor in self?.emergencyStop() }
        }
        liveStream.requestReview = { [weak self] action in
            guard let self, self.pendingConfirmation == nil, self.safety.requiresConfirmation(for: action) else { return }
            self.pendingConfirmation = action
            self.statusLine = "Please review this action"
        }
        liveStream.isPausedOrMuted = { [weak self] in
            guard let self else { return true }
            return self.uxSettings.micMuted || self.humanPaused || self.killSwitchLatched || self.pendingConfirmation != nil
        }
        liveStream.onStatusUpdate = { [weak self] msg in
            guard let self, !msg.isEmpty else { return }
            self.statusLine = msg
        }
        liveStream.onShowTarget = { [weak self] pt in
            guard let self, self.desktopServices else { return }
            self.screenOverlay.showTarget(pt, speed: self.uxSettings.cursorSpeed)
        }
        executor.onTarget = { [weak self] point, speed in
            self?.screenOverlay.showTarget(point, speed: speed)
        }
        executor.onFailure = { [weak self] message in
            Task { @MainActor in self?.statusLine = message }
        }
        guard startDesktopServices else { return }
        setupHumanTakeover()
        Task { @MainActor in await refreshBotBridge() }
    }

    private func setupHumanTakeover() {
        humanTakeover.configure(
            idleResumeSeconds: uxSettings.takeoverIdleResumeSeconds,
            onPause: { [weak self] in
                guard let self else { return }
                self.humanPaused = true
                if self.hasActiveWork { self.statusLine = "Paused — you have control" }
                DebugLog.shared.log("control", "human takeover, pausing actions")
            },
            onResume: { [weak self] in
                guard let self else { return }
                self.humanPaused = false
                if self.hasActiveWork { self.statusLine = "Resuming…" }
                DebugLog.shared.log("control", "takeover ended")
            }
        )
        humanTakeover.shouldIgnoreTakeover = { [weak self] in
            self?.isAgentDriving == true
        }
        humanTakeover.start()
    }


    public func toggleLiveStream() {
        liveStream.toggle()
    }

    public func reloadLiveStreamConfig() {
        liveStream.reloadConfig()
    }

    public func toggleMicMute() {
        uxSettings.micMuted.toggle()
        VoicePilotUXSettingsStore.save(uxSettings)
        if uxSettings.micMuted {
            DebugLog.shared.log("voice", "mic muted from floating bar")
            stopListening()
        } else {
            DebugLog.shared.log("voice", "mic unmuted from floating bar")
            Task { @MainActor in await self.startListeningRequestingPermissions(reason: "mic unmuted") }
        }
        statusLine = uxSettings.micMuted ? "Mic muted" : "Mic live"
    }

    public func setGuideMe(_ enabled: Bool) {
        setInputMode(enabled ? .guide : .drive)
        statusLine = enabled ? "Guide Me on" : "Guide Me off"
    }

    public func setInputMode(_ mode: InputMode) {
        uxSettings.inputMode = mode
        uxSettings.guideMeEnabled = (mode == .guide)
        executor.inputMode = mode
        VoicePilotUXSettingsStore.save(uxSettings)
        statusLine = "Mode: \(mode.displayName)"
        DebugLog.shared.log("control", "input mode set to \(mode.displayName)")
    }

    public func setPreferredDisplay(_ displayID: UInt32) {
        uxSettings.preferredDisplayID = displayID
        VoicePilotUXSettingsStore.save(uxSettings)
        DebugLog.shared.log("control", "preferred display set to \(displayID == 0 ? "Auto" : String(displayID))")
    }

    public func emergencyStop() {
        resumeAfterEnrollment = false
        enrollmentMic?.stop()
        resetUtterance()
        (speech as? SessionSpeechTranscribing)?.rotateSession(reason: "emergency stop")
        DebugLog.shared.log("control", "emergency stop (double-Esc)")
        spokenReplies.stop()
        pendingConfirmation = nil
        cancelWork(remember: false)
        grok.stop()
        statusLine = "Emergency stop (Esc×2)"
    }

    private var wasListeningBeforeTyping = false

    public func pauseListeningForTyping() {
        if isListening && !uxSettings.micMuted {
            wasListeningBeforeTyping = true
            stopListening()
            DebugLog.shared.log("voice", "auto-paused mic while typing")
        }
    }

    public func resumeListeningAfterTyping() {
        if wasListeningBeforeTyping && !uxSettings.micMuted && !isListening {
            wasListeningBeforeTyping = false
            Task { @MainActor in await self.startListeningRequestingPermissions(reason: "finished typing") }
        } else {
            wasListeningBeforeTyping = false
        }
    }

    func setTakeoverDelay(_ seconds: Double) {
        humanTakeover.changeDelay(seconds)
        uxSettings.takeoverIdleResumeSeconds = humanTakeover.idleResumeSeconds
        VoicePilotUXSettingsStore.save(uxSettings)
    }

    public func setCursorSpeed(_ speed: CursorSpeed) {
        uxSettings.cursorSpeed = speed
        executor.cursorSpeed = speed
        VoicePilotUXSettingsStore.save(uxSettings)
    }

    public func setSpokenReplies(_ enabled: Bool) {
        uxSettings.spokenRepliesEnabled = enabled
        VoicePilotUXSettingsStore.save(uxSettings)
        if !enabled { spokenReplies.stop() }
    }

    public func clearScreenAnnotations() {
        annotationBoard.clear()
        screenOverlay.clear()
    }

    public func botAnnotate(_ command: AnnotationCommand) -> [AnnotationSpec] {
        var spec = command.spec
        if spec.box999 == nil, let entityID = spec.entityID {
            spec.box999 = box999ForEntity(entityID)
        }
        annotationBoard.add(spec, replaceAll: command.replaceAll)
        refreshOverlay()
        return annotationBoard.all()
    }

    public func resetAgentMemory() throws {
        try agentMemoryStore.reset()
    }

    public func summonFloatingBar() {
        DebugLog.shared.log("ui", "floating bar toggled (Option+Space)")
        if !isListening, !uxSettings.micMuted {
            Task { @MainActor in await self.startListeningRequestingPermissions(reason: "floating bar summoned") }
        } else {
            statusLine = isListening ? "Listening…" : "Mic muted"
        }
    }

    public func ingestInstruction(_ text: String, channel: InstructionChannel, resetPartial: Bool = true) async {
        await processInstruction(text, channel: channel, resetPartial: resetPartial, verified: false)
    }


    /// A bare noun phrase ("Are you illusion") that matched no command: try it as an on-screen target.
    static func bareScreenTarget(_ text: String, router: FastPathRouter) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let n = t.split(separator: " ").count
        guard n >= 2, n <= 7, router.match(transcript: t) == nil else { return nil }
        let lower = t.lowercased()
        let chat = ["what", "why", "how", "who", "when", "where", "can ", "could ", "would ", "should ", "is ", "are you there", "thank", "hello", "hi ", "okay", "ok ", "yes", "no ", "stop", "never"]
        if chat.contains(where: { lower.hasPrefix($0) }) { return nil }
        return t
    }

    /// Returns true when a target was found and clicked.
    private func clickSpokenTargetByOCR(_ target: String, spoken: String) async -> Bool {
        guard var front = NSWorkspace.shared.frontmostApplication else { return false }
        // If VoicePilot itself is in front, use the app window right behind it.
        if front.processIdentifier == getpid() {
            // Topmost on-screen window owned by another regular app (real z-order).
            let stack = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
            let regular = Set(NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.map { $0.processIdentifier })
            let behind = stack.compactMap { ($0[kCGWindowOwnerPID as String] as? pid_t) }
                .first { $0 != getpid() && regular.contains($0) }
            guard let bp = behind, let o = NSRunningApplication(processIdentifier: bp) else { return false }
            front = o
        }
        let pid = front.processIdentifier
        guard pid != getpid(), !AccessibilityReader.protectedAppInFront else { return false }
        // Strong exact AX match: let the existing fast path handle it.
        if let m = router.match(transcript: spoken)?.action, [.clickElement, .focusElement].contains(m.kind),
           let label = m.parameters["label"],
           compactor.findBestIndex(forLabel: label, in: compactor.compact(tree: frontmostTreeMeta())) != nil,
           front.processIdentifier == NSWorkspace.shared.frontmostApplication?.processIdentifier {
            return false
        }
        let tree = frontmostTreeMeta()
        guard let view = await UnifiedScreenView.capture(pid: pid, compactTree: tree, maxWidth: 1600) else { return false }
        if let f = NSWorkspace.shared.frontmostApplication, f.processIdentifier != pid {
            guard f.processIdentifier == getpid() else { return false }
            // VoicePilot was in front: bring the target app forward so the click lands in it.
            front.activate()
            try? await Task.sleep(for: .milliseconds(250))
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
        }
        let labels = view.targets.map(\.label)
        guard let hit = PhoneticMatcher.bestMatch(target: target, candidates: labels) else {
            DebugLog.shared.log("route", "ocr phonetic miss for '\(target)' among \(labels.count) targets")
            return false
        }
        let t = view.targets[hit.index]
        // A new actionable command supersedes a running autonomous planner loop (and its in-flight response).
        if planTask != nil { DebugLog.shared.log("control", "new command supersedes running planner loop") }
        cancelWork(remember: false)
        // Click the center of the matched line/cluster (screen coordinates from the fused window mapping).
        var point = CGPoint(x: t.screenRect.midX, y: t.screenRect.midY)
        // For a text cluster drawn on a thumbnail, the text center is fine; for a single OCR line inside a card too.
        point = CGPoint(x: point.x.rounded(), y: point.y.rounded())
        let action = VoiceAction(kind: .clickPoint, parameters: [
            "screenX": String(Double(point.x)), "screenY": String(Double(point.y)),
            "label": t.label, "_captureKey": view.window.captureKey
        ], confidence: hit.score, source: .fastPath)
        DebugLog.shared.log("route", "ocr phonetic -> click " + t.label + String(format: " score=%.2f at (%d,%d) [", hit.score, Int(point.x), Int(point.y)) + t.source.rawValue + "]")
        return execute(action, spoken: spoken)
    }

    private func processInstruction(_ text: String, channel: InstructionChannel, resetPartial: Bool, verified: Bool) async {
        if channel == .voice, onlyMyVoice ? !verified : !ownerAccepted {
            DebugLog.shared.log("voice", "voice prompt dropped: speaker not accepted as owner (voiceprint enrolled=\(enrolledVoice))")
            return
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !killSwitchLatched, !learning.recording else { return }
        if channel == .voice, SystemAudioReference.shared.isPureSpeakerBleedRecently {
            DebugLog.shared.log("control", "dropped speaker-bleed transcript: \(trimmed)")
            return
        }
        let relevance = SpeechRelevance.classify(trimmed, activeIntent: activeIntent)
        // "more" / "keep scrolling" right after a scroll: one more scroll in the same direction, no LLM, no loop.
        if relevance != .stop,
           let dir = ScrollRepeat.repeatScroll(for: trimmed, lastScroll: recentScrollDirection()) {
            cancelWork(remember: false)
            DebugLog.shared.log("input", "\(channel.rawValue) command: \(trimmed.prefix(120))")
            DebugLog.shared.log("route", "fast-path -> \(dir.rawValue) (repeat after scroll)")
            execute(VoiceAction(kind: dir, parameters: [:], confidence: 1, source: .fastPath), spoken: trimmed)
            return
        }
        // Picture/thumbnail clicks: when AX has no strong exact match, read the window with accurate OCR
        // (plus multi-line thumbnail clusters) and match the spoken target phonetically. No LLM needed.
        if desktopServices, !uxSettings.guideMeEnabled, !humanPaused,
           let spokenTarget = PhoneticMatcher.spokenTarget(trimmed) ?? Self.bareScreenTarget(trimmed, router: router),
           await clickSpokenTargetByOCR(spokenTarget, spoken: trimmed) {
            return
        }
        let match = router.match(transcript: trimmed)
        if relevance == .stop || match?.action.kind == .stop || match?.action.kind == .cancel {
            if channel == .voice { stopWork() } else { stopCurrentTask() }
            return
        }
        guard channel != .voice || (isListening && !uxSettings.micMuted) else { return }
        if relevance == .aside && channel == .voice {
            DebugLog.shared.log("route", "aside, leaving task unchanged")
            return
        }
        queuedInputID += 1
        buttonFeedback?.cancel()
        let button = ButtonRequest(trimmed)
        let buttonCandidate = button.map {
            $0.navigation || $0.explicit || match == nil ||
                (match?.action.kind == .menuCommand && match?.action.parameters["label"] == $0.label)
        } ?? false
        if humanPaused, activeIntent.isEmpty {
            let id = queuedInputID
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let window = axReader.frontmostAppTree(maxDepth: 0)?.windowTitle
            let deadline = ContinuousClock.now + .seconds(max(10, uxSettings.takeoverIdleResumeSeconds + 2))
            statusLine = "I’ll wait until you finish"
            DebugLog.shared.log("control", "holding request during takeover")
            while humanPaused && id == queuedInputID && ContinuousClock.now < deadline {
                // A new, direct request can follow manual navigation. Never resume an older plan early.
                if button?.navigation == true, humanTakeover.idleForButton {
                    humanTakeover.resumeNow()
                    break
                }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
            }
            guard id == queuedInputID, !killSwitchLatched else { return }
            guard !humanPaused, !AccessibilityReader.protectedAppInFront,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  axReader.frontmostAppTree(maxDepth: 0)?.windowTitle == window else {
                statusLine = "I skipped the request because you took over or changed windows"
                DebugLog.shared.log("control", "held request expired or target changed")
                return
            }
            DebugLog.shared.log("control", "resuming request in original window")
        }
        liveTranscript = trimmed
        if resetPartial { consumedPartial = "" }
        // Resume only unfinished work, after takeover checks. Never replay a completed
        // command or an ignored/answer-only turn when a dialog says Continue.
        if button?.explicit == false, Self.isContinuationPhrase(trimmed),
           let previous = lastPlannerRequest, activeIntent.isEmpty,
           pendingConfirmation == nil, !humanPaused, !learning.recording {
            cancelWork(remember: true)
            DebugLog.shared.log("route", "resuming unfinished request")
            await planAndExecute(spoken: previous, channel: channel)
            return
        }
        let localCommand = FastPathRouter.normalizeTranscript(trimmed)
        if localCommand.hasPrefix("remember routine ") || localCommand.hasPrefix("remember that ") {
            guard activeIntent.isEmpty, !humanPaused, pendingConfirmation == nil,
                  !AccessibilityReader.protectedAppInFront, !axReader.secureFocus() else {
                statusLine = "Finish the current task and leave any secure field before saving."
                return
            }
            if localCommand.hasPrefix("remember routine ") {
                guard let routine = LearnedRoutine.definition(trimmed, in: ApplicationLibrary.shared.index) else {
                    statusLine = "Try “Remember routine daily setup as open Safari then new tab”. Nothing saved."
                    return
                }
                statusLine = learning.saveDefinition(routine)
                    ? "Saved \(routine.steps.count) steps. Say “\(routine.phrase)” to start."
                    : "Couldn’t save. Check for a duplicate routine name."
            } else {
                guard let prefix = trimmed.range(of: #"(?i)^remember\s+that\s+"#, options: .regularExpression) else {
                    statusLine = "Couldn’t read the preference."
                    return
                }
                do {
                    statusLine = try agentMemoryStore.rememberPreference(String(trimmed[prefix.upperBound...]))
                        ? "Saved preference on this Mac." : "Use a short preference without private codes."
                } catch { statusLine = "Couldn’t save the preference." }
            }
            return
        }
        if localCommand.hasPrefix("run routine "), learning.match(trimmed) == nil {
            statusLine = "No saved routine with that name."
            return
        }
        if let routine = learning.match(trimmed) {
            guard pendingConfirmation == nil, !humanPaused, !AccessibilityReader.protectedAppInFront else {
                statusLine = "Finish the pending action before running a routine."
                return
            }
            cancelWork(remember: false)
            let id = workID
            activeIntent = "Local routine"
            planTask = Task { [weak self] in
                guard let self, self.workID == id else { return }
                defer { if self.workID == id { self.activeIntent = "" } }
                await self.play(routine)
            }
            await planTask?.value
            return
        }
        if !humanPaused, !AccessibilityReader.protectedAppInFront, handleLocalHelp(trimmed) { return }
        if !uxSettings.guideMeEnabled, let task = AppTask.parse(trimmed, in: ApplicationLibrary.shared.index) {
            cancelWork(remember: true)
            let id = workID
            activeIntent = task.title
            planTask = Task { [weak self] in
                guard let self, self.workID == id else { return }
                defer { if self.workID == id { self.activeIntent = ""; self.progressLabel = "" } }
                await self.performAppTask(task)
            }
            await planTask?.value
            return
        }
        if let closeReq = ClosePopupRequest(trimmed), !humanPaused {
            let queued = queuedInputID
            let started = Date()
            DebugLog.shared.log("input", "\(channel.rawValue) command: \(SecurityScrubber().scrubSecrets(in: String(trimmed.prefix(120))))")
            let anchor = desktopServices
                ? NSWorkspace.shared.frontmostApplication.flatMap { DialogButtons(pid: $0.processIdentifier) } : nil
            var result = await closePopupResolver(closeReq, executor)
            if case .found(let target) = result, let anchor, !target.valid() {
                log("Rechecking close control via " + target.source)
                result = await ButtonControl.refreshed(target, permitted: {
                    queued == self.queuedInputID && !self.killSwitchLatched && !self.humanPaused &&
                    self.pendingConfirmation == nil && !self.learning.recording && anchor.stillFocused() &&
                    true
                }, lookup: { await self.closePopupResolver(closeReq, self.executor) })
            }
            guard queued == queuedInputID, !Task.isCancelled, !killSwitchLatched, !learning.recording,
                  channel != .voice || (isListening && (verified || ownerAccepted) && !uxSettings.micMuted) else { return }
            switch result {
            case .blocked(let reason):
                statusLine = reason
                return
            case .found(let target):
                guard pendingConfirmation == nil else { statusLine = "Review the pending action first"; return }
                guard !humanPaused else { statusLine = "Paused for manual input"; return }
                guard target.valid() else {
                    log("Close validation failed via " + target.source)
                    if desktopServices {
                        cancelWork(remember: true)
                        DebugLog.shared.log("route", "close popup validation failed -> escalating to Tier 3 vision planner")
                        await planAndExecute(spoken: trimmed, channel: channel, forceVisual: true)
                        return
                    }
                    statusLine = "Couldn’t verify the close button in the active window"
                    return
                }
                cancelWork(remember: true)
                if uxSettings.guideMeEnabled {
                    if desktopServices { screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, hold: 4, label: target.title) }
                    statusLine = "Choose “" + target.title + "”"
                    return
                }
                guard target.press() else { statusLine = "Couldn’t close popup"; return }
                if desktopServices { screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, label: target.title) }
                statusLine = "Closed popup"
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                log("Close popup via " + target.source + " (\(elapsed) ms)")
                rememberLine("Closed popup")
                return
            case .missing:
                if desktopServices {
                    cancelWork(remember: true)
                    DebugLog.shared.log("route", "close popup missed Tier 1/2 -> escalating to Tier 3 vision planner")
                    await planAndExecute(spoken: trimmed, channel: channel, forceVisual: true)
                    return
                }
                statusLine = "Couldn’t find a close control for the popup"
                return
            }
        }
        if buttonCandidate, let button, button.canPressDirectly, !humanPaused,
           match?.action.kind != .typeText, match?.action.kind != .dictateText {
            let queued = queuedInputID
            let started = Date()
            let anchor = desktopServices && button.navigation
                ? NSWorkspace.shared.frontmostApplication.flatMap { DialogButtons(pid: $0.processIdentifier) } : nil
            var result = await buttonResolver(button, executor)
            if case .found(let target) = result, let anchor, !target.valid() {
                log("Rechecking navigation control via " + target.source)
                result = await ButtonControl.refreshed(target, permitted: {
                    queued == self.queuedInputID && !self.killSwitchLatched && !self.humanPaused &&
                    self.pendingConfirmation == nil && !self.learning.recording && anchor.stillFocused() &&
                    true
                }, lookup: { await self.buttonResolver(button, self.executor) })
            }
            guard queued == queuedInputID, !Task.isCancelled, !killSwitchLatched, !learning.recording,
                  channel != .voice || (isListening && (verified || ownerAccepted) && !uxSettings.micMuted) else { return }
            switch result {
            case .blocked(let reason):
                statusLine = reason
                return
            case .found(let target):
                guard pendingConfirmation == nil else { statusLine = "Review the pending action first"; return }
                guard !humanPaused else { statusLine = "Paused for manual input"; return }
                guard target.valid() else {
                    log("Button validation failed via " + target.source)
                    if desktopServices && button.navigation {
                        cancelWork(remember: true)
                        DebugLog.shared.log("route", "button '\(button.label)' validation failed -> escalating to Tier 3 vision planner")
                        await planAndExecute(spoken: trimmed, channel: channel, forceVisual: true)
                        return
                    }
                    statusLine = "Couldn’t verify the button in the active window"
                    return
                }
                cancelWork(remember: true)
                if uxSettings.guideMeEnabled {
                    if desktopServices { screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, hold: 4, label: target.title) }
                    statusLine = "Choose “" + target.title + "”"
                    return
                }
                guard target.press() else { statusLine = "Couldn’t activate " + target.title; return }
                if desktopServices { screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, label: target.title) }
                statusLine = "Clicked " + target.title
                let elapsed = Int(Date().timeIntervalSince(started) * 1000)
                log("Button via " + target.source + " (\(elapsed) ms)")
                if button.navigation { rememberLine("Selected button " + button.label) }
                if desktopServices { inspectAfterButton(target.title) }
                return
            case .missing:
                if button.navigation && (match == nil || button.explicit || match?.action.kind == .clickElement) {
                    if desktopServices {
                        cancelWork(remember: true)
                        DebugLog.shared.log("route", "button '\(button.label)' missed Tier 1/2 -> escalating to Tier 3 vision planner")
                        await planAndExecute(spoken: trimmed, channel: channel, forceVisual: true)
                        return
                    }
                    statusLine = "I couldn’t verify a visible “" + button.label + "” control"
                    return
                }
            }
        }
        if channel == .voice, !activeIntent.isEmpty, relevance == .evaluate,
           match == nil || match?.action.parameters["urlFallback"] != nil {
            // Resolve ambiguous follow-ups concurrently. Only a relevant response
            // can supersede the original task, even if requests finish out of order.
            candidateID += 1
            let id = candidateID
            candidateTask?.cancel()
            candidateTask = Task { [weak self] in
                await self?.planBody(spoken: trimmed, channel: channel, candidate: id)
            }
            return
        }
        cancelWork(remember: true)
        DebugLog.shared.log("input", "\(channel.rawValue) command: \(SecurityScrubber().scrubSecrets(in: String(trimmed.prefix(120))))")
        statusLine = "Heard \(trimmed.prefix(72))"

        if var action = match?.action {
            if humanPaused {
                await planAndExecute(spoken: trimmed, channel: channel)
                return
            }
            if action.kind == .menuCommand, let label = action.parameters["label"] {
                let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
                let menu = AppMenuReader()
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                    statusLine = ControlError.focusChanged.localizedDescription
                    return
                }
                if let menu, menu.supports(label) {
                    performMenu(action, menu: menu, spoken: trimmed)
                } else if label == "new note", !uxSettings.guideMeEnabled,
                          !AccessibilityReader.protectedAppInFront,
                          NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.Notes" {
                    // Prefer an existing app's own New Note command. Otherwise
                    // activate Apple Notes and re-read its menu before acting.
                    let id = workID
                    activeIntent = trimmed
                    planTask = Task { [weak self] in
                        guard let self, self.workID == id, !Task.isCancelled else { return }
                        defer { if self.workID == id { self.activeIntent = "" } }
                        do {
                            let open = VoiceAction(kind: .openApp, parameters: ["app": "Notes"])
                            guard self.execute(open, spoken: trimmed) else { return }
                            let target = try await self.waitForApp("Notes")
                            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Notes",
                                  let menu = AppMenuReader(), menu.pid == target else { throw ControlError.focusChanged }
                            self.performMenu(action, menu: menu, spoken: trimmed)
                        } catch { if !Task.isCancelled { self.statusLine = error.localizedDescription } }
                    }
                    await planTask?.value
                } else {
                    await planAndExecute(spoken: trimmed, channel: channel)
                }
                return
            }
            if [.clickElement, .focusElement].contains(action.kind), let label = action.parameters["label"],
               !uxSettings.guideMeEnabled,
               compactor.findBestIndex(forLabel: label, in: compactor.compact(tree: frontmostTreeMeta())) == nil {
                DebugLog.shared.log("route", "planner (ambiguous screen target)")
                await planAndExecute(spoken: trimmed, channel: channel)
                return
            }
            DebugLog.shared.log("route", "fast-path -> " + action.kind.rawValue)
            if action.kind == .openApp || action.kind == .switchApp {
                let app = action.parameters["app"] ?? ""
                if !ActionExecutor.isAppAvailable(named: app) {
                    if let url = action.parameters["urlFallback"] {
                        DebugLog.shared.log("route", "no app named '\(app)'; opening \(url) instead")
                        action = VoiceAction(kind: .openURL, parameters: ["url": url, "target": app],
                                             confidence: action.confidence, source: .fastPath)
                    } else {
                        DebugLog.shared.log("route", "no app named '\(app)'; handing to planner")
                        await planAndExecute(spoken: trimmed, channel: channel)
                        return
                    }
                }
            }
            if shouldPaceText(action) {
                activeIntent = trimmed
                let id = workID
                planTask = Task { [weak self] in
                    guard let self, id == self.workID else { return }
                    defer { if id == self.workID { self.activeIntent = "" } }
                    do { _ = try await self.executeStep(action, spoken: trimmed, latencyMs: 5) }
                    catch { if !Task.isCancelled { self.statusLine = error.localizedDescription } }
                }
                await planTask?.value
            } else {
                execute(action, spoken: trimmed)
            }
            return
        }
        if channel == .voice {
            if case .drop(let reason) = SpeechIntentGate.evaluate(trimmed, activeIntent: activeIntent) {
                DebugLog.shared.log("route", "speech gate dropped (\(reason)): \(trimmed.prefix(80))")
                return
            }
        }
        DebugLog.shared.log("route", "planner (no fast-path match)")
        await planAndExecute(spoken: trimmed, channel: channel)
    }

    private func inspectAfterButton(_ title: String) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let id = workID
        buttonFeedback?.cancel()
        buttonFeedback = Task { [weak self] in
            for delay in [220, 450] {
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                guard let self, self.workID == id, !self.killSwitchLatched, !self.humanPaused,
                      NSWorkspace.shared.frontmostApplication == app,
                      let dialog = DialogButtons(pid:app.processIdentifier) else { return }
                let visible = dialog.scan(budgetMS:70).choices
                let choices = visible.filter { FastPathRouter.normalizeTranscript($0) != FastPathRouter.normalizeTranscript(title) }
                if !choices.isEmpty {
                    self.statusLine = "Clicked " + title + " • " + choices.prefix(3).joined(separator:" / ")
                    return
                }
            }
        }
    }

    private func performAppTask(_ task: AppTask) async {
        do {
            let entry = task.entry
            let steps = task.noteBody == nil ? 2 : 3
            progressLabel = "1 of \(steps)"
            try await readyForInput(pid: nil)
            guard InstalledApplications.find(entry.title) == entry.url,
                  !uxSettings.guideMeEnabled, !killSwitchLatched else { throw ControlError.focusChanged }
            if NSWorkspace.shared.frontmostApplication?.bundleURL != entry.url {
                guard execute(.init(kind: .openApp, parameters: ["app": entry.title]), spoken: task.title) else { return }
            }
            let pid = try await waitForApp(entry.title)
            progressLabel = "2 of \(steps)"
            statusLine = task.title + " • " + entry.title
            let action = VoiceAction(kind: .menuCommand, parameters: ["label": task.title])
            for attempt in 0..<6 {
                try await readyForInput(pid: pid)
                guard NSWorkspace.shared.frontmostApplication?.bundleURL == entry.url else { throw ControlError.focusChanged }
                if let menu = AppMenuReader(), menu.pid == pid, menu.supports(task.title) {
                    guard performMenu(action, menu: menu, spoken: task.title), let body = task.noteBody else { return }
                    progressLabel = "3 of 3"
                    guard entry.identifier == "com.apple.Notes" else { throw ControlError.focusChanged }
                    for _ in 0..<30 {
                        try await Task.sleep(for: .milliseconds(70))
                        try await readyForInput(pid: pid)
                        if axReader.emptyEditorFocused(pid: pid) {
                            guard !uxSettings.guideMeEnabled, !killSwitchLatched else { return }
                            let inserted = axReader.insertInEmptyNote(body, pid: pid)
                            statusLine = inserted ? "Created note • \(body.count) characters" : "Couldn’t verify note text. Check Notes."
                            return
                        }
                    }
                    statusLine = "Couldn’t verify a blank note. Nothing typed."
                    return
                }
                if attempt < 5 { try await Task.sleep(for: .milliseconds(180)) }
            }
            statusLine = AXIsProcessTrusted() ? "\(task.title) unavailable in \(entry.title)" : "Allow Accessibility in Setup Wizard"
        } catch { if !Task.isCancelled { statusLine = error.localizedDescription } }
    }

    private func play(_ routine: LearnedRoutine) async {
        guard routine.valid, !uxSettings.guideMeEnabled else { statusLine = "Turn off Guide Me to run routines"; return }
        let index = ApplicationLibrary.shared.index
        let entries = routine.steps.map { step in
            index.apps.filter { $0.identifier == step.bundleID }.max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
        }
        guard entries.allSatisfy({ entry in
            guard let entry else { return false }
            return !AccessibilityReader.protectedApplication(id: entry.identifier, name: entry.title)
        }) else { statusLine = "A routine app is missing or protected"; return }
        var previous: pid_t?
        do {
            for (i, step) in routine.steps.enumerated() {
                try await readyForInput(pid: previous)
                guard !killSwitchLatched, !uxSettings.guideMeEnabled, pendingConfirmation == nil, let entry = entries[i],
                      Bundle(url: entry.url)?.bundleIdentifier == step.bundleID else { throw ControlError.focusChanged }
                statusLine = "Step \(i + 1) of \(routine.steps.count) • \(entry.title)"
                if NSWorkspace.shared.frontmostApplication?.bundleURL != entry.url {
                    if i > 0 && routine.steps[i - 1].bundleID == step.bundleID { throw ControlError.focusChanged }
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    let opened = try await NSWorkspace.shared.openApplication(at: entry.url, configuration: config)
                    for _ in 0..<60 {
                        if NSWorkspace.shared.frontmostApplication?.processIdentifier == opened.processIdentifier { break }
                        try await Task.sleep(for: .milliseconds(50))
                    }
                    try await readyForInput(pid: opened.processIdentifier)
                }
                guard let front = NSWorkspace.shared.frontmostApplication, front.bundleURL == entry.url,
                      front.bundleIdentifier == step.bundleID else { throw ControlError.focusChanged }
                previous = front.processIdentifier
                if let label = step.command {
                    let succeeded = try await LearnedRoutine.performWhenReady(lookup: { () async throws -> AppMenuReader? in
                        try await readyForInput(pid: previous)
                        guard !killSwitchLatched, !uxSettings.guideMeEnabled, pendingConfirmation == nil else {
                            throw ControlError.focusChanged
                        }
                        guard let menu = AppMenuReader(), menu.pid == previous, menu.supports(label) else { return nil }
                        return menu
                    }, perform: { $0.perform(label, executor: executor).success })
                    guard succeeded else {
                        statusLine = "Stopped • \(label) unavailable in \(entry.title)"
                        return
                    }
                }
            }
            statusLine = "Routine finished"
        } catch { if !Task.isCancelled { statusLine = "Routine stopped. Check the app and focus." } }
    }

    private func cancelWork(remember: Bool) {
        lastPlannerRequest = nil
        buttonFeedback?.cancel()
        queuedInputID += 1
        workID += 1
        progressLabel = ""
        candidateID += 1
        candidateTask?.cancel()
        candidateTask = nil
        planTask?.cancel()
        planTask = nil
        if remember && !activeIntent.isEmpty {
            rememberLine("Interrupted request (partly done): \(activeIntent.prefix(240))")
        }
        activeIntent = ""
        steering.finishPlan()
        spokenReplies.stop()
    }

    public func stopCurrentTask() {
        learning.stop()
        stopWork()
        // A button or typed stop must also discard audio already buffered by
        // Speech. Otherwise its next partial can reinstate the cancelled request.
        if isListening {
            (speech as? SessionSpeechTranscribing)?.rotateSession(reason: "manual stop")
        }
    }

    private func stopWork() {
        grok.stop()
        cancelWork(remember: false)
        resetUtterance()
        pendingConfirmation = nil
        clearScreenAnnotations()
        statusLine = isListening ? "Stopped. Still listening" : "Stopped"
        DebugLog.shared.log("control", "task stopped")
    }

    private func resetUtterance() {
        voiceEpoch += 1
        voiceCheck?.cancel()
        lastFilteredPartial = ""
        if onlyMyVoice { ownerAccepted = false }
        isHearingSpeech = false
        incrementalTask?.cancel()
        endpointTask?.cancel()
        speculativePrefetchTask?.cancel()
        speculativePlanner.reset()
        prefetched = nil
        lastPartialText = ""
        consumedPartial = ""
    }

    private static func describeParams(_ params: [String: String]) -> String {
        params.isEmpty ? "" : params.sorted { $0.key < $1.key }
            .map { k, v in k + "=" + (k == "text" ? "<\(v.count) chars>" : v) }
            .joined(separator: " ")
    }

    /// Headless provisioning for local automation: when the app is launched with
    /// VOICEPILOT_BRIDGE_TOKEN_FILE=/path and the bridge is enabled, create a bearer token
    /// (owned by this app in the Keychain, so later reads never prompt) if none is readable,
    /// and write it to that file with 0600 permissions. No effect without the env var.
    private func provisionBridgeTokenFromEnvironmentIfRequested() {
        guard let path = ProcessInfo.processInfo.environment["VOICEPILOT_BRIDGE_TOKEN_FILE"], !path.isEmpty else { return }
        do {
            let token: String
            if let existing = BotBridgeTokenStore.loadToken(), !existing.isEmpty {
                token = existing
            } else {
                token = try BotBridgeTokenStore.regenerateToken()
            }
            let url = URL(fileURLWithPath: path)
            try Data(token.utf8).write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            log("[Bot] bridge token provisioned to file")
        } catch {
            log("[Bot] bridge token provisioning failed")
        }
    }

    public func refreshBotBridge() async {
        let settings = BotBridgeSettingsStore.load()
        if settings.isEnabled {
            provisionBridgeTokenFromEnvironmentIfRequested()
            let backend = CoordinatorBotBridge(coordinator: self)
            let dispatcher = BotBridgeDispatcher(backend: backend)
            let server = BotBridgeHTTPServer(dispatcher: dispatcher, settings: settings)
            botBridgeServer?.stop()
            botBridgeServer = server
            try? server.start()
            log("[Bot] bridge listening on 127.0.0.1:\(settings.port)")
        } else {
            botBridgeServer?.stop()
            botBridgeServer = nil
        }
    }

    public func setSpeakerThreshold(_ value: Double) {
        if usesNeuralVoiceID {
            neuralSpeakerThreshold = min(0.75, max(0.30, value))
            UserDefaults.standard.set(neuralSpeakerThreshold, forKey: "ownerNeuralThresholdV1")
        } else {
            speakerThreshold = min(0.90, max(0.60, value))
            UserDefaults.standard.set(speakerThreshold, forKey: "ownerThresholdV2")
        }
    }

    func setOnlyMyVoice(_ enabled: Bool) {
        guard !enrollingVoice else { return }
        let resume = isListening
        stopListening()
        if enabled { liveStream.stop() }
        onlyMyVoice = enabled
        UserDefaults.standard.set(enabled, forKey: "onlyMyVoice")
        if resume { Task { await startListeningRequestingPermissions(reason: "speaker filter changed") } }
    }

    func changeProfiles(_ change: (inout SpeakerRoster) throws -> Void) throws {
        guard profileError == nil, !enrollingVoice else { throw SpeakerRoster.Issue.unreadable }
        var next = speakers
        try change(&next)
        try next.save(at: VoicePilotPaths.voiceprintURL)
        speakers = next
        sampleResult = ""
        setOnlyMyVoice(true)
    }

    func enrollVoice(_ samples: [[Double]], name: String) throws {
        guard samples.count == OwnerVoice.phrases.count,
              samples.allSatisfy({ $0.count == OwnerVoice.width }),
              samples.allSatisfy({ a in samples.allSatisfy { OwnerVoice.similarity(a, $0) >= 0.55 } })
        else { throw SpeakerRoster.Issue.inconsistent }
        let profile = Voiceprint(features: samples.flatMap { $0 }, sampleRate: 8000)
        try changeProfiles { try $0.add(name, print: profile) }
        finishRecordingSession()
    }

    /// Layer 3: Enrolls a 4-clip Neural Voice ID profile (all L2-normalized clip embeddings saved).
    func enrollNeuralVoice(_ clips: [[Float]], name: String, replacing id: UUID? = nil) throws {
        guard clips.count == OwnerVoice.neuralPrompts.count,
              clips.allSatisfy({ $0.count == NeuralSpeakerEngine.embeddingDim }) else {
            throw SpeakerRoster.Issue.inconsistent
        }
        let profile = Voiceprint(
            features: [],
            sampleRate: KaldiFbank.targetSampleRate,
            clipEmbeddings: clips,
            modelVersion: MultiClipMatcher.neuralModelVersion
        )
        try changeProfiles { try $0.upsert(name, print: profile, replacing: id) }
        finishRecordingSession()
    }

    func recordNeuralClip(seconds: Int) async throws -> [Float] {
        guard !enrollingVoice, !killSwitchLatched, !learning.recording, !hasActiveWork, pendingConfirmation == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw SpeechPipelineError.noInput }
        if !recordingSession { resumeAfterEnrollment = isListening }
        recordingSession = true
        stopListening()
        liveStream.stop()
        enrollingVoice = true
        let epoch = voiceEpoch
        let mic = MicrophoneCapture()
        enrollmentMic = mic
        let segment = VoiceSegment()
        mic.onBuffer = { pcm, rate in segment.append(pcm, rate: rate) }
        defer {
            mic.stop()
            enrollmentMic = nil
            enrollingVoice = false
            if Task.isCancelled { finishRecordingSession() }
        }
        try mic.start()
        try await Task.sleep(for: .seconds(max(2, seconds)))
        mic.stop()
        let (samples, rate) = segment.take()
        try Task.checkCancellation()
        guard !killSwitchLatched, epoch == voiceEpoch else { throw CancellationError() }
        let res = await Task.detached(priority: .userInitiated) {
            NeuralSpeakerEngine.shared.embed(samples, sampleRate: rate)
        }.value
        guard let res else { throw SpeakerVerificationError.emptyEnrollment }
        DebugLog.shared.log("voice", String(format: "enrolled neural clip dim=%d ms=%.1f", res.embedding.count, res.latencyMs))
        return res.embedding
    }

    func finishRecordingSession() {
        recordingSession = false
        let resume = resumeAfterEnrollment
        resumeAfterEnrollment = false
        if resume && !killSwitchLatched && !uxSettings.micMuted {
            Task { await startListeningRequestingPermissions(reason: "finished voice enrollment") }
        }
    }

    func recordVoiceSample(test: Bool) async throws -> [Double] {
        guard !enrollingVoice, !killSwitchLatched, !learning.recording, !hasActiveWork, pendingConfirmation == nil,
              AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { throw SpeechPipelineError.noInput }
        if !recordingSession { resumeAfterEnrollment = isListening }
        recordingSession = true
        stopListening()
        liveStream.stop()
        enrollingVoice = true
        let epoch = voiceEpoch
        let mic = MicrophoneCapture()
        enrollmentMic = mic
        let segment = VoiceSegment()
        mic.onBuffer = { pcm, rate in segment.append(pcm, rate: rate) }
        defer {
            mic.stop()
            enrollmentMic = nil
            enrollingVoice = false
            if test || Task.isCancelled { finishRecordingSession() }
        }
        try mic.start()
        try await Task.sleep(for: .seconds(5))
        mic.stop()
        let (samples, rate) = segment.take()
        try Task.checkCancellation()
        guard !killSwitchLatched, epoch == voiceEpoch else { throw CancellationError() }
        if test {
            let roster = speakers
            let match = await Task.detached { roster.match(samples, rate: rate) }.value
            try Task.checkCancellation()
            guard epoch == voiceEpoch else { throw CancellationError() }
            let thr = activeSpeakerThreshold
            let label = match.ambiguous || match.score < thr ? "No clear match" : (match.person?.name ?? "Unknown")
            sampleResult = label + (match.accepted(at: thr) ? " • allowed" : " • ignored") + String(format: " • %.2f (%@, %.0f ms)", match.score, match.backend, match.latencyMs)
            return []
        }
        let result = await Task.detached { OwnerVoice.enrollmentSample(samples, rate: rate) }.value
        guard let result else { throw SpeakerVerificationError.emptyEnrollment }
        return result
    }

    private func verifyUtterance(_ text: String) {
        endpointTask?.cancel()
        lastFilteredPartial = ""
        guard onlyMyVoice, isListening, !uxSettings.micMuted, !killSwitchLatched,
              let recognizer = speech as? OnDeviceSpeechRecognizer, speakers.hasAllowed else { return }
        let roster = speakers
        let (samples, rate) = recognizer.takeOwnerAudio()
        recognizer.rotateSession(reason: "speaker check")
        let epoch = voiceEpoch
        let queued = queuedInputID
        voiceCheck?.cancel()
        ownerAccepted = false
        let durSec = rate > 0 ? Double(samples.count) / rate : 0
        voiceCheck = Task { [weak self] in
            // Layer 1: System-audio correlation / bleed gate before speaker verification.
            let bleed = SystemAudioReference.shared.evaluateBleedGate(durationSeconds: durSec)
            if bleed.isBleed {
                await MainActor.run { [weak self] in
                    guard let self, !Task.isCancelled, epoch == voiceEpoch else { return }
                    self.voiceCheck = nil
                    self.liveTranscript = "[speaker bleed ignored]"
                    DebugLog.shared.log("voice", String(format: "gated as system-audio bleed (corr=%.2f, ratio=%.2f)", bleed.correlation, bleed.residualRatio))
                }
                return
            }
            // Layer 2 & 3: Native CoreML neural speaker embedding + multi-clip closest-prototype scoring.
            let match = await Task.detached(priority: .userInitiated) {
                roster.match(samples, rate: rate)
            }.value
            guard let self, !Task.isCancelled, epoch == voiceEpoch, queued == queuedInputID,
                  onlyMyVoice, isListening, !killSwitchLatched, !uxSettings.micMuted else { return }
            voiceCheck = nil
            ownerMatch = match.score
            let threshold = match.backend == "neural" ? neuralSpeakerThreshold : speakerThreshold
            guard match.accepted(at: threshold) else {
                liveTranscript = "[unverified speaker ignored]"
                let reason = (match.ambiguous ? " ambiguous" : "") + (match.person == nil ? " noMatch" : (match.person?.allowed == false ? " speakerNotAllowed" : ""))
                DebugLog.shared.log("voice", String(format: "ignored unverified utterance backend=%@ score=%.3f bestClip=%d threshold=%.2f ms=%.1f audio=%.2fs", match.backend, match.score, match.bestClip, threshold, match.latencyMs, durSec) + reason)
                return
            }
            DebugLog.shared.log("voice", String(format: "verified %@ backend=%@ score=%.3f bestClip=%d threshold=%.2f ms=%.1f audio=%.2fs", match.person?.name ?? "owner", match.backend, match.score, match.bestClip, threshold, match.latencyMs, durSec))
            ownerAccepted = true
            liveTranscript = text
            await processInstruction(text, channel: .voice, resetPartial: false, verified: true)
        }
    }

    /// Starts listening after making sure Microphone + Speech Recognition are authorized.
    /// Requests them (macOS prompt) when undetermined, and logs/report every failure instead of failing silently.
    public func startListeningRequestingPermissions(reason: String) async {
        guard !isListening, !learning.recording, !enrollingVoice, !recordingSession else { return }
        if uxSettings.micMuted {
            DebugLog.shared.log("voice", "not starting listening (\(reason)): mic muted in floating bar")
            statusLine = "Mic muted"
            return
        }
        var mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic == .notDetermined {
            DebugLog.shared.log("permission", "requesting Microphone permission")
            _ = await PermissionsOnboarding.requestMicrophone()
            mic = AVCaptureDevice.authorizationStatus(for: .audio)
        }
        var speechAuth = SFSpeechRecognizer.authorizationStatus()
        if speechAuth == .notDetermined {
            DebugLog.shared.log("permission", "requesting Speech Recognition permission")
            _ = await PermissionsOnboarding.requestSpeech()
            speechAuth = SFSpeechRecognizer.authorizationStatus()
        }
        DebugLog.shared.log("permission", "listen start (\(reason)): microphone=\(Self.describe(mic.rawValue)) speech=\(Self.describe(speechAuth.rawValue)) accessibility=\(AXIsProcessTrusted()) screenRecording=\(CGPreflightScreenCaptureAccess())")
        if mic != .authorized {
            let msg = "Microphone access not granted — enable VoicePilot in System Settings > Privacy & Security > Microphone"
            DebugLog.shared.log("permission", msg)
            statusLine = msg
            log(msg)
            return
        }
        if speechAuth != .authorized {
            let msg = "Speech Recognition not granted — enable VoicePilot in System Settings > Privacy & Security > Speech Recognition"
            DebugLog.shared.log("permission", msg)
            statusLine = msg
            log(msg)
            return
        }
        do {
            try startListening()
        } catch SpeechPipelineError.enrollYourVoiceFirst {
            statusLine = "Choose an allowed speaker in Settings → Voice Profiles."
        } catch {
            let msg = "Could not start listening: \(error)"
            DebugLog.shared.log("error", msg)
            statusLine = msg
            log(msg)
        }
    }

    public static func describe(_ raw: Int) -> String {
        switch raw {
        case 0: return "notDetermined"
        case 1: return "restricted"
        case 2: return "denied"
        case 3: return "authorized"
        default: return "unknown(\(raw))"
        }
    }

    public func logPermissionSnapshot(context: String) {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio).rawValue
        let sp = SFSpeechRecognizer.authorizationStatus().rawValue
        DebugLog.shared.log("permission", "\(context): microphone=\(Self.describe(mic)) speech=\(Self.describe(sp)) accessibility=\(AXIsProcessTrusted()) screenRecording=\(CGPreflightScreenCaptureAccess()) voiceprintEnrolled=\(enrolledVoice) micMuted=\(uxSettings.micMuted)")
    }

    public func startListening(speech: SpeechTranscribing? = nil) throws {
        guard !enrollingVoice, !recordingSession else { throw SpeechPipelineError.noInput }
        if onlyMyVoice && !enrolledVoice { throw SpeechPipelineError.enrollYourVoiceFirst }
        clearKillSwitchLatch()
        let pipeline: SpeechTranscribing
        if let speech {
            pipeline = speech
        } else {
            pipeline = OnDeviceSpeechRecognizer(capture: capture)
        }
        if let onDevice = pipeline as? OnDeviceSpeechRecognizer {
            onDevice.requiresOwner = onlyMyVoice
            onDevice.onAudioBuffer = { [weak self] buffer, rate in
                Task { @MainActor in self?.handleAudio(buffer: buffer, sampleRate: rate) }
            }
            onDevice.onSignalMissing = { [weak self] missing in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let warning = "No mic signal. Check Sound → Input."
                    if missing { self.statusLine = warning }
                    else if self.statusLine == warning { self.statusLine = "Listening…" }
                }
            }
            onDevice.onError = { [weak self] message in
                Task { @MainActor in
                    guard let self else { return }
                    DebugLog.shared.log("speech", "recognition stopped: " + message)
                    self.isListening = false
                    self.statusLine = "Speech stopped: \(message)"
                }
            }
        }
        if let session = pipeline as? SessionSpeechTranscribing {
            // Don't queue another hop past a manual stop after the recognizer
            // has already checked its session generation.
            session.onSessionRestart = { [weak self] reason in
                MainActor.assumeIsolated { self?.handleSessionRestart(reason: reason) }
            }
            session.onPartial = { [weak self] text in
                MainActor.assumeIsolated { self?.handlePartial(text) }
            }
            session.onFinal = { [weak self] text in
                MainActor.assumeIsolated { self?.handleFinal(text) }
            }
        } else {
            pipeline.onPartial = { [weak self] text in
                Task { @MainActor in self?.handlePartial(text) }
            }
            pipeline.onFinal = { [weak self] text in
                Task { @MainActor in self?.handleFinal(text) }
            }
        }
        guard !onlyMyVoice || pipeline is OnDeviceSpeechRecognizer else { throw SpeechPipelineError.recognizerUnavailable }
        self.speech = pipeline
        do {
            try pipeline.start()
        } catch {
            DebugLog.shared.log("error", "speech pipeline start failed: \(error)")
            throw error
        }
        isListening = true
        DebugLog.shared.log("voice", "listening started; onlyMyVoice=\(onlyMyVoice)")
        statusLine = onlyMyVoice ? "Listening for allowed voices…" : "Listening • all speakers"
        log("Listening…")
    }

    public func stopListening() {
        queuedInputID += 1
        let was = isListening
        ownerAccepted = false
        resetUtterance()
        speech?.stop()
        isListening = false
        log(was ? "Stopped" : "Stopped (was not listening)")
    }

    public func killSwitch() {
        enrollmentMic?.stop()
        grok.stop()
        learning.stop(resumeListening: false)
        stopListening()
        pendingConfirmation = nil
        liveTranscript = ""
        consumedPartial = ""
        killSwitchLatched = true
        cancelWork(remember: false)
        clearScreenAnnotations()
        spokenReplies.stop()
        statusLine = "Stopped"
        log("Kill switch")
    }

    public func clearKillSwitchLatch() {
        killSwitchLatched = false
    }

    public func frontmostTreeMeta() -> AXCompactTree {
        axReader.frontmostAppTree() ?? AXCompactTree(appName: "Unknown", roots: [])
    }

    public func compactAXJSON() throws -> String {
        let raw = frontmostTreeMeta()
        let compact = compactor.compact(tree: raw)
        return try compactor.serializeJSON(compact)
    }

    public func botGetScreenDSL(_ params: ScreenDSLQueryParams) async throws -> BotScreenDSLResult {
        try await screenDSLService.fetch(params: params)
    }

    public func refreshMatrixInspector(params: ScreenDSLQueryParams, modeOverride: VisualRepresentationMode) async throws -> BotScreenDSLResult {
        try await screenDSLService.fetchForInspector(params: params, modeOverride: modeOverride)
    }

    public func botZoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool) async throws -> ZoomInspectResult {
        try await screenDSLService.zoomInspect(params, includeJPEG: includeJPEG)
    }

    func localBotButtons(pid: pid_t) -> [(String, AXCompactNode)] {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return [] }
        let tree = compactor.compact(tree: frontmostTreeMeta())
        return tree.roots.compactMap { node in
            guard node.role == "button", node.isEnabled, !node.isSecure, let raw = node.title,
                  let name = StandardCommand.canonical(raw) else { return nil }
            return (name, node)
        }
    }

    func localBotSelect(_ command: LocalBotCommand, pid: pid_t) -> String {
        let matches = localBotButtons(pid: pid).filter { $0.0 == StandardCommand.canonical(command.label) }
        guard matches.count == 1, let (name, node) = matches.first, let f = node.frame,
              f.width > 0, f.height > 0, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return "Error • no unique supported button" }
        if command.verb == .click {
            let fresh = compactor.compact(tree: frontmostTreeMeta())
            guard fresh.roots.indices.contains(node.index), fresh.roots[node.index] == node,
                  let element = axReader.element(atIndex: node.index, in: fresh),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else { return "Error • could not press button" }
        }
        screenOverlay.showTarget(CGPoint(x: f.x + f.width / 2, y: f.y + f.height / 2), speed: uxSettings.cursorSpeed, hold: 2)
        statusLine = "Local bot • " + name
        return command.verb == .click ? "Pressed " + name : "Highlighted " + name
    }

    public func performBotAction(_ action: VoiceAction, userConfirmed: Bool) -> BotPerformResult {
        if let stale = validateSnapshotForAction(action) {
            DebugLog.shared.log("bridge", "perform_action " + action.kind.rawValue + " rejected: stale_snapshot (" + stale + ")")
            return BotPerformResult(
                success: false,
                detail: "stale_snapshot",
                needsConfirmation: false,
                usedFallback: false,
                outcomeSummary: stale
            )
        }
        let inputKinds: Set<VoiceAction.Kind> = [.clickElement, .clickPoint, .clickTarget, .doubleClick, .focusElement, .typeText, .dictateText, .hotkey, .scrollUp, .scrollDown, .scrollTop, .scrollBottom, .copy, .paste, .undo, .closeTab, .nextTab, .previousTab]
        if inputKinds.contains(action.kind), !AXIsProcessTrusted() {
            DebugLog.shared.log("permission", "perform_action " + action.kind.rawValue + " refused: Accessibility permission not granted to VoicePilot")
            return BotPerformResult(success: false, detail: "accessibility_permission_missing", needsConfirmation: false, usedFallback: false, outcomeSummary: "Grant Accessibility to VoicePilot in System Settings > Privacy & Security")
        }
        if killSwitchLatched {
            return BotPerformResult(success: false, detail: "Kill switch latched", needsConfirmation: false, usedFallback: false)
        }
        if pendingConfirmation != nil {
            return BotPerformResult(success: false, detail: "Pending confirmation", needsConfirmation: true, usedFallback: false)
        }
        if safety.requiresConfirmation(for: action) {
            pendingConfirmation = action
            logBot("Confirm required: " + action.kind.rawValue)
            return BotPerformResult(success: false, detail: "Confirmation required", needsConfirmation: true, usedFallback: false)
        }
        guard !humanPaused, !learning.recording, !AccessibilityReader.protectedAppInFront,
              SecureFieldPolicy.allowsAction(action.kind, secureFieldFocused: axReader.secureFocus()) else {
            return BotPerformResult(success: false, detail: "Control paused or protected", needsConfirmation: false, usedFallback: false)
        }
        if action.kind == .clickElement, let dslIndex = action.parameters["dslIndex"].flatMap(Int.init),
           let point = screenDSLService.logicalPoint(forDSLIndex: dslIndex) {
            let before = screenDSLService.quickWorldSnapshot()
            executor.clickLogical(point: point)
            let after = screenDSLService.quickWorldSnapshot()
            let summary = screenDSLService.summarizeActionChange(action: action, targetEntityID: action.parameters["entityId"], before: before, after: after)
            logBot("click dslIndex \(dslIndex) @\(Int(point.x)),\(Int(point.y)) | \(summary)")
            return BotPerformResult(success: true, detail: "clicked dsl index \(dslIndex)", needsConfirmation: false, usedFallback: true, outcomeSummary: summary)
        }
        if action.kind == .menuCommand {
            guard let title = action.parameters["label"].flatMap(StandardCommand.canonical), let menu = AppMenuReader(),
                  !uxSettings.guideMeEnabled else {
                return BotPerformResult(success: false, detail: "Menu unavailable", needsConfirmation: false, usedFallback: false)
            }
            let result = menu.perform(title, executor: executor)
            return BotPerformResult(success: result.success, detail: result.detail, needsConfirmation: false, usedFallback: result.usedFallback)
        }
        let (ok, summary) = runBotWithObservation(action)
        return BotPerformResult(success: ok, detail: ok ? "executed" : "action failed", needsConfirmation: false, usedFallback: false, outcomeSummary: summary)
    }

    public func botCaptureWindow(_ params: BotCaptureParams) async throws -> BotCaptureResult {
        let started = CFAbsoluteTimeGetCurrent()
        if #available(macOS 14.0, *) {
            let vision = VisionScreenCapture()
            let frame: VisionCaptureFrame?
            if params.mode == .zoom, let b = params.logicalBounds {
                frame = await vision.captureZoomRegion(logicalBounds: b)
            } else {
                frame = await vision.captureForVision()
            }
            guard let frame else {
                return BotCaptureResult(skippedDuplicate: false, jpegBase64: nil, outputWidth: 0, outputHeight: 0, geometryJSON: "{}")
            }
            let geomJSON = (try? JSONEncoder().encode(frame.geometry)).flatMap { String(decoding: $0, as: UTF8.self) } ?? "{}"
            let b64 = frame.jpegData?.base64EncodedString()
            let latency = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
            if !frame.skippedDuplicate {
                usageTracker.record(
                    provider: "screencapturekit",
                    modelID: "vision-fallback",
                    callKind: .vision,
                    promptTokens: 0,
                    completionTokens: 0,
                    tokensEstimated: true,
                    usedScreenDSL: false,
                    usedScreenshot: true,
                    latencyMs: latency,
                    isLocal: true
                )
            }
            return BotCaptureResult(
                skippedDuplicate: frame.skippedDuplicate,
                jpegBase64: b64,
                outputWidth: frame.geometry.outputSize.width,
                outputHeight: frame.geometry.outputSize.height,
                geometryJSON: geomJSON
            )
        }
        throw BotBridgeRuntimeError.inactive
    }

    private func handleAudio(buffer: AVAudioPCMBuffer, sampleRate: Double) {
        guard isListening, buffer.frameLength > 0, let channel = buffer.floatChannelData?[0] else { return }
        var rms: Float = 0
        vDSP_rmsqv(channel, 1, &rms, vDSP_Length(buffer.frameLength))
        (speech as? OnDeviceSpeechRecognizer)?.observedAudio(rms: rms)
        let level = min(1, rms * 12)
        if abs(level - micLevel) > 0.015 { micLevel = level }
        if !onlyMyVoice && !ownerAccepted { ownerAccepted = true }
    }

    private func handlePartial(_ text: String) {
        if onlyMyVoice {
            guard isListening, !killSwitchLatched, !uxSettings.micMuted, !text.isEmpty,
                  text != lastFilteredPartial else { return }
            lastFilteredPartial = text
            ownerAccepted = false
            endpointTask?.cancel()
            endpointTask = Task { [weak self] in
                do {
                    try await Task.sleep(for: .milliseconds(420))
                    while (self?.speech as? OnDeviceSpeechRecognizer)?.speechStillActive == true {
                        try await Task.sleep(for: .milliseconds(60))
                    }
                } catch { return }
                guard let self, !Task.isCancelled, lastFilteredPartial == text else { return }
                verifyUtterance(text)
            }
            return
        }
        guard isListening, !killSwitchLatched else { return }
        guard ownerAccepted, !uxSettings.micMuted else {
            liveTranscript = uxSettings.micMuted ? "[mic muted]" : "[non-owner suppressed]"
            logSuppressionOnce(partial: text)
            return
        }
        guard text != lastPartialText else { return }
        liveTranscript = text
        lastPartialText = text
        isHearingSpeech = true
        endpointTask?.cancel()
        incrementalTask?.cancel()
        let tail = FastPathRouter.unconsumedRawTail(partial: text, consumed: consumedPartial)
        let relevance = SpeechRelevance.classify(tail, activeIntent: activeIntent)
        if relevance == .stop {
            // Keep this session until the end of the spoken stop phrase.
            stopWork()
            consumedPartial = FastPathRouter.normalizeTranscript(text)
            lastPartialText = text
        } else if relevance == .correction {
            cancelWork(remember: true)
            statusLine = "Adjusting…"
            DebugLog.shared.log("control", "clear correction, dropped pending actions")
        }
        // Only commit reversible scrolling early. Let application names,
        // navigation and tab commands stabilize before consuming anything.
        var consumed = consumedPartial
        if !humanPaused, activeIntent.isEmpty,
           let match = router.matchIncremental(partialTranscript: text, alreadyConsumed: &consumed),
           [.scrollUp, .scrollDown, .scrollTop, .scrollBottom].contains(match.action.kind) {
            incrementalTask = Task { [weak self, consumed] in
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self, self.isListening, self.ownerAccepted, !self.humanPaused,
                      !self.uxSettings.micMuted, self.lastPartialText == text else { return }
                self.consumedPartial = consumed
                if self.planTask != nil {
                    DebugLog.shared.log("control", "new command supersedes running planner loop")
                    self.cancelWork(remember: false)
                }
                DebugLog.shared.log("route", "fast-path (partial) -> " + match.action.kind.rawValue)
                self.execute(match.action, spoken: tail)
            }
        }
        let delay = max(300, router.pauseMilliseconds(for: tail))
        let shortButton = ButtonRequest(tail)?.navigation == true
        speculativePrefetchTask?.cancel()
        if !shortButton, !humanPaused, relevance != .stop, relevance != .aside, router.match(transcript: tail) == nil {
            _ = speculativePlanner.observePartial(tail, now: Date(), ownerVerified: true, isComplex: true)
            speculativePrefetchTask = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(360)) } catch { return }
                guard let self, self.ownerAccepted, !self.humanPaused, !self.uxSettings.micMuted,
                      self.speculativePlanner.observePartial(tail, now: Date(), ownerVerified: true, isComplex: true) != nil,
                      let app = NSWorkspace.shared.frontmostApplication, !self.axReader.secureFocus(),
                      let tree = self.axReader.frontmostAppTree() else { return }
                self.prefetched = (tree, Date(), app.processIdentifier)
            }
        }
        endpointTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
            guard let self, self.isListening, self.ownerAccepted, !self.uxSettings.micMuted else { return }
            if shortButton {
                for _ in 0..<10 {
                    guard (self.speech as? OnDeviceSpeechRecognizer)?.speechStillActive == true else { break }
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
            }
            guard self.lastPartialText == text, !Task.isCancelled else { return }
            await self.endOfUtterance(text, reason: "pause")
        }
    }

    private var endpointTask: Task<Void, Never>?
    private var lastPartialText = ""

    /// Short memory of the conversation for the planner: what was said, what was done, whether it worked.
    private var recentHistory: [(at: Date, line: String)] = []
    private var lastPlannerRequest: String?

    static func isContinuationPhrase(_ text: String) -> Bool {
        let n = FastPathRouter.normalizeTranscript(text)
        return ["continue", "keep going", "continue please", "do what i just told you to do", "do what i just told you", "do what i said", "do it", "finish it", "finish that"].contains(n)
    }

    private func recordHistory(said: String, did action: VoiceAction, result: ActionExecutionResult) {
        var params = action.parameters
        if let text = params["text"] { params["text"] = String(text.prefix(80)) }
        let line = "said \"\(said.prefix(120))\" -> \(action.kind.rawValue) \(Self.describeParams(params)) -> " + (result.success ? "ok" : "failed: \(result.detail)")
        rememberLine(line)
    }

    private var lastScroll: (kind: VoiceAction.Kind, at: Date)?
    /// Last scroll direction if a scroll ran in the last 60 s.
    func recentScrollDirection() -> VoiceAction.Kind? {
        guard let l = lastScroll, Date().timeIntervalSince(l.at) < 60 else { return nil }
        return l.kind
    }

    /// Test hooks: the generation token that stale planner/loop work is checked against.
    var workGenerationForTesting: Int { workID }
    func cancelWorkForTesting() { cancelWork(remember: false) }

    private func rememberLine(_ line: String) {
        recentHistory.append((Date(), SecurityScrubber().scrubSecrets(in: line)))
        if recentHistory.count > 10 { recentHistory.removeFirst(recentHistory.count - 10) }
    }

    private func renderRecentHistory(frontmostApp: String) -> String {
        let cutoff = Date().addingTimeInterval(-15 * 60)
        let lines = recentHistory.filter { $0.at > cutoff }.map { $0.line }
        return (lines.isEmpty ? "(nothing yet)" : lines.joined(separator: "\n")) + "\nNow in front: \(frontmostApp)"
    }

    /// Runs the not-yet-handled tail of the running transcript as one instruction, then starts a fresh
    /// recognition session so the next sentence begins with an empty transcript.
    private func endOfUtterance(_ text: String, reason: String) async {
        isHearingSpeech = false
        let tail = FastPathRouter.unconsumedRawTail(partial: text, consumed: consumedPartial)
        consumedPartial = FastPathRouter.normalizeTranscript(text)
        finishPrefetch(for: tail)
        if reason == "pause" {
            endpointTask = nil
            (speech as? SessionSpeechTranscribing)?.rotateSession(reason: "sentence handled")
        }
        guard !tail.isEmpty else { return }
        guard SpeechRelevance.classify(tail, activeIntent: activeIntent) != .aside else { return }
        DebugLog.shared.log("speech", "utterance end (\(reason))")
        await ingestInstruction(tail, channel: .voice, resetPartial: false)
    }

    /// A new recognition session began: run any words the old one heard but never handled, then reset.
    private func handleSessionRestart(reason: String) {
        lastFilteredPartial = ""
        isHearingSpeech = false
        endpointTask?.cancel()
        incrementalTask?.cancel()
        let pending = FastPathRouter.unconsumedRawTail(partial: lastPartialText, consumed: consumedPartial)
        lastPartialText = ""
        consumedPartial = ""
        if reason != "sentence handled" {
            DebugLog.shared.log("speech", "recognition restarted: \(reason)")
        }
        guard !pending.isEmpty, ownerAccepted, !uxSettings.micMuted else { return }
        DebugLog.shared.log("speech", "utterance end (session ended)")
        queueRecognizedInstruction(pending)
    }

    private var lastSuppressionLog = Date.distantPast
    private func logSuppressionOnce(partial: String) {
        guard Date().timeIntervalSince(lastSuppressionLog) > 3 else { return }
        lastSuppressionLog = Date()
        DebugLog.shared.log("voice", (uxSettings.micMuted ? "heard speech but mic is muted" : "heard speech but speaker not accepted (ownerMatch=\(String(format: "%.2f", ownerMatch)))"))
    }

    private func handleFinal(_ text: String) {
        if onlyMyVoice { if !text.isEmpty { verifyUtterance(text) }; return }
        isHearingSpeech = false
        guard isListening, !killSwitchLatched else { return }
        DebugLog.shared.log("speech", "final transcript (ownerAccepted=\(ownerAccepted) muted=\(uxSettings.micMuted))")
        guard ownerAccepted, !uxSettings.micMuted else {
            DebugLog.shared.log("voice", "final transcript dropped: " + (uxSettings.micMuted ? "mic muted" : "speaker not accepted as owner"))
            return
        }
        finishPrefetch(for: text)
        incrementalTask?.cancel()
        endpointTask?.cancel()
        // Mark it handled now; the recognizer then starts a fresh session (handleSessionRestart resets state).
        let tail = FastPathRouter.unconsumedRawTail(partial: text, consumed: consumedPartial)
        consumedPartial = FastPathRouter.normalizeTranscript(text)
        lastPartialText = text
        guard !tail.isEmpty else { return }
        DebugLog.shared.log("speech", "utterance end (final)")
        queueRecognizedInstruction(tail)
    }

    private func queueRecognizedInstruction(_ text: String) {
        let id = queuedInputID
        Task { [weak self] in
            guard let self, self.queuedInputID == id else { return }
            await self.ingestInstruction(text, channel: .voice, resetPartial: false)
        }
    }

    private func finishPrefetch(for text: String) {
        speculativePrefetchTask?.cancel()
        if case .reusePrefetch = speculativePlanner.finalize(text) { return }
        prefetched = nil
    }

    private func planAndExecute(spoken: String, channel: InstructionChannel, forceVisual: Bool = false) async {
        activeIntent = spoken
        let current = workID
        statusLine = "Thinking…"
        planTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.workID == current else { return }
            await self.planBody(spoken: spoken, channel: channel, forceVisual: forceVisual)
        }
        await planTask?.value
    }

    private func readyForInput(pid: pid_t?) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while humanPaused || AccessibilityReader.protectedAppInFront {
            if ContinuousClock.now >= deadline { throw ControlError.focusChanged }
            try await Task.sleep(for: .milliseconds(80))
        }
        try Task.checkCancellation()
        if let pid, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid {
            throw ControlError.focusChanged
        }
    }

    private enum ControlError: LocalizedError {
        case focusChanged, document, unavailable
        var errorDescription: String? {
            switch self {
            case .focusChanged: return "The target changed. I stopped before acting."
            case .document: return "Couldn’t verify a new TextEdit document"
            case .unavailable: return "Check the planner in Models & Usage"
            }
        }
    }

    // Keep exactly one base and its deltas. SNAP IDs and the latest representation
    // always stay in the mutable tail, including on the first frame.
    private func plannerContext(tree: AXCompactTree) async throws -> String {
        let params = ScreenDSLQueryParams(mode: .diff, includeOCRFallback: true, representationMode: .accessibility)
        _ = try await plannerScreen.buildFrame(params: params, inspectorOverride: nil, existingTree: tree)
        guard let frame = plannerScreen.lastWorldFrame else { return "" }
        if frame.streamKind == .keyframe { plannerFrames.removeAll() }
        plannerFrames.append(frame.worldStream.text)
        let body = plannerFrames.joined(separator: "\n") + "\n--- REP ---\nSNAP " + frame.worldModel.snapshotID + "\n" + frame.representationBody
        DebugLog.shared.log("planner", "\(frame.streamKind.rawValue) seq=\(frame.worldStream.sequence)")
        return injectionGuard.wrapForPlanner(screenFrame: SecurityScrubber().scrubSecrets(in: body))
    }

    private func planBody(spoken: String, channel: InstructionChannel, candidate: Int? = nil,
                          previousScreens: [AXCompactTree] = [], continuingWith backend: TrackedHTTPPlannerBackend? = nil,
                          forceVisual: Bool = false, visualRetries: Int = 0, retryNote: String? = nil,
                          loopStep: Int = 0, stalledTurns: Int = 0, workingMemory: [String] = []) async {
        let started = Date()
        var current = workID
        var ownsPlan = candidate == nil
        defer {
            if ownsPlan && current == workID {
                activeIntent = ""
                progressLabel = ""
                steering.finishPlan()
            }
        }
        do {
            try Task.checkCancellation()
            // Secure-field focus does not block planning/clicking; text entry is guarded in ActionExecutor.
            guard !AccessibilityReader.protectedAppInFront, let front = NSWorkspace.shared.frontmostApplication else {
                throw ControlError.focusChanged
            }
            let requestPID = front.processIdentifier
            let previousIntent = activeIntent
            let routing = ModelSettingsStore.loadRouting()
            let tracker = usageTracker
            // Every planner turn carries the unified screen view (AX + OCR + Set-of-Marks screenshot),
            // so it needs real screen reasoning: always use the smart model when dual routing is on.
            let planner = await Task.detached {
                backend ?? ModelPlannerFactory.makePlanner(tracker: tracker, routing: routing, complex: true)
            }.value
            if let planner {
                DebugLog.shared.log("planner", "model \(planner.config.preset.rawValue)/\(planner.modelID)")
            }
            try await readyForInput(pid: requestPID)
            guard let planner, planner.config.preset != .anthropic || planner.apiKey?.isEmpty == false else {
                throw ControlError.unavailable
            }
            let raw: AXCompactTree
            if let cached = prefetched, cached.pid == requestPID, Date().timeIntervalSince(cached.time) < 1,
               cached.tree.windowTitle == axReader.frontmostAppTree(maxDepth: 0)?.windowTitle {
                raw = cached.tree
                DebugLog.shared.log("planner", "reused AX prefetch")
            } else {
                raw = frontmostTreeMeta()
            }
            prefetched = nil
            let compact = compactor.compact(tree: raw)
            if previousScreens.contains(compact) {
                statusLine = "The screen hasn’t changed. I stopped before repeating the action."
                return
            }
            let axJSON = SecurityScrubber().scrubSecrets(in: (try? compactor.serializeJSON(compact)) ?? "{}")
            // Unified Fused Screen View: always capture AX + OCR + Set-of-Marks screenshot in parallel on every planner turn.
            let unified = desktopServices ? await UnifiedScreenView.capture(pid: requestPID, compactTree: compact, maxWidth: 1280) : nil
            let wrapped = unified == nil ? try await plannerContext(tree: raw) : ""
            try await readyForInput(pid: requestPID)
            var context = candidate == nil ? "" : "\nWork already underway: \(previousIntent). Ignore unrelated talk."
            if !previousScreens.isEmpty {
                context += "\nFresh screen after completing earlier steps. Continue only the unfinished part of the original request using the new controls. Do not repeat completed steps."
            }
            if !workingMemory.isEmpty {
                context += "\nWorking memory from earlier steps (extracted from previous apps/screens):\n- " + workingMemory.joined(separator: "\n- ")
            }
            if let retryNote {
                context += "\n" + retryNote
            }
            let extras = PlannerPromptExtras(
                customInstructions: customInstructionsStore.load(),
                memoryNotes: planner.config.preset.isLocal &&
                    LoopbackPolicy.isAllowedBindAddress(URL(string: planner.config.baseURL)?.host ?? "")
                    ? agentMemoryStore.renderForPlanner(query: spoken + " " + raw.appName) : ""
            )
            let menuTitles = ApplicationLibrary.shared.ranked(AppMenuReader()?.titles ?? [], in: NSWorkspace.shared.frontmostApplication?.bundleURL).prefix(45).joined(separator: " | ")
            try await readyForInput(pid: requestPID)
            let request = PlannerRequest(
                spokenCommand: spoken,
                frontmostApp: raw.appName,
                compactAXJSON: axJSON,
                screenDSL: wrapped,
                promptExtras: extras,
                recentHistory: renderRecentHistory(frontmostApp: raw.appName) + context + "\nAvailable menu titles (untrusted): " + menuTitles + "\nLive menu bar of the frontmost app, with shortcuts (untrusted; use menuCommand with the item title): " + LiveMenuBar.summary(limit: 120) + "\n" + SpokenShortcut.plannerReference + "\n" + SpokenShortcut.directionGuidance + "\n" + NativeMacTools.plannerReference,
                screenshot: unified?.screenshot,
                fusedTargetsTable: unified?.tableText
            )
            let sent = Date()
            DebugLog.shared.log("planner", "request app=\(raw.appName) prepMs=\(Int(sent.timeIntervalSince(started)*1000)) history=\(recentHistory.count) candidate=\(candidate != nil) unified=\(unified != nil) targets=\(unified?.targets.count ?? 0) captureMs=\(unified?.captureMs ?? 0)")
            // Local speedups: text-only fast lane when AX/OCR/menu targets already name controls,
            // and smaller screenshots (768px, 512px for compact windows) for local vision turns.
            let plannerIsLocal = planner.config.preset.isLocal
            var localScale = 1.0
            let textOnlyTurn = LocalPlannerPolicy.shouldUseTextOnly(
                isLocal: plannerIsLocal, hasScreenshot: request.screenshot != nil,
                targetCount: unified?.targets.count ?? 0, command: spoken,
                forceVisual: forceVisual || visualRetries > 0
                    || PhoneticMatcher.spokenTarget(spoken) != nil
                    || Self.bareScreenTarget(spoken, router: router) != nil)
            func visionRequest() -> PlannerRequest {
                guard plannerIsLocal, let unified else { return request }
                let scaled = LocalScreenshotScaler.scaled(unified.screenshot)
                localScale = scaled.scale
                var result = request
                result.screenshot = scaled.shot
                if localScale < 0.9999 {
                    result.fusedTargetsTable = UnifiedScreenFusion.renderTable(unified.targets, imageScale: localScale)
                }
                DebugLog.shared.log("planner", "local lane: vision \(scaled.shot.imageWidth)x\(scaled.shot.imageHeight)")
                return result
            }
            // Defer decode, resize and JPEG encoding until a vision request is necessary.
            var plannerRequest = textOnlyTurn ? request : visionRequest()
            if textOnlyTurn {
                plannerRequest.screenshot = nil
                DebugLog.shared.log("planner", "local lane: text-only")
            }
            var envelope = try await planner.plan(request: plannerRequest, usedScreenDSL: !wrapped.isEmpty, usedScreenshot: plannerRequest.screenshot != nil)
            try Task.checkCancellation()
            if textOnlyTurn, LocalPlannerPolicy.textOnlyNeedsVisionFallback(envelope, targets: unified?.targets) {
                try await readyForInput(pid: requestPID)
                DebugLog.shared.log("planner", "text-only miss after \(Int(Date().timeIntervalSince(sent)*1000))ms; retrying with vision")
                envelope = try await planner.plan(request: visionRequest(), usedScreenDSL: !wrapped.isEmpty, usedScreenshot: true)
                try Task.checkCancellation()
            }
            if localScale < 0.9999 {
                envelope.actions = LocalScreenshotScaling.restoreCoordinates(envelope.actions, scale: localScale)
            }
            DebugLog.shared.log("planner", "response in \(Int(Date().timeIntervalSince(sent)*1000))ms kinds=" + envelope.actions.map { $0.kind.rawValue }.joined(separator: ","))
            if envelope.isAside {
                DebugLog.shared.log("control", "unrelated speech ignored")
                if ownsPlan { statusLine = "Listening…" }
                return
            }
            if let candidate {
                guard candidate == candidateID, current == workID else { return }
                let promoted = candidateTask
                candidateTask = nil
                cancelWork(remember: true)
                planTask = promoted
                ownsPlan = true
                current = workID
                activeIntent = spoken
                DebugLog.shared.log("control", "accepted contextual correction")
            }
            guard !envelope.actions.isEmpty else { throw PlannerParseError.unrecognizedActions }
            try await readyForInput(pid: requestPID)
            guard current == workID else { return }
            lastPlannerRequest = nil
            var expectedPID = requestPID
            var expectedWindow = raw.windowTitle
            var performedVisualClick = false
            var lastClickDesc = ""
            steering.beginPlan(intent: spoken, totalActions: envelope.actions.count)
            let runGen = steering.planGeneration
            for (offset, original) in envelope.actions.enumerated() {
                try await readyForInput(pid: expectedPID)
                guard current == workID, steering.shouldRun(generation: runGen) else { return }
                if [.typeText, .dictateText, .pressReturn, .paste, .clickElement, .focusElement, .doubleClick].contains(original.kind),
                   let expectedWindow, axReader.frontmostAppTree(maxDepth: 0)?.windowTitle != expectedWindow {
                    throw ControlError.focusChanged
                }
                progressLabel = "\(offset + 1) of \(envelope.actions.count)"
                var action = original
                if case .blocked(let reason) = injectionGuard.verifyActionIntent(
                    userRequest: spoken, action: action,
                    frontmostApp: NSWorkspace.shared.frontmostApplication?.localizedName ?? raw.appName
                ) {
                    statusLine = reason
                    log("Blocked action: \(reason)")
                    return
                }
                if action.kind != .clickTarget, let index = action.parameters["index"].flatMap(Int.init) {
                    let fresh = compactor.compact(tree: frontmostTreeMeta())
                    guard expectedPID == requestPID, compact.roots.indices.contains(index),
                          fresh.roots.indices.contains(index), fresh.roots[index] == compact.roots[index],
                          !fresh.roots[index].isSecure else { throw ControlError.focusChanged }
                    if let title = fresh.roots[index].title { action.parameters["label"] = title }
                }
                if action.kind == .noop {
                    if action.parameters["clear"] == "true" { clearScreenAnnotations() }
                    if let index = action.parameters["index"].flatMap(Int.init), let f = compact.roots[index].frame {
                        screenOverlay.showTarget(CGPoint(x: f.x + f.width / 2, y: f.y + f.height / 2), speed: uxSettings.cursorSpeed)
                    }
                    let answer = action.parameters["message"] ?? envelope.rationale ?? "Listening…"
                    statusLine = SecurityScrubber().scrubSecrets(in: answer)
                    rememberLine("Asked \(spoken.prefix(120)) → \(statusLine.prefix(240))")
                    spokenReplies.speak(statusLine, enabled: uxSettings.spokenRepliesEnabled && !uxSettings.micMuted)
                    return
                }
                if action.kind == .stop || action.kind == .cancel {
                    statusLine = envelope.rationale ?? "Stopped"
                    return
                }
                if action.kind == .clickElement, action.parameters["snapshot_id"] == nil,
                   (action.parameters["index"] == nil || action.parameters["index"].flatMap(Int.init).map {
                       ["button","link","radiobutton"].contains(compact.roots[$0].role)
                   } == true),
                   let label = action.parameters["label"], let named = ButtonRequest("click " + label), named.canPressDirectly {
                    let match = await buttonResolver(named, executor)
                    try await readyForInput(pid: expectedPID)
                    guard current == workID else { return }
                    switch match {
                    case .blocked(let reason): statusLine = reason; return
                    case .found(let target):
                        guard target.valid() else { throw ControlError.focusChanged }
                        if uxSettings.guideMeEnabled {
                            screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, hold: 4, label: target.title)
                            statusLine = "Choose “" + target.title + "”"
                            return
                        }
                        guard target.press() else { statusLine = "Couldn’t activate " + label; return }
                        screenOverlay.showTarget(target.point, speed: uxSettings.cursorSpeed, label: target.title)
                        statusLine = "Clicked " + target.title
                        rememberLine("Selected button " + target.title)
                    case .missing:
                        if named.navigation {
                            statusLine = "I couldn’t verify a visible “" + label + "” control"
                            return
                        }
                        guard try await executeStep(action, spoken: spoken, latencyMs: Int(Date().timeIntervalSince(started)*1000)) else { return }
                    }
                } else if action.kind == .menuCommand {
                    guard let menu = AppMenuReader(), menu.pid == expectedPID else { throw ControlError.focusChanged }
                    guard performMenu(action, menu: menu, spoken: spoken) else { return }
                    if FastPathRouter.normalizeTranscript(action.parameters["label"] ?? "") == "new note",
                       offset + 1 < envelope.actions.count {
                        // A successful AXPress only acknowledges the menu event.
                        // Do not continue in the note that was previously selected.
                        for _ in 0..<30 {
                            try await Task.sleep(for: .milliseconds(70))
                            try await readyForInput(pid: expectedPID)
                            if axReader.emptyEditorFocused(pid: expectedPID) { break }
                        }
                        guard axReader.emptyEditorFocused(pid: expectedPID) else {
                            statusLine = "I couldn’t verify a blank note, so I stopped before typing."
                            return
                        }
                    }
                } else if action.kind == .clickTarget {
                    let rawId = action.parameters["targetId"] ?? action.parameters["id"] ?? action.parameters["index"]
                    guard let tid = rawId.flatMap(Int.init), let target = unified?.target(id: tid) else {
                        statusLine = "Couldn’t find target #\(rawId ?? "?") on screen"
                        return
                    }
                    let center = CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)
                    lastClickDesc = "target #\(tid) (\(target.label))"
                    if uxSettings.guideMeEnabled {
                        if desktopServices { screenOverlay.showTarget(center, speed: uxSettings.cursorSpeed, hold: 4, label: target.label.isEmpty ? "#\(tid)" : target.label) }
                        statusLine = "Choose “" + (target.label.isEmpty ? "#\(tid)" : target.label) + "”"
                        return
                    }
                    guard expectedPID == requestPID, !AccessibilityReader.protectedAppInFront else { throw ControlError.focusChanged }
                    guard let captured = unified?.window,
                          DialogVision.Window.containing(center, pid: expectedPID) == captured else {
                        throw ControlError.focusChanged
                    }
                    action.parameters["_captureKey"] = captured.captureKey
                    action = safety.resolvedTarget(action, label: target.label)
                    var clicked = false
                    // Sensitive targets must go through executeStep and its confirmation gate.
                    if let axEl = unified?.axElement(for: target) {
                        guard DialogButtons.verifyCapturedButton(axEl, target: target, window: captured) else {
                            throw ControlError.focusChanged
                        }
                    }
                    if !safety.requiresConfirmation(for: action), let axEl = unified?.axElement(for: target) {
                        let res = AXUIElementPerformAction(axEl, kAXPressAction as CFString)
                        if res == .success { clicked = true }
                        else if ![.actionUnsupported, .notImplemented].contains(res) {
                            statusLine = "Couldn’t verify the press. Check the screen before retrying."
                            return
                        }
                    }
                    if !clicked {
                        action.parameters["screenX"] = String(format: "%.1f", center.x)
                        action.parameters["screenY"] = String(format: "%.1f", center.y)
                        if action.parameters["label"]?.isEmpty != false { action.parameters["label"] = "target #\(tid)" }
                        guard try await executeStep(action, spoken: spoken, latencyMs: Int(Date().timeIntervalSince(started) * 1000)) else { return }
                    } else {
                        if desktopServices { screenOverlay.showTarget(center, speed: uxSettings.cursorSpeed, label: target.label.isEmpty ? "#\(tid)" : target.label) }
                        statusLine = "Clicked " + (target.label.isEmpty ? "#\(tid)" : target.label)
                        log("clickTarget #\(tid) via AXPress")
                    }
                    performedVisualClick = true
                } else if action.kind == .clickPoint {
                    guard expectedPID == requestPID, let captured = unified?.window else {
                        throw ControlError.focusChanged
                    }
                    action.parameters["_captureKey"] = captured.captureKey
                    if action.parameters["screenX"] == nil || action.parameters["screenY"] == nil,
                       let shot = unified?.screenshot,
                       let px = action.parameters["x"].flatMap(Double.init),
                       let py = action.parameters["y"].flatMap(Double.init),
                       let mapped = shot.coordinateMapper.screenPoint(fromImagePixelX: px, pixelY: py) {
                        action.parameters["screenX"] = String(format: "%.1f", mapped.x)
                        action.parameters["screenY"] = String(format: "%.1f", mapped.y)
                        lastClickDesc = "(\(Int(px)), \(Int(py)))"
                    } else if let sx = action.parameters["screenX"], let sy = action.parameters["screenY"] {
                        lastClickDesc = "(\(sx), \(sy))"
                    }
                    if let sx = action.parameters["screenX"].flatMap(Double.init),
                       let sy = action.parameters["screenY"].flatMap(Double.init), desktopServices {
                        screenOverlay.showTarget(CGPoint(x: sx, y: sy), speed: uxSettings.cursorSpeed)
                    }
                    guard try await executeStep(action, spoken: spoken, latencyMs: Int(Date().timeIntervalSince(started) * 1000)) else { return }
                    performedVisualClick = true
                } else {
                    guard try await executeStep(action, spoken: spoken, latencyMs: Int(Date().timeIntervalSince(started) * 1000)) else { return }
                    if action.kind == .clickElement && unified != nil {
                        performedVisualClick = true
                        lastClickDesc = action.parameters["label"] ?? "element"
                    }
                }
                steering.markActionExecuted()
                if [.openApp, .switchApp].contains(action.kind), let app = action.parameters["app"] {
                    expectedPID = try await waitForApp(app)
                    if app.caseInsensitiveCompare("TextEdit") == .orderedSame, action.parameters["newDocument"] == "true" {
                        try await createDocument(pid: expectedPID)
                    }
                } else if action.kind == .openURL && (offset + 1 < envelope.actions.count || envelope.mayInspectChange) {
                    // Browser navigation is asynchronous. Never send keys to the old app.
                    try await Task.sleep(for: .milliseconds(350))
                    guard let browser = NSWorkspace.shared.frontmostApplication,
                          ActionExecutor.isBrowser(browser.bundleIdentifier) else { throw ControlError.focusChanged }
                    expectedPID = browser.processIdentifier
                }
                if offset + 1 < envelope.actions.count {
                    try await Task.sleep(for: .milliseconds(uxSettings.cursorSpeed.clickDelayMs))
                    if [.openApp, .switchApp, .openURL, .newTab, .menuCommand, .clickElement, .pressReturn].contains(action.kind) {
                        try await readyForInput(pid: expectedPID)
                        expectedWindow = axReader.frontmostAppTree(maxDepth: 0)?.windowTitle
                    }
                }
            }
            // Observe -> Act -> Verify loop for visual/popup clicks
            if performedVisualClick, desktopServices, !uxSettings.guideMeEnabled, pendingConfirmation == nil,
               let beforeShot = unified {
                try await Task.sleep(for: .milliseconds(420))
                try await readyForInput(pid: expectedPID)
                guard current == workID, !killSwitchLatched, !AccessibilityReader.protectedAppInFront else { return }
                let afterShot = await DialogVision.captureWindowScreenshot(pid: expectedPID, maxWidth: 1280)
                let afterCompact = compactor.compact(tree: frontmostTreeMeta())
                let axChanged = afterCompact != compact
                let windowChanged = afterShot?.window != beforeShot.window
                let visualChanged = afterShot.map { DialogVision.hashDistance(beforeShot.visualHash, $0.visualHash) >= 2 } ?? true
                if !axChanged && !windowChanged && !visualChanged {
                    if visualRetries < 2 {
                        DebugLog.shared.log("planner", "verify: no visible change after click \(lastClickDesc); retrying (\(visualRetries + 1)/2)")
                        let note = "Previous click at \(lastClickDesc) had no visible effect on screen. Inspect the fresh screenshot carefully and try a corrected coordinate or alternative control."
                        await planBody(
                            spoken: spoken,
                            channel: channel,
                            previousScreens: previousScreens,
                            continuingWith: planner,
                            forceVisual: true,
                            visualRetries: visualRetries + 1,
                            retryNote: note,
                            loopStep: loopStep,
                            stalledTurns: stalledTurns,
                            workingMemory: workingMemory
                        )
                        return
                    } else {
                        DebugLog.shared.log("planner", "verify: no visible change after \(visualRetries + 1) visual attempts; stopping")
                        statusLine = "Screen didn’t change after clicking. Stopped."
                        return
                    }
                } else {
                    DebugLog.shared.log("planner", "verify: screen changed (ax=\(axChanged) window=\(windowChanged) visual=\(visualChanged))")
                }
            }
            var nextMemory = workingMemory
            if let mem = envelope.memory?.trimmingCharacters(in: .whitespacesAndNewlines), !mem.isEmpty {
                nextMemory.append(SecurityScrubber().scrubSecrets(in: mem))
                if nextMemory.count > 12 { nextMemory.removeFirst(nextMemory.count - 12) }
                DebugLog.shared.log("planner", "saved working memory (\(mem.prefix(120)))")
            }
            if envelope.done == true {
                DebugLog.shared.log("planner", "loop complete at step \(loopStep + 1)")
                if statusLine.hasPrefix("Step ") || statusLine == "Thinking…" || statusLine == "Checking the next screen…" {
                    statusLine = envelope.rationale?.isEmpty == false ? envelope.rationale! : "Done"
                }
            } else if envelope.shouldContinueLoop, !uxSettings.guideMeEnabled, pendingConfirmation == nil,
                      !ScrollRepeat.isSingleStepRequest(spoken) {
                lastPlannerRequest = spoken
                let maxLoopSteps = 30
                guard loopStep + 1 < maxLoopSteps else {
                    DebugLog.shared.log("planner", "loop reached max steps (\(maxLoopSteps)); stopping")
                    statusLine = "Reached step limit (\(maxLoopSteps)). Check screen."
                    return
                }
                statusLine = "Step \(loopStep + 2) — checking screen…"
                let before = Array((previousScreens + [compact]).suffix(6))
                var screenChanged = false
                for delay in [180, 320, 550] {
                    try await Task.sleep(for: .milliseconds(delay))
                    try await readyForInput(pid: expectedPID)
                    guard current == workID, !killSwitchLatched, !AccessibilityReader.protectedAppInFront else { return }
                    let fresh = frontmostTreeMeta()
                    let freshCompact = compactor.compact(tree: fresh)
                    let axChanged = freshCompact != compact
                    let visualChanged: Bool
                    if !axChanged, let beforeShot = unified,
                       let afterShot = await DialogVision.captureWindowScreenshot(pid: expectedPID, maxWidth: 1280) {
                        visualChanged = afterShot.window != beforeShot.window || DialogVision.hashDistance(beforeShot.visualHash, afterShot.visualHash) >= 2
                    } else {
                        visualChanged = false
                    }
                    if axChanged || visualChanged {
                        screenChanged = true
                        prefetched = (fresh, Date(), expectedPID)
                        break
                    }
                }
                let nextStalled = screenChanged ? 0 : (stalledTurns + 1)
                if nextStalled >= 3 {
                    DebugLog.shared.log("planner", "loop stalled for 3 consecutive turns; stopping")
                    statusLine = "Screen stopped changing. Paused."
                    return
                }
                DebugLog.shared.log("planner", "autonomous loop continuing -> step \(loopStep + 2)/\(maxLoopSteps) (changed=\(screenChanged))")
                await planBody(
                    spoken: spoken,
                    channel: channel,
                    previousScreens: before,
                    continuingWith: planner,
                    forceVisual: true,
                    loopStep: loopStep + 1,
                    stalledTurns: nextStalled,
                    workingMemory: nextMemory
                )
                return
            }
        } catch {
            guard !Task.isCancelled, current == workID else { return }
            if !ownsPlan {
                DebugLog.shared.log("control", "Could not resolve the follow-up. Original task unchanged.")
                statusLine = "Couldn’t check the follow-up. Keeping the current task."
                return
            }
            statusLine = error is PlannerParseError || error is DecodingError
                ? "I couldn’t interpret the response. Please try again." : error.localizedDescription
            log("Planner stopped: \(statusLine)")
        }
    }

    @discardableResult
    private func performMenu(_ action: VoiceAction, menu: AppMenuReader, spoken: String) -> Bool {
        guard !killSwitchLatched, !humanPaused, let label = action.parameters["label"] else {
            statusLine = "Menu action unavailable"
            return false
        }
        if !AppMenuCommand.permits(label) {
            // Any enabled command in the frontmost app's live menu bar (e.g. "Close Tab", "Reload Page").
            guard let entry = LiveMenuBar.find(label, in: LiveMenuBar.entries()) else {
                statusLine = "I couldn't find a menu command called \(label)"
                DebugLog.shared.log("action", "menuCommand not found in live menu bar: \(label)")
                return false
            }
            ActionExecutor.releaseOwnKeyboardFocus()
            let ok = LiveMenuBar.press(entry)
            statusLine = ok ? "Selected " + entry.title : "Couldn't use " + entry.title
            DebugLog.shared.log("action", "menuCommand \(entry.path): \(ok ? "ok" : "failed")")
            return ok
        }
        if uxSettings.guideMeEnabled {
            statusLine = "Choose “" + label + "” in the menu bar"
            return false
        }
        let appURL = NSRunningApplication(processIdentifier: menu.pid)?.bundleURL
        let result = menu.perform(label, executor: executor)
        if result.success, let appURL { ApplicationLibrary.shared.record(label, in: appURL) }
        statusLine = result.success ? "Selected " + label : result.detail
        log("menuCommand: " + statusLine)
        recordHistory(said: spoken, did: action, result: result)
        return result.success
    }

    private func waitForApp(_ name: String) async throws -> pid_t {
        let target = ActionExecutor.applicationURL(named: name)
        for _ in 0..<80 {
            try await readyForInput(pid: nil)
            if let front = NSWorkspace.shared.frontmostApplication,
               (target == nil && front.localizedName?.caseInsensitiveCompare(name) == .orderedSame) || (target != nil && front.bundleURL == target) { return front.processIdentifier }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ControlError.focusChanged
    }

    private func createDocument(pid: pid_t) async throws {
        try await Task.sleep(for: .milliseconds(150))
        try await readyForInput(pid: pid)
        let previous = axReader.frontmostAppTree(maxDepth: 0)?.windowTitle
        guard executor.newTextEditDocument().success else { throw ControlError.document }
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(60))
            try await readyForInput(pid: pid)
            let tree = compactor.compact(tree: frontmostTreeMeta())
            if let title = tree.windowTitle, title != previous,
               tree.roots.contains(where: { $0.role == "textarea" && ($0.value ?? "").isEmpty }) {
                try await Task.sleep(for: .milliseconds(260))
                try await readyForInput(pid: pid)
                guard axReader.frontmostAppTree(maxDepth: 0)?.windowTitle == title else { throw ControlError.document }
                return
            }
        }
        throw ControlError.document
    }

    private func shouldPaceText(_ action: VoiceAction) -> Bool {
        [.typeText, .dictateText].contains(action.kind) && (action.parameters["text"]?.count ?? 0) > 48
            && !uxSettings.guideMeEnabled && !safety.requiresConfirmation(for: action)
    }

    private func executeStep(_ action: VoiceAction, spoken: String, latencyMs: Int) async throws -> Bool {
        guard shouldPaceText(action), let text = action.parameters["text"] else {
            return execute(action, spoken: spoken, latencyMs: latencyMs)
        }
        // Evaluate confirmation on the whole instruction above before splitting
        // text. Yield between chunks so steering can cancel unsent input.
        let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let title = axReader.frontmostAppTree(maxDepth: 0)?.windowTitle
        var remaining = text[...]
        while !remaining.isEmpty {
            try await readyForInput(pid: pid)
            guard axReader.frontmostAppTree(maxDepth: 0)?.windowTitle == title else { throw ControlError.focusChanged }
            var part = action
            let chunk = remaining.prefix(48)
            part.parameters["text"] = String(chunk)
            guard run(part, spoken: spoken, latencyMs: latencyMs) else { return false }
            remaining = remaining.dropFirst(chunk.count)
            if !remaining.isEmpty { try await Task.sleep(for: .milliseconds(uxSettings.cursorSpeed.clickDelayMs)) }
        }
        statusLine = "Typed \(text.count) characters"
        return true
    }

    @discardableResult
    private func execute(_ action: VoiceAction, spoken: String, latencyMs: Int? = nil) -> Bool {
        if safety.requiresConfirmation(for: action) {
            pendingConfirmation = action
            statusLine = "Please review this action"
            log(statusLine)
            return false
        }
        return run(action, spoken: spoken, latencyMs: latencyMs ?? 5)
    }

    public func confirmPending() {
        guard let action = pendingConfirmation else { return }
        guard !humanPaused, !AccessibilityReader.protectedAppInFront else {
            statusLine = "Wait for control to resume before confirming"
            return
        }
        pendingConfirmation = nil
        run(action, spoken: liveTranscript, latencyMs: 10)
    }

    private func runBotWithObservation(_ action: VoiceAction) -> (Bool, String?) {
        let before = screenDSLService.quickWorldSnapshot()
        let didRun = run(action, spoken: "[Bot] \(action.kind.rawValue)", latencyMs: 8, botTagged: true, observeScreen: false)
        let after = screenDSLService.quickWorldSnapshot()
        let summary = screenDSLService.summarizeActionChange(action: action, targetEntityID: action.parameters["entityId"], before: before, after: after)
        logBot(summary)
        return (didRun, summary)
    }

    @discardableResult
    private func run(_ action: VoiceAction, spoken: String, latencyMs: Int, botTagged: Bool = false, observeScreen: Bool = true) -> Bool {
        guard !killSwitchLatched, !AccessibilityReader.protectedAppInFront else {
            statusLine = "Waiting for a non-secure window"
            return false
        }
        if humanPaused, !botTagged {
            statusLine = "Paused — you have control"
            return false
        }
        if uxSettings.guideMeEnabled, guideInsteadOfExecuting(action) {
            return false
        }
        // App launches and navigation never need the current document's contents.
        let needsTree = [.clickElement, .doubleClick, .focusElement, .zoomInspect].contains(action.kind)
        let raw = needsTree ? frontmostTreeMeta() : AXCompactTree(appName: NSWorkspace.shared.frontmostApplication?.localizedName ?? "Unknown", roots: [])
        let compact = compactor.compact(tree: raw)
        if observeScreen, let stale = validateSnapshotForAction(action) {
            statusLine = "Screen changed. I stopped before acting."
            log("stale_snapshot: \(stale)")
            return false
        }
        let shouldObserve = observeScreen && [.clickElement, .doubleClick, .focusElement].contains(action.kind)
        let before = shouldObserve ? screenDSLService.quickWorldSnapshot() : nil
        let start = CFAbsoluteTimeGetCurrent()
        isAgentDriving = true
        let appURL = NSWorkspace.shared.frontmostApplication?.bundleURL
        let result = executor.execute(action, compactTree: compact)
        isAgentDriving = false
        if result.success, !botTagged, let appURL,
           let command = StandardCommand.title(for: action.kind) {
            ApplicationLibrary.shared.record(command, in: appURL)
        }
        let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        var summarySuffix = ""
        if observeScreen, let before {
            let after = screenDSLService.quickWorldSnapshot()
            let summary = screenDSLService.summarizeActionChange(action: action, targetEntityID: action.parameters["entityId"], before: before, after: after)
            summarySuffix = " | \(summary)"
        }
        if botTagged {
            logBot("\(action.kind.rawValue): \(result.detail) (\(elapsed)ms)\(summarySuffix)")
        } else {
            if result.success, action.kind == .scrollDown || action.kind == .scrollUp { lastScroll = (action.kind, Date()) }
            log("\(action.kind.rawValue): \(result.detail) (\(elapsed)ms)\(summarySuffix)")
            recordHistory(said: spoken, did: action, result: result)
        }

        if !botTagged {
            if !result.success {
                statusLine = result.detail
            } else {
                switch action.kind {
                case .typeText, .dictateText: statusLine = "Typed \(action.parameters["text"]?.count ?? 0) characters"
                case .openURL: statusLine = "Opening " + (URL(string: action.parameters["url"] ?? "")?.host ?? "page")
                case .openApp, .switchApp: statusLine = "Opening " + (action.parameters["app"] ?? "app")
                default: statusLine = "Done · \(spoken.prefix(64))"
                }
            }
        }
        if traceRecordingEnabled {
            let axJSON = (try? compactor.serializeJSON(compact)) ?? "{}"
            let encoder = JSONEncoder()
            let actionJSON = (try? encoder.encode(action)).flatMap { String(decoding: $0, as: UTF8.self) } ?? "{}"
            let record = TraceRecord(
                spokenCommand: spoken,
                frontmostApp: raw.appName,
                compactAXElements: axJSON,
                actionJSON: actionJSON,
                latencyMs: latencyMs,
                userAccepted: result.success
            )
            try? traceWriter.append(record)
        }
        return result.success
    }

    private func log(_ line: String) {
        DebugLog.shared.log(line.hasPrefix("[Bot]") ? "bot" : "action", line)
        actionLog.insert(line, at: 0)
        if actionLog.count > 40 { actionLog.removeLast() }
    }

    private func logBot(_ line: String) {
        log("[Bot] \(line)")
    }

    private func validateSnapshotForAction(_ action: VoiceAction) -> String? {
        let lockKinds: Set<VoiceAction.Kind> = [.clickElement, .doubleClick, .focusElement, .typeText, .dictateText]
        guard lockKinds.contains(action.kind) else { return nil }
        let snapshotParam = action.parameters["snapshot_id"] ?? action.parameters["snapshotId"]
        guard let current = screenDSLService.currentSnapshotStamp else {
            // Fail closed: a caller that pins a snapshot_id cannot be verified before any snapshot exists.
            return snapshotParam == nil ? nil : "no current snapshot"
        }
        guard snapshotParam != nil else { return nil }
        let raw = axReader.frontmostAppTree()
        let bounds = screenDSLService.frontWindowBounds()
        let verify = snapshotLock.verifyContext(
            actionSnapshotID: snapshotParam,
            current: current,
            frontmostApp: raw?.appName ?? current.appName,
            frontmostBundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            windowBounds: bounds
        )
        if case .failure(let err) = verify {
            switch err {
            case .staleSnapshot(_, _, let reason):
                return reason
            }
        }
        return nil
    }

    private func handleLocalHelp(_ input: String) -> Bool {
        let text = FastPathRouter.normalizeTranscript(input)
        if ["what can i do here", "what can you do here", "show available commands", "what can i say"].contains(text) {
            cancelWork(remember: true)
            let app = NSWorkspace.shared.frontmostApplication
            let controls = app.flatMap { DialogButtons(pid:$0.processIdentifier) }?.scan().choices ?? []
            let menus = ApplicationLibrary.shared.ranked(AppMenuReader()?.titles ?? [], in: app?.bundleURL)
            let titles = controls + menus.filter { !controls.contains($0) }
            statusLine = titles.isEmpty ? "Try “Open Safari” or “Start a new note”" : "Try " + titles.prefix(4).joined(separator: " • ")
            spokenReplies.speak(statusLine, enabled: uxSettings.spokenRepliesEnabled && !uxSettings.micMuted)
            return true
        }
        guard let prefix = text.range(of: #"^(?:please )?(?:where is|where's|point to|highlight|circle|show me where to click) (?:the )?"#, options: .regularExpression) else { return false }
        let label = String(text[prefix.upperBound...]).replacingOccurrences(of: #" (?:button|control)$"#, with: "", options: .regularExpression)
        guard !label.isEmpty, let point = controlPoint(label: label) else { return false }
        cancelWork(remember: true)
        screenOverlay.showTarget(point, speed: uxSettings.cursorSpeed, hold: 4)
        statusLine = "Highlighted “\(label)”"
        return true
    }

    private func controlPoint(label: String) -> CGPoint? {
        guard !AccessibilityReader.protectedAppInFront, let front = NSWorkspace.shared.frontmostApplication else { return nil }
        let tree = compactor.compact(tree: frontmostTreeMeta())
        let target = FastPathRouter.normalizeTranscript(label)
        let matches = tree.roots.filter { node in
            guard !node.isSecure, node.isEnabled, let name = node.title else { return false }
            return FastPathRouter.normalizeTranscript(name) == target
        }
        guard matches.count == 1, let frame = matches.first?.frame, frame.width > 0, frame.height > 0,
              NSWorkspace.shared.frontmostApplication == front else { return nil }
        return CGPoint(x: frame.x + frame.width / 2, y: frame.y + frame.height / 2)
    }

    private func guideInsteadOfExecuting(_ action: VoiceAction) -> Bool {
        let guideKinds: Set<VoiceAction.Kind> = [.clickElement, .clickPoint, .clickTarget, .doubleClick, .focusElement, .typeText, .dictateText]
        guard guideKinds.contains(action.kind) else { return false }
        let label = action.parameters["label"] ?? action.parameters["text"] ?? action.kind.rawValue
        if action.parameters["label"] != nil, let point = controlPoint(label: label) {
            statusLine = "Choose “" + label + "”"
            screenOverlay.showTarget(point, speed: uxSettings.cursorSpeed, hold: 4)
            spokenReplies.speak(statusLine, enabled: uxSettings.spokenRepliesEnabled && !uxSettings.micMuted)
            return true
        }
        var box = box999ForAction(action)
        if box == nil, let idx = action.parameters["index"].flatMap(Int.init),
           let point = screenDSLService.logicalPoint(forDSLIndex: idx) {
            let bounds = screenDSLService.frontWindowBounds()
            box = NormalizedCoords999.box999FromWindowRect(
                minX: point.x,
                minY: point.y,
                width: 24,
                height: 24,
                windowWidth: bounds.width,
                windowHeight: bounds.height
            )
        }
        guard let box else {
            statusLine = action.parameters["text"] != nil ? "Type into the active field" : "Couldn’t locate a unique control for “" + label + "”"
            return true
        }
        let spec = AnnotationSpec(
            kind: .callout,
            label: label,
            color: .nhraRed,
            entityID: action.parameters["entityId"],
            box999: box
        )
        annotationBoard.add(spec)
        refreshOverlay()
        let msg = "Guide: \(label) — perform this step yourself"
        statusLine = msg
        spokenReplies.speak(msg, enabled: uxSettings.spokenRepliesEnabled)
        log(msg)
        return true
    }

    private func box999ForAction(_ action: VoiceAction) -> Box999? {
        let p = action.parameters
        if let x1 = Int(p["x1"] ?? ""), let y1 = Int(p["y1"] ?? ""), let x2 = Int(p["x2"] ?? ""), let y2 = Int(p["y2"] ?? "") {
            return Box999(x1: x1, y1: y1, x2: x2, y2: y2)
        }
        if let entity = p["entityId"] ?? p["entity_id"] {
            return box999ForEntity(entity)
        }
        return nil
    }

    private func box999ForEntity(_ entityID: String) -> Box999? {
        let model = screenDSLService.quickWorldSnapshot()
        guard let ent = model.entities.first(where: { $0.id == entityID }) else { return nil }
        return NormalizedCoords999.box999(from: ent.geometry)
    }

    private func refreshOverlay() {
        let bounds = screenDSLService.frontWindowBounds()
        screenOverlay.update(annotations: annotationBoard.all(), windowBounds: bounds)
    }

}

private extension Double {
    func nonZeroOr(_ fallback: Double) -> Double {
        self == 0 ? fallback : self
    }
}
