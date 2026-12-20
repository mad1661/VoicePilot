import Foundation
import VoicePilotCore

public enum BotBridgeTokenStore {
    public static func loadToken() -> String? {
        KeychainSecrets.load(key: BotBridgeSettings.keychainTokenAccount)
    }

  public static func saveToken(_ token: String) throws {
        try KeychainSecrets.save(key: BotBridgeSettings.keychainTokenAccount, value: token)
        let hash = BotTokenAuth.hashToken(token)
        try KeychainSecrets.save(key: "\(BotBridgeSettings.keychainTokenAccount).hash", value: hash)
    }

    public static func regenerateToken() throws -> String {
        let token = BotTokenAuth.generateToken()
        try saveToken(token)
        return token
    }

    public static func validateAuthorizationHeader(_ header: String?, bridgeEnabled: Bool) -> Bool {
        guard bridgeEnabled, let token = loadToken() else { return false }
        return BotTokenAuth.validateBearer(header, expectedToken: token, bridgeEnabled: bridgeEnabled)
    }
}