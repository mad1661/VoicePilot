import Foundation

public protocol BotBridgeBackend: Sendable {
    func getStatus() async throws -> BotStatus
    func getAXTreeJSON() async throws -> String
    func performAction(_ action: VoiceAction, userConfirmed: Bool) async throws -> BotPerformResult
    func captureWindow(_ params: BotCaptureParams) async throws -> BotCaptureResult
    func getScreenDSL(_ params: ScreenDSLQueryParams) async throws -> BotScreenDSLResult
    func zoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool) async throws -> ZoomInspectResult
    func annotate(_ command: AnnotationCommand) async throws -> [AnnotationSpec]
    func clearAnnotations() async throws
    func resetAgentMemory() async throws
}