import Foundation

public enum InstructionChannel: String, Codable, Sendable {
    case voice
    case typed
}

public enum SteeringDecision: Equatable, Sendable {
    case proceed
    case cancelAndReplan(instruction: String, channel: InstructionChannel)
}

/// Cancels queued planner steps when the user steers mid-task.
public struct LiveSteeringController: Sendable {
    public private(set) var planGeneration: Int = 0
    public private(set) var isExecutingPlan: Bool = false
    public private(set) var queuedRemaining: Int = 0
    public private(set) var activeIntent: String = ""
    public private(set) var steeringInstruction: String?

    public init() {}

    public mutating func beginPlan(intent: String, totalActions: Int) {
        planGeneration += 1
        isExecutingPlan = true
        queuedRemaining = totalActions
        activeIntent = intent
        steeringInstruction = nil
    }

    public mutating func markActionExecuted() {
        if queuedRemaining > 0 { queuedRemaining -= 1 }
        if queuedRemaining <= 0 { finishPlan() }
    }

    public mutating func finishPlan() {
        isExecutingPlan = false
        queuedRemaining = 0
        steeringInstruction = nil
    }

    public mutating func interrupt(newInstruction: String, channel: InstructionChannel) -> SteeringDecision {
        let trimmed = newInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .proceed }
        guard isExecutingPlan, queuedRemaining > 0 else { return .proceed }
        steeringInstruction = trimmed
        planGeneration += 1
        queuedRemaining = 0
        isExecutingPlan = false
        return .cancelAndReplan(instruction: trimmed, channel: channel)
    }

    public func shouldRun(generation: Int) -> Bool {
        generation == planGeneration
    }
}

/// Uncertain speech is adjudicated by the planner while the original task runs.
public enum SpeechRelevance: Equatable, Sendable {
    case stop, correction, aside, evaluate

    static func isStop(_ normalized: String) -> Bool {
        let command = FastPathRouter.withoutTrailingPlease(FastPathRouter.withoutPolitePrefix(normalized))
        return ["stop", "stop that", "stop it", "stop typing", "stop clicking", "stop doing that",
                "cancel", "cancel that", "never mind", "nevermind", "abort"].contains(command)
    }

    public static func classify(_ speech: String, activeIntent: String) -> Self {
        let text = FastPathRouter.normalizeTranscript(speech)
        if isStop(text) { return .stop }
        if ["ok", "okay", "yeah", "uh huh", "thanks", "thank you", "great", "looks good", "keep going"].contains(text) {
            return .aside
        }
        // Obvious off-screen conversation should stay local. Anchor at the
        // start so dictation and searches keep all the words after their verb.
        if text.range(of: #"^(?:go (?:upstairs|downstairs|outside|inside|to bed)|(?:i think |i guess )?(?:he|she|they|he's|she's|they're|we're|we were|you already) .+)$"#, options: .regularExpression) != nil,
           text.range(of: #"\b(?:screen|app|window|file|button|page|click|open|type|search|find|show|need|want|can you|could you|instead|meant|undo|note|tab)\b"#, options: .regularExpression) == nil {
            return .aside
        }
        guard !activeIntent.isEmpty, !text.isEmpty else { return .evaluate }
        let command = FastPathRouter.withoutPolitePrefix(text)
        if command.range(of: #"^(?:(?:actually|no|wait|sorry|instead|please) )*(?:make that|i meant|change that to|use the other|(?:don't|do not) (?:click|type|open|send|submit|delete)|scratch that|cancel that|hold on|stop doing that)(?: |$)"#, options: .regularExpression) != nil {
            return .correction
        }
        if command.range(of: #"^(?:no |actually |wait |instead )?(?:use|open|switch to|go to|search for|click|choose|put|make) .+ instead$"#, options: .regularExpression) != nil {
            return .correction
        }
        return .evaluate
    }
}

public extension PlannerActionEnvelope {
    var isAside: Bool {
        actions.count == 1 && actions[0].kind == .noop && actions[0].parameters["ignore"] == "true"
    }
}
