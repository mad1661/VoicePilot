import Foundation

/// Speed policy for local (Ollama / LM Studio / MLX) planner calls.
public enum LocalPlannerPolicy {
    /// Keep local models resident between voice commands so they never cold-start.
    public static let ollamaKeepAlive = "30m"
    /// Largest image dimension sent to a local vision model.
    public static let localImageMaxDimension = 768
    /// Smaller dimension for compact dialogs / small frontmost windows.
    public static let localCompactImageMaxDimension = 512
    /// A window whose longer side is at most this many points counts as compact.
    public static let compactWindowMaxPoints: Double = 700

    public static func localImageDimension(windowWidth: Double, windowHeight: Double) -> Int {
        max(windowWidth, windowHeight) <= compactWindowMaxPoints ? localCompactImageMaxDimension : localImageMaxDimension
    }

    /// Phrases that need the actual pixels: appearance, spatial layout, icons, or "what's on screen" questions.
    static let visualCues: [String] = [
        "icon", "logo", "image", "picture", "photo", "thumbnail", "color", "colour", "blue", "red", "green",
        "yellow", "orange", "purple", "black", "white", "gray", "grey",
        "on the left", "on the right", "top left", "top right", "bottom left", "bottom right",
        "upper left", "upper right", "lower left", "lower right", "corner", "left side", "right side",
        "what's on", "whats on", "what is on", "what do you see", "what can you see", "describe",
        "look at", "read the screen", "read my screen", "on screen", "on the screen", "on my screen",
        "drawing", "canvas", "map", "chart", "graph",
    ]

    public static func isVisuallyAmbiguous(_ command: String) -> Bool {
        let c = " " + command.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        return visualCues.contains { c.contains($0) }
    }

    /// Local models get a text-only turn (no screenshot) when the fused AX/OCR/menu target list already
    /// names controls and the command is not visually ambiguous.
    public static func shouldUseTextOnly(isLocal: Bool, hasScreenshot: Bool, targetCount: Int,
                                         command: String, forceVisual: Bool) -> Bool {
        guard isLocal, hasScreenshot, !forceVisual, targetCount >= 1 else { return false }
        return !isVisuallyAmbiguous(command)
    }

    /// Number of numbered targets in the fused target table.
    public static func targetCount(in table: String?) -> Int {
        guard let table, table != "(no fused targets)", !table.isEmpty else { return 0 }
        return table.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.count
    }

    /// True when a text-only answer failed to find the target and a screenshot turn should follow.
    public static func textOnlyNeedsVisionFallback(_ envelope: PlannerActionEnvelope, targets: [FusedTarget]? = nil) -> Bool {
        if envelope.isAside { return false }
        guard !envelope.actions.isEmpty else { return true }
        // Validate the entire burst before any action runs. Pixel guesses require an image.
        for action in envelope.actions {
            if action.kind == .clickPoint { return true }
            if action.kind == .clickTarget, let targets {
                let raw = action.parameters["targetId"] ?? action.parameters["id"] ?? action.parameters["index"]
                guard let id = raw.flatMap(Int.init), targets.contains(where: { $0.id == id }) else { return true }
            }
        }
        return envelope.actions.allSatisfy { $0.kind == .noop }
    }
}

/// Pure resizing math for local screenshots (pixel work happens in the Mac layer).
public enum LocalScreenshotScaling {
    public struct Plan: Equatable, Sendable {
        public var width: Int
        public var height: Int
        /// sent pixels / original pixels (<= 1)
        public var scale: Double
        public var resized: Bool { scale < 0.9999 }
    }

    public static func plan(imageWidth: Int, imageHeight: Int, windowWidth: Double, windowHeight: Double) -> Plan {
        let limit = LocalPlannerPolicy.localImageDimension(windowWidth: windowWidth, windowHeight: windowHeight)
        let longest = max(imageWidth, imageHeight)
        guard longest > limit, longest > 0 else {
            return Plan(width: imageWidth, height: imageHeight, scale: 1)
        }
        let scale = Double(limit) / Double(longest)
        return Plan(width: max(1, Int((Double(imageWidth) * scale).rounded())),
                    height: max(1, Int((Double(imageHeight) * scale).rounded())),
                    scale: scale)
    }

    /// Maps clickPoint coordinates given in the resized image back to the original image pixel space.
    public static func restoreCoordinates(_ actions: [VoiceAction], scale: Double) -> [VoiceAction] {
        guard scale > 0, scale < 0.9999 else { return actions }
        return actions.map { action in
            guard action.kind == .clickPoint, action.parameters["screenX"] == nil else { return action }
            var a = action
            for key in ["x", "y"] {
                if let v = a.parameters[key].flatMap(Double.init) {
                    a.parameters[key] = String(format: "%.1f", v / scale)
                }
            }
            return a
        }
    }
}
