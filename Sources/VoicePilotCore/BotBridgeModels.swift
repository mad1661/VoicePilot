import Foundation

public struct BotStatus: Codable, Sendable, Equatable {
    public var bridgeEnabled: Bool
    public var frontmostApp: String
    public var windowTitle: String?
    public var permissions: [BotPermissionStatus]
    public var killSwitchLatched: Bool
    public var pendingConfirmation: Bool
    public var isListening: Bool

    public init(
        bridgeEnabled: Bool,
        frontmostApp: String,
        windowTitle: String? = nil,
        permissions: [BotPermissionStatus],
        killSwitchLatched: Bool,
        pendingConfirmation: Bool,
        isListening: Bool
    ) {
        self.bridgeEnabled = bridgeEnabled
        self.frontmostApp = frontmostApp
        self.windowTitle = windowTitle
        self.permissions = permissions
        self.killSwitchLatched = killSwitchLatched
        self.pendingConfirmation = pendingConfirmation
        self.isListening = isListening
    }
}

public struct BotPermissionStatus: Codable, Sendable, Equatable {
    public var name: String
    public var granted: Bool

    public init(name: String, granted: Bool) {
        self.name = name
        self.granted = granted
    }
}

public struct BotPerformResult: Codable, Sendable, Equatable {
    public var success: Bool
    public var detail: String
    public var needsConfirmation: Bool
    public var usedFallback: Bool
    public var outcomeSummary: String?

    public init(success: Bool, detail: String, needsConfirmation: Bool, usedFallback: Bool, outcomeSummary: String? = nil) {
        self.success = success
        self.detail = detail
        self.needsConfirmation = needsConfirmation
        self.usedFallback = usedFallback
        self.outcomeSummary = outcomeSummary
    }
}

public struct BotCaptureParams: Codable, Sendable, Equatable {
    public enum Mode: String, Codable, Sendable {
        case window
        case zoom
    }

    public var mode: Mode
    public var logicalBounds: LogicalRect?

    public init(mode: Mode = .window, logicalBounds: LogicalRect? = nil) {
        self.mode = mode
        self.logicalBounds = logicalBounds
    }
}

public struct BotCaptureResult: Codable, Sendable, Equatable {
    public var skippedDuplicate: Bool
    public var jpegBase64: String?
    public var outputWidth: Int
    public var outputHeight: Int
    public var geometryJSON: String

    public init(
        skippedDuplicate: Bool,
        jpegBase64: String?,
        outputWidth: Int,
        outputHeight: Int,
        geometryJSON: String
    ) {
        self.skippedDuplicate = skippedDuplicate
        self.jpegBase64 = jpegBase64
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.geometryJSON = geometryJSON
    }
}