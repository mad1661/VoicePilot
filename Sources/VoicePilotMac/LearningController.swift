import AppKit
import ApplicationServices
import VoicePilotCore

struct LearnedRoutine: Codable, Identifiable, Equatable {
    struct Step: Codable, Equatable {
        let bundleID: String
        let command: String?
        var isValid: Bool {
            guard !bundleID.isEmpty else { return false }
            guard let command else { return true }
            return StandardCommand.canonical(command) == command
        }
    }
    let phrase: String
    let steps: [Step]
    var id: String { FastPathRouter.normalizeTranscript(phrase) }
    var valid: Bool {
        (2...12).contains(id.split(separator: " ").count) && phrase.count <= 90 &&
        SpeechRelevance.classify(id, activeIntent: "") == .evaluate &&
        !(id == "stop" || id.hasPrefix("stop ") || id.hasPrefix("cancel ") || id.hasPrefix("scroll ")) &&
        (1...20).contains(steps.count) && steps.allSatisfy(\.isValid)
    }
}

@MainActor final class LearningController: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var steps = [LearnedRoutine.Step]()
    @Published private(set) var routines = (LibraryFiles.read([LearnedRoutine].self, "Routines.json") ?? []).filter(\.valid)
    @Published var message = ""
    private var activation: NSObjectProtocol?
    private var observer: AXObserver?
    private var target: String?
    private var timeout: Task<Void, Never>?
    private var resume = false
    private weak var coordinator: VoicePilotCoordinator?

    func match(_ phrase: String) -> LearnedRoutine? {
        let key = FastPathRouter.normalizeTranscript(phrase)
        return routines.first { $0.id == key }
    }

    func begin(_ owner: VoicePilotCoordinator) {
        guard !recording, !owner.killSwitchLatched else { return }
        coordinator = owner
        owner.stopCurrentTask()
        resume = owner.isListening
        owner.stopListening()
        owner.statusLine = "Learning • Use Stop to finish"
        steps = []
        recording = true
        message = "Switch to an app, then choose a supported menu item. Stop to review."
        activation = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.observeFrontApp() }
        }
        observeFrontApp()
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(180)) } catch { return }
            self?.stop()
        }
    }

    private func detach() {
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        target = nil
    }

    private func observeFrontApp() {
        detach()
        guard recording, let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid(),
              !AccessibilityReader.protectedAppInFront,
              let entry = ApplicationLibrary.shared.index.apps.first(where: { $0.url == app.bundleURL }) else { return }
        target = entry.identifier
        if steps.last?.bundleID != entry.identifier { append(entry.identifier, nil) }
        guard recording else { return }
        var created: AXObserver?
        let callback: AXObserverCallback = { observer, element, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let owner = Unmanaged<LearningController>.fromOpaque(context).takeUnretainedValue()
                guard owner.observer === observer, owner.recording, let target = owner.target,
                      !AccessibilityReader.protectedAppInFront, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == target else { return }
                var raw: AnyObject?
                guard AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &raw) == .success,
                      let title = raw as? String, let standard = StandardCommand.canonical(title) else {
                    owner.message = "Skipped an unsupported item. Check the steps before saving."
                    return
                }
                owner.append(target, standard)
            }
        }
        guard AXIsProcessTrusted(), AXObserverCreate(app.processIdentifier, callback, &created) == .success,
              let created, AXObserverAddNotification(created, AXUIElementCreateApplication(app.processIdentifier),
                  kAXMenuItemSelectedNotification as CFString, Unmanaged.passUnretained(self).toOpaque()) == .success else {
            message = "Menu capture unavailable. Check Accessibility or add a step below."
            return
        }
        observer = created
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(created), .commonModes)
    }

    func append(_ bundle: String, _ command: String?) {
        let step = LearnedRoutine.Step(bundleID: bundle, command: command)
        guard steps.count < 20, step.isValid else { return }
        steps.append(step)
        if steps.count == 20 && recording { stop() }
    }
    func removeStep(_ index: Int) { if steps.indices.contains(index) { steps.remove(at: index) } }
    func stop(resumeListening: Bool = true) {
        guard recording else { return }
        recording = false
        timeout?.cancel()
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        detach()
        message = "Review the captured steps. Add any missing menu commands before saving."
        if resume, resumeListening, let coordinator {
            Task { @MainActor in
                guard !coordinator.killSwitchLatched, !self.recording else { return }
                await coordinator.startListeningRequestingPermissions(reason: "finished teaching")
            }
        }
        resume = false
    }
    func discard() { stop(); steps = []; message = "" }
    func save(_ phrase: String) -> Bool {
        let new = LearnedRoutine(phrase: phrase.trimmingCharacters(in: .whitespacesAndNewlines), steps: steps)
        guard !recording, new.valid, match(phrase) == nil else {
            message = "Use a unique phrase of 2–12 words. Stop, cancel and scrolling commands are reserved."
            return false
        }
        guard persist(routines + [new]) else { return false }
        steps = []
        message = "Saved on this Mac. Say or type the phrase to run it."
        return true
    }
    func delete(_ id: String) { _ = persist(routines.filter { $0.id != id }) }
    private func persist(_ list: [LearnedRoutine]) -> Bool {
        do { try LibraryFiles.save(list, "Routines.json"); routines = list; return true }
        catch { message = "Couldn’t save routines on this Mac."; return false }
    }
}

extension LearnedRoutine {
    // Resolve the entire definition before writing anything. Store only bundle IDs and
    // standard menu commands. No generated scripts, typed payloads, or recorded coordinates.
    static func definition(_ input: String, in index: InstalledApplications.Index) -> Self? {
        let text = FastPathRouter.normalizeTranscript(input)
        let prefix = "remember routine "
        guard text.hasPrefix(prefix), text.count <= 600, !SecurityScrubber().containsSecretPattern(input),
              let split = text.range(of: " as "), split.lowerBound > text.index(text.startIndex, offsetBy: prefix.count) else { return nil }
        let name = String(text[text.index(text.startIndex, offsetBy: prefix.count)..<split.lowerBound])
        guard name.range(of: #"^[a-z][a-z ]{0,48}$"#, options: .regularExpression) != nil else { return nil }
        let clauses = text[split.upperBound...].replacingOccurrences(of: " and then ", with: " then ").components(separatedBy: " then ")
        guard (2...20).contains(clauses.count) else { return nil }
        var steps = [Step]()
        for clause in clauses {
            if clause.hasPrefix("open "), let app = index.entry(String(clause.dropFirst(5))) {
                guard !AccessibilityReader.protectedApplication(id: app.identifier, name: app.title) else { return nil }
                steps.append(Step(bundleID: app.identifier, command: nil))
            } else {
                guard let bundle = steps.last?.bundleID, let title = StandardCommand.canonical(clause) else { return nil }
                steps.append(Step(bundleID: bundle, command: title))
            }
        }
        let result = Self(phrase: "run routine " + name, steps: steps)
        return result.valid ? result : nil
    }
}

extension LearningController {
    func saveDefinition(_ routine: LearnedRoutine) -> Bool {
        guard !recording, routine.valid, match(routine.phrase) == nil else { return false }
        return persist(routines + [routine])
    }
}

extension LearnedRoutine {
    /// Wait for a menu to become actionable. Once attempted, the press is never repeated.
    @MainActor static func performWhenReady<Menu>(
        delays: [Int] = [0, 80, 160, 320, 640],
        lookup: () async throws -> Menu?, perform: (Menu) -> Bool
    ) async throws -> Bool {
        for delay in delays {
            if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
            try Task.checkCancellation()
            if let menu = try await lookup() {
                try Task.checkCancellation()
                return perform(menu)
            }
        }
        return false
    }
}
