import Foundation

/// How the lines of a page make paragraphs, and how the words of a paragraph go into lines. Geometry only: nothing here
/// knows about PDF. Same rules as the web's textFlow.ts.
enum TextFlow {
    enum Align { case left, right, center, justify }

    struct Line {
        /// along the text direction
        let start: Double, end: Double
        /// height on the page, growing upwards
        let y: Double
        let height: Double
        let text: String
        /// width of the first word
        let first: Double
        /// lines that differ in one of these (direction; stream and weight) never belong together
        let direction: [Int], kind: String
        var middle: Double { (start + end) / 2 }
    }

    struct Shape {
        var align: Align
        /// where the first line starts, and the others
        var first: Double, left: Double, right: Double
        /// distance between lines
        var spacing: Double
    }

    // MARK: Characters

    /// JavaScript's \s
    static func isWhite(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 9...13, 32, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }
    static func isLetter(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
    static func isMark(_ c: Unicode.Scalar) -> Bool {
        switch c.properties.generalCategory { case .nonspacingMark, .spacingMark, .enclosingMark: true; default: false }
    }

    /// Chinese characters, kana and the punctuation set with them: a line may end after each.
    private static let cjk: [ClosedRange<UInt32>] = [
        0x2E80...0x2E99, 0x2E9B...0x2EF3, 0x2F00...0x2FD5, 0x3000...0x303F, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA,
        0x30FD...0x30FF, 0x31F0...0x31FF, 0x32D0...0x32FE, 0x3300...0x3357, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFA6D,
        0xFA70...0xFAD9, 0xFF00...0xFFEF, 0x16FE2...0x16FE3, 0x16FF0...0x16FF6, 0x1AFF0...0x1AFF3, 0x1AFF5...0x1AFFB,
        0x1AFFD...0x1AFFE, 0x1B000...0x1B128, 0x1B132...0x1B132, 0x1B150...0x1B152, 0x1B155...0x1B155, 0x1B164...0x1B168,
        0x1F200...0x1F200, 0x20000...0x2A6DF, 0x2A700...0x2B81E, 0x2B820...0x2CEAD, 0x2CEB0...0x2EBE0, 0x2EBF0...0x2EE5D,
        0x2F800...0x2FA1D, 0x30000...0x3134A, 0x31350...0x33479,
    ]
    static func isCJK(_ c: Unicode.Scalar) -> Bool { c.value >= 0x2E80 && cjk.contains { $0.contains(c.value) } }

    private static let closers = Set("、。，．・：；？！」』）】〕〉》ー".unicodeScalars), openers = Set("「『（【〔〈《".unicodeScalars)
    private static let bullets = Set("•‣◦▪●○■□◆➢✓*–—-".unicodeScalars)

    /// "• ", "12. ", "a) ", "(iv) "
    static func startsAsListItem(_ s: String) -> Bool {
        let c = Array(s.unicodeScalars.prefix(9))
        func white(_ i: Int) -> Bool { i < c.count && isWhite(c[i]) }
        if let f = c.first, bullets.contains(f), white(1) { return true }
        let from = c.first == "(" ? 1 : 0
        func item(_ longest: Int, _ of: (Unicode.Scalar) -> Bool) -> Bool {
            var i = from
            while i < c.count, i - from < longest, of(c[i]) { i += 1 }
            return i > from && i < c.count && (c[i] == "." || c[i] == ")") && white(i + 1)
        }
        return item(3) { ("0"..."9").contains($0) } || item(1) { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
            || item(5) { ["i", "v", "x", "I", "V", "X"].contains($0) }
    }

    /// Dots that lead the eye to a page number.
    static func hasLeader(_ s: String) -> Bool {
        let u = Array(s.utf16)
        func has(_ p: [UInt16]) -> Bool { u.count >= p.count && (0...u.count - p.count).contains { u[$0..<$0 + p.count].elementsEqual(p) } }
        return has(Array("....".utf16)) || has(Array("……".utf16)) || has(Array(". . . . ".utf16))
    }

    // MARK: Paragraphs

    /// Lines that follow each other as one paragraph, as indexes, and how far their column reaches. Every line is in exactly one.
    static func group(_ lines: [Line]) -> [(ids: [Int], right: Double)] {
        var next = Array(repeating: -1, count: lines.count), prev = next
        for (i, p) in lines.enumerated() {
            var best = -1
            for (j, q) in lines.enumerated() {
                let d = p.y - q.y
                if i == j || d < p.height * 0.5 || d > p.height * 3 || q.direction != p.direction { continue }
                if min(p.end, q.end) - max(p.start, q.start) <= 0 { continue }
                if best < 0 || lines[best].y < q.y { best = j }
            }
            if best >= 0, prev[best] < 0 || lines[prev[best]].y > p.y {
                if prev[best] >= 0 { next[prev[best]] = -1 }
                next[i] = best
                prev[best] = i
            }
        }
        var out: [(ids: [Int], right: Double)] = []
        for i in lines.indices where prev[i] < 0 {
            var run: [Int] = [], j = i
            while j >= 0 { run.append(j); j = next[j] }
            let reach = { (k: Int) in run.filter { abs(lines[$0].height - lines[k].height) < lines[k].height * 0.15 }.map { lines[$0].end }.max() ?? lines[k].end }
            var current = [run[0]]
            for k in run.dropFirst() {
                if follows(current.map { lines[$0] }, lines[k], reach(k)) { current.append(k) } else {
                    out.append((current, reach(current[0])))
                    current = [k]
                }
            }
            out.append((current, reach(current[0])))
        }
        return out.sorted { $0.ids[0] < $1.ids[0] }
    }

    /// Does `q` go on with the paragraph `block`, in a column that reaches to `right`?
    private static func follows(_ block: [Line], _ q: Line, _ right: Double) -> Bool {
        let p = block[block.count - 1], h = q.height, d = p.y - q.y
        let near = { (a: Double, b: Double) in abs(a - b) < h * 0.2 }
        if p.kind != q.kind || p.direction != q.direction || abs(p.height - h) > h * 0.08 || d > h * 2 { return false }
        if block.count > 1, abs(block[block.count - 2].y - p.y - d) > h * 0.12 { return false }
        if startsAsListItem(q.text) || hasLeader(p.text) || hasLeader(q.text) { return false }
        // a column of numbers or names is not a paragraph
        if wordCount(p.text) < 3 || p.end - p.start < h * 6 { return false }
        let flush = block.count > 1 ? near(p.start, q.start) : abs(p.start - q.start) < h * 4
        let centered = block.allSatisfy { near($0.middle, q.middle) }, ragged = block.allSatisfy { near($0.end, q.end) }
        if !flush, !centered, !ragged { return false }
        // the first word of the next line would have fitted here: the line was ended on purpose
        let left = min(block.map(\.start).min()!, q.start)
        let free = near(p.start, q.start) || !(centered || ragged) ? right - p.end : right - left - (p.end - p.start)
        return free < q.first + (needsSpace(p.text, q.text) ? h * 0.22 : 0) + h * 0.05
    }

    private static func wordCount(_ s: String) -> Double {
        if s.unicodeScalars.contains(where: isCJK) { return Double(s.utf16.count) / 2 }
        var n = 1.0, white = false
        for c in s.unicodeScalars { let w = isWhite(c); if w, !white { n += 1 }; white = w }
        return n
    }

    static func shape(_ lines: [Line], right: Double) -> Shape {
        let h = lines[0].height, rest = Array(lines.dropFirst())
        let near = { (a: Double, b: Double) in abs(a - b) < h * 0.2 }
        func all(_ of: [Line], _ v: (Line) -> Double) -> Bool { of.allSatisfy { near(v($0), v(of[0])) } }
        let ends = lines.map(\.end).max()!, edge = max(right, ends)
        var align = Align.left
        if lines.count > 1, !(all(lines, \.start) || (rest.count > 1 && all(rest, \.start))) {
            if all(lines, \.middle) { align = .center } else if all(lines, \.end) { align = .right }
        } else if lines.count > 2, all(lines.dropLast(), \.end), near(lines[0].end, edge) { align = .justify }
        let aligned = align == .center || align == .right
        let left = (!rest.isEmpty && !aligned ? rest : lines).map(\.start).min()!
        return Shape(align: align, first: aligned ? left : lines[0].start, left: left, right: aligned ? ends : edge,
                     spacing: lines.count > 1 ? (lines[0].y - lines[lines.count - 1].y) / Double(lines.count - 1) : h * 1.2)
    }

    /// Is there a space between two lines that are read as one?
    static func needsSpace(_ a: String, _ b: String) -> Bool {
        let u = a.unicodeScalars
        if let p = u.last, let q = b.unicodeScalars.first, isCJK(p), isCJK(q) { return false }
        guard let last = u.last, last == "-" || last == "\u{AD}", let before = u.dropLast().last else { return true }
        return !isLetter(before)
    }

    // MARK: Words

    /// May a line end between these two characters, although there is no space?
    static func breaks(_ before: String, _ ch: Unicode.Scalar) -> Bool {
        let u = before.unicodeScalars
        guard let p = u.last else { return isCJK(ch) && !closers.contains(ch) && !isMark(ch) }
        if closers.contains(ch) || isMark(ch) || openers.contains(p) { return false }
        return isCJK(p) || isCJK(ch) || (p == "-" && isLetter(ch) && (u.dropLast().last.map(isLetter) ?? false))
    }

    struct Token {
        var text: String
        /// follows the one before without a space
        let glue: Bool
        /// starts a new line because the text has a line break here
        let brk: Bool
        /// part of the same word as the one before: no line ends between them
        var tied = false
        /// direction of the space before it (UAX #9), in lines with right-to-left text
        var space: Int?
    }

    static func tokens(_ text: String) -> [Token] {
        var out: [Token] = [], open = false, brk = false
        for ch in text.unicodeScalars {
            if isWhite(ch) { if ch == "\n", !out.isEmpty { brk = true }; open = false; continue }
            if !open || breaks(out[out.count - 1].text, ch) { out.append(Token(text: String(ch), glue: open, brk: brk)); open = true } else {
                out[out.count - 1].text.unicodeScalars.append(ch)
            }
            brk = false
        }
        return out
    }

    /// For each new word the old word it is, or -1: the longest common sequence, so that several small edits stay small.
    static func match(_ old: [String], _ now: [String]) -> [Int] {
        // by code units: Swift takes differently composed letters for equal
        var numbers: [[UInt16]: Int32] = [:]
        func number(_ s: String) -> Int32 {
            let key = Array(s.utf16)
            if let n = numbers[key] { return n }
            numbers[key] = Int32(numbers.count)
            return numbers[key]!
        }
        let old = old.map(number), now = now.map(number)
        var out = Array(repeating: -1, count: now.count)
        var a = 0, b = old.count, c = now.count
        while a < b, a < c, old[a] == now[a] { out[a] = a; a += 1 }
        while b > a, c > a, old[b - 1] == now[c - 1] { b -= 1; c -= 1; out[c] = b }
        let n = b - a, m = c - a, w = m + 1
        if n == 0 || m == 0 || n * m > 4_000_000 { return out }
        var t = [UInt16](repeating: 0, count: (n + 1) * w)
        for i in (0..<n).reversed() {
            for j in (0..<m).reversed() {
                t[i * w + j] = old[a + i] == now[a + j] ? t[(i + 1) * w + j + 1] + 1 : max(t[(i + 1) * w + j], t[i * w + j + 1])
            }
        }
        var i = 0, j = 0
        while i < n, j < m {
            if old[a + i] == now[a + j] { out[a + j] = a + i; i += 1; j += 1 } else if t[(i + 1) * w + j] >= t[i * w + j + 1] { i += 1 } else { j += 1 }
        }
        return out
    }

    struct Word {
        var width: Double
        /// space before it when it isn't the first of its line
        var gap: Double
        let glue: Bool, brk: Bool
        var tied = false
    }

    /// Words `from..<to`, and where each starts. `was`: the old line it still is.
    struct Placed { let from: Int, to: Int; var x: [Double]; var was: Int? }

    /// Puts words into lines. `keep(i)` gives the line that starts at word `i` and stays as it was, if there is one.
    static func wrap(_ words: [Word], _ shape: Shape, keep: (Int) -> Placed?) -> [Placed] {
        var out: [Placed] = [], i = 0
        let aligned = shape.align == .center || shape.align == .right
        while i < words.count {
            if let same = keep(i) { out.append(same); i = same.to; continue }
            let start = aligned || !out.isEmpty ? shape.left : shape.first, room = shape.right - start
            var to = i + 1, width = words[i].width
            while to < words.count, !words[to].brk, width + words[to].gap + words[to].width <= room + 0.01 { width += words[to].gap + words[to].width; to += 1 }
            // a word in several pieces goes to the next line as a whole, unless it is alone on this one
            var whole = to
            while whole > i, whole < words.count, words[whole].tied { whole -= 1 }
            if whole > i { while to > whole { to -= 1; width -= words[to].gap + words[to].width } }
            var x = shape.align == .center ? (shape.left + shape.right - width) / 2 : shape.align == .right ? shape.right - width : start
            let spaces = words[(i + 1)..<to].filter { !$0.glue }.count
            let extra = shape.align == .justify && to < words.count && !words[to].brk && spaces > 0 ? (room - width) / Double(spaces) : 0
            var at: [Double] = []
            for k in i..<to {
                if k > i { x += words[k].gap + (words[k].glue ? 0 : extra) }
                at.append(x)
                x += words[k].width
            }
            out.append(Placed(from: i, to: to, x: at))
            i = to
        }
        return out
    }
}
