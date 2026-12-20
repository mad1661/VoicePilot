import Foundation

public struct SnapshotStamp: Codable, Equatable, Sendable {
    public var snapshotID: String
    public var sequence: Int
    public var appName: String
    public var bundleID: String?
    public var windowBoundsKey: String

    public init(snapshotID: String, sequence: Int, appName: String, bundleID: String?, windowBoundsKey: String) {
        self.snapshotID = snapshotID
        self.sequence = sequence
        self.appName = appName
        self.bundleID = bundleID
        self.windowBoundsKey = windowBoundsKey
    }
}

public enum SnapshotClickLockError: Error, Equatable {
    case staleSnapshot(expected: String, actual: String, reason: String)
}

public struct SnapshotClickLock: Sendable {
    public init() {}

    public func makeStamp(
        monotonic: Int,
        sequence: Int,
        appName: String,
        bundleID: String?,
        windowBounds: LogicalRect
    ) -> SnapshotStamp {
        let key = boundsKey(windowBounds)
        return SnapshotStamp(
            snapshotID: "snap_\(monotonic)",
            sequence: sequence,
            appName: appName,
            bundleID: bundleID,
            windowBoundsKey: key
        )
    }

    public func verify(actionSnapshotID: String?, current: SnapshotStamp) -> Result<Void, SnapshotClickLockError> {
        guard let actionSnapshotID, !actionSnapshotID.isEmpty else { return .success(()) }
        guard actionSnapshotID == current.snapshotID else {
            return .failure(.staleSnapshot(expected: actionSnapshotID, actual: current.snapshotID, reason: "snapshot_id mismatch"))
        }
        return .success(())
    }

    public func verifyContext(
        actionSnapshotID: String?,
        current: SnapshotStamp,
        frontmostApp: String,
        frontmostBundleID: String?,
        windowBounds: LogicalRect
    ) -> Result<Void, SnapshotClickLockError> {
        if let failure = verify(actionSnapshotID: actionSnapshotID, current: current).failureValue {
            return .failure(failure)
        }
        guard actionSnapshotID != nil else { return .success(()) }
        if frontmostApp != current.appName {
            return .failure(.staleSnapshot(expected: current.snapshotID, actual: current.snapshotID, reason: "frontmost app changed"))
        }
        if let bid = current.bundleID, let front = frontmostBundleID, bid != front {
            return .failure(.staleSnapshot(expected: current.snapshotID, actual: current.snapshotID, reason: "bundle id changed"))
        }
        let key = boundsKey(windowBounds)
        if key != current.windowBoundsKey {
            return .failure(.staleSnapshot(expected: current.snapshotID, actual: current.snapshotID, reason: "window bounds drifted"))
        }
        return .success(())
    }

    public func boundsKey(_ rect: LogicalRect) -> String {
        func r(_ v: Double) -> Int { Int((v * 2).rounded()) }
        return "\(r(rect.minX)),\(r(rect.minY)),\(r(rect.width)),\(r(rect.height))"
    }
}

private extension Result where Failure == SnapshotClickLockError {
    var failureValue: Failure? {
        if case .failure(let e) = self { return e }
        return nil
    }
}