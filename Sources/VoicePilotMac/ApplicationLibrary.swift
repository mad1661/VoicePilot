import AppKit
import VoicePilotCore

enum LibraryFiles {
    static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: VoicePilotPaths.appSupport.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    static func save<T: Encodable>(_ value: T, _ name: String) throws {
        let fm = FileManager.default, folder = VoicePilotPaths.appSupport
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let temp = folder.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let dest = folder.appendingPathComponent(name)
        guard fm.createFile(atPath: temp.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        try JSONEncoder().encode(value).write(to: temp)
        guard rename(temp.path, dest.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}

final class ApplicationLibrary: @unchecked Sendable {
    static let shared = ApplicationLibrary()
    static let sharing = "shareStandardCommands"
    static let changed = Notification.Name("VoicePilotLibraryChanged")
    private static let endpoint = "https://voicepilot-community-71c2-default-rtdb.firebaseio.com/v1/counts"
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 30
        return URLSession(configuration: config)
    }()
    private let lock = NSLock()
    private let worker = DispatchQueue(label: "VoicePilot.AppIndex", qos: .utility)
    private var current: InstalledApplications.Index
    private var catalog: PublicAppCatalog
    private var votes: [String:Int]
    private var checking = false
    private var lastCheck = Date.distantPast
    var index: InstalledApplications.Index { lock.withLock { current } }
    var info: (Int,Date,Bool) { lock.withLock { (catalog.profiles.count,catalog.updated,checking) } }

    static func bundled() -> PublicAppCatalog? {
        let url = Bundle.main.url(forResource: "Apps", withExtension: "json", subdirectory: "Catalog")
            ?? Bundle.module.url(forResource: "Apps", withExtension: "json", subdirectory: "Catalog")
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PublicAppCatalog.self, from: data)
    }

    private init() {
        let cached = LibraryFiles.read(PublicAppCatalog.self, "AppCatalog.json")
        let source = [cached, Self.bundled()].compactMap { $0 }.max { $0.updated < $1.updated }
            ?? PublicAppCatalog(updated: .distantPast, profiles: [])
        catalog = source
        votes = LibraryFiles.read([String:Int].self, "CommandCounts.json") ?? [:]
        let previous = LibraryFiles.read([String:AppKnowledge].self, "AppKnowledge.json") ?? [:]
        current = .init(InstalledApplications.scan(source, previous: previous))
    }

    @MainActor func start() {
        worker.async { self.persist(); self.update(force: false); self.schedule() }
        _ = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, let app = NSWorkspace.shared.frontmostApplication,
                      app.processIdentifier != getpid(), let url = app.bundleURL,
                      self.index.apps.contains(where: { $0.url == url }) else { return }
                try? await Task.sleep(for: .milliseconds(650))
                guard AXIsProcessTrusted(), NSWorkspace.shared.frontmostApplication == app else { return }
                self.worker.async {
                    guard let menu = AppMenuReader(), menu.pid == app.processIdentifier else { return }
                    let keys = menu.standardShortcuts()
                    self.modify(url) { $0.shortcuts.merge(keys) { _, new in new } }
                }
            }
        }
    }

    private func schedule() {
        worker.asyncAfter(deadline: .now() + 180) {
            self.rescan()
            self.update(force: false)
            self.schedule()
        }
    }
    func refresh() { worker.async { self.rescan(); self.update(force: true) } }
    private func snapshot() -> [String:AppKnowledge] {
        Dictionary(index.apps.map { ($0.identity,$0.details) }, uniquingKeysWith: { a,_ in a })
    }
    private func persist() {
        do { try LibraryFiles.save(snapshot(), "AppKnowledge.json") }
        catch { DebugLog.shared.log("index", "Cannot save app memory") }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: nil) }
    }
    private func rescan() {
        let next = InstalledApplications.Index(InstalledApplications.scan(catalog, previous: snapshot()))
        lock.withLock { current = next }
        persist()
    }
    private func modify(_ url: URL, _ body: (inout AppKnowledge) -> Void) {
        var apps = index.apps
        guard let i = apps.firstIndex(where: { $0.url == url }) else { return }
        let old = apps[i].details
        body(&apps[i].details)
        guard old.shortcuts != apps[i].details.shortcuts || old.successes != apps[i].details.successes else { return }
        let next = InstalledApplications.Index(apps)
        lock.withLock { current = next }
        persist()
    }

    private func update(force: Bool) {
        guard !checking, force || Date().timeIntervalSince(lastCheck) > 3600 else { return }
        lastCheck = Date()
        let needsCatalog = force || Date().timeIntervalSince(catalog.updated) >= 86400 ||
            !UserDefaults.standard.bool(forKey: "catalogChecked")
        let needsCounts = force || Date().timeIntervalSince(UserDefaults.standard.object(forKey: "countsChecked") as? Date ?? .distantPast) >= 86400
        guard needsCatalog || needsCounts else { return }
        lock.withLock { checking = true }
        persist()
        Task.detached(priority: .utility) {
            let counts = needsCounts ? await Self.download(Self.endpoint + ".json").flatMap { try? JSONDecoder().decode([String:Int].self, from: $0) } : nil
            let updated = needsCatalog ? await Self.download("https://formulae.brew.sh/api/cask.json").flatMap { try? PublicAppCatalog.parse($0) } : nil
            self.worker.async {
                if let counts {
                    let valid = Set(StandardCommand.codes.values)
                    let safe = counts.filter { valid.contains($0.key) && $0.value > 0 }
                    self.lock.withLock { self.votes = safe }
                    try? LibraryFiles.save(safe, "CommandCounts.json")
                    UserDefaults.standard.set(Date(), forKey: "countsChecked")
                }
                if let updated {
                    try? LibraryFiles.save(updated, "AppCatalog.json")
                    UserDefaults.standard.set(true, forKey: "catalogChecked")
                    self.lock.withLock { self.catalog = updated }
                    self.rescan()
                }
                self.lock.withLock { self.checking = false }
                self.persist()
                DebugLog.shared.log("index", "Catalog \(self.info.0), installed \(self.index.apps.count), refreshed \(updated != nil), counts \(counts != nil)")
            }
        }
    }

    private static func download(_ address: String) async -> Data? {
        guard let (data,response) = try? await session.data(from: URL(string: address)!),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    func record(_ raw: String, in url: URL) {
        guard let title = StandardCommand.canonical(raw), let code = StandardCommand.codes[title] else { return }
        let optedIn = UserDefaults.standard.bool(forKey: Self.sharing)
        worker.async {
            self.modify(url) { $0.successes[title, default: 0] += 1 }
            let prefs = UserDefaults.standard, key = "sharedCommand." + code
            guard optedIn, prefs.bool(forKey: Self.sharing),
                  Date().timeIntervalSince(prefs.object(forKey: key) as? Date ?? .distantPast) >= 86400 else { return }
            prefs.set(Date(), forKey: key)
            var request = URLRequest(url: URL(string: Self.endpoint + "/" + code + ".json")!)
            request.httpMethod = "PUT"
            request.httpBody = Data(#"{".sv":{"increment":1}}"#.utf8)
            Self.session.dataTask(with: request).resume()
        }
    }

    func ranked(_ titles: [String], in url: URL?) -> [String] {
        let local = index.apps.first { $0.url == url }?.details.successes ?? [:]
        let global = lock.withLock { votes }
        return Self.rank(titles, local: local, global: global)
    }
    static func rank(_ titles: [String], local: [String:Int], global: [String:Int]) -> [String] {
        let scored = titles.compactMap { raw -> (String,Int)? in
            guard let title = StandardCommand.canonical(raw), let code = StandardCommand.codes[title] else { return nil }
            let count = global[code] ?? 0
            return (raw, min(local[title] ?? 0, 1000) * 1000 + (count >= 5 ? min(count,999) : 0))
        }
        return scored.sorted { $0.1 > $1.1 }.map(\.0)
    }
}
