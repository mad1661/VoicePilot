import Foundation

public struct BotBridgeAuthContext: Sendable {
    public var bridgeEnabled: Bool
    public var authorizationHeader: String?
    public var peerHost: String?
    public var validateToken: @Sendable (String?) -> Bool
    public var validateLoopback: @Sendable (String?) -> Bool

    public init(
        bridgeEnabled: Bool,
        authorizationHeader: String?,
        peerHost: String?,
        validateToken: @escaping @Sendable (String?) -> Bool,
        validateLoopback: @escaping @Sendable (String?) -> Bool = { LoopbackPolicy.isAllowedPeerHost($0) }
    ) {
        self.bridgeEnabled = bridgeEnabled
        self.authorizationHeader = authorizationHeader
        self.peerHost = peerHost
        self.validateToken = validateToken
        self.validateLoopback = validateLoopback
    }
}

public actor BotBridgeDispatcher {
    private let backend: BotBridgeBackend
    private let safety: SafetyPolicy

    public init(backend: BotBridgeBackend, safety: SafetyPolicy = .default) {
        self.backend = backend
        self.safety = safety
    }

    public func handle(requestData: Data, auth: BotBridgeAuthContext) async -> Data {
        let rpcRequest: JSONRPCRequest
        do {
            rpcRequest = try JSONDecoder().decode(JSONRPCRequest.self, from: requestData)
        } catch {
            return encode(
                JSONRPCResponse(
                    id: nil,
                    error: JSONRPCErrorObject(code: JSONRPCErrorCode.parseError, message: "Parse error")
                )
            )
        }
        let res = await handle(request: rpcRequest, auth: auth)
        return encode(res)
    }

    public func handle(request: JSONRPCRequest, auth: BotBridgeAuthContext) async -> JSONRPCResponse {
        guard request.jsonrpc == "2.0" else {
            return rpcError(id: request.id, code: JSONRPCErrorCode.invalidRequest, message: "Invalid Request")
        }
        guard auth.bridgeEnabled else {
            return rpcError(id: request.id, code: JSONRPCErrorCode.bridgeDisabled, message: "Bot bridge disabled")
        }
        guard auth.validateLoopback(auth.peerHost) else {
            return rpcError(id: request.id, code: JSONRPCErrorCode.unauthorized, message: "Loopback peers only")
        }
        guard auth.validateToken(auth.authorizationHeader) else {
            return rpcError(id: request.id, code: JSONRPCErrorCode.unauthorized, message: "Unauthorized")
        }

        switch request.method {
        case "initialize":
            return ok(id: request.id, result: MCPStaticCatalog.initializeResult())
        case "tools/list":
            return ok(id: request.id, result: MCPStaticCatalog.toolsListResult())
        case "tools/call":
            return await handleToolCall(id: request.id, params: request.params)
        case "get_status":
            return await toolWrapper(id: request.id) { try await backend.getStatus() }
        case "get_logs", "logs":
            return ok(id: request.id, result: Self.logsResult(params: request.params))
        case "get_ax_tree":
            return await toolWrapper(id: request.id) { try await backend.getAXTreeJSON() }
        case "perform_action":
            return await handlePerformAction(id: request.id, params: request.params)
        case "capture_window":
            return await handleCaptureWindow(id: request.id, params: request.params)
        case "get_screen_dsl":
            return await handleScreenDSL(id: request.id, params: request.params)
        default:
            return rpcError(id: request.id, code: JSONRPCErrorCode.methodNotFound, message: "Method not found")
        }
    }

    private func handleToolCall(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        guard let params, let obj = params.objectValue,
              let name = obj["name"]?.stringValue else {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: "Missing tool name")
        }
        let arguments = obj["arguments"]
        switch name {
        case "get_status":
            return await toolWrapper(id: id) { try await backend.getStatus() }
        case "get_logs", "logs":
            return ok(id: id, result: Self.logsResult(params: arguments))
        case "get_ax_tree":
            return await toolWrapper(id: id) { try await backend.getAXTreeJSON() }
        case "perform_action":
            return await handlePerformAction(id: id, params: arguments)
        case "capture_window":
            return await handleCaptureWindow(id: id, params: arguments)
        case "get_screen_dsl", "get_screen":
            return await handleScreenDSL(id: id, params: arguments)
        case "zoom_inspect":
            return await handleZoomInspect(id: id, params: arguments)
        case "annotate":
            return await handleAnnotate(id: id, params: arguments)
        case "clear_annotations":
            return await handleClearAnnotations(id: id)
        case "reset_agent_memory":
            return await handleResetMemory(id: id)
        default:
            return rpcError(id: id, code: JSONRPCErrorCode.methodNotFound, message: "Unknown tool")
        }
    }

    private func handleScreenDSL(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        let query = parseScreenDSLParams(params)
        return await toolWrapper(id: id) { try await backend.getScreenDSL(query) }
    }

    private func parseScreenDSLParams(_ params: JSONValue?) -> ScreenDSLQueryParams {
        guard let obj = params?.objectValue else { return ScreenDSLQueryParams() }
        let modeStr = obj["mode"]?.stringValue ?? "full"
        let mode = ScreenDSLQueryParams.Mode(rawValue: modeStr) ?? .full
        let include = obj["include_ocr_fallback"]?.boolValue ?? obj["includeOCRFallback"]?.boolValue ?? true
        let repStr = obj["representation_mode"]?.stringValue
            ?? obj["representationMode"]?.stringValue
            ?? obj["mode_representation"]?.stringValue
        let representation = repStr.flatMap { VisualRepresentationMode(rawValue: $0) } ?? .auto
        let asciiCols = obj["ascii_columns"]?.intValue ?? obj["asciiColumns"]?.intValue
        let asciiRows = obj["ascii_rows"]?.intValue ?? obj["asciiRows"]?.intValue
        let preferVision = obj["prefer_vision_fallback"]?.boolValue ?? obj["preferVisionFallback"]?.boolValue ?? false
        let detailStr = obj["detail_level"]?.stringValue ?? obj["detailLevel"]?.stringValue
        let detail = detailStr.flatMap { DetailLevel(rawValue: $0) }
        let tierStr = obj["planner_tier"]?.stringValue ?? obj["plannerTier"]?.stringValue ?? "smart"
        let tier = PlannerModelTier(rawValue: tierStr) ?? .smart
        let inspectID = obj["inspect_entity_id"]?.stringValue ?? obj["inspectEntityID"]?.stringValue
        return ScreenDSLQueryParams(
            mode: mode,
            includeOCRFallback: include,
            representationMode: representation,
            asciiColumns: asciiCols,
            asciiRows: asciiRows,
            preferVisionFallback: preferVision,
            detailLevel: detail,
            plannerTier: tier,
            inspectEntityID: inspectID
        )
    }

    private func handlePerformAction(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        do {
            let action = try parseAction(params)
            // Only an on-device review may authorize a sensitive action.
            let confirmed = false
            if safety.requiresConfirmation(for: action) {
                return rpcError(
                    id: id,
                    code: JSONRPCErrorCode.confirmationRequired,
                    message: "Confirmation required",
                    data: .object(["kind": .string(action.kind.rawValue)])
                )
            }
            let result = try await backend.performAction(action, userConfirmed: confirmed)
            if result.needsConfirmation {
                return rpcError(id: id, code: JSONRPCErrorCode.confirmationRequired, message: result.detail)
            }
            if result.detail == "stale_snapshot" {
                return rpcError(
                    id: id,
                    code: JSONRPCErrorCode.staleSnapshot,
                    message: "stale_snapshot",
                    data: .object(["outcomeSummary": .string(result.outcomeSummary ?? "")])
                )
            }
            return await toolWrapper(id: id) { result }
        } catch let caught {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: caught.localizedDescription)
        }
    }

    private func handleCaptureWindow(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        do {
            let captureParams = try parseCaptureParams(params)
            return await toolWrapper(id: id) { try await backend.captureWindow(captureParams) }
        } catch let caught {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: caught.localizedDescription)
        }
    }

    private func parseAction(_ params: JSONValue?) throws -> VoiceAction {
        guard let obj = params?.objectValue,
              let kindStr = obj["kind"]?.stringValue,
              let kind = VoiceAction.Kind(rawValue: kindStr) else {
            throw NSError(domain: "BotBridge", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid action"])
        }
        var parameters: [String: String] = [:]
        if let p = obj["parameters"]?.objectValue {
            for (k, v) in p {
                if let s = v.stringValue { parameters[k] = s }
                else if case .number(let n) = v, let number = Int(exactly: n) { parameters[k] = String(number) }
            }
        }
        if let snap = obj["snapshot_id"]?.stringValue ?? obj["snapshotId"]?.stringValue {
            parameters["snapshot_id"] = snap
        }
        return VoiceAction(kind: kind, parameters: parameters, confidence: 1, source: .manual)
    }

    private func handleZoomInspect(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        do {
            let query = try parseZoomInspectParams(params)
            let includeJPEG = params?.objectValue?["include_jpeg"]?.boolValue ?? params?.objectValue?["includeJPEG"]?.boolValue ?? false
            return await toolWrapper(id: id) { try await backend.zoomInspect(query, includeJPEG: includeJPEG) }
        } catch let caught {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: caught.localizedDescription)
        }
    }

    private func parseZoomInspectParams(_ params: JSONValue?) throws -> ZoomInspectParams {
        guard let obj = params?.objectValue else {
            throw NSError(domain: "BotBridge", code: 2, userInfo: [NSLocalizedDescriptionKey: "Missing zoom_inspect arguments"])
        }
        func intVal(_ key: String) -> Int? {
            if let i = obj[key]?.intValue { return i }
            if let s = obj[key]?.stringValue, let i = Int(s) { return i }
            return nil
        }
        guard let x1 = intVal("x1"), let y1 = intVal("y1"), let x2 = intVal("x2"), let y2 = intVal("y2") else {
            throw NSError(domain: "BotBridge", code: 3, userInfo: [NSLocalizedDescriptionKey: "x1,y1,x2,y2 required (0-999)"])
        }
        return ZoomInspectParams(x1: x1, y1: y1, x2: x2, y2: y2)
    }

    private func handleAnnotate(id: JSONValue?, params: JSONValue?) async -> JSONRPCResponse {
        do {
            let command = try parseAnnotateParams(params)
            return await toolWrapper(id: id) { try await backend.annotate(command) }
        } catch let caught {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: caught.localizedDescription)
        }
    }

    private func handleClearAnnotations(id: JSONValue?) async -> JSONRPCResponse {
        await toolWrapper(id: id) {
            try await backend.clearAnnotations()
            return BridgeToolAck(ok: true)
        }
    }

    private func handleResetMemory(id: JSONValue?) async -> JSONRPCResponse {
        await toolWrapper(id: id) {
            try await backend.resetAgentMemory()
            return BridgeToolAck(ok: true)
        }
    }

    private func parseAnnotateParams(_ params: JSONValue?) throws -> AnnotationCommand {
        guard let obj = params?.objectValue else {
            throw NSError(domain: "BotBridge", code: 4, userInfo: [NSLocalizedDescriptionKey: "Missing annotate args"])
        }
        let kindStr = obj["kind"]?.stringValue ?? "pointer"
        let kind = AnnotationKind(rawValue: kindStr) ?? .pointer
        let label = obj["label"]?.stringValue
        let color = AnnotationColor(rawValue: obj["color"]?.stringValue ?? "") ?? .nhraRed
        let entityID = obj["entity_id"]?.stringValue ?? obj["entityId"]?.stringValue ?? obj["target"]?.stringValue
        var box: Box999?
        if let x1 = obj["x1"]?.intValue ?? Int(obj["x1"]?.stringValue ?? ""), let y1 = obj["y1"]?.intValue ?? Int(obj["y1"]?.stringValue ?? ""),
           let x2 = obj["x2"]?.intValue ?? Int(obj["x2"]?.stringValue ?? ""), let y2 = obj["y2"]?.intValue ?? Int(obj["y2"]?.stringValue ?? "") {
            box = Box999(x1: x1, y1: y1, x2: x2, y2: y2)
        }
        let replaceAll = obj["replace_all"]?.boolValue ?? obj["replaceAll"]?.boolValue ?? false
        let spec = AnnotationSpec(kind: kind, label: label, color: color, entityID: entityID, box999: box)
        return AnnotationCommand(spec: spec, replaceAll: replaceAll)
    }

    private func parseCaptureParams(_ params: JSONValue?) throws -> BotCaptureParams {
        guard let obj = params?.objectValue else { return BotCaptureParams() }
        let modeStr = obj["mode"]?.stringValue ?? "window"
        let mode = BotCaptureParams.Mode(rawValue: modeStr) ?? .window
        var bounds: LogicalRect?
        if let b = obj["logicalBounds"]?.objectValue {
            func num(_ key: String) -> Double? {
                if case .number(let n) = b[key] ?? .null { return n }
                if let s = b[key]?.stringValue, let d = Double(s) { return d }
                return nil
            }
            if let minX = num("minX"), let minY = num("minY"), let w = num("width"), let h = num("height") {
                bounds = LogicalRect(minX: minX, minY: minY, width: w, height: h)
            }
        }
        return BotCaptureParams(mode: mode, logicalBounds: bounds)
    }

    private func toolWrapper<T: Encodable>(id: JSONValue?, _ body: () async throws -> T) async -> JSONRPCResponse {
        do {
            let value = try await body()
            let data = try JSONEncoder().encode(value)
            let json = try JSONDecoder().decode(JSONValue.self, from: data)
            return ok(id: id, result: json)
        } catch let caught {
            return rpcError(id: id, code: JSONRPCErrorCode.invalidRequest, message: caught.localizedDescription)
        }
    }

    static func logsResult(params: JSONValue?) -> JSONValue {
        var lines = 200
        if let n = params?.objectValue?["lines"] {
            if case .number(let v) = n { lines = Int(v) }
            if let str = n.stringValue, let v = Int(str) { lines = v }
        }
        lines = min(max(lines, 1), 5000)
        let text = DebugLog.shared.tail(lines: lines)
        return .object([
            "path": .string(DebugLog.shared.fileURL.path),
            "lines": .number(Double(text.isEmpty ? 0 : text.split(separator: "\n").count)),
            "text": .string(text),
        ])
    }

    private func ok(id: JSONValue?, result: JSONValue) -> JSONRPCResponse {
        JSONRPCResponse(id: id, result: result)
    }

    private func rpcError(id: JSONValue?, code: Int, message: String, data: JSONValue? = nil) -> JSONRPCResponse {
        JSONRPCResponse(id: id, error: JSONRPCErrorObject(code: code, message: message, data: data))
    }

    private func encode(_ response: JSONRPCResponse) -> Data {
        (try? JSONEncoder().encode(response)) ?? Data()
    }

    private static var toolDescriptors: [JSONValue] { MCPStaticCatalog.toolDescriptors }
}

private struct BridgeToolAck: Encodable {
    var ok: Bool
}

private extension JSONValue {
    var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    var intValue: Int? {
        if case .number(let n) = self { return Int(n) }
        return nil
    }
}