import Foundation
import Network
import VoicePilotCore

@MainActor
public final class BotBridgeHTTPServer {
    private var listener: NWListener?
    private let dispatcher: BotBridgeDispatcher
    private var settings: BotBridgeSettings

    public init(dispatcher: BotBridgeDispatcher, settings: BotBridgeSettings) {
        self.dispatcher = dispatcher
        self.settings = settings
    }

    public func start() throws {
        guard settings.isEnabled else { return }
        guard LoopbackPolicy.isAllowedBindAddress(settings.bindAddress) else {
            throw BotBridgeServerError.loopbackOnly
        }
        stop()
        let nwPort = NWEndpoint.Port(rawValue: settings.port)!
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(settings.bindAddress),
            port: nwPort
        )
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.handle(connection: connection) }
        }
        listener.start(queue: .global(qos: .userInitiated))
        self.listener = listener
    }

    public func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(connection: NWConnection) {
        connection.start(queue: .global(qos: .userInitiated))
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1_048_576) { [weak self] data, _, _, _ in
            guard let self, let data else { return }
            Task { @MainActor in
                let response = await self.processHTTPRequest(data: data, remote: connection.endpoint)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func processHTTPRequest(data: Data, remote: NWEndpoint) async -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return httpResponse(status: 400, body: "{}") }
        let parts = text.components(separatedBy: "\r\n\r\n")
        let headerBlock = parts.first ?? ""
        let body = parts.dropFirst().joined(separator: "\r\n\r\n")
        var authHeader: String?
        var hostHeader: String?
        var method = ""
        var path = ""
        for (i, line) in headerBlock.components(separatedBy: "\n").enumerated() {
            let s = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if i == 0 {
                let bits = s.split(separator: " ")
                if bits.count >= 2 {
                    method = String(bits[0])
                    path = String(bits[1])
                }
            } else if s.lowercased().hasPrefix("authorization:") {
                authHeader = s.split(separator: ":", maxSplits: 1).dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
            } else if s.lowercased().hasPrefix("host:") {
                hostHeader = s.split(separator: ":", maxSplits: 1).dropFirst().joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if method == "GET", path == "/logs" || path.hasPrefix("/logs?") {
            let bridgeEnabled = settings.isEnabled
            let auth = BotBridgeAuthContext(
                bridgeEnabled: bridgeEnabled,
                authorizationHeader: authHeader,
                peerHost: hostHeader ?? peerHost(from: remote),
                validateToken: { BotBridgeTokenStore.validateAuthorizationHeader($0, bridgeEnabled: bridgeEnabled) }
            )
            let params: JSONValue? = path.contains("lines=")
                ? .object(["lines": .string(String(path.split(separator: "=").last ?? "200"))])
                : nil
            let rpc = JSONRPCRequest(jsonrpc: "2.0", id: .number(1), method: "get_logs", params: params)
            let dispatcherRef = dispatcher
            let response = await dispatcherRef.handle(request: rpc, auth: auth)
            let data = (try? JSONEncoder().encode(response)) ?? Data()
            return httpResponse(status: 200, body: String(data: data, encoding: .utf8) ?? "{}")
        }
        guard method == "POST", path == "/mcp" || path == "/jsonrpc" else {
            return httpResponse(status: 404, body: "{\"error\":\"not found\"}")
        }
        let peerHost = hostHeader ?? peerHost(from: remote)
        let bridgeEnabled = settings.isEnabled
        let auth = BotBridgeAuthContext(
            bridgeEnabled: bridgeEnabled,
            authorizationHeader: authHeader,
            peerHost: peerHost,
            validateToken: { BotBridgeTokenStore.validateAuthorizationHeader($0, bridgeEnabled: bridgeEnabled) }
        )
        let responseData = await dispatcher.handle(requestData: Data(body.utf8), auth: auth)
        return httpResponse(status: 200, body: String(data: responseData, encoding: .utf8) ?? "{}")
    }

    private func peerHost(from endpoint: NWEndpoint) -> String? {
        switch endpoint {
        case .hostPort(let host, _):
            return "\(host)"
        default:
            return "127.0.0.1"
        }
    }

    private func httpResponse(status: Int, body: String) -> Data {
        let statusLine = status == 200 ? "200 OK" : "\(status)"
        let header = """
        HTTP/1.1 \(statusLine)\r
        Content-Type: application/json\r
        Content-Length: \(body.utf8.count)\r
        Connection: close\r
        \r
        \(body)
        """
        return Data(header.utf8)
    }
}

public enum BotBridgeServerError: Error {
    case loopbackOnly
}