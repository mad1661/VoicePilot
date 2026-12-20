import AppKit
import Foundation
import VoicePilotCore

/// Fast 1-step native Mac actions (PandaDive style) so VoicePilot does not waste clicks on menus
/// when a direct macOS API, AppleScript, pasteboard, or Shortcuts CLI call finishes immediately.
/// Safety: never auto-sends emails or messages; Mail always opens a compose draft only.
public enum NativeMacTools {
    public struct ToolResult: Sendable, Equatable {
        public let success: Bool
        public let detail: String
        public let output: String?

        public init(success: Bool, detail: String, output: String? = nil) {
            self.success = success
            self.detail = detail
            self.output = output
        }
    }

    public static let plannerReference = """
    Native Mac tools (prefer these 1-step actions over clicking menus when applicable): \
    return {"kind":"nativeTool","parameters":{"tool":"<name>", ...}}. \
    Available tools: \
    searchWeb (query), openFile (path), readClipboard (), writeClipboard (text), \
    runShortcut (name), mediaControl (command: play|pause|playPause|next|previous|mute), \
    createNote (title, body), createReminder (title, dueDate?), \
    listCalendarToday (), createCalendarEvent (title, start, end?), \
    createMailDraft (to, subject, body — ALWAYS opens a draft only, NEVER sends). \
    Multi-action bursts: you may return up to 5 chained actions in one "actions" array (e.g. 3 arrow keys in a game, or clickTarget + typeText + pressReturn) and omit inspectAfter unless you need a fresh screen look after a transition.
    """

    @MainActor
    public static func execute(action: VoiceAction) -> ToolResult {
        let tool = (action.parameters["tool"] ?? action.parameters["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch tool.lowercased() {
        case "searchweb", "search_web", "websearch":
            return searchWeb(query: action.parameters["query"] ?? action.parameters["text"] ?? "")
        case "openfile", "open_file", "openfolder", "open_folder":
            return openFile(path: action.parameters["path"] ?? action.parameters["url"] ?? "")
        case "readclipboard", "read_clipboard", "getclipboard":
            return readClipboard()
        case "writeclipboard", "write_clipboard", "setclipboard":
            return writeClipboard(text: action.parameters["text"] ?? action.parameters["value"] ?? "")
        case "runshortcut", "run_shortcut", "shortcut":
            return runShortcut(name: action.parameters["shortcut"] ?? action.parameters["name"] ?? action.parameters["title"] ?? "")
        case "mediacontrol", "media_control", "music":
            return mediaControl(command: action.parameters["command"] ?? action.parameters["action"] ?? "playPause")
        case "createnote", "create_note", "note":
            return createNote(title: action.parameters["title"] ?? "Note", body: action.parameters["body"] ?? action.parameters["text"] ?? "")
        case "createreminder", "create_reminder", "reminder":
            return createReminder(title: action.parameters["title"] ?? action.parameters["text"] ?? "")
        case "listcalendartoday", "list_calendar_today", "calendar":
            return listCalendarToday()
        case "createcalendarevent", "create_calendar_event":
            return createCalendarEvent(
                title: action.parameters["title"] ?? "Event",
                start: action.parameters["start"] ?? "",
                end: action.parameters["end"] ?? ""
            )
        case "createmaildraft", "create_mail_draft", "maildraft", "draftemail":
            return createMailDraft(
                to: action.parameters["to"] ?? "",
                subject: action.parameters["subject"] ?? "",
                body: action.parameters["body"] ?? action.parameters["text"] ?? ""
            )
        default:
            return ToolResult(success: false, detail: "Unknown native tool: \(tool)")
        }
    }

    @MainActor
    static func searchWeb(query: String) -> ToolResult {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty,
              let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://www.google.com/search?q=\(encoded)") else {
            return ToolResult(success: false, detail: "Missing search query")
        }
        let ok = NSWorkspace.shared.open(url)
        return ToolResult(success: ok, detail: ok ? "Searched web for \"\(q)\"" : "Could not open browser")
    }

    @MainActor
    static func openFile(path: String) -> ToolResult {
        let expanded = (path as NSString).expandingTildeInPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expanded.isEmpty else { return ToolResult(success: false, detail: "Missing file path") }
        let url = URL(fileURLWithPath: expanded)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ToolResult(success: false, detail: "Not found: \(expanded)")
        }
        let ok = NSWorkspace.shared.open(url)
        return ToolResult(success: ok, detail: ok ? "Opened \(url.lastPathComponent)" : "Could not open \(url.lastPathComponent)")
    }

    @MainActor
    static func readClipboard() -> ToolResult {
        let text = NSPasteboard.general.string(forType: .string) ?? ""
        let preview = SecurityScrubber().scrubSecrets(in: String(text.prefix(160)))
        return ToolResult(success: true, detail: text.isEmpty ? "Clipboard is empty" : "Clipboard: \(preview)", output: text)
    }

    @MainActor
    static func writeClipboard(text: String) -> ToolResult {
        NSPasteboard.general.clearContents()
        let ok = NSPasteboard.general.setString(text, forType: .string)
        return ToolResult(success: ok, detail: ok ? "Copied \(text.count) chars to clipboard" : "Failed to write clipboard")
    }

    static func runShortcut(name: String) -> ToolResult {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ToolResult(success: false, detail: "Missing shortcut name") }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        proc.arguments = ["run", trimmed]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ok = proc.terminationStatus == 0
            return ToolResult(success: ok, detail: ok ? "Ran shortcut \"\(trimmed)\"" : "Shortcut failed: \(out.prefix(120))", output: out)
        } catch {
            return ToolResult(success: false, detail: "Could not run shortcut: \(error.localizedDescription)")
        }
    }

    static func mediaControl(command: String) -> ToolResult {
        let cmd = command.lowercased()
        let script: String
        switch cmd {
        case "play": script = #"tell application "Music" to play"#
        case "pause": script = #"tell application "Music" to pause"#
        case "playpause", "toggle": script = #"tell application "Music" to playpause"#
        case "next", "skip": script = #"tell application "Music" to next track"#
        case "previous", "prev", "back": script = #"tell application "Music" to previous track"#
        case "mute": script = #"set volume with output muted"#
        case "unmute": script = #"set volume without output muted"#
        default: return ToolResult(success: false, detail: "Unknown media command: \(command)")
        }
        return runAppleScript(script, successDetail: "Media: \(cmd)")
    }

    static func createNote(title: String, body: String) -> ToolResult {
        let t = escapeAppleScript(title)
        let b = escapeAppleScript(body)
        let script = """
        tell application "Notes"
            make new note at folder "Notes" with properties {name:"\(t)", body:"\(b)"}
        end tell
        """
        return runAppleScript(script, successDetail: "Created note \"\(title)\"")
    }

    static func createReminder(title: String) -> ToolResult {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ToolResult(success: false, detail: "Missing reminder title")
        }
        let t = escapeAppleScript(title)
        let script = """
        tell application "Reminders"
            make new reminder with properties {name:"\(t)"}
        end tell
        """
        return runAppleScript(script, successDetail: "Created reminder \"\(title)\"")
    }

    static func listCalendarToday() -> ToolResult {
        let script = """
        set startD to (current date)
        set time of startD to 0
        set endD to startD + (24 * 60 * 60)
        set outLines to {}
        tell application "Calendar"
            repeat with cal in calendars
                set evs to (every event of cal whose start date ≥ startD and start date < endD)
                repeat with ev in evs
                    set end of outLines to (summary of ev) & " (" & (time string of (start date of ev)) & ")"
                end repeat
            end repeat
        end tell
        if (count of outLines) is 0 then return "No events today"
        set AppleScript's text item delimiters to ", "
        return outLines as string
        """
        return runAppleScript(script, successDetail: "Today's calendar")
    }

    static func createCalendarEvent(title: String, start: String, end: String) -> ToolResult {
        let t = escapeAppleScript(title)
        let s = escapeAppleScript(start.isEmpty ? "today" : start)
        let script = """
        set startD to date "\(s)"
        set endD to startD + (60 * 60)
        tell application "Calendar"
            tell first calendar
                make new event with properties {summary:"\(t)", start date:startD, end date:endD}
            end tell
        end tell
        """
        return runAppleScript(script, successDetail: "Created calendar event \"\(title)\"")
    }

    /// Opens a draft compose window in Mail. NEVER sends automatically.
    @MainActor
    static func createMailDraft(to: String, subject: String, body: String) -> ToolResult {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = to.trimmingCharacters(in: .whitespacesAndNewlines)
        var items: [URLQueryItem] = []
        if !subject.isEmpty { items.append(URLQueryItem(name: "subject", value: subject)) }
        if !body.isEmpty { items.append(URLQueryItem(name: "body", value: body)) }
        if !items.isEmpty { components.queryItems = items }
        guard let url = components.url else {
            return ToolResult(success: false, detail: "Could not build mail draft URL")
        }
        let ok = NSWorkspace.shared.open(url)
        return ToolResult(success: ok, detail: ok ? "Opened Mail draft (not sent)" : "Could not open Mail draft")
    }

    private static func escapeAppleScript(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
         .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func runAppleScript(_ source: String, successDetail: String) -> ToolResult {
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else {
            return ToolResult(success: false, detail: "Invalid AppleScript")
        }
        let res = script.executeAndReturnError(&err)
        if let err {
            let msg = err[NSAppleScript.errorMessage] as? String ?? "AppleScript error"
            return ToolResult(success: false, detail: msg)
        }
        let out = res.stringValue
        let detail = (out?.isEmpty == false && successDetail == "Today's calendar") ? out! : successDetail
        return ToolResult(success: true, detail: detail, output: out)
    }
}
