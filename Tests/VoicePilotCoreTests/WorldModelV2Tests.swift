import XCTest
@testable import VoicePilotCore

final class WorldModelV2Tests: XCTestCase {
    func testStableWorldIDs() {
        var builder = ScreenWorldModelBuilder()
        let obs1 = [
            WorldObservation(kind: "button", label: "Save", geometry: WorldGeometry(x: 0.1, y: 0.2, w: 0.1, h: 0.05), confidence: 0.9, source: "ax"),
        ]
        let m1 = builder.update(sequence: 1, appName: "App", windowTitle: "W", observations: obs1)
        XCTAssertEqual(m1.entities.first?.id, "E1")

        let obs2 = [
            WorldObservation(kind: "button", label: "Save", geometry: WorldGeometry(x: 0.11, y: 0.21, w: 0.1, h: 0.05), confidence: 0.9, source: "ax"),
        ]
        let m2 = builder.update(sequence: 2, appName: "App", windowTitle: "W", observations: obs2)
        XCTAssertEqual(m2.entities.first?.id, "E1")
    }

    func testSpatialRelationsAndInspectRegion() {
        var builder = ScreenWorldModelBuilder()
        let obs = [
            WorldObservation(kind: "group", label: "Panel", geometry: WorldGeometry(x: 0, y: 0, w: 0.5, h: 0.5), confidence: 0.8, source: "ax"),
            WorldObservation(kind: "button", label: "OK", geometry: WorldGeometry(x: 0.05, y: 0.05, w: 0.1, h: 0.05), confidence: 0.9, source: "ax"),
            WorldObservation(kind: "button", label: "Cancel", geometry: WorldGeometry(x: 0.6, y: 0.05, w: 0.1, h: 0.05), confidence: 0.9, source: "ax"),
        ]
        let model = builder.update(sequence: 1, appName: "A", windowTitle: nil, observations: obs)
        XCTAssertTrue(model.relations.contains { $0.relation == "inside" || $0.relation == "leftOf" })
        let panelID = model.entities.first(where: { $0.label == "Panel" })?.id ?? "E1"
        let focused = ScreenWorldModelBuilder.inspectRegion(id: panelID, in: model)
        XCTAssertTrue(focused.entities.count >= 2)
    }

    func testKeyframeAndDeltaEncoder() {
        var encoder = KeyframeDeltaEncoder(keyframeEvery: 100)
        let e1 = WorldEntity(id: "E1", kind: "btn", label: "One", geometry: WorldGeometry(x: 0.1, y: 0.1, w: 0.1, h: 0.05), confidence: 0.9, source: "ax")
        let base = ScreenWorldModel(sequence: 1, appName: "A", windowTitle: nil, entities: [e1], relations: [])
        let key = encoder.encode(current: base, sceneChanged: true, detail: .standard)
        XCTAssertEqual(key.kind, .keyframe)
        XCTAssertTrue(key.text.contains("KEYFRAME"))

        let e2 = WorldEntity(id: "E1", kind: "btn", label: "One", geometry: WorldGeometry(x: 0.2, y: 0.1, w: 0.1, h: 0.05), confidence: 0.9, source: "ax")
        let e3 = WorldEntity(id: "E2", kind: "btn", label: "New", geometry: WorldGeometry(x: 0.3, y: 0.1, w: 0.1, h: 0.05), confidence: 0.9, source: "ax")
        let next = ScreenWorldModel(sequence: 2, appName: "A", windowTitle: nil, entities: [e2, e3], relations: [])
        let delta = encoder.encode(current: next, sceneChanged: false, detail: .standard)
        XCTAssertEqual(delta.kind, .delta)
        XCTAssertTrue(delta.text.contains("+") && delta.text.contains("E2"))
        XCTAssertTrue(delta.text.contains("~moved E1"))
    }

    func testScrollTranslateUniform() {
        var encoder = KeyframeDeltaEncoder()
        let mk: (Int, Double) -> WorldEntity = { id, dx in
            WorldEntity(
                id: "E\(id)",
                kind: "btn",
                label: "x",
                geometry: WorldGeometry(x: 0.1 + dx, y: 0.2 + dx, w: 0.05, h: 0.05),
                confidence: 0.9,
                source: "ax"
            )
        }
        let base = ScreenWorldModel(sequence: 1, appName: "A", windowTitle: nil, entities: [mk(1, 0), mk(2, 0), mk(3, 0)], relations: [])
        _ = encoder.encode(current: base, sceneChanged: true, detail: .standard)
        let shifted = ScreenWorldModel(sequence: 2, appName: "A", windowTitle: nil, entities: [mk(1, 0.05), mk(2, 0.05), mk(3, 0.05)], relations: [])
        let delta = encoder.encode(current: shifted, sceneChanged: false, detail: .standard)
        XCTAssertTrue(delta.text.contains("~translate"))
    }

    func testObjectListSerializer() {
        let serializer = ObjectListSerializer()
        let entries = [
            ObjectListEntry(
                id: "O12",
                label: "Play",
                kind: "button",
                box999: Box999(x1: 412, y1: 220, x2: 500, y2: 254),
                confidence: 0.88,
                source: "contour"
            ),
        ]
        let text = serializer.render(header: "HDR", entries: entries, detail: .standard, includeAsciiOverview: false, asciiOverview: nil)
        XCTAssertTrue(text.contains("O12"))
        XCTAssertTrue(text.contains("412"))
        XCTAssertTrue(text.contains("OBJECT_TABLE"))
    }

    func testVisualRegionCacheLRU() {
        var cache = VisualRegionCache(capacity: 2)
        XCTAssertNil(cache.lookup(hash: 1))
        cache.store(hash: 1, region: CachedVisualRegion(label: "A", kind: "icon", confidence: 0.9))
        cache.store(hash: 2, region: CachedVisualRegion(label: "B", kind: "icon", confidence: 0.9))
        cache.store(hash: 3, region: CachedVisualRegion(label: "C", kind: "icon", confidence: 0.9))
        _ = cache.lookup(hash: 2)
        XCTAssertGreaterThan(cache.hitRate, 0)
    }

    func testActionChangeObserver() {
        let observer = ActionChangeObserver()
        let before = ScreenWorldModel(
            sequence: 1,
            appName: "A",
            windowTitle: nil,
            entities: [WorldEntity(id: "E7", kind: "btn", label: "Save", geometry: WorldGeometry(x: 0, y: 0, w: 0.1, h: 0.1), confidence: 0.9, source: "ax")],
            relations: []
        )
        let after = ScreenWorldModel(
            sequence: 2,
            appName: "A",
            windowTitle: nil,
            entities: before.entities + [WorldEntity(id: "E8", kind: "btn", label: "Cancel", geometry: WorldGeometry(x: 0.2, y: 0, w: 0.1, h: 0.1), confidence: 0.9, source: "ax")],
            relations: []
        )
        let action = VoiceAction(kind: .clickElement, parameters: ["label": "Save"])
        let line = observer.summarize(action: action, targetEntityID: "E7", before: before, after: after)
        XCTAssertTrue(line.contains("E7"))
        XCTAssertTrue(line.contains("+"))
    }

    func testDirtyRegionTracker() {
        var tracker = DirtyRegionTracker()
        var samples = [UInt8](repeating: 0, count: 100 * 100)
        let first = tracker.observe(samples: samples, width: 100, height: 100)
        XCTAssertFalse(first.isEmpty)
        let second = tracker.observe(samples: samples, width: 100, height: 100)
        XCTAssertTrue(second.isEmpty)
    }
}