import Foundation

public struct BotBridgeSettings: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var port: UInt16
    public var bindAddress: String

    public init(isEnabled: Bool = false, port: UInt16 = 38_475, bindAddress: String = "127.0.0.1") {
        self.isEnabled = isEnabled
        self.port = port
        self.bindAddress = bindAddress
    }

    public static let `default` = BotBridgeSettings()
    public static let keychainTokenAccount = "botBridgeBearerToken"
}