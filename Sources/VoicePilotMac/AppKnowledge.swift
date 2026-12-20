import Foundation
import UniformTypeIdentifiers

struct AppKnowledge: Codable, Sendable {
    var build = ""
    var category = ""
    var aliases = [String]()
    var summary = ""
    var extensions = [String]()
    var dictionary = [String: String]()
    var objects = [String]()
    var shortcuts = [String: String]()
    var successes = [String: Int]()

    static func read(bundle: Bundle, build: String) -> Self {
        var info = Self()
        info.build = build
        info.category = (bundle.infoDictionary?["LSApplicationCategoryType"] as? String)?
            .components(separatedBy: ".").last?.replacingOccurrences(of: "-", with: " ").capitalized ?? ""
        let types = bundle.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        var formats = Set<String>()
        for type in types {
            for name in type["CFBundleTypeExtensions"] as? [String] ?? [] { formats.insert(name.lowercased()) }
            for uti in type["LSItemContentTypes"] as? [String] ?? [] {
                if let ext = UTType(uti)?.preferredFilenameExtension { formats.insert(ext.lowercased()) }
            }
        }
        info.extensions = formats.filter { $0.range(of: #"^[a-z0-9]{1,12}$"#, options: .regularExpression) != nil }.sorted()
        let parser = DefinitionReader()
        for url in (bundle.urls(forResourcesWithExtension: "sdef", subdirectory: nil) ?? []).prefix(6) {
            guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 5_000_000,
                  let xml = XMLParser(contentsOf: url) else { continue }
            xml.shouldResolveExternalEntities = false
            xml.externalEntityResolvingPolicy = .never
            xml.delegate = parser
            _ = xml.parse()
        }
        info.dictionary = parser.commands
        info.objects = parser.objects.sorted()
        return info
    }

    private final class DefinitionReader: NSObject, XMLParserDelegate {
        var commands = [String: String]()
        var objects = Set<String>()
        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attrs: [String: String]) {
            guard attrs["hidden"] != "yes", let name = attrs["name"]?.components(separatedBy: "=").last,
                  !name.isEmpty, name.count < 70 else { return }
            if elementName == "command" && commands.count < 600 {
                commands[name] = String((attrs["description"] ?? "").prefix(200))
            } else if elementName == "class" && objects.count < 300 { objects.insert(name) }
        }
    }
}
