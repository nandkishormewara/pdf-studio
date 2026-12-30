import Foundation

/// Lines with right-to-left text (Arabic, Urdu, Hebrew). A PDF has the glyphs from left to right as they are seen; people
/// read and type them in another order. Same rules as the web's textDirection.ts and the bidi part of its unicodeText.ts.
enum TextDirection {
    // MARK: Characters

    /// Unicode bidi classes.
    enum Kind { case l, r, al, en, an, es, et, cs, nsm, ws, on }

    private static func isHebrewBlock(_ v: UInt32) -> Bool { (0x590...0x5FF).contains(v) || (0xFB1D...0xFB4F).contains(v) }

    /// The bidi class of a character, for the ranges that text here is written in (everything else counts as `l`).
    static func kind(_ c: Unicode.Scalar) -> Kind {
        switch c.value {
        case 0x30...0x39, 0x6F0...0x6F9: .en
        case 0x20, 0x09, 0x0C, 0x2000...0x200A, 0x2028, 0x205F, 0x3000: .ws
        case 0x2B, 0x2D, 0x2212: .es
        case 0x23, 0x24, 0x25, 0xA2...0xA5, 0xB0, 0xB1, 0x20A0...0x20CF, 0x66A, 0x2030, 0x609, 0x60A: .et
        case 0x2C, 0x2E, 0x2F, 0x3A, 0xA0, 0x60C, 0x202F: .cs
        case 0x200E: .l
        case 0x200F: .r
        // joiners, variation selectors and combining marks take the class of what they follow
        case 0x200B...0x200D, 0xFEFF, 0xFE00...0xFE0F, 0x300...0x36F: .nsm
        case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xB5, 0xBA, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0xFF: .l
        case ...0xFF: .on
        case 0x591...0x5BD, 0x5BF, 0x5C1, 0x5C2, 0x5C4, 0x5C5, 0x5C7, 0xFB1E: .nsm
        case let v where isHebrewBlock(v): .r
        case 0x600...0x605, 0x660...0x669, 0x66B, 0x66C, 0x6DD, 0x890, 0x891, 0x8E2: .an
        case 0x610...0x61A, 0x64B...0x65F, 0x670, 0x6D6...0x6DC, 0x6DF...0x6E4, 0x6E7, 0x6E8, 0x6EA...0x6ED, 0x898...0x89F, 0x8CA...0x8FF: .nsm
        case 0x606...0x608, 0x60E, 0x60F, 0x6DE, 0x6E9, 0xFD3E, 0xFD3F: .on
        case 0x600...0x6FF, 0x750...0x77F, 0x870...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: .al
        case 0x2010...0x2BFF: .on
        case 0x1F1E6...0x1F1FF: .l
        case 0x1F000...0x1FAFF: .on // emoji
        default: .l
        }
    }

    static func isRightToLeft(_ c: Unicode.Scalar) -> Bool { let k = kind(c); return k == .r || k == .al }
    static func hasRightToLeft(_ s: String) -> Bool { s.unicodeScalars.contains(where: isRightToLeft) }
    /// Letters that join, and change with their neighbours.
    static func isArabic(_ c: Unicode.Scalar) -> Bool { isRightToLeft(c) && !isHebrewBlock(c.value) }

    private static let mirrors: [Unicode.Scalar: Unicode.Scalar] = ["(": ")", ")": "(", "[": "]", "]": "[", "{": "}", "}": "{", "<": ">", ">": "<", "«": "»", "»": "«"]
    /// A bracket as it is drawn in right-to-left text; anything else stays the same.
    static func mirrored(_ c: Unicode.Scalar) -> Unicode.Scalar { mirrors[c] ?? c }

    // MARK: Levels

    /// Brackets that come in pairs, each opening one followed by its closing one.
    private static let brackets = Array("()[]{}\u{2045}\u{2046}\u{207D}\u{207E}\u{208D}\u{208E}\u{3008}\u{3009}\u{300A}\u{300B}\u{300C}\u{300D}\u{300E}\u{300F}\u{3010}\u{3011}\u{3014}\u{3015}\u{FF08}\u{FF09}".unicodeScalars)

    /// Embedding levels of one line (0 = left to right, 1 = right to left, 2 = left to right inside right to left), by the
    /// Unicode bidi algorithm without explicit embeddings or isolates (UAX #9 rules P2-P3, W1-W7, N0-N2, I1-I2, L1).
    /// `afterArabic`: the last letter before this text is Arabic, which makes a difference for numbers (W2).
    static func levels(_ text: [Unicode.Scalar], rtl given: Bool? = nil, afterArabic: Bool = false) -> (levels: [Int], rtl: Bool) {
        var types = text.map(kind)
        let n = types.count, first = types.first { $0 == .l || $0 == .r || $0 == .al }
        let rtl = given ?? (first == .r || first == .al), sor: Kind = rtl ? .r : .l
        // W1: marks take the class of what they follow
        for i in 0..<n where types[i] == .nsm { types[i] = i > 0 ? types[i - 1] : sor }
        // W2: European digits after Arabic letters are Arabic numbers; W3: AL is R
        var strong = afterArabic ? .al : sor
        for i in 0..<n {
            let t = types[i]
            if t == .en, strong == .al { types[i] = .an }
            if t == .l || t == .r || t == .al { strong = t }
        }
        for i in 0..<n where types[i] == .al { types[i] = .r }
        // W4: one separator between two numbers of the same kind joins them (1,000  3.5)
        for i in stride(from: 1, to: n - 1, by: 1) {
            let a = types[i - 1], t = types[i], c = types[i + 1]
            if t == .es, a == .en, c == .en { types[i] = .en } else if t == .cs, a == .en || a == .an, c == a { types[i] = a }
        }
        // W5: terminators next to European numbers (50%  $5) are numbers
        for i in 0..<n where types[i] == .en {
            var j = i - 1
            while j >= 0, types[j] == .et { types[j] = .en; j -= 1 }
            j = i + 1
            while j < n, types[j] == .et { types[j] = .en; j += 1 }
        }
        // W6: remaining separators and terminators are neutral
        for i in 0..<n where types[i] == .es || types[i] == .et || types[i] == .cs { types[i] = .on }
        // W7: European numbers in a left-to-right context are L
        strong = sor
        for i in 0..<n {
            let t = types[i]
            if t == .en, strong == .l { types[i] = .l }
            if t == .l || t == .r { strong = t }
        }
        func way(_ t: Kind) -> Kind? { t == .l ? .l : t == .r || t == .en || t == .an ? .r : nil }
        // N0: a pair of brackets goes the way of the line, unless there are only words of the other way in it and before it
        var pairs: [(Int, Int)] = [], opened: [(close: Unicode.Scalar, at: Int)] = []
        for i in 0..<n where types[i] == .on {
            guard let p = brackets.firstIndex(of: text[i]) else { continue }
            if p % 2 == 0 { opened.append((brackets[p + 1], i)); continue }
            if let k = opened.lastIndex(where: { $0.close == text[i] }) { pairs.append((opened[k].at, i)); opened.removeSubrange(k...) }
        }
        for (a, b) in pairs.sorted(by: { $0.0 < $1.0 }) {
            let within = types[(a + 1)..<b].compactMap(way)
            guard var dir = within.contains(sor) ? sor : within.first else { continue }
            if dir != sor, (types[..<a].lazy.reversed().compactMap(way).first ?? sor) != dir { dir = sor }
            types[a] = dir
            types[b] = dir
        }
        // N1/N2: neutrals between two of the same direction take it (numbers count as R), others the base direction
        var i = 0
        while i < n {
            if way(types[i]) != nil { i += 1; continue }
            var end = i
            while end < n, way(types[end]) == nil { end += 1 }
            let before = i > 0 ? way(types[i - 1])! : sor, after = end < n ? way(types[end])! : sor
            for j in i..<end { types[j] = before == after ? before : sor }
            i = end
        }
        // I1/I2
        var levels = types.map { t in rtl ? (t == .l || t == .en || t == .an ? 2 : 1) : t == .r ? 1 : t == .an || t == .en ? 2 : 0 }
        // L1: trailing whitespace goes back to the base level
        for i in (0..<n).reversed() { if kind(text[i]) == .ws { levels[i] = rtl ? 1 : 0 } else { break } }
        return (levels, rtl)
    }

    /// The level of each piece of a text: the lowest of its characters. `open`: the words at the end, which go the other
    /// way, go on in the next line, so that a comma after them belongs to them.
    static func levels(of pieces: [String], rtl: Bool, open: Bool = false, afterArabic: Bool = false) -> [Int] {
        let all = levels(pieces.flatMap { Array($0.unicodeScalars) } + (open ? [rtl ? "a" : "\u{5D0}"] : []), rtl: rtl, afterArabic: afterArabic).levels
        var i = 0
        return pieces.map { p in
            let n = p.unicodeScalars.count
            defer { i += n }
            return all[i..<i + n].min() ?? (rtl ? 1 : 0)
        }
    }

    /// Puts units (or words) with these levels in the order they are seen, or the other way round: UAX #9, rule L2.
    static func reorder(_ levels: [Int], rtl: Bool) -> [Int] {
        var order = Array(levels.indices), k = levels.max() ?? 0
        while k > (rtl ? 1 : 0) {
            order = turn(order) { levels[$0] >= k }
            k -= 1
        }
        return order
    }

    /// Pieces in the order they are seen from left to right.
    static func visual(_ levels: [Int], rtl: Bool) -> [Int] {
        let order = reorder(levels, rtl: rtl)
        return rtl ? order.reversed() : order
    }

    /// Reverses every run of entries for which `of` holds.
    private static func turn(_ order: [Int], _ of: (Int) -> Bool) -> [Int] {
        var out: [Int] = [], i = 0
        while i < order.count {
            var end = i + 1
            if of(order[i]) {
                while end < order.count, of(order[end]) { end += 1 }
                out += order[i..<end].reversed()
            } else { out.append(order[i]) }
            i = end
        }
        return out
    }

    // MARK: Reading order

    /// Something drawn: its place along the line and what it reads as.
    struct Mark {
        let text: String, pos: Double, end: Double
        func distance(to m: Mark) -> Double { max(pos - m.pos, m.pos - end, 0) }
    }

    /// One letter with its marks, or what stands for several letters: indexes into the marks it was made of.
    struct Unit { var text: String; var of: [Int] }

    /// A line in reading order; `open` and `afterArabic` as in `levels(of:)`.
    struct Reading {
        let units: [Unit]
        let rtl: Bool, open: Bool, afterArabic: Bool
        var text: String { units.map(\.text).joined() }
        var levels: [Int] { TextDirection.levels(of: units.map(\.text), rtl: rtl, open: open, afterArabic: afterArabic) }
    }

    private static func isWhite(_ s: String) -> Bool { !s.isEmpty && s.unicodeScalars.allSatisfy(TextFlow.isWhite) }

    /// Letters as they are typed: joined forms and ligatures are taken apart.
    private static func plain(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for c in text.unicodeScalars {
            guard (0xFB1D...0xFDFF).contains(c.value) || (0xFE70...0xFEFC).contains(c.value) else { out.append(c); continue }
            let apart = Array(String(c).precomposedStringWithCompatibilityMapping.unicodeScalars)
            for (i, a) in apart.enumerated() where !(a == " " && i + 1 < apart.count && TextFlow.isMark(apart[i + 1])) { out.append(a) }
        }
        // the ligature of lam and alef, named in the order it is seen
        let u = Array(out)
        if u.count == 2, u[1] == "\u{644}", ["\u{622}", "\u{623}", "\u{625}", "\u{627}"].contains(u[0]) { return "\(u[1])\(u[0])" }
        return String(out)
    }

    /// The units of a line in reading order. `seen` goes from left to right. Nil when there is no order that, written again,
    /// gives what is seen: then it is better not to touch the line. `given`: the direction of the line, if it is known.
    static func readingOrder(_ seen: [Mark], rtl given: Bool? = nil) -> Reading? {
        // a mark belongs to the letter it stands on; what reads as nothing, to what is drawn next to it
        var units: [Unit] = [], places: [Mark] = [], own = [Int?](repeating: nil, count: seen.count)
        for (i, m) in seen.enumerated() where !m.text.unicodeScalars.allSatisfy(TextFlow.isMark) {
            own[i] = units.count
            units.append(Unit(text: plain(m.text), of: [i]))
            places.append(m)
        }
        if units.isEmpty { return nil }
        for (i, m) in seen.enumerated() where own[i] == nil {
            var best = 0
            if !m.text.isEmpty {
                for k in units.indices where !isWhite(units[k].text) && (isWhite(units[best].text) || places[k].distance(to: m) <= places[best].distance(to: m)) { best = k }
                units[best].text.unicodeScalars.append(contentsOf: m.text.unicodeScalars)
            } else {
                // the dots of a letter may be drawn before it; what has a width goes on with the letter before
                let j = own[..<i].lastIndex { $0 != nil }, k = own[i...].firstIndex { $0 != nil }
                if let k, j.map({ m.end - m.pos < 1e-6 && !isWhite(seen[k].text) && seen[k].distance(to: m) <= seen[$0].distance(to: m) }) ?? true { best = own[k]! } else { best = own[j!]! }
            }
            units[best].of.append(i)
        }
        for k in units.indices { units[k].of.sort(); units[k].text = units[k].text.precomposedStringWithCanonicalMapping }

        let letters = units.flatMap { $0.text.unicodeScalars.filter(TextFlow.isLetter) }, right = letters.filter(isRightToLeft).count
        let line = Seen(units.map(\.text))
        // a sentence ends at the edge it is read towards; without that, most letters decide
        let stops: Set<Unicode.Scalar> = [".", "!", "?", ":", "؟", "،", ",", ";"]
        let a = line.single[0].map(stops.contains) ?? false, b = line.single[units.count - 1].map(stops.contains) ?? false
        let likely = a != b ? a : right * 2 > letters.count
        let arabic = letters.contains { kind($0) == .al }
        var first: Reading?
        for rtl in given.map({ [$0] }) ?? [likely, !likely] {
            let ends = line.endsOpen(rtl)
            // how a sign or a number next to a word was meant depends on what comes before it, so the likely ways are tried
            for way in 0..<(arabic ? 128 : 64) {
                let open = (way & 32 > 0) != ends, after = way & 64 > 0
                let (order, names) = line.guess(rtl, Way(joins: way & 1 == 0, signs: way & 2 == 0, points: way & 4 == 0, arabic: way & 8 == 0, pairs: way & 16 == 0, open: open, afterArabic: after))
                let texts = order.map { names[$0] }
                let again = visual(levels(of: texts, rtl: rtl, open: open, afterArabic: after), rtl: rtl)
                guard again.enumerated().allSatisfy({ names[order[$1]] == names[$0] }) else { continue }
                let found = Reading(units: zip(order, texts).map { Unit(text: $1, of: units[$0].of) }, rtl: rtl, open: open, afterArabic: after)
                // brackets that don't fit together, or a line that starts with "%15": there may be a better way
                let all = texts.flatMap { Array($0.unicodeScalars) }
                if isBalanced(all), !(rtl && arabic && startsWithSign(all)) { return found }
                if first == nil { first = found }
            }
        }
        return first
    }

    private static func isDigit(_ c: Unicode.Scalar) -> Bool { ("0"..."9").contains(c) }
    private static func startsWithSign(_ s: [Unicode.Scalar]) -> Bool {
        guard let i = s.firstIndex(where: { TextFlow.isLetter($0) || isDigit($0) }), i > 0, isDigit(s[i]) else { return false }
        return s[i - 1] == "%" || s[i - 1] == "٪"
    }

    private static let openers: Set<Unicode.Scalar> = ["(", "[", "{", "<", "«"]
    private static func opening(_ c: Unicode.Scalar) -> Unicode.Scalar { openers.contains(c) ? c : mirrored(c) }
    /// Does every bracket have its counterpart? Those inside a word that reads as one count too.
    private static func isBalanced(_ s: [Unicode.Scalar]) -> Bool {
        var open: [Unicode.Scalar] = []
        for c in s where mirrored(c) != c {
            if openers.contains(c) { open.append(c) } else if open.popLast() != mirrored(c) { return false }
        }
        return open.isEmpty
    }

    private struct Way { let joins: Bool, signs: Bool, points: Bool, arabic: Bool, pairs: Bool, open: Bool, afterArabic: Bool }

    /// The units of a line from left to right.
    private struct Seen {
        enum Side { case right, left, number, none }
        let texts: [String]
        /// the character of a unit that has only one
        let single: [Unicode.Scalar?]
        let kinds: [Side]
        let isBracket: [Bool]
        /// a bracket has what is in it on one side only: 1 when that is on the right, as for "(" in a left-to-right line
        let sides: [Int]

        init(_ texts: [String]) {
            self.texts = texts
            let single = texts.map { t in let u = t.unicodeScalars; return u.count == 1 ? u.first : nil }
            let kinds = texts.map { t -> Side in
                for c in t.unicodeScalars {
                    switch kind(c) { case .r, .al: return .right; case .l: return .left; case .en, .an: return .number; default: continue }
                }
                return .none
            }
            let bracket = single.indices.map { i in kinds[i] == .none && single[i].map { mirrored($0) != $0 } ?? false }
            let full = { (i: Int) in kinds.indices.contains(i) && kinds[i] != .none ? 1 : 0 }
            self.single = single
            self.kinds = kinds
            isBracket = bracket
            sides = texts.indices.map { bracket[$0] ? full($0 + 1) - full($0 - 1) : 0 }
        }

        /// Does the line end with a phrase that goes the other way, and a sign that stands at its last word, not at the edge?
        func endsOpen(_ rtl: Bool) -> Bool {
            let s = rtl ? texts : texts.reversed(), signs: Set<String> = [".", ",", ":", ";", "!", "?", "،", "؛", "؟"]
            let i = s.firstIndex { t in !(rtl ? t.unicodeScalars.contains(where: TextFlow.isLetter) && !hasRightToLeft(t) : hasRightToLeft(t)) } ?? s.count
            let j = s[i...].firstIndex { !signs.contains($0) } ?? s.count
            return i > 0 && j > i && j < s.count && isWhite(s[j])
        }

        /// A reading order for what is seen: right-to-left runs turned round, with words and numbers inside them left alone.
        func guess(_ rtl: Bool, _ how: Way) -> (order: [Int], names: [String]) {
            let n = texts.count
            // Brackets go the other way when what is in them does, and the word before them (UAX #9, N0): "Reader (PDF)". Only
            // their place tells which one opens, as some files name what is seen and others what is meant.
            var kinds = kinds, names = texts
            if how.pairs {
                let other: Side = rtl ? .left : .right, base: Side = rtl ? .right : .left
                var open: [(at: Int, go: Bool)] = [], last = Side.none
                for i in rtl ? Array(0..<n) : (0..<n).reversed() {
                    guard isBracket[i], let c = single[i] else {
                        if kinds[i] == .left || kinds[i] == .right { last = kinds[i] }
                        continue
                    }
                    let starts = sides[i] * (rtl ? 1 : -1)
                    if let top = open.last, starts < 0 || (starts == 0 && (single[top.at] == mirrored(c) || single[top.at] == c)) {
                        open.removeLast()
                        let a = min(top.at, i), b = max(top.at, i), within = kinds[(a + 1)..<b].filter { $0 != .none }
                        if within.isEmpty { continue }
                        let go = top.go && !within.contains(base) ? other : base, o = opening(single[a]!)
                        kinds[a] = go
                        kinds[b] = go
                        names[go == .right ? b : a] = String(o)
                        names[go == .right ? a : b] = String(mirrored(o))
                        last = go
                    } else if starts >= 0 { open.append((i, last == other)) }
                }
            }
            let separators: Set<Unicode.Scalar> = [".", ",", ":", "/", "٫", "٬", "،", "\u{A0}", "+", "-", "−"], signs: Set<Unicode.Scalar> = ["%", "٪", "$", "€", "£", "₪", "°", "#"]
            let commas: Set<Unicode.Scalar> = [".", ",", ":", ";", "،", "؛"]
            let isSign = { (i: Int) in single[i].map(signs.contains) ?? false }
            // runs that go from left to right inside right-to-left text
            var ltr = kinds.map { $0 == .left || $0 == .number }
            if how.points {
                for i in stride(from: 1, to: n - 1, by: 1) where kinds[i] == .none && kinds[i - 1] == .number && kinds[i + 1] == .number {
                    if let c = single[i], separators.contains(c) { ltr[i] = true }
                }
            }
            // a number after an Arabic word keeps to itself: its sign stands on the other side; not one after Latin words, as in
            // "PDF 15%"
            func followsArabic(_ i: Int) -> Bool {
                if rtl, let k = kinds[..<i].lastIndex(where: { $0 == .left || $0 == .right }), kinds[k] == .left,
                   (k + 1..<i).allSatisfy({ kinds[$0] == .number || isSign($0) || TextDirection.isWhite(texts[$0]) || single[$0].map(separators.contains) == true }) { return false }
                guard let j = kinds[(i + 1)...].firstIndex(where: { $0 == .right || $0 == .left }) else { return how.afterArabic }
                return texts[j].unicodeScalars.first.map { kind($0) == .al } ?? false
            }
            if how.signs {
                for i in 0..<n where kinds[i] == .number && !(how.arabic && followsArabic(i)) {
                    var j = i - 1
                    while j >= 0, isSign(j) { ltr[j] = true; j -= 1 }
                    j = i + 1
                    while j < n, isSign(j) { ltr[j] = true; j += 1 }
                }
            }
            // what stands between two words that go from left to right goes with them
            var i = 0
            while i < n {
                if ltr[i] { i += 1; continue }
                var end = i
                while end < n, !ltr[end] { end += 1 }
                // the number can have a sign before it ("PDF $50"); a comma next to the number was typed after it ("12, PDF")
                var next = end
                while next < n - 1, ltr[next], kinds[next] == .none { next += 1 }
                let apart = rtl && end - i > 1 && TextDirection.isWhite(texts[i]) && single[end - 1].map(commas.contains) == true
                if i > 0, end < n, kinds[i..<end].allSatisfy({ $0 == .none }), kinds[i - 1] == .left,
                   kinds[end] == .left || (how.joins && !apart && kinds[next] == .number) {
                    for j in i..<end { ltr[j] = true }
                }
                i = end
            }
            // the line ends in the middle of a phrase that goes the other way: signs after its last word are part of it
            let isLoose = { (i: Int) in i >= 0 && i < n && kinds[i] == .none && !isWhite(texts[i]) }
            if rtl, how.open, ltr[0] {
                var end = ltr.firstIndex(of: false) ?? n
                while isLoose(end) { ltr[end] = true; end += 1 }
            }
            // in right-to-left text the bracket that opens is on the right of what it has in it
            func name(_ rtl: (Int) -> Bool) {
                for (i, d) in sides.enumerated() where d != 0 {
                    let o = opening(single[i]!)
                    names[i] = String((d > 0) != rtl(i) ? o : mirrored(o))
                }
            }
            if rtl {
                name { !ltr[$0] }
                return (turn((0..<n).reversed()) { ltr[$0] }, names)
            }
            // left-to-right line: from the first to the last right-to-left letter of a run without Latin words in it
            var inside = [Bool](repeating: false, count: n)
            i = 0
            while i < n {
                if kinds[i] != .right { i += 1; continue }
                var last = i, j = i, first = i
                while j < n, kinds[j] != .left { if kinds[j] == .right { last = j }; j += 1 }
                // a number at the left end was typed after the words
                var k = i - 1
                while k >= 0, kinds[k] != .left, kinds[k] != .right { if kinds[k] == .number { first = k }; k -= 1 }
                if how.open, last == n - 1 { while isLoose(first - 1) { first -= 1 } }
                for k in first...last { inside[k] = true }
                i = last + 1
            }
            name { inside[$0] && !ltr[$0] }
            return (turn(turn(Array(0..<n)) { inside[$0] }) { inside[$0] && ltr[$0] }, names)
        }
    }
}
