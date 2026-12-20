import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum BotTokenAuth {
    public static func generateToken(byteCount: Int = 32) -> String {
        let bytes = (0..<byteCount).map { _ in UInt8.random(in: 0...255) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func hashToken(_ token: String) -> String {
        let data = Data(token.utf8)
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
        #else
        return String(data.base64EncodedString().prefix(64))
        #endif
    }

    public static func validateBearer(
        _ authorizationHeader: String?,
        expectedToken: String?,
        bridgeEnabled: Bool
    ) -> Bool {
        guard bridgeEnabled, let expectedToken, !expectedToken.isEmpty else { return false }
        guard let header = authorizationHeader else { return false }
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return constantTimeEquals(parts[1], expectedToken)
    }

    public static func validateBearerHash(
        _ authorizationHeader: String?,
        expectedHash: String?,
        bridgeEnabled: Bool,
        tokenHasher: (String) -> String = hashToken
    ) -> Bool {
        guard bridgeEnabled, let expectedHash, !expectedHash.isEmpty else { return false }
        guard let header = authorizationHeader else { return false }
        let parts = header.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return constantTimeEquals(tokenHasher(parts[1]), expectedHash)
    }

    public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let da = Data(a.utf8)
        let db = Data(b.utf8)
        guard da.count == db.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<da.count {
            diff |= da[i] ^ db[i]
        }
        return diff == 0
    }
}