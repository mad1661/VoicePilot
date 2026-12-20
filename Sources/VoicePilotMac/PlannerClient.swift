import Foundation
import VoicePilotCore

public protocol PlannerBackend: Sendable {
    func plan(request: PlannerRequest) async throws -> PlannerActionEnvelope
}

/// MLX / Ollama / OpenAI-compatible HTTP planner.
public struct HTTPPlannerBackend: PlannerBackend {
    public var baseURL: URL
    public var apiKey: String?
    public var model: String

    public init(baseURL: URL, apiKey: String? = nil, model: String = "voicepilot-router") {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
    }

    public func plan(request: PlannerRequest) async throws -> PlannerActionEnvelope {
        var url = baseURL
        if baseURL.path.isEmpty || baseURL.path == "/" {
            url = baseURL.appendingPathComponent("v1/chat/completions")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let apiKey { req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }

        let body: [String: Any] = [
            "model": model,
            "messages": [
                ["role": "system", "content": PlannerPromptBuilder.systemPrompt(extras: request.promptExtras)],
                ["role": "user", "content": PlannerPromptBuilder.userPrompt(request: request)],
            ],
            "temperature": 0.1,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, _) = try await URLSession.shared.data(for: req)
        struct ChatResponse: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { var content: String }
                var message: Message
            }
            var choices: [Choice]
        }
        let decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        guard let content = decoded.choices.first?.message.content else {
            throw PlannerParseError.noJSON
        }
        return try PlannerJSONParser().parse(content)
    }
}

public enum KeychainSecrets {
    public static func save(key: String, value: String) throws {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: "VoicePilot",
            kSecValueData as String: data,
        ]
        SecItemDelete(query as CFDictionary)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    public static func load(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrService as String: "VoicePilot",
            kSecReturnData as String: true,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

public enum KeychainError: Error {
    case status(OSStatus)
}