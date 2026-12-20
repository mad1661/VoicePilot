import Foundation

/// Incrementally parses streamed planner output (one JSON action per line OR streamed {"actions":[...]} JSON)
/// so each complete VoiceAction can be executed immediately as it arrives.
public struct StreamingActionBuffer: Sendable {
    private var buffer = ""
    private var emittedCount = 0
    private var scanIndex: String.Index
    private var insideActionsArray = false
    private var actionsArrayStarted = false
    private let parser = PlannerJSONParser()

    public private(set) var fullText = ""

    public init() {
        self.scanIndex = buffer.startIndex
    }

    /// Feeds a new text chunk from SSE and returns any newly completed VoiceActions.
    public mutating func feed(_ delta: String) -> [VoiceAction] {
        guard !delta.isEmpty else { return [] }
        fullText.append(delta)
        buffer.append(delta)
        return extractReadyActions()
    }

    /// Extracts an SSE delta string from one raw SSE "data: ..." line (Anthropic or OpenAI format).
    public static func extractSSEDelta(from line: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else { return nil }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload.isEmpty || payload == "[DONE]" { return nil }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        // Anthropic SSE: {"type":"content_block_delta","delta":{"type":"text_delta","text":"..."}}
        if let delta = json["delta"] as? [String: Any], let text = delta["text"] as? String {
            return text
        }
        // OpenAI-compatible SSE: {"choices":[{"delta":{"content":"..."}}]}
        if let choices = json["choices"] as? [[String: Any]],
           let first = choices.first,
           let delta = first["delta"] as? [String: Any],
           let content = delta["content"] as? String {
            return content
        }
        return nil
    }

    private mutating func extractReadyActions() -> [VoiceAction] {
        var ready: [VoiceAction] = []

        // Mode 1: Check for JSON-lines (one complete JSON object per line, e.g. {"kind":"hotkey",...}\n)
        // when the stream does NOT start with an {"actions": envelope.
        let trimmedStart = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        let isEnvelope = trimmedStart.contains("\"actions\"") || trimmedStart.contains("\"steps\"")

        if !isEnvelope {
            while let nl = buffer.firstIndex(of: "\n") {
                let line = String(buffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                buffer.removeSubrange(...nl)
                guard line.hasPrefix("{"), line.hasSuffix("}") else { continue }
                if let env = try? parser.parse(line) {
                    ready.append(contentsOf: env.actions)
                    emittedCount += env.actions.count
                }
            }
            return ready
        }

        // Mode 2: Incremental extraction of complete {...} objects inside the "actions":[ ... ] array.
        if !actionsArrayStarted {
            if let keyRange = buffer.range(of: "\"actions\"") ?? buffer.range(of: "\"steps\""),
               let bracket = buffer[keyRange.upperBound...].firstIndex(of: "[") {
                actionsArrayStarted = true
                insideActionsArray = true
                scanIndex = buffer.index(after: bracket)
            } else {
                return []
            }
        }

        guard insideActionsArray else { return [] }

        var idx = scanIndex
        while idx < buffer.endIndex {
            let ch = buffer[idx]
            if ch == "]" {
                insideActionsArray = false
                scanIndex = buffer.index(after: idx)
                break
            }
            if ch == "{" {
                if let end = findMatchingBrace(in: buffer, from: idx) {
                    let objText = String(buffer[idx...end])
                    if let env = try? parser.parse(objText) {
                        ready.append(contentsOf: env.actions)
                        emittedCount += env.actions.count
                    }
                    idx = buffer.index(after: end)
                    scanIndex = idx
                    continue
                } else {
                    // Incomplete object — wait for more chunks.
                    scanIndex = idx
                    break
                }
            }
            idx = buffer.index(after: idx)
            scanIndex = idx
        }
        return ready
    }

    private func findMatchingBrace(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return idx }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}
