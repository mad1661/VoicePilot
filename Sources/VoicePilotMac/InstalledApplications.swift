import Foundation
import VoicePilotCore

/// Immutable, precomputed lookups. URLs are discovered locally and never read from a catalog.
enum InstalledApplications {
    struct Entry: Sendable {
        let url: URL
        let names: [String]
        let identifier: String
        let version: String
        var details = AppKnowledge()
        var title: String { names.first ?? url.deletingPathExtension().lastPathComponent }
        var identity: String { identifier + "@" + version }
    }

    struct Index: Sendable {
        let apps: [Entry]
        let matches: [String: Int]
        let router: FastPathRouter
        let hints: [String]

        init(_ apps: [Entry]) {
            self.apps = apps
            var ranked = [String: (rank: Int, ids: [String: Int])]()
            for (i, app) in apps.enumerated() {
                func include(_ text: String, _ priority: Int) {
                    let key = InstalledApplications.key(text)
                    guard key.count >= 2 else { return }
                    var group = ranked[key] ?? (priority, [:])
                    if group.rank > priority { return }
                    if group.rank < priority { group = (priority, [:]) }
                    if let previous = group.ids[app.identifier],
                       apps[previous].version.compare(app.version, options: .numeric) != .orderedAscending { return }
                    group.ids[app.identifier] = i
                    ranked[key] = group
                }
                for name in app.names {
                    let full = key(name)
                    let base = full.replacingOccurrences(of: #" (?:20\d\d|v?\d+(?: \d+)*)$"#, with: "", options: .regularExpression)
                    include(full, name == app.title ? 6 : 5)
                    include(base, 4)
                    for value in [full, base] {
                        let parts = value.split(separator: " ")
                        guard parts.count > 1, let prefix = parts.first,
                              ["adobe", "microsoft", "google", "apple", "mozilla", "parallels", "autodesk"].contains(prefix)
                                || app.identifier.lowercased().split(separator: ".").dropFirst().first == prefix else { continue }
                        let short = parts.dropFirst().joined(separator: " ")
                        if short.count >= 3 { include(short, 3) }
                    }
                }
                for alias in app.details.aliases { include(alias, 2) }
            }
            var map = ranked.compactMapValues { $0.ids.count == 1 ? $0.ids.values.first : nil }
            for (alias, name) in FastPathRouter.defaultAppAliases {
                if let id = map[key(name)] { map[alias] = id }
            }
            for (word, pairs) in Dictionary(grouping: map, by: { $0.key.replacingOccurrences(of: " ", with: "") }) {
                if ranked[word] == nil && Set(pairs.map { $0.value }).count == 1 { map[word] = pairs.first?.value }
            }
            matches = map
            // Keep each version addressable even where the filenames are identical.
            let aliases = map.mapValues { apps[$0].title }
            router = FastPathRouter(installedApps: aliases)
            var seen = Set<String>()
            let names = apps.sorted { $0.url.path < $1.url.path }.map { app in
                app.title.replacingOccurrences(of: #"^(?:Adobe|Microsoft) | 20\d\d$"#, with: "", options: .regularExpression)
            }
            hints = Array((["TextEdit", "Safari", "Finder", "Calculator", "NHRA", "VoicePilot"] + names)
                .filter { !$0.isEmpty && $0.count <= 48 && seen.insert($0).inserted }.prefix(95))
        }

        func entry(_ requested: String) -> Entry? {
            guard !requested.contains("/"), let found = matches[key(requested)] ?? matches[key(requested).replacingOccurrences(of: " ", with: "")] else { return nil }
            return apps[found]
        }
    }

    static func resolve(_ requested: String, in apps: [Entry]) -> URL? {
        Index(apps).entry(requested)?.url
    }

    static func key(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static func find(_ name: String) -> URL? {
        guard let entry = ApplicationLibrary.shared.index.entry(name),
              FileManager.default.fileExists(atPath: entry.url.path) else { return nil }
        return entry.url
    }

    static func scan(_ catalog: PublicAppCatalog, previous: [String: AppKnowledge]) -> [Entry] {
        let fm = FileManager.default
        let profiles = Dictionary(catalog.profiles.map { (key($0.name), $0) }, uniquingKeysWith: { a, _ in a })
        var entries = [Entry]()
        var seen = Set<String>()
        func add(_ source: URL) {
            let url = source.resolvingSymlinksInPath()
            guard seen.insert(url.path).inserted else { return }
            guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, let info = bundle.infoDictionary,
                  info["LSBackgroundOnly"] as? Bool != true,
                  let binary = bundle.executableURL, fm.isExecutableFile(atPath: binary.path) else { return }
            let file = url.deletingPathExtension().lastPathComponent
            guard file.range(of: #"(?i)\b(helper|uninstaller|uninstall|installer|url handler|cleanup)\b"#, options: .regularExpression) == nil else { return }
            let folder = url.deletingLastPathComponent().lastPathComponent
            let title = folder.hasPrefix(file + " ") && folder.suffix(4).allSatisfy(\.isNumber) ? folder : file
            let names = [file, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String,
                         bundle.localizedInfoDictionary?["CFBundleDisplayName"] as? String].compactMap { $0 }
            var entry = Entry(url: url, names: [title] + Set(names).subtracting([title]).sorted(), identifier: id,
                              version: info["CFBundleShortVersionString"] as? String ?? "0")
            let normalized = entry.names.map { key($0) }
            let unversioned = normalized.map { $0.replacingOccurrences(of: #" 20\d\d$"#, with: "", options: .regularExpression) }
            let profile = (normalized + unversioned).lazy.compactMap { profiles[$0] }.first
            let build = info["CFBundleVersion"] as? String ?? entry.version
            if let old = previous[entry.identity], old.build == build {
                entry.details = old
            } else {
                entry.details = AppKnowledge.read(bundle: bundle, build: build)
                entry.details.successes = previous[entry.identity]?.successes ?? [:]
            }
            entry.details.summary = profile?.summary ?? entry.details.category
            entry.details.aliases = profile?.aliases ?? []
            entries.append(entry)
        }
        func visit(_ folder: URL, depth: Int) {
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
            guard let children = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys), options: []) else { return }
            for url in children where !url.lastPathComponent.hasPrefix(".") {
                if url.pathExtension.lowercased() == "app" { add(url) }
                else if depth > 0, let values = try? url.resourceValues(forKeys: keys),
                        values.isDirectory == true, values.isSymbolicLink != true, values.isPackage != true {
                    visit(url, depth: depth - 1)
                }
            }
        }
        for path in ["/Applications", NSHomeDirectory()+"/Applications", "/System/Applications", "/System/Library/CoreServices/Applications"] {
            visit(URL(fileURLWithPath: path), depth: 4)
        }
        add(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        return entries.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
