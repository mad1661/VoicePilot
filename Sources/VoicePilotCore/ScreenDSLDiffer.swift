import Foundation

/// Line-level DSL diff: `+` added, `-` removed, `~` changed (same index, different body).
public struct ScreenDSLDiffer: Sendable {
    public init() {}

    public func diff(previous: ScreenDSLSnapshot?, current: ScreenDSLSnapshot) -> String {
        guard let previous, previous != current else {
            return current.dslText
        }

        let oldMap = Dictionary(uniqueKeysWithValues: previous.elements.map { ($0.index, $0.canonicalLine()) })
        let newMap = Dictionary(uniqueKeysWithValues: current.elements.map { ($0.index, $0.canonicalLine()) })
        var out: [String] = ["--- DSL", "+++ DSL"]

        if previous.header != current.header {
            out.append("~ \(current.header)")
        }

        let allIDs = Set(oldMap.keys).union(newMap.keys).sorted()
        for id in allIDs {
            switch (oldMap[id], newMap[id]) {
            case (nil, let new?):
                out.append("+ \(new)")
            case (let old?, nil):
                out.append("- \(old)")
            case (let old?, let new?) where old != new:
                out.append("- \(old)")
                out.append("+ \(new)")
            default:
                continue
            }
        }
        if out.count == 2 {
            return ""
        }
        return out.joined(separator: "\n")
    }

    public func materialize(mode: ScreenDSLQueryParams.Mode, previous: ScreenDSLSnapshot?, current: ScreenDSLSnapshot) -> (dsl: String, isDiff: Bool) {
        switch mode {
        case .full:
            return (current.dslText, false)
        case .diff:
            guard previous != nil else {
                return (current.dslText, false)
            }
            let delta = diff(previous: previous, current: current)
            return (delta, true)
        }
    }
}