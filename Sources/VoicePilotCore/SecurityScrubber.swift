import Foundation

/// Redacts secure UI fields and obvious secret patterns from screen/world text.
public struct SecurityScrubber: Sendable {
    public init() {}

    public func scrubLabel(_ label: String, isSecure: Bool, role: String = "") -> String {
        if isSecure || isSecureRole(role) {
            return "[REDACTED]"
        }
        return scrubSecrets(in: label)
    }

    public func scrubKind(_ kind: String, isSecure: Bool, role: String) -> String {
        if isSecure || isSecureRole(role) {
            return "secure_field"
        }
        return kind
    }

    public func isSecureRole(_ role: String) -> Bool {
        let r = role.lowercased()
        return r.contains("secure") || r == "axsecuretextfield"
    }

    public func shouldCacheRegion(isSecure: Bool, label: String, kind: String) -> Bool {
        if isSecure || isSecureRole(kind) { return false }
        if label == "[REDACTED]" { return false }
        if containsSecretPattern(label) { return false }
        return true
    }

    public func scrubSecrets(in text: String) -> String {
        var result = text
        for pattern in Self.secretPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = re.stringByReplacingMatches(in: result, range: range, withTemplate: "[REDACTED]")
        }
        return result
    }

    public func containsSecretPattern(_ text: String) -> Bool {
        for pattern in Self.secretPatterns {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if re.firstMatch(in: text, range: range) != nil { return true }
        }
        return false
    }

    private static let secretPatterns = [
        #"(?i)\b(sk-|pk_live_|pk_test_)[A-Za-z0-9_-]{8,}\b"#,
        #"(?i)\bapi[_-]?key\s*[:=]\s*\S+"#,
        #"(?i)\bbearer\s+[A-Za-z0-9._-]{8,}\b"#,
        #"\b\d{3}-\d{2}-\d{4}\b"#,
        #"\b(?:\d[ -]*?){13,16}\b"#,
        #"(?i)\bpassword\s*[:=]\s*\S+"#,
    ]
}