import Foundation

/// Canonical action envelope emitted by fast-path router or planner backend.
public struct VoiceAction: Codable, Equatable, Sendable {
    public var kind: Kind
    public var parameters: [String: String]
    public var confidence: Double
    public var source: Source

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case switchApp
        case openApp
        case nextTab
        case previousTab
        case closeTab
        case scrollUp
        case scrollDown
        case scrollTop
        case scrollBottom
        case clickElement
        case focusElement
        case typeText
        case dictateText
        case copy
        case paste
        case undo
        case back
        case forward
        case zoomIn
        case zoomOut
        case tileLeft
        case tileRight
        case minimizeWindow
        case fullscreen
        case stop
        case cancel
        case hotkey
        case runShortcut
        case screenshot
        case zoomInspect
        case doubleClick
        case planner
        case noop
        case openURL
        case menuCommand
        case newTab
        case pressReturn
        case clickPoint
        case clickTarget
        case nativeTool
    }

    public enum Source: String, Codable, Sendable {
        case fastPath
        case planner
        case manual
    }

    public init(
        kind: Kind,
        parameters: [String: String] = [:],
        confidence: Double = 1.0,
        source: Source = .fastPath
    ) {
        self.kind = kind
        self.parameters = parameters
        self.confidence = confidence
        self.source = source
    }

    public func requiresConfirmation(safety: SafetyPolicy = .default) -> Bool {
        safety.requiresConfirmation(for: self)
    }
}


/// Compressed window screenshot attached to Tier-3 vision planner requests.
public struct PlannerScreenshot: Codable, Equatable, Sendable {
    public var jpegBase64: String
    public var imageWidth: Int
    public var imageHeight: Int
    public var windowOriginX: Double
    public var windowOriginY: Double
    public var windowWidth: Double
    public var windowHeight: Double
    public var backingScale: Double
    public var mediaType: String

    public init(
        jpegBase64: String,
        imageWidth: Int,
        imageHeight: Int,
        windowOriginX: Double,
        windowOriginY: Double,
        windowWidth: Double,
        windowHeight: Double,
        backingScale: Double = 1.0,
        mediaType: String = "image/jpeg"
    ) {
        self.jpegBase64 = jpegBase64
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.windowOriginX = windowOriginX
        self.windowOriginY = windowOriginY
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.backingScale = backingScale
        self.mediaType = mediaType
    }

    public var coordinateMapper: ScreenCoordinateMapper {
        ScreenCoordinateMapper(
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            windowOriginX: windowOriginX,
            windowOriginY: windowOriginY,
            windowWidth: windowWidth,
            windowHeight: windowHeight
        )
    }
}

/// Maps screenshot image pixel coordinates (top-left origin) into macOS global screen points (CGEvent space).
/// Automatically handles Retina backing scale and downscaled capture dimensions.
public struct ScreenCoordinateMapper: Equatable, Sendable {
    public let imageWidth: Int
    public let imageHeight: Int
    public let windowOriginX: Double
    public let windowOriginY: Double
    public let windowWidth: Double
    public let windowHeight: Double

    public init(
        imageWidth: Int,
        imageHeight: Int,
        windowOriginX: Double,
        windowOriginY: Double,
        windowWidth: Double,
        windowHeight: Double
    ) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.windowOriginX = windowOriginX
        self.windowOriginY = windowOriginY
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
    }

    public func screenPoint(fromImagePixelX px: Double, pixelY py: Double) -> (x: Double, y: Double)? {
        guard imageWidth > 0, imageHeight > 0, windowWidth > 0, windowHeight > 0,
              px.isFinite, py.isFinite,
              px >= 0, px <= Double(imageWidth),
              py >= 0, py <= Double(imageHeight) else { return nil }
        let x = windowOriginX + (px / Double(imageWidth)) * windowWidth
        let y = windowOriginY + (py / Double(imageHeight)) * windowHeight
        return (x, y)
    }
}

public struct PlannerRequest: Codable, Sendable {
    public var spokenCommand: String
    public var frontmostApp: String
    public var compactAXJSON: String
    public var screenDSL: String?
    public var partialTranscript: String?
    public var promptExtras: PlannerPromptExtras
    /// The last few things the user said and what VoicePilot did, oldest first, so the planner can resolve
    /// "it", "there", "that page", "now search for X" without the user repeating themselves.
    public var recentHistory: String?
    public var screenshot: PlannerScreenshot?
    public var fusedTargetsTable: String?

    public init(
        spokenCommand: String,
        frontmostApp: String,
        compactAXJSON: String,
        screenDSL: String? = nil,
        partialTranscript: String? = nil,
        promptExtras: PlannerPromptExtras = PlannerPromptExtras(),
        recentHistory: String? = nil,
        screenshot: PlannerScreenshot? = nil,
        fusedTargetsTable: String? = nil
    ) {
        self.spokenCommand = spokenCommand
        self.frontmostApp = frontmostApp
        self.compactAXJSON = compactAXJSON
        self.screenDSL = screenDSL
        self.partialTranscript = partialTranscript
        self.promptExtras = promptExtras
        self.recentHistory = recentHistory
        self.screenshot = screenshot
        self.fusedTargetsTable = fusedTargetsTable
    }
}