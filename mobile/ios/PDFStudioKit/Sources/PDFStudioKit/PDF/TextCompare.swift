import Foundation

/// Compares the text of two documents word by word, in reading order. The same steps as the web SDK's `compare.ts`
/// (explained there) and Android's `TextCompare.kt`; `mobile/shared/compare/cases.json` keeps the three in step.
public enum TextCompare {
    /// Something to mark on a page.
    public struct Mark: Equatable, Sendable {
        /// 0-based
        public var page: Int
        public var box: Box
    }
    /// One document's part of a change.
    public struct Side: Equatable, Sendable {
        /// The words, joined; empty when this document has nothing here.
        public var text: String
        public var words: Int
        /// What to mark: one box per line, in page units.
        public var marks: [Mark]
        /// Where to scroll to, also when there is nothing to mark: a page (0-based) and the distance from its top.
        public var page: Int
        public var y: Double
    }
    public struct Change: Equatable, Sendable {
        public enum Kind: String, Sendable { case added, removed, changed }
        public var kind: Kind
        public var before: Side
        public var after: Side
    }
    public struct Result: Equatable, Sendable {
        public var changes: [Change]
        /// Words added and removed.
        public var added: Int
        public var removed: Int
        /// Pages (0-based) with no text at all, for example scans: nothing on them was compared.
        public var noTextBefore: [Int]
        public var noTextAfter: [Int]
    }

    /// Compares pages from `StudioDocument.extractText`. Annotations, form entries and pictures are not compared.
    public static func compare(_ before: [PageTextContent], _ after: [PageTextContent], ignoreCase: Bool = false) -> Result {
        let runBefore = runningLines(before, ignoreCase), runAfter = runningLines(after, ignoreCase)
        func skip(_ own: [String: [LineRef]], _ other: [String: [LineRef]]) -> Set<LineRef> {
            Set(own.filter { other[$0.key] != nil }.flatMap(\.value))
        }
        var a = tokens(before, skip: skip(runBefore, runAfter), ignoreCase), b = tokens(after, skip: skip(runAfter, runBefore), ignoreCase)
        settleHyphens(&a, b)
        settleHyphens(&b, a)
        // whole numbers compare much faster than strings
        var ids: [String: Int] = [:]
        func number(_ t: Token) -> Int {
            if let id = ids[t.key] { return id }
            ids[t.key] = ids.count
            return ids.count - 1
        }
        let changes = join(diff(a.map(number), b.map(number))).map { h in
            Change(kind: h.a0 == h.a1 ? .added : h.b0 == h.b1 ? .removed : .changed, before: side(a, h.a0, h.a1), after: side(b, h.b0, h.b1))
        }
        func empty(_ pages: [PageTextContent]) -> [Int] { pages.indices.filter { i in pages[i].lines.allSatisfy(\.words.isEmpty) } }
        return Result(changes: changes, added: changes.reduce(0) { $0 + $1.after.words }, removed: changes.reduce(0) { $0 + $1.before.words },
                      noTextBefore: empty(before), noTextAfter: empty(after))
    }

    private struct LineRef: Hashable { let page: Int, line: Int }
    private struct Token {
        var key: String
        var text: String
        var boxes: [(at: LineRef, box: Box)]
        /// no space before it: it continues the character before
        let glued: Bool
        /// a word joined over a line end: the key if its hyphen belongs to the word
        var hyphenKey: String?
    }
    /// a[a0..<a1] was replaced by b[b0..<b1]
    private struct Hunk { var a0: Int, a1: Int, b0: Int, b1: Int }

    /// lines in this share of the page at the top and bottom can be headers and footers
    private static let margin = 0.12
    /// biggest table (words × words) worked out in full
    private static let maxTable = 4_000_000
    private static let ligatures = ["ff", "fi", "fl", "ffi", "ffl", "st", "st"] // U+FB00 to U+FB06

    /// What two words are compared by: ligatures, curly quotes and invisible characters make no difference.
    private static func key(_ text: String, _ ignoreCase: Bool) -> String {
        var out = String.UnicodeScalarView()
        for u in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch u.value {
            case 0xFB00...0xFB06: out.append(contentsOf: ligatures[Int(u.value - 0xFB00)].unicodeScalars)
            case 0x2018, 0x2019: out.append("'")
            case 0x201C, 0x201D: out.append("\"")
            case 0x00AD, 0x200B, 0xFEFF: break
            default: out.append(u)
            }
        }
        return ignoreCase ? String(out).lowercased() : String(out)
    }

    private static func isCjk(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x3000...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFF60, 0x20000...0x3FFFF: return true
        default: return false
        }
    }

    /// The word, cut so that every Chinese or Japanese character stands alone; boxes are shared out by character count.
    private static func pieces(_ w: TextWord) -> [TextWord] {
        let chars = Array(w.text.unicodeScalars)
        guard chars.contains(where: isCjk) else { return [w] }
        let n = chars.count, tall = w.box.h > w.box.w && n > 1
        var out: [TextWord] = [], i = 0
        while i < n {
            var j = i + 1
            if !isCjk(chars[i]) { while j < n, !isCjk(chars[j]) { j += 1 } }
            let from = Double(i) / Double(n), size = Double(j - i) / Double(n)
            var text = String.UnicodeScalarView()
            text.append(contentsOf: chars[i..<j])
            out.append(TextWord(text: String(text), box: tall ? Box(x: w.box.x, y: w.box.y + w.box.h * from, w: w.box.w, h: w.box.h * size)
                                    : Box(x: w.box.x + w.box.w * from, y: w.box.y, w: w.box.w * size, h: w.box.h)))
            i = j
        }
        return out
    }

    /// Text and numbers in turn: odd places are numbers.
    private static func parts(_ text: String) -> [String] {
        var out: [String] = [""]
        for u in text.unicodeScalars {
            let digit = (0x30...0x39).contains(u.value)
            if digit != (out.count % 2 == 0) { out.append("") }
            out[out.count - 1].unicodeScalars.append(u)
        }
        if out.count % 2 == 0 { out.append("") }
        return out
    }

    /// The document's repeated header and footer lines, as text and where they are. Numbers that count up with the pages,
    /// and the page count, become "#". A line whose numbers change in any other way is not a header.
    private static func runningLines(_ pages: [PageTextContent], _ ignoreCase: Bool) -> [String: [LineRef]] {
        var groups: [String: [(at: LineRef, parts: [String])]] = [:]
        for (page, p) in pages.enumerated() {
            for (line, l) in p.lines.enumerated() {
                let cy = l.box.y + l.box.h / 2
                if cy > p.height * margin && cy < p.height * (1 - margin) { continue }
                let found = parts(l.words.map { key($0.text, ignoreCase) }.joined(separator: " "))
                let shape = found.enumerated().map { $0.offset % 2 == 1 ? "#" : $0.element }.joined()
                groups[shape, default: []].append((LineRef(page: page, line: line), found))
            }
        }
        var out: [String: [LineRef]] = [:]
        for lines in groups.values where Set(lines.map(\.at.page)).count >= 2 {
            let first = lines[0]
            var steady = true, text = ""
            for (i, s) in first.parts.enumerated() {
                if i % 2 == 0 { text += s; continue }
                if lines.allSatisfy({ $0.parts[i] == s }) {
                    text += s == String(pages.count) ? "#" : s
                } else if lines.allSatisfy({ $0.parts[i].count < 10 && Int($0.parts[i])! - $0.at.page == Int(s)! - first.at.page }) {
                    text += "#"
                } else { steady = false }
            }
            if steady { out[text] = lines.map(\.at) }
        }
        return out
    }

    private static func tokens(_ pages: [PageTextContent], skip: Set<LineRef>, _ ignoreCase: Bool) -> [Token] {
        var out: [Token] = []
        for (page, p) in pages.enumerated() {
            for (line, l) in p.lines.enumerated() {
                let at = LineRef(page: page, line: line)
                if skip.contains(at) { continue }
                for (wi, w) in l.words.enumerated() {
                    for (pi, piece) in pieces(w).enumerated() {
                        let k = key(piece.text, ignoreCase)
                        if k.isEmpty { continue }
                        // "agree-" at a line end and "ment" at the start of the next
                        if wi == 0, pi == 0, let last = out.last, endsWithHyphen(last.text),
                           piece.text.unicodeScalars.first?.properties.generalCategory == .lowercaseLetter {
                            let i = out.count - 1
                            let stem = withoutLast(last.key)
                            out[i].hyphenKey = "\(stem)-\(k)"
                            out[i].key = stem + k
                            out[i].text = withoutLast(last.text) + piece.text
                            out[i].boxes.append((at, piece.box))
                            continue
                        }
                        out.append(Token(key: k, text: piece.text, boxes: [(at, piece.box)], glued: pi > 0))
                    }
                }
            }
        }
        return out
    }

    private static func endsWithHyphen(_ s: String) -> Bool {
        let tail = Array(s.unicodeScalars.suffix(2))
        guard tail.count == 2, tail[1].value == 0x2D || tail[1].value == 0x2010 else { return false }
        switch tail[0].properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }
    private static func withoutLast(_ s: String) -> String { String(String.UnicodeScalarView(s.unicodeScalars.dropLast())) }

    /// Gives joined words their hyphen back when the other document has the word with it ("well-known").
    private static func settleHyphens(_ list: inout [Token], _ other: [Token]) {
        let known = Set(other.filter { $0.hyphenKey == nil }.map(\.key))
        for i in list.indices {
            if let h = list[i].hyphenKey, !known.contains(list[i].key), known.contains(h) { list[i].key = h }
        }
    }

    /// Positions of words that occur once in both ranges, in the longest order-keeping run.
    private static func anchors(_ a: [Int], _ b: [Int], _ h: Hunk) -> [(a: Int, b: Int)] {
        var inA: [Int: Int] = [:], inB: [Int: Int] = [:] // position, or -1 when repeated
        for i in h.a0..<h.a1 { inA[a[i]] = inA[a[i]] == nil ? i : -1 }
        for j in h.b0..<h.b1 { inB[b[j]] = inB[b[j]] == nil ? j : -1 }
        var pairs: [(a: Int, b: Int)] = []
        for i in h.a0..<h.a1 where inA[a[i]] == i {
            if let j = inB[a[i]], j >= 0 { pairs.append((i, j)) }
        }
        var tails: [Int] = [], back = [Int](repeating: -1, count: pairs.count)
        for k in pairs.indices {
            var lo = 0, hi = tails.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if pairs[tails[mid]].b < pairs[k].b { lo = mid + 1 } else { hi = mid }
            }
            if lo > 0 { back[k] = tails[lo - 1] }
            if lo == tails.count { tails.append(k) } else { tails[lo] = k }
        }
        var run: [(a: Int, b: Int)] = [], k = tails.last ?? -1
        while k >= 0 { run.append(pairs[k]); k = back[k] }
        return run.reversed()
    }

    private static func diff(_ a: [Int], _ b: [Int]) -> [Hunk] {
        var out: [Hunk] = [], todo = [Hunk(a0: 0, a1: a.count, b0: 0, b1: b.count)]
        while var h = todo.popLast() {
            while h.a0 < h.a1, h.b0 < h.b1, a[h.a0] == b[h.b0] { h.a0 += 1; h.b0 += 1 }
            while h.a0 < h.a1, h.b0 < h.b1, a[h.a1 - 1] == b[h.b1 - 1] { h.a1 -= 1; h.b1 -= 1 }
            let n = h.a1 - h.a0, m = h.b1 - h.b0
            if n == 0 && m == 0 { continue }
            if n == 0 || m == 0 { out.append(h); continue }
            let run = anchors(a, b, h)
            if !run.isEmpty {
                // added last to first, so changes come out in order
                var ea = h.a1, eb = h.b1
                for r in run.reversed() {
                    todo.append(Hunk(a0: r.a + 1, a1: ea, b0: r.b + 1, b1: eb))
                    (ea, eb) = r
                }
                todo.append(Hunk(a0: h.a0, a1: ea, b0: h.b0, b1: eb))
                continue
            }
            if n * m > maxTable { out.append(h); continue }
            let w = m + 1
            var lcs = [Int32](repeating: 0, count: (n + 1) * w)
            lcs.withUnsafeMutableBufferPointer { t in
                for i in stride(from: n - 1, through: 0, by: -1) {
                    for j in stride(from: m - 1, through: 0, by: -1) {
                        t[i * w + j] = a[h.a0 + i] == b[h.b0 + j] ? t[(i + 1) * w + j + 1] + 1 : max(t[(i + 1) * w + j], t[i * w + j + 1])
                    }
                }
            }
            var i = 0, j = 0
            func same() -> Bool { i < n && j < m && a[h.a0 + i] == b[h.b0 + j] }
            while i < n || j < m {
                if same() { i += 1; j += 1; continue }
                let si = i, sj = j
                while (i < n || j < m) && !same() {
                    if j == m || (i < n && lcs[(i + 1) * w + j] >= lcs[i * w + j + 1]) { i += 1 } else { j += 1 }
                }
                out.append(Hunk(a0: h.a0 + si, a1: h.a0 + i, b0: h.b0 + sj, b1: h.b0 + j))
            }
        }
        return out
    }

    /// Joins changes that touch, and larger ones with only a word or two between them.
    private static func join(_ hunks: [Hunk]) -> [Hunk] {
        func size(_ h: Hunk) -> Int { max(h.a1 - h.a0, h.b1 - h.b0) }
        var out: [Hunk] = []
        for h in hunks {
            if let last = out.last {
                let gap = h.a0 - last.a1
                if gap == 0 || (gap <= 2 && min(size(last), size(h)) >= 2 && max(size(last), size(h)) >= 3) {
                    out[out.count - 1].a1 = h.a1
                    out[out.count - 1].b1 = h.b1
                    continue
                }
            }
            out.append(h)
        }
        return out
    }

    private static func side(_ list: [Token], _ from: Int, _ to: Int) -> Side {
        var text = "", boxes: [(at: LineRef, box: Box)] = []
        for (i, t) in list[from..<to].enumerated() {
            text += (i > 0 && !t.glued ? " " : "") + t.text
            for b in t.boxes {
                if let last = boxes.last, last.at == b.at {
                    let x = min(last.box.x, b.box.x), y = min(last.box.y, b.box.y)
                    boxes[boxes.count - 1].box = Box(x: x, y: y, w: max(last.box.maxX, b.box.maxX) - x, h: max(last.box.maxY, b.box.maxY) - y)
                } else { boxes.append(b) }
            }
        }
        let near = boxes.first ?? (from > 0 ? list[from - 1].boxes.last : to < list.count ? list[to].boxes.first : nil)
        return Side(text: text, words: to - from, marks: boxes.map { Mark(page: $0.at.page, box: $0.box) }, page: near?.at.page ?? 0, y: near?.box.y ?? 0)
    }
}
