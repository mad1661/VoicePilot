import Foundation

/// Enforces loopback-only binding and inbound Host headers for the local bot bridge.
public enum LoopbackPolicy {
    private static let allowedHosts: Set<String> = [
        "127.0.0.1",
        "localhost",
        "[::1]",
        "::1",
    ]

    public static func isAllowedBindAddress(_ address: String) -> Bool {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return a == "127.0.0.1" || a == "::1" || a == "localhost"
    }

    public static func isAllowedPeerHost(_ host: String?) -> Bool {
        guard let host else { return false }
        let h = host.split(separator: ":").first.map(String.init)?.lowercased() ?? host.lowercased()
        if h == "localhost" { return true }
        if h == "127.0.0.1" { return true }
        if h == "::1" || h == "[::1]" { return true }
        return false
    }

    public static func rejectPublicBind(_ address: String) -> Bool {
        let a = address.lowercased()
        if a == "0.0.0.0" || a == "::" || a == "*" { return true }
        return !isAllowedBindAddress(a)
    }
}