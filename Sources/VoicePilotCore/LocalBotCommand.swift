import Foundation

/// Short-lived, single-app command set for local terminal clients. Separate from full MCP.
public struct LocalBotCommand: Codable, Sendable {
    public enum Verb: String, Codable, Sendable { case status, open, controls, menu, point, click, stop }
    public let verb: Verb
    public let label: String
    public init?(_ args: [String]) {
        guard let first = args.first, let verb = Verb(rawValue: first) else { return nil }
        self.verb = verb
        label = args.dropFirst().joined(separator: " ")
        guard valid else { return nil }
    }
    public var valid: Bool {
        switch verb {
        case .status, .open, .controls, .stop: return label.isEmpty
        case .menu, .point, .click: return (1...72).contains(label.count) && label.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }
    public static let file = "LocalBotSession.json"
    public static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("VoicePilot").appendingPathComponent(file)
    }
    public static let help = "Usage: voicepilot-mcp --local status | open | controls | menu 'New Note' | point 'New Note' | click 'New Note' | stop"
    public func send(to name: String) -> String? {
        guard valid, let port = CFMessagePortCreateRemote(nil, name as CFString),
              let data = try? JSONEncoder().encode(self) else { return nil }
        var output: Unmanaged<CFData>?
        guard CFMessagePortSendRequest(port, 1, data as CFData, 2, 8, CFRunLoopMode.defaultMode.rawValue, &output) == kCFMessagePortSuccess,
              let output else { return nil }
        return String(data: output.takeRetainedValue() as Data, encoding: .utf8)
    }
}
