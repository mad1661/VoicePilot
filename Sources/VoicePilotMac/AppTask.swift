import Foundation
import VoicePilotCore

/// Resolve only a complete, explicit app + menu request. Leave other work to the planner.
struct AppTask {
    let entry: InstalledApplications.Entry
    let title: String
    let noteBody: String?

    static func parse(_ speech: String, in index: InstalledApplications.Index) -> AppTask? {
        let plain = FastPathRouter.normalizeTranscript(speech)
        let text = plain.replacingOccurrences(of: #"^(?:(?:please|hey|(?:can|could|would|will) you) )+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #" please$"#, with: "", options: .regularExpression)
        if let body = dictatedNote(speech), let notes = index.apps.first(where: { $0.identifier == "com.apple.Notes" }) {
            return AppTask(entry: notes, title: "New Note", noteBody: body)
        }
        func task(_ name: String, _ command: String) -> AppTask? {
            guard let entry = index.entry(name) else { return nil }
            let action = index.router.match(transcript: command)?.action
            let label = action?.kind == .newTab ? "New Tab" : (action?.kind == .menuCommand ? action?.parameters["label"] : nil)
            guard let label else { return nil }
            // Local vocabulary is independent of the community counter schema.
            let workbook = entry.identifier.lowercased() == "com.microsoft.excel" && label == "new workbook"
            guard let title = workbook ? "New Workbook" : StandardCommand.canonical(label) else { return nil }
            return AppTask(entry: entry, title: title, noteBody: nil)
        }
        if let divider = text.range(of: #" (?:and then|and|then) "#, options: .regularExpression) {
            let first = String(text[..<divider.lowerBound])
            guard let open = index.router.match(transcript: first)?.action,
                  [.openApp,.switchApp].contains(open.kind), let name = open.parameters["app"] else { return nil }
            return task(name, String(text[divider.upperBound...]))
        }
        if let divider = text.range(of: " in ", options: .backwards) {
            return task(String(text[divider.upperBound...]), String(text[..<divider.lowerBound]))
        }
        if text.hasPrefix("in ") {
            let rest = text.dropFirst(3)
            for i in rest.indices.reversed() where rest[i] == " " {
                if let result = task(String(rest[..<i]), String(rest[rest.index(after:i)...])) { return result }
            }
        }
        return nil
    }

    private static func dictatedNote(_ input: String) -> String? {
        let pattern = #"(?i)^(?:(?:please|hey|(?:can|could|would|will) you)[,\s]+)*(?:(?:open|launch) (?:apple )?notes[,\s]+(?:and (?:then )?)?)?(?:(?:start|create|make|write|add|open) (?:me )?(?:a )?(?:new )?|new )note(?: in (?:apple )?notes)?[,\s]+(?:saying|that says|called|titled|and (?:type|write))[,: ]+(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let found = regex.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)),
              let range = Range(found.range(at: 1), in: input) else { return nil }
        let body = String(input[range]).trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty, body.count <= 500, !body.contains("\n"),
              body.range(of: #"(?i)\b(?:and then|then|and (?:open|click|send|share|email|delete|press|launch))\b"#, options: .regularExpression) == nil,
              !SafetyPolicy.default.requiresConfirmation(for: .init(kind: .typeText, parameters: ["text": body])) else { return nil }
        return body
    }
}
