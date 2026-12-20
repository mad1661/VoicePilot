import Foundation
import VoicePilotCore

@MainActor
public final class ScreenDSLService {
    private let adaptive = AdaptiveScreenService()

    public init() {}

    public var registry: ScreenDSLRegistry? { adaptive.registry }
    public var lastAdaptiveOutput: MatrixFrameAssembler.Output? { adaptive.lastOutput }

    public func fetch(params: ScreenDSLQueryParams) async throws -> BotScreenDSLResult {
        try await adaptive.buildFrame(params: params, inspectorOverride: nil)
    }

    public func fetchForInspector(params: ScreenDSLQueryParams, modeOverride: VisualRepresentationMode) async throws -> BotScreenDSLResult {
        var merged = params
        merged.representationMode = modeOverride
        return try await adaptive.buildFrame(params: merged, inspectorOverride: modeOverride)
    }

    public func logicalPoint(forDSLIndex index: Int) -> LogicalPoint? {
        adaptive.logicalPoint(forDSLIndex: index)
    }

    public func quickWorldSnapshot() -> ScreenWorldModel {
        adaptive.quickWorldSnapshot()
    }

    public func summarizeActionChange(
        action: VoiceAction,
        targetEntityID: String?,
        before: ScreenWorldModel,
        after: ScreenWorldModel
    ) -> String {
        adaptive.summarizeActionChange(action: action, targetEntityID: targetEntityID, before: before, after: after)
    }

    public var lastWorldFrame: MatrixWorldFrame? { adaptive.lastWorldFrame }
    public var currentSnapshotStamp: SnapshotStamp? { adaptive.currentSnapshotStamp }

    public func zoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool = false) async throws -> ZoomInspectResult {
        try await adaptive.zoomInspect(params, includeJPEG: includeJPEG)
    }

    public func frontWindowBounds() -> LogicalRect {
        adaptive.frontWindowBounds()
    }
}