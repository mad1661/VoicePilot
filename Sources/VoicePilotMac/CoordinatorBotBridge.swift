import Foundation
import VoicePilotCore

@MainActor
public final class CoordinatorBotBridge: BotBridgeBackend {
    private weak var coordinator: VoicePilotCoordinator?

    public init(coordinator: VoicePilotCoordinator) {
        self.coordinator = coordinator
    }

    public func getStatus() async throws -> BotStatus {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        let tree = coordinator.frontmostTreeMeta()
        let perms = PermissionsOnboarding.checklist().map {
            BotPermissionStatus(name: $0.name, granted: $0.granted)
        }
        return BotStatus(
            bridgeEnabled: BotBridgeSettingsStore.load().isEnabled,
            frontmostApp: tree.appName,
            windowTitle: tree.windowTitle,
            permissions: perms,
            killSwitchLatched: coordinator.killSwitchLatched,
            pendingConfirmation: coordinator.pendingConfirmation != nil,
            isListening: coordinator.isListening
        )
    }

    public func getAXTreeJSON() async throws -> String {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return try coordinator.compactAXJSON()
    }

    public func performAction(_ action: VoiceAction, userConfirmed: Bool) async throws -> BotPerformResult {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return coordinator.performBotAction(action, userConfirmed: userConfirmed)
    }

    public func captureWindow(_ params: BotCaptureParams) async throws -> BotCaptureResult {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return try await coordinator.botCaptureWindow(params)
    }

    public func getScreenDSL(_ params: ScreenDSLQueryParams) async throws -> BotScreenDSLResult {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return try await coordinator.botGetScreenDSL(params)
    }

    public func zoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool) async throws -> ZoomInspectResult {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return try await coordinator.botZoomInspect(params, includeJPEG: includeJPEG)
    }

    public func annotate(_ command: AnnotationCommand) async throws -> [AnnotationSpec] {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        return coordinator.botAnnotate(command)
    }

    public func clearAnnotations() async throws {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        coordinator.clearScreenAnnotations()
    }

    public func resetAgentMemory() async throws {
        guard let coordinator else { throw BotBridgeRuntimeError.inactive }
        try coordinator.resetAgentMemory()
    }
}

public enum BotBridgeRuntimeError: Error {
    case inactive
}