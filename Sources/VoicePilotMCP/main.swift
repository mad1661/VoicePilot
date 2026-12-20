import Foundation
import VoicePilotCore

/// Stdio MCP client wrapper → VoicePilot localhost JSON-RPC bridge.
final class StdioMCPProxy {
    let port: Int
    let token: String
    var buffer = Data()

    init(port: Int, token: String) {
        self.port = port
        self.token = token
    }

    func extractMessage() -> Data? {
        if let framed = MCPStdioFraming.nextMessage(from: &buffer) { return framed }
        let text = String(decoding: buffer, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let trimmedData = Data(text.utf8)
        guard (try? JSONDecoder().decode(JSONRPCRequest.self, from: trimmedData)) != nil else { return nil }
        buffer.removeAll()
        return trimmedData
    }

    func extractMessageFromBufferOnly() -> Data? {
        MCPStdioFraming.nextMessage(from: &buffer)
    }

    func handleLocally(_ requestData: Data) -> Data? {
        guard let req = try? JSONDecoder().decode(JSONRPCRequest.self, from: requestData),
              let response = MCPStaticCatalog.responseForMethod(req.method, id: req.id) else {
            return nil
        }
        return try? JSONEncoder().encode(response)
    }

    func forward(_ requestData: Data) async -> Data {
        let url = URL(string: "http://127.0.0.1:\(port)/mcp")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("127.0.0.1:\(port)", forHTTPHeaderField: "Host")
        req.httpBody = requestData
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            return data
        } catch {
            let err = JSONRPCResponse(
                id: nil,
                error: JSONRPCErrorObject(code: JSONRPCErrorCode.unauthorized, message: "Bridge unreachable: \(error.localizedDescription)")
            )
            return (try? JSONEncoder().encode(err)) ?? Data()
        }
    }

    func process(_ requestData: Data) async -> Data {
        if let local = handleLocally(requestData) { return local }
        return await forward(requestData)
    }
}

if CommandLine.arguments.dropFirst().first == "--local" {
    let arguments = Array(CommandLine.arguments.dropFirst(2))
    if arguments == ["help"] { print(LocalBotCommand.help); exit(0) }
    guard let command = LocalBotCommand(arguments) else { fputs(LocalBotCommand.help + "\n", stderr); exit(2) }
    guard let data = try? Data(contentsOf: LocalBotCommand.url),
          let name = try? JSONDecoder().decode(String.self, from: data), name.hasPrefix("com.voicepilot.bot."),
          let result = command.send(to: name) else {
        fputs("No active session. In VoicePilot, open Connect Grok Bot and start a session.\n", stderr)
        exit(1)
    }
    print(result)
    exit(result.hasPrefix("Error") ? 1 : 0)
}

let port = Int(ProcessInfo.processInfo.environment["VOICEPILOT_BOT_PORT"] ?? "") ?? 38_475
guard let token = ProcessInfo.processInfo.environment["VOICEPILOT_BOT_TOKEN"], !token.isEmpty else {
    fputs("VOICEPILOT_BOT_TOKEN is required\n", stderr)
    exit(1)
}

var proxy = StdioMCPProxy(port: port, token: token)
while let line = readLine(strippingNewline: false) {
    proxy.buffer.append(Data(line.utf8))
    if let msg = proxy.extractMessage() {
        let response = await proxy.process(msg)
        FileHandle.standardOutput.write(MCPStdioFraming.encodeMessage(response))
        fflush(stdout)
    }
}
if let msg = proxy.extractMessageFromBufferOnly() {
    let response = await proxy.process(msg)
    FileHandle.standardOutput.write(MCPStdioFraming.encodeMessage(response))
}