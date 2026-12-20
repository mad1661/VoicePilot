import XCTest
@testable import VoicePilotCore

final class WorldModelV21Tests: XCTestCase {
    func testNormalizedCoordRoundTrip() {
        let box = Box999(x1: 100, y1: 200, x2: 300, y2: 400)
        let rect = NormalizedCoords999.logicalRect(box: box, windowWidth: 800, windowHeight: 600)
        let back = NormalizedCoords999.box999FromWindowRect(
            minX: rect.minX,
            minY: rect.minY,
            width: rect.width,
            height: rect.height,
            windowWidth: 800,
            windowHeight: 600
        )
        XCTAssertEqual(back.x1, box.x1, accuracy: 2)
        XCTAssertEqual(back.y2, box.y2, accuracy: 2)
    }

    func testZoomInspectCropClamp() {
        let box = Box999(x1: 0, y1: 0, x2: 999, y2: 999)
        let crop = NormalizedCoords999.pixelCrop(box: box, windowWidth: 1920, windowHeight: 1080, maxSide: 320)
        XCTAssertLessThanOrEqual(max(crop.width, crop.height), 320)
        XCTAssertGreaterThan(crop.width, 0)
    }

    func testGONETombstoneInDelta() {
        var encoder = KeyframeDeltaEncoder(keyframeEvery: 100)
        let e1 = WorldEntity(
            id: "E1",
            kind: "button",
            label: "Ok",
            geometry: WorldGeometry(x: 0.1, y: 0.1, w: 0.1, h: 0.1),
            confidence: 1,
            source: "ax"
        )
        let base = ScreenWorldModel(sequence: 1, appName: "A", windowTitle: nil, entities: [e1], relations: [])
        _ = encoder.encode(current: base, sceneChanged: true, detail: .standard)
        let next = ScreenWorldModel(sequence: 2, appName: "A", windowTitle: nil, entities: [], relations: [])
        let delta = encoder.encode(current: next, sceneChanged: false, detail: .standard)
        XCTAssertEqual(delta.kind, .delta)
        XCTAssertTrue(delta.text.contains("GONE id=E1"))
    }

    func testAnthropicPrefixImmutability() {
        let req = PlannerRequest(
            spokenCommand: "hi",
            frontmostApp: "Notes",
            compactAXJSON: "{}",
            screenDSL: "KEYFRAME seq=1\nENTITY_TABLE"
        )
        let split = PlannerAnthropicMessages.splitForCaching(systemPrompt: "SYS", request: req)
        XCTAssertTrue(split.immutablePrefix.contains("SYS"))
        XCTAssertTrue(split.immutablePrefix.contains("KEYFRAME"))
        XCTAssertTrue(split.mutableTail.contains("hi"))
        let body = PlannerAnthropicMessages.anthropicMessagesBody(split: split, model: "claude-test")
        let messages = body["messages"] as? [[String: Any]]
        let content = messages?.first?["content"] as? [[String: Any]]
        XCTAssertNotNil(content?.first?["cache_control"])
    }

    func testSnapshotClickLockMatchAndDrift() {
        let lock = SnapshotClickLock()
        let bounds = LogicalRect(minX: 0, minY: 0, width: 800, height: 600)
        let stamp = lock.makeStamp(monotonic: 7, sequence: 7, appName: "Notes", bundleID: "com.apple.Notes", windowBounds: bounds)
        XCTAssertTrue(
            lock.verifyContext(
                actionSnapshotID: stamp.snapshotID,
                current: stamp,
                frontmostApp: "Notes",
                frontmostBundleID: "com.apple.Notes",
                windowBounds: bounds
            ).isSuccess
        )
        let drifted = LogicalRect(minX: 50, minY: 0, width: 800, height: 600)
        XCTAssertFalse(
            lock.verifyContext(
                actionSnapshotID: stamp.snapshotID,
                current: stamp,
                frontmostApp: "Notes",
                frontmostBundleID: "com.apple.Notes",
                windowBounds: drifted
            ).isSuccess
        )
        XCTAssertFalse(
            lock.verifyContext(
                actionSnapshotID: "snap_6",
                current: stamp,
                frontmostApp: "Notes",
                frontmostBundleID: "com.apple.Notes",
                windowBounds: bounds
            ).isSuccess
        )
    }

    func testSecurityRedactionWorldAndObjectList() {
        let scrub = SecurityScrubber()
        XCTAssertEqual(scrub.scrubLabel("password", isSecure: true, role: "textfield"), "[REDACTED]")
        XCTAssertEqual(scrub.scrubLabel("sk-ant-api03-abcdefghij", isSecure: false, role: "text"), "[REDACTED]")

        var builder = ScreenWorldModelBuilder()
        let obs = [
            WorldObservation(
                kind: "text field",
                label: "hunter2",
                geometry: WorldGeometry(x: 0.1, y: 0.1, w: 0.2, h: 0.05),
                confidence: 0.9,
                source: "ax",
                isSecure: true
            ),
        ]
        let model = builder.update(sequence: 1, appName: "App", windowTitle: nil, observations: obs)
        XCTAssertEqual(model.entities.first?.label, "[REDACTED]")
        XCTAssertEqual(model.entities.first?.kind, "secure_field")

        let serializer = ObjectListSerializer()
        let text = serializer.render(
            header: "H",
            entries: [
                ObjectListEntry(
                    id: "S1",
                    label: "secret",
                    kind: "secure_field",
                    box999: Box999(x1: 1, y1: 1, x2: 2, y2: 2),
                    confidence: 1,
                    source: "ax"
                ),
            ],
            detail: .standard,
            includeAsciiOverview: false,
            asciiOverview: nil
        )
        XCTAssertFalse(text.contains("secret"))
        XCTAssertTrue(text.contains("[REDACTED]"))
    }

    func testVisualRegionCacheSkipsSecure() {
        let scrub = SecurityScrubber()
        XCTAssertTrue(scrub.shouldCacheRegion(isSecure: false, label: "Play", kind: "button"))
        XCTAssertFalse(scrub.shouldCacheRegion(isSecure: true, label: "pwd", kind: "secure_field"))
    }
}

private extension Result where Success == Void, Failure == SnapshotClickLockError {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}