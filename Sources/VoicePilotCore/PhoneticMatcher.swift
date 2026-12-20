import Foundation

/// Fast phonetic / fuzzy matching of spoken targets against on-screen labels (AX + OCR + thumbnail clusters).
public enum PhoneticMatcher {
    static let stop: Set<String> = ["a","an","the","on","in","of","to","and","or","is","it","at","by","for","my","me","this","that","with","please"]

    public static func words(_ s: String) -> [String] {
        let w = s.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'", with: "")
            .map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
            .split(separator: " ").map(String.init)
        // Join runs of spelled-out single letters: "n h r a" -> "nhra".
        var out: [String] = []
        var run: [String] = []
        for t in w {
            if t.count == 1 && t.first!.isLetter { run.append(t); continue }
            if run.count >= 2 { out.append(run.joined()) } else { out += run }
            run = []
            out.append(t)
        }
        if run.count >= 2 { out.append(run.joined()) } else { out += run }
        return out
    }

    /// Canonical sound spelling.
    public static func phonetic(_ word: String) -> String {
        var s = String(word.lowercased().filter { $0.isLetter || $0.isNumber })
        guard !s.isEmpty else { return "" }
        let rules: [(String, String)] = [
            ("^kn", "n"), ("^wr", "r"), ("^gn", "n"), ("^ps", "s"), ("^x", "z"),
            ("ph", "f"), ("gh", ""), ("ck", "k"), ("qu", "kw"), ("tch", "ch"),
            ("tion", "shn"), ("sion", "shn"), ("sch", "sk"),
            ("ee", "i"), ("ea", "i"), ("ie", "i"), ("ey", "i"),
            ("oo", "u"), ("ou", "u"), ("ai", "a"), ("ay", "a"), ("oa", "o"), ("ow", "o"),
        ]
        for (p, r) in rules { s = s.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        let chars = Array(s)
        var out: [Character] = []
        for (i, c0) in chars.enumerated() {
            var c = c0
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            if c == "c" { c = (next == "e" || next == "i" || next == "y") ? "s" : "k" }
            if c == "q" { c = "k" }
            if c == "x" { out.append("k"); c = "s" }
            if c == "z" { c = "s" }
            if c == "y" && i > 0 { c = "i" }
            out.append(c)
        }
        var cs = out
        if cs.count > 2, cs.last == "e" { cs.removeLast() }
        var collapsed: [Character] = []
        for c in cs where collapsed.last != c { collapsed.append(c) }
        var res = ""
        for (i, c) in collapsed.enumerated() {
            if i > 0 && "aeiou".contains(c) { continue }
            res.append(c)
        }
        return res.isEmpty ? String(collapsed) : res
    }

    public static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j-1] + 1, prev[j-1] + (a[i-1] == b[j-1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }

    /// Similarity of two single words, 0...1.
    public static func wordScore(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        let short = min(a.count, b.count)
        if short <= 2 { return 0 }
        let pa = phonetic(a), pb = phonetic(b)
        if pa == pb && pa.count >= 2 { return 0.93 }
        let lev = 1 - Double(levenshtein(a, b)) / Double(max(a.count, b.count))
        let plev = pa.isEmpty || pb.isEmpty ? 0 : 1 - Double(levenshtein(pa, pb)) / Double(max(pa.count, pb.count))
        var s = max(lev, plev * 0.92)
        if short == 3 && lev < 0.66 { s = 0 }
        return s
    }

    /// How well the spoken target matches a candidate label, 0...1.
    public static func score(target: String, candidate: String) -> Double {
        let tAll = words(target), cAll = words(candidate)
        guard !tAll.isEmpty, !cAll.isEmpty else { return 0 }
        var t = tAll.filter { !stop.contains($0) }
        if t.isEmpty { t = tAll }
        let c = cAll
        let tj = t.joined(), cj = c.filter { !stop.contains($0) }.joined()
        if tj == cj { return 1 }
        if tj.count >= 4, cj.count >= 4, phonetic(tj) == phonetic(cj) { return 0.95 }
        if tj.count >= 4, cj.contains(tj) { return 0.97 }
        var total = 0.0
        for tw in t {
            var best = 0.0
            for cw in c { best = max(best, wordScore(tw, cw)) }
            if c.count >= 2 {
                for i in 0..<(c.count - 1) { best = max(best, wordScore(tw, c[i] + c[i+1])) }
            }
            if tw.count >= 4, cj.contains(tw) { best = max(best, 0.95) }
            total += best
        }
        var s = total / Double(t.count)
        if tj.count >= 5, cj.count <= tj.count * 2 {
            let whole = 1 - Double(levenshtein(tj, cj)) / Double(max(tj.count, cj.count))
            let ptj = phonetic(tj), pcj = phonetic(cj)
            let pwhole = 1 - Double(levenshtein(ptj, pcj)) / Double(max(1, max(ptj.count, pcj.count)))
            s = max(s, max(whole, pwhole * 0.9))
        }
        // Mis-heard phrases ("trail illusion", "are you illusion" for "Tru Illusion"): compare the
        // sound of the whole phrase, spacing-insensitive, against the start of the candidate.
        let pt = phonetic(tj)
        if pt.count >= 5 {
            let cw = c.filter { !stop.contains($0) }
            for n in 1...max(1, cw.count) {
                let pc = phonetic(cw.prefix(n).joined())
                guard pc.count >= 4 else { continue }
                let d = levenshtein(pt, pc)
                if d <= 1 { s = max(s, d == 0 ? 0.9 : 0.82) }
            }
        }
        return s
    }

    public struct Hit: Equatable, Sendable {
        public let index: Int
        public let score: Double
    }

    public static func bestMatch(target: String, candidates: [String], minimum: Double = 0.78) -> Hit? {
        var scored: [(Int, Double)] = []
        for (i, c) in candidates.enumerated() {
            let s = score(target: target, candidate: c)
            if s >= minimum { scored.append((i, s)) }
        }
        guard let best = scored.max(by: { $0.1 < $1.1 }) else { return nil }
        return Hit(index: best.0, score: best.1)
    }

    /// Extracts the spoken target from a click/open/play style command. nil if not such a command.
    public static func spokenTarget(_ command: String) -> String? {
        let s = command.lowercased().trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let verbs = ["click on the", "click on", "click", "play the", "play", "open the", "open", "tap on", "tap",
                     "press", "select the", "select", "watch the", "watch", "go to the", "go to", "choose"]
        for v in verbs.sorted(by: { $0.count > $1.count }) where s.hasPrefix(v + " ") {
            var rest = String(s.dropFirst(v.count + 1))
            for lead in ["the ", "that ", "video ", "picture ", "thumbnail ", "image "] where rest.hasPrefix(lead) {
                rest = String(rest.dropFirst(lead.count))
            }
            for tail in [" video", " thumbnail", " picture", " for me", " please"] where rest.hasSuffix(tail) {
                rest = String(rest.dropLast(tail.count))
            }
            rest = rest.trimmingCharacters(in: .whitespaces)
            return rest.isEmpty ? nil : rest
        }
        return nil
    }
}

/// Multi-line OCR clustering: stacked lines inside one thumbnail/card become one combined target.
public enum OCRThumbnailCluster {
    public struct Box: Equatable, Sendable {
        public var text: String
        public var x: Double, y: Double, w: Double, h: Double
        public init(text: String, x: Double, y: Double, w: Double, h: Double) {
            self.text = text; self.x = x; self.y = y; self.w = w; self.h = h
        }
        public var midX: Double { x + w / 2 }
        public var midY: Double { y + h / 2 }
    }

    static func adjacent(_ a: Box, _ b: Box) -> Bool {
        let overlap = min(a.x + a.w, b.x + b.w) - max(a.x, b.x)
        let minW = max(1e-6, min(a.w, b.w))
        let xClose = overlap / minW >= 0.3 || abs(a.x - b.x) <= 0.02
        let gap = max(a.y, b.y) - min(a.y + a.h, b.y + b.h)
        let lineH = max(a.h, b.h)
        return xClose && gap <= lineH * 1.1 && gap >= -lineH
    }

    public static func clusters(_ boxes: [Box]) -> [[Int]] {
        var parent = Array(boxes.indices)
        func find(_ i: Int) -> Int { var i = i; while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }; return i }
        for i in boxes.indices {
            for j in boxes.indices where j > i && adjacent(boxes[i], boxes[j]) {
                parent[find(i)] = find(j)
            }
        }
        var groups: [Int: [Int]] = [:]
        for i in boxes.indices { groups[find(i), default: []].append(i) }
        return groups.values.filter { $0.count >= 2 && $0.count <= 6 }
            .map { $0.sorted { boxes[$0].y < boxes[$1].y } }
            .sorted { boxes[$0[0]].y < boxes[$1[0]].y }
    }

    public static func union(_ boxes: [Box], _ idx: [Int]) -> Box {
        let sel = idx.map { boxes[$0] }
        let x0 = sel.map(\.x).min()!, y0 = sel.map(\.y).min()!
        let x1 = sel.map { $0.x + $0.w }.max()!, y1 = sel.map { $0.y + $0.h }.max()!
        return Box(text: sel.map(\.text).joined(separator: " "), x: x0, y: y0, w: x1 - x0, h: y1 - y0)
    }
}
