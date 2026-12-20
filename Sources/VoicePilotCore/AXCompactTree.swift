import Foundation

/// Platform-independent representation of a compact, indexed accessibility tree.
public struct AXCompactNode: Codable, Equatable, Sendable {
    public var index: Int
    public var role: String
    public var title: String?
    public var value: String?
    public var frame: AXFrame?
    public var isSecure: Bool
    public var isEnabled: Bool
    public var children: [AXCompactNode]

    public init(
        index: Int,
        role: String,
        title: String? = nil,
        value: String? = nil,
        frame: AXFrame? = nil,
        isSecure: Bool = false,
        isEnabled: Bool = true,
        children: [AXCompactNode] = []
    ) {
        self.index = index
        self.role = role
        self.title = title
        self.value = value
        self.frame = frame
        self.isSecure = isSecure
        self.isEnabled = isEnabled
        self.children = children
    }
}

public struct AXFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public struct AXCompactTree: Codable, Equatable, Sendable {
    public var appName: String
    public var bundleID: String?
    public var windowTitle: String?
    public var roots: [AXCompactNode]

    public init(appName: String, bundleID: String? = nil, windowTitle: String? = nil, roots: [AXCompactNode]) {
        self.appName = appName
        self.bundleID = bundleID
        self.windowTitle = windowTitle
        self.roots = roots
    }
}

/// Flattens interactive nodes and reindexes for planner / fast-path element lookup.
public struct AXTreeCompactor: Sendable {
    public let interactiveRoles: Set<String>

    public init(interactiveRoles: Set<String> = AXTreeCompactor.defaultInteractiveRoles) {
        self.interactiveRoles = interactiveRoles
    }

    public func compact(tree: AXCompactTree, maxNodes: Int = 120) -> AXCompactTree {
        var flat: [AXCompactNode] = []
        let canonicalRoles = Set(interactiveRoles.map { $0.replacingOccurrences(of: " ", with: "") })
        var counter = 0
        func walk(_ nodes: [AXCompactNode]) {
            for var n in nodes {
                let role = n.role.lowercased()
                let children = n.children
                // AXRole returns AXTextArea, AXStaticText, etc. without spaces.
                let interactive = interactiveRoles.contains(role) || canonicalRoles.contains(role)
                let isContainer = role == "group" || role == "window"
                if interactive, !isContainer, counter < maxNodes, n.isEnabled {
                    n.children = []
                    n.index = counter
                    flat.append(n)
                    counter += 1
                }
                if counter < maxNodes {
                    walk(children)
                }
            }
        }
        walk(tree.roots)
        return AXCompactTree(
            appName: tree.appName,
            bundleID: tree.bundleID,
            windowTitle: tree.windowTitle,
            roots: flat
        )
    }

    public func serializeJSON(_ tree: AXCompactTree, pretty: Bool = false) throws -> String {
        let encoder = JSONEncoder()
        if pretty { encoder.outputFormatting = [.prettyPrinted, .sortedKeys] }
        let data = try encoder.encode(tree)
        return String(decoding: data, as: UTF8.self)
    }

    /// A spoken label must identify exactly one actionable target.
    public func findBestIndex(forLabel label: String, in tree: AXCompactTree) -> Int? {
        let needle = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return nil }
        let matches = tree.roots.filter { node in
            node.isEnabled && !node.isSecure &&
                (node.title?.lowercased() == needle || node.value?.lowercased() == needle)
        }
        return matches.count == 1 ? matches[0].index : nil
    }

    public static let defaultInteractiveRoles: Set<String> = [
        "button", "checkbox", "radio button", "text field", "text area", "combo box",
        "pop up button", "menu item", "menu bar", "tab", "link", "scroll bar", "slider",
        "toolbar", "row", "cell", "static text", "group", "window", "close button",
        "incrementor", "disclosure triangle", "switch", "search field",
    ]
}
