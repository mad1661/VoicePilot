import Foundation

public struct ScreenDSLRegistry: Sendable {
    public private(set) var elementsByIndex: [Int: ScreenDSLElement]

    public init(snapshot: ScreenDSLSnapshot) {
        elementsByIndex = Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.index, $0) })
    }

    public func logicalPoint(forIndex index: Int) -> LogicalPoint? {
        guard let el = elementsByIndex[index] else { return nil }
        return LogicalPoint(x: Double(el.logicalX), y: Double(el.logicalY))
    }

    public func element(forIndex index: Int) -> ScreenDSLElement? {
        elementsByIndex[index]
    }

    /// Parse `[12] ocr "Submit" @640,420` style lines (for tests and round-trips).
    public static func parseLine(_ line: String) -> ScreenDSLElement? {
        let pattern = #"^\[(\d+)\]\s+(\w+)\s+"((?:\\.|[^"\\])*)"\s+@(-?\d+),(-?\d+)(?:\s+val="((?:\\.|[^"\\])*)")?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = line as NSString
        guard let m = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String {
            ns.substring(with: m.range(at: i))
        }
        let index = Int(group(1)) ?? 0
        let kind = group(2)
        let label = unescape(group(3))
        let x = Int(group(4)) ?? 0
        let y = Int(group(5)) ?? 0
        var value: String?
        if m.range(at: 6).location != NSNotFound {
            value = unescape(group(6))
        }
        let source: ScreenDSLElement.Source = kind == "ocr" ? .ocr : .ax
        let secure = value == "[REDACTED]"
        return ScreenDSLElement(index: index, kind: kind, label: label, logicalX: x, logicalY: y, value: value, isSecure: secure, source: source)
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
    }
}