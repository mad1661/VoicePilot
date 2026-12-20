import AppKit
import ApplicationServices
import Foundation
import VoicePilotCore

@MainActor
protocol LiveStreamTransport: AnyObject {
    var onStateChange: ((LiveStreamConnectionState) -> Void)? { get set }
    var onToolCall: ((LiveToolCall) -> Void)? { get set }
    var onTextDelta: ((String) -> Void)? { get set }
    func connect()
    func disconnect()
    func sendAudio(pcm16Base64: String)
    func sendScreenFrame(_ view: UnifiedScreenView, includeFusedTargets: Bool)
    func sendToolResult(callID: String, name: String, output: String)
}

/// Shared WebSocket client for BOTH Local /v1/realtime (e.g. dmlx + Qwen3-Omni) and OpenAI Realtime.
@MainActor
final class OpenAIRealtimeClient: LiveStreamTransport {
    private let url: URL
    private let apiKey: String?
    private let isOpenAICloud: Bool
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var active = false

    var onStateChange: ((LiveStreamConnectionState) -> Void)?
    var onToolCall: ((LiveToolCall) -> Void)?
    var onTextDelta: ((String) -> Void)?

    init(url: URL, apiKey: String?, isOpenAICloud: Bool) {
        self.url = url
        self.apiKey = apiKey
        self.isOpenAICloud = isOpenAICloud
    }

    func connect() {
        disconnect()
        active = true
        onStateChange?(.connecting)
        var req = URLRequest(url: url)
        if let apiKey, !apiKey.isEmpty {
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        }
        if isOpenAICloud {
            req.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        }
        let ws = URLSession.shared.webSocketTask(with: req)
        self.task = ws
        ws.resume()
        sendJSON(OpenAIRealtimeProtocol.sessionUpdate())
        startReceiveLoop(ws: ws)
        onStateChange?(.streaming)
    }

    func disconnect() {
        active = false
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    func sendAudio(pcm16Base64: String) {
        guard active else { return }
        sendJSON(OpenAIRealtimeProtocol.inputAudioAppend(pcm16Base64: pcm16Base64))
    }

    func sendScreenFrame(_ view: UnifiedScreenView, includeFusedTargets: Bool) {
        guard active else { return }
        let payload = OpenAIRealtimeProtocol.screenFrameItem(
            jpegBase64: view.screenshot.jpegBase64,
            fusedTargetsTable: includeFusedTargets ? view.tableText : nil,
            imageWidth: view.screenshot.imageWidth,
            imageHeight: view.screenshot.imageHeight
        )
        sendJSON(payload)
    }

    func sendToolResult(callID: String, name: String, output: String) {
        guard active else { return }
        sendJSON(OpenAIRealtimeProtocol.functionCallOutput(callID: callID, output: output))
        sendJSON(OpenAIRealtimeProtocol.responseCreate())
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let ws = task, let text = try? OpenAIRealtimeProtocol.encodeJSON(object) else { return }
        ws.send(.string(text)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    guard let self, self.active else { return }
                    self.active = false
                    self.onStateChange?(.error(error.localizedDescription))
                }
            }
        }
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            while let self, self.active, !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    let data: Data
                    switch message {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: continue
                    }
                    let event = OpenAIRealtimeProtocol.decodeEvent(data)
                    switch event {
                    case .sessionCreated, .sessionUpdated:
                        self.onStateChange?(.streaming)
                    case .functionCall(let call):
                        self.onToolCall?(call)
                    case .textDelta(let delta):
                        if !delta.isEmpty { self.onTextDelta?(delta) }
                    case .error(let msg):
                        self.onStateChange?(.error(msg))
                    case .audioDelta, .other:
                        break
                    }
                } catch {
                    if self.active && !Task.isCancelled {
                        self.active = false
                        self.onStateChange?(.error(error.localizedDescription))
                    }
                    break
                }
            }
        }
    }
}

/// WebSocket client for Google Gemini Live (BidiGenerateContent).
@MainActor
final class GeminiLiveClient: LiveStreamTransport {
    private let apiKey: String
    private let model: String
    private var task: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var active = false

    var onStateChange: ((LiveStreamConnectionState) -> Void)?
    var onToolCall: ((LiveToolCall) -> Void)?
    var onTextDelta: ((String) -> Void)?

    init(apiKey: String, model: String) {
        self.apiKey = apiKey
        self.model = model
    }

    func connect() {
        disconnect()
        guard let encodedKey = apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encodedKey)") else {
            onStateChange?(.error("Invalid Gemini Live URL"))
            return
        }
        active = true
        onStateChange?(.connecting)
        let ws = URLSession.shared.webSocketTask(with: URLRequest(url: url))
        self.task = ws
        ws.resume()
        sendJSON(GeminiLiveProtocol.setup(model: model))
        startReceiveLoop(ws: ws)
    }

    func disconnect() {
        active = false
        receiveTask?.cancel()
        receiveTask = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
    }

    func sendAudio(pcm16Base64: String) {
        guard active else { return }
        sendJSON(GeminiLiveProtocol.audioChunk(pcm16Base64: pcm16Base64, sampleRate: 16000))
    }

    func sendScreenFrame(_ view: UnifiedScreenView, includeFusedTargets: Bool) {
        guard active else { return }
        sendJSON(GeminiLiveProtocol.imageChunk(jpegBase64: view.screenshot.jpegBase64))
        if includeFusedTargets && !view.tableText.isEmpty {
            sendJSON(GeminiLiveProtocol.fusedTargetsContext(
                table: view.tableText,
                imageWidth: view.screenshot.imageWidth,
                imageHeight: view.screenshot.imageHeight
            ))
        }
    }

    func sendToolResult(callID: String, name: String, output: String) {
        guard active else { return }
        sendJSON(GeminiLiveProtocol.toolResponse(callID: callID, name: name, result: output))
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let ws = task, let text = try? GeminiLiveProtocol.encodeJSON(object) else { return }
        ws.send(.string(text)) { [weak self] error in
            if let error {
                Task { @MainActor [weak self] in
                    guard let self, self.active else { return }
                    self.active = false
                    self.onStateChange?(.error(error.localizedDescription))
                }
            }
        }
    }

    private func startReceiveLoop(ws: URLSessionWebSocketTask) {
        receiveTask = Task { [weak self] in
            while let self, self.active, !Task.isCancelled {
                do {
                    let message = try await ws.receive()
                    let data: Data
                    switch message {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: continue
                    }
                    let event = GeminiLiveProtocol.decodeEvent(data)
                    switch event {
                    case .setupComplete:
                        self.onStateChange?(.streaming)
                    case .toolCalls(let calls):
                        for call in calls { self.onToolCall?(call) }
                    case .textDelta(let delta):
                        if !delta.isEmpty { self.onTextDelta?(delta) }
                    case .error(let msg):
                        self.onStateChange?(.error(msg))
                    case .audioDelta, .other:
                        break
                    }
                } catch {
                    if self.active && !Task.isCancelled {
                        self.active = false
                        self.onStateChange?(.error(error.localizedDescription))
                    }
                    break
                }
            }
        }
    }
}

/// Manages Live Stream Mode lifecycle, frame/audio streaming, and tool execution against VoicePilot's macOS executor.
@MainActor
public final class LiveStreamSessionController: ObservableObject {
    @Published public private(set) var state: LiveStreamConnectionState = .off
    @Published public private(set) var config: LiveStreamConfig = LiveStreamSettingsStore.load()
    @Published public private(set) var lastMessage: String = "Live stream off"

    private let streamer = LiveMediaStreamer()
    private var transport: LiveStreamTransport?
    private var latestView: UnifiedScreenView?
    private var pendingText = ""

    var requestReview: ((VoiceAction) -> Void)?
    var ownerFilterActive: () -> Bool = { false }
    public var isPausedOrMuted: () -> Bool = { false }
    public var onStatusUpdate: ((String) -> Void)?
    public var onShowTarget: ((CGPoint) -> Void)?

    private let executor: ActionExecutor

    public init(executor: ActionExecutor = ActionExecutor()) {
        self.executor = executor
    }

    public func reloadConfig() {
        let wasActive = state.isActive
        config = LiveStreamSettingsStore.load()
        if wasActive && config.enabled {
            stop()
            start()
        } else if !config.enabled && wasActive {
            stop()
        }
    }

    public func toggle() {
        if state.isActive {
            stop()
        } else {
            start()
        }
    }

    public func start() {
        stop()
        config = LiveStreamSettingsStore.load()
        guard !ownerFilterActive() else {
            setError("Live Stream cannot verify speakers. Use local listening while voice filtering is enabled.")
            return
        }
        let client: LiveStreamTransport
        switch config.backend {
        case .localRealtime:
            guard let url = URL(string: config.localURL), url.scheme == "ws" || url.scheme == "wss" else {
                setError("Invalid Local Realtime WebSocket URL")
                return
            }
            client = OpenAIRealtimeClient(url: url, apiKey: nil, isOpenAICloud: false)
        case .openAIRealtime:
            guard let key = LiveStreamSettingsStore.apiKey(for: .openAIRealtime), !key.isEmpty else {
                setError("Add your OpenAI API key in Live Stream Settings")
                return
            }
            let modelEnc = config.openAIModel.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "gpt-realtime"
            guard let url = URL(string: "wss://api.openai.com/v1/realtime?model=\(modelEnc)") else {
                setError("Invalid OpenAI Realtime URL")
                return
            }
            client = OpenAIRealtimeClient(url: url, apiKey: key, isOpenAICloud: true)
        case .geminiLive:
            guard let key = LiveStreamSettingsStore.apiKey(for: .geminiLive), !key.isEmpty else {
                setError("Add your Gemini API key in Live Stream Settings")
                return
            }
            client = GeminiLiveClient(apiKey: key, model: config.geminiModel)
        }

        client.onStateChange = { [weak self] newState in
            guard let self else { return }
            self.state = newState
            switch newState {
            case .connecting:
                self.lastMessage = "Connecting to \(self.config.backend.displayName)…"
            case .streaming:
                self.lastMessage = "Live streaming (\(self.config.backend.displayName))"
                self.streamer.forceNextFrame()
            case .error(let msg):
                self.lastMessage = msg
                self.streamer.stop()
                DebugLog.shared.log("live", "stream error (\(self.config.backend.rawValue)): \(msg)")
            case .off:
                self.lastMessage = "Live stream off"
            }
            self.onStatusUpdate?(self.lastMessage)
        }
        client.onTextDelta = { [weak self] delta in
            guard let self else { return }
            self.pendingText = String((self.pendingText + delta).suffix(180))
            self.onStatusUpdate?(self.pendingText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        client.onToolCall = { [weak self] call in
            guard let self else { return }
            Task { @MainActor in
                await self.handleToolCall(call)
            }
        }

        self.transport = client
        streamer.isAudioPaused = { [weak self] in self?.isPausedOrMuted() ?? true }
        streamer.onScreenFrame = { [weak self] view in
            guard let self else { return }
            self.latestView = view
            self.transport?.sendScreenFrame(view, includeFusedTargets: self.config.includeFusedTargets)
        }
        streamer.onAudioChunk = { [weak self] pcmB64 in
            self?.transport?.sendAudio(pcm16Base64: pcmB64)
        }

        DebugLog.shared.log("live", "starting \(config.backend.rawValue) model=\(config.activeModelName) fps=\(config.clampedFPS)")
        client.connect()
        streamer.start(fps: config.clampedFPS, sampleRate: config.audioSampleRate)
    }

    public func stop() {
        streamer.stop()
        transport?.disconnect()
        transport = nil
        latestView = nil
        pendingText = ""
        state = .off
        lastMessage = "Live stream off"
    }

    private func setError(_ msg: String) {
        state = .error(msg)
        lastMessage = msg
        onStatusUpdate?(msg)
        DebugLog.shared.log("live", "config error: \(msg)")
    }

    private func handleToolCall(_ call: LiveToolCall) async {
        guard !ownerFilterActive(), !isPausedOrMuted(), !AccessibilityReader.protectedAppInFront, transport != nil else { return }
        pendingText = ""
        DebugLog.shared.log("live", "toolCall \(call.name)")
        let output: String
        switch call.name {
        case "click_target":
            if let tid = (call.arguments["target_id"] ?? call.arguments["id"]).flatMap(Int.init),
               let target = latestView?.target(id: tid) {
                let pt = CGPoint(x: target.screenRect.midX, y: target.screenRect.midY)
                guard let captured = latestView?.window,
                      NSWorkspace.shared.frontmostApplication?.processIdentifier == captured.pid,
                      DialogVision.Window.containing(pt, pid: captured.pid) == captured else {
                    output = "Target window changed"
                    break
                }
                let proposed = VoiceAction(kind: .clickTarget, parameters: [
                    "screenX": String(format: "%.1f", pt.x), "screenY": String(format: "%.1f", pt.y),
                    "_captureKey": captured.captureKey, "label": call.arguments["label"] ?? "target #\(tid)"
                ], source: .planner)
                let action = SafetyPolicy.default.resolvedTarget(proposed, label: target.label)
                if SafetyPolicy.default.requiresConfirmation(for: action) {
                    requestReview?(action)
                    output = "User confirmation required"
                    break
                }
                let ok: Bool
                if let ax = latestView?.axElement(for: target) {
                    guard DialogButtons.verifyCapturedButton(ax, target: target, window: captured) else {
                        output = "Target changed"
                        break
                    }
                    let result = AXUIElementPerformAction(ax, kAXPressAction as CFString)
                    if [.notImplemented, .actionUnsupported].contains(result) {
                        ok = executor.execute(action, compactTree: nil).success
                    } else { ok = result == .success }
                } else { ok = executor.execute(action, compactTree: nil).success }
                if ok { onShowTarget?(pt) }
                output = ok ? "Clicked target #\(tid) (\(target.label))" : "Failed to click target #\(tid)"
            } else {
                output = "Target not found in latest frame"
            }

        case "click_point":
            if let px = call.arguments["x"].flatMap(Double.init),
               let py = call.arguments["y"].flatMap(Double.init),
               let shot = latestView?.screenshot,
               let mapped = shot.coordinateMapper.screenPoint(fromImagePixelX: px, pixelY: py) {
                guard let captured = latestView?.window else { output = "Missing target window"; break }
                let action = VoiceAction(kind: .clickPoint, parameters: [
                    "screenX": String(format: "%.1f", mapped.x),
                    "screenY": String(format: "%.1f", mapped.y),
                    "_captureKey": captured.captureKey, "label": call.arguments["label"] ?? "point"
                ], source: .planner)
                if SafetyPolicy.default.requiresConfirmation(for: action) {
                    requestReview?(action)
                    output = "User confirmation required"
                    break
                }
                let res = executor.execute(action, compactTree: nil)
                if res.success { onShowTarget?(CGPoint(x: mapped.x, y: mapped.y)) }
                output = res.detail
            } else {
                output = "Missing coordinates or screen frame"
            }

        case "close_popup":
            if let req = ClosePopupRequest("close popup") {
                let res = await ButtonControl.resolveClose(req, executor: executor)
                switch res {
                case .found(let target):
                    let ok = !ownerFilterActive() && !isPausedOrMuted() && target.valid() && target.press()
                    if ok { onShowTarget?(target.point) }
                    output = ok ? "Closed popup via \(target.source)" : "Could not press close button"
                case .blocked(let reason):
                    output = "Blocked: \(reason)"
                case .missing:
                    output = "No AX/OCR close control found; use click_point on the X icon"
                }
            } else {
                output = "Unable to build close request"
            }

        case "type_text":
            let text = call.arguments["text"] ?? ""
            let action = VoiceAction(kind: .typeText, parameters: ["text": text], source: .planner)
            guard !SafetyPolicy.default.requiresConfirmation(for: action) else {
                output = "Use the standard command bar to review this text"
                break
            }
            let res = executor.execute(action, compactTree: nil)
            output = res.detail

        case "press_key":
            let key = (call.arguments["key"] ?? "").lowercased()
            let res: ActionExecutionResult
            switch key {
            case "return", "enter": res = executor.execute(VoiceAction(kind: .pressReturn, source: .planner), compactTree: nil)
            case "escape", "esc": res = executor.sendEscape()
            case "copy": res = executor.execute(VoiceAction(kind: .copy, source: .planner), compactTree: nil)
            case "paste": res = executor.execute(VoiceAction(kind: .paste, source: .planner), compactTree: nil)
            case "undo": res = executor.execute(VoiceAction(kind: .undo, source: .planner), compactTree: nil)
            default: res = .init(success: false, detail: "Unsupported key: \(key)", usedFallback: false)
            }
            output = res.detail

        case "open_app":
            let app = call.arguments["app"] ?? ""
            let res = executor.execute(VoiceAction(kind: .openApp, parameters: ["app": app], source: .planner), compactTree: nil)
            output = res.detail

        case "scroll":
            let dir = (call.arguments["direction"] ?? "down").lowercased()
            let kind: VoiceAction.Kind = dir == "up" ? .scrollUp : .scrollDown
            let res = executor.execute(VoiceAction(kind: kind, source: .planner), compactTree: nil)
            output = res.detail

        case "refresh_screen":
            streamer.forceNextFrame()
            output = "Refreshing screen frame"

        default:
            output = "Unknown tool: \(call.name)"
        }

        // Force a fresh screen frame after acting so the live model sees the new state immediately
        streamer.forceNextFrame()
        transport?.sendToolResult(callID: call.id, name: call.name, output: output)
    }
}
