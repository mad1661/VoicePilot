import Foundation

/// A public, data-only directory. Do not keep installer URLs, scripts, or package instructions.
struct PublicAppCatalog: Codable, Sendable {
    struct Profile: Codable, Sendable {
        let name: String
        let aliases: [String]
        let summary: String
    }
    let updated: Date
    let profiles: [Profile]

    static func parse(_ data: Data) throws -> Self {
        guard data.count < 48_000_000,
              let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var profiles = [Profile]()
        var seen = Set<String>()
        for row in rows {
            guard (row["token"] as? String)?.contains("@") != true, row["disabled"] as? Bool != true, row["deprecated"] as? Bool != true,
                  let names = row["name"] as? [String], let first = names.first,
                  let artifacts = row["artifacts"] as? [[String: Any]] else { continue }
            let apps = artifacts.compactMap { artifact -> String? in
                guard let file = (artifact["app"] as? [Any])?.first as? String, file.hasSuffix(".app") else { return nil }
                return URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
            }
            guard !apps.isEmpty || artifacts.contains(where: { $0["pkg"] != nil }) else { continue }
            let name = apps.first ?? first
            guard validName(name), seen.insert(name.lowercased()).inserted else { continue }
            let aliases = Set(names.filter { validName($0) && $0 != name })
            let summary = (row["desc"] as? String ?? "").split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            profiles.append(Profile(name: name, aliases: Array(aliases.sorted().prefix(5)), summary: String(summary.prefix(220))))
        }
        guard profiles.count > 1000 else { throw CocoaError(.fileReadCorruptFile) }
        return Self(updated: Date(), profiles: profiles.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending })
    }

    private static func validName(_ text: String) -> Bool {
        (2...80).contains(text.count) && !text.contains("/") && text.rangeOfCharacter(from: .controlCharacters) == nil
    }
}
