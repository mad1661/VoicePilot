import XCTest
@testable import VoicePilotCore

final class BotBridgeTests: XCTestCase {
    func testLoopbackBindRejectsPublic() {
        XCTAssertTrue(LoopbackPolicy.rejectPublicBind("0.0.0.0"))
        XCTAssertTrue(LoopbackPolicy.isAllowedBindAddress("127.0.0.1"))
        XCTAssertFalse(LoopbackPolicy.isAllowedPeerHost("192.168.1.1"))
        XCTAssertTrue(LoopbackPolicy.isAllowedPeerHost("localhost"))
    }

    func testTokenAuth() {
        let token = BotTokenAuth.generateToken()
        XCTAssertTrue(BotTokenAuth.validateBearer("Bearer \(token)", expectedToken: token, bridgeEnabled: true))
        XCTAssertFalse(BotTokenAuth.validateBearer("Bearer wrong", expectedToken: token, bridgeEnabled: true))
        XCTAssertFalse(BotTokenAuth.validateBearer("Bearer \(token)", expectedToken: token, bridgeEnabled: false))
    }

    func testHashValidation() {
        let token = "test-token-abc"
        let hash = BotTokenAuth.hashToken(token)
        XCTAssertTrue(BotTokenAuth.validateBearerHash("Bearer \(token)", expectedHash: hash, bridgeEnabled: true))
    }

    func testDispatcherUnauthorized() async {
        let backend = MockBotBackend()
        let dispatcher = BotBridgeDispatcher(backend: backend)
        let req = JSONRPCRequest(id: .number(1), method: "get_status")
        let auth = BotBridgeAuthContext(
            bridgeEnabled: true,
            authorizationHeader: nil,
            peerHost: "127.0.0.1",
            validateToken: { _ in false }
        )
        let res = await dispatcher.handle(request: req, auth: auth)
        XCTAssertEqual(res.error?.code, JSONRPCErrorCode.unauthorized)
    }

    func testSafetyGateOnPerformAction() async {
        let backend = MockBotBackend()
        let dispatcher = BotBridgeDispatcher(backend: backend)
        let req = JSONRPCRequest(
            id: .number(2),
            method: "tools/call",
            params: .object([
                "name": .string("perform_action"),
                "arguments": .object([
                    "kind": .string("clickElement"),
                    "parameters": .object(["label": .string("Send")]),
                ]),
            ])
        )
        let auth = goodAuth()
        let res = await dispatcher.handle(request: req, auth: auth)
        XCTAssertEqual(res.error?.code, JSONRPCErrorCode.confirmationRequired)
        XCTAssertFalse(backend.performed)
    }

    func testExternalCallerCannotSelfConfirm() async {
        let backend = MockBotBackend()
        let dispatcher = BotBridgeDispatcher(backend: backend)
        let request = JSONRPCRequest(method: "perform_action", params: .object([
            "kind": .string("clickElement"),
            "parameters": .object(["label": .string("Send")]),
            "userConfirmed": .bool(true)
        ]))
        let response = await dispatcher.handle(request: request, auth: goodAuth())
        XCTAssertEqual(response.error?.code, JSONRPCErrorCode.confirmationRequired)
        XCTAssertFalse(backend.performed)
    }

    func testPerformActionWithConfirm() async {
        let backend = MockBotBackend()
        let dispatcher = BotBridgeDispatcher(backend: backend)
        let req = JSONRPCRequest(
            id: .number(3),
            method: "perform_action",
            params: .object([
                "kind": .string("scrollDown"),
                "parameters": .object([:]),
                "userConfirmed": .bool(false),
            ])
        )
        let res = await dispatcher.handle(request: req, auth: goodAuth())
        XCTAssertNotNil(res.result)
        XCTAssertTrue(backend.performed)
    }
}

private func goodAuth() -> BotBridgeAuthContext {
    BotBridgeAuthContext(
        bridgeEnabled: true,
        authorizationHeader: "Bearer ok",
        peerHost: "127.0.0.1",
        validateToken: { $0 == "Bearer ok" }
    )
}

private final class MockBotBackend: BotBridgeBackend, @unchecked Sendable {
    var performed = false

    func getStatus() async throws -> BotStatus {
        BotStatus(
            bridgeEnabled: true,
            frontmostApp: "Test",
            windowTitle: nil,
            permissions: [],
            killSwitchLatched: false,
            pendingConfirmation: false,
            isListening: false
        )
    }

    func getAXTreeJSON() async throws -> String { "{}" }

    func performAction(_ action: VoiceAction, userConfirmed: Bool) async throws -> BotPerformResult {
        performed = true
        return BotPerformResult(success: true, detail: "ok", needsConfirmation: false, usedFallback: false)
    }

    func captureWindow(_ params: BotCaptureParams) async throws -> BotCaptureResult {
        BotCaptureResult(skippedDuplicate: false, jpegBase64: nil, outputWidth: 0, outputHeight: 0, geometryJSON: "{}")
    }

    func getScreenDSL(_ params: ScreenDSLQueryParams) async throws -> BotScreenDSLResult {
        BotScreenDSLResult(mode: params.mode.rawValue, dsl: "APP Test", elementCount: 0, usedOCRFallback: false, isDiff: false)
    }

    func zoomInspect(_ params: ZoomInspectParams, includeJPEG: Bool) async throws -> ZoomInspectResult {
        ZoomInspectResult(
            objectLines: ["O1|contour|region1|[1,1,2,2]|0.7"],
            ocrLines: [],
            cropWidth: 64,
            cropHeight: 64,
            jpegBase64: includeJPEG ? "" : nil
        )
    }

    func annotate(_ command: AnnotationCommand) async throws -> [AnnotationSpec] {
        [command.spec]
    }

    func clearAnnotations() async throws {}

    func resetAgentMemory() async throws {}
}