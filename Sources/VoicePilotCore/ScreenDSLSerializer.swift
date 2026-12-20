import Foundation

public struct ScreenDSLSerializer: Sendable {
    public var sparseElementThreshold: Int
    public var maxElements: Int

    public init(sparseElementThreshold: Int = 3, maxElements: Int = 200) {
        self.sparseElementThreshold = sparseElementThreshold
        self.maxElements = maxElements
    }

    public static func escapeQuoted(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    public func build(
        appName: String,
        windowTitle: String?,
        windowSize: (width: Int, height: Int),
        axNodes: [AXCompactNode],
        ocrLines: [ScreenDSLElement] = []
    ) -> ScreenDSLSnapshot {
        let title = windowTitle ?? ""
        let header = "APP \(appName) | WIN \"\(Self.escapeQuoted(title))\" | \(windowSize.width)x\(windowSize.height)"

        var elements: [ScreenDSLElement] = []
        var nextIndex = 1
        for node in axNodes.prefix(maxElements) {
            guard let el = element(fromAX: node, index: nextIndex) else { continue }
            elements.append(el)
            nextIndex += 1
        }

        let axCount = elements.count
        let sparse = axCount < sparseElementThreshold
        if sparse, !ocrLines.isEmpty {
            for ocr in ocrLines {
                guard elements.count < maxElements else { break }
                var item = ocr
                item.index = nextIndex
                elements.append(item)
                nextIndex += 1
            }
        }

        return ScreenDSLSnapshot(header: header, elements: elements)
    }

    public func shouldRunOCRFallback(axElementCount: Int, includeOCRRequested: Bool) -> Bool {
        includeOCRRequested && axElementCount < sparseElementThreshold
    }

    public static func render(snapshot: ScreenDSLSnapshot) -> String {
        var lines = [snapshot.header]
        for el in snapshot.elements {
            lines.append(el.canonicalLine())
        }
        return lines.joined(separator: "\n")
    }

    private func element(fromAX node: AXCompactNode, index: Int) -> ScreenDSLElement? {
        let label = (node.title?.trimmingCharacters(in: .whitespacesAndNewlines))
            ?? (node.value?.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let label, !label.isEmpty else { return nil }

        let (cx, cy) = centerCoordinates(frame: node.frame)
        let kind = roleToken(node.role)
        let value = node.value
        return ScreenDSLElement(
            index: index,
            kind: kind,
            label: label,
            logicalX: cx,
            logicalY: cy,
            value: value,
            isSecure: node.isSecure,
            source: .ax
        )
    }

    public func roleToken(_ role: String) -> String {
        switch role.lowercased() {
        case "button", "close button", "incrementor": return "btn"
        case "text field", "text area", "search field": return "input"
        case "link": return "link"
        case "check box", "checkbox": return "check"
        case "pop up button", "combo box": return "menu"
        case "tab": return "tab"
        case "radio button": return "radio"
        case "switch": return "switch"
        case "static text": return "text"
        default: return "el"
        }
    }

    private func centerCoordinates(frame: AXFrame?) -> (Int, Int) {
        guard let frame else { return (0, 0) }
        let cx = Int((frame.x + frame.width / 2).rounded())
        let cy = Int((frame.y + frame.height / 2).rounded())
        return (cx, cy)
    }
}