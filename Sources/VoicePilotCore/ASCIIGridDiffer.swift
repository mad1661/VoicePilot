import Foundation

public struct ASCIIGridDiffer: Sendable {
    public init() {}

    public func fullFrame(snapshot: ASCIIGridSnapshot, header: String) -> String {
        var lines = [header, "GRID \(snapshot.columns)x\(snapshot.rows)"]
        if !snapshot.regionTags.isEmpty {
            lines.append("REGIONS " + snapshot.regionTags.joined(separator: " "))
        }
        for (idx, row) in snapshot.lines.enumerated() {
            lines.append(String(format: "r%02d: %@", idx, row))
        }
        return lines.joined(separator: "\n")
    }

    /// Row-level diffs: only changed rows as `~r12: ...`.
    public func diff(previous: ASCIIGridSnapshot?, current: ASCIIGridSnapshot, header: String) -> (text: String, isDiff: Bool) {
        guard let previous, previous.columns == current.columns, previous.rows == current.rows else {
            return (fullFrame(snapshot: current, header: header), false)
        }
        var changes: [String] = []
        let maxRows = max(previous.lines.count, current.lines.count)
        for row in 0..<maxRows {
            let oldLine = row < previous.lines.count ? previous.lines[row] : ""
            let newLine = row < current.lines.count ? current.lines[row] : ""
            if oldLine != newLine {
                changes.append(String(format: "~r%02d: %@", row, newLine))
            }
        }
        if changes.isEmpty {
            return ("\(header)\nGRID_DIFF (unchanged)", true)
        }
        return ("\(header)\nGRID_DIFF\n" + changes.joined(separator: "\n"), true)
    }
}