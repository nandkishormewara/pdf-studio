package com.pdfstudio.sdk.pdf.text

import java.text.Normalizer
import kotlin.math.max
import kotlin.math.min

/**
 * Lines with right-to-left text (Arabic, Urdu, Hebrew). A PDF has the glyphs from left to right as they are seen; people read and
 * type them in another order. The same rules as the web's textDirection.ts and the bidi part of its unicodeText.ts: Android's own
 * bidi differs between versions, and the unit tests have none.
 *
 * A direction (`base`) is 0 for left to right and 1 for right to left, like the levels of the Unicode bidi algorithm (UAX #9).
 * `afterArabic`: the last letter before the text is Arabic, which makes a difference for numbers.
 */
internal object TextDirection {
    private enum class Bidi { L, R, AL, EN, AN, ES, ET, CS, NSM, WS, ON }

    private val ARABIC = listOf(0x600..0x6FF, 0x750..0x77F, 0x870..0x8FF, 0xFB50..0xFDFF, 0xFE70..0xFEFF)
    private val HEBREW = listOf(0x590..0x5FF, 0xFB1D..0xFB4F)
    private val HEBREW_MARKS = listOf(0x591..0x5BD, 0x5BF..0x5BF, 0x5C1..0x5C2, 0x5C4..0x5C5, 0x5C7..0x5C7, 0xFB1E..0xFB1E)
    private val ARABIC_NUMBERS = listOf(0x600..0x605, 0x660..0x669, 0x66B..0x66C, 0x6DD..0x6DD, 0x890..0x891, 0x8E2..0x8E2)
    private val ARABIC_MARKS = listOf(0x610..0x61A, 0x64B..0x65F, 0x670..0x670, 0x6D6..0x6DC, 0x6DF..0x6E4, 0x6E7..0x6E8, 0x6EA..0x6ED, 0x898..0x89F, 0x8CA..0x8FF)
    private val ARABIC_SIGNS = listOf(0x606..0x608, 0x60E..0x60F, 0x6DE..0x6DE, 0x6E9..0x6E9, 0xFD3E..0xFD3F)
    private infix fun Int.within(ranges: List<IntRange>) = ranges.any { this in it }

    /** Unicode bidi class of a character, for the scripts this knows; everything else counts as L. */
    private fun bidiType(c: Int): Bidi = when {
        c in 0x30..0x39 -> Bidi.EN
        c == 0x20 || c == 9 || c == 12 || c in 0x2000..0x200A || c == 0x2028 || c == 0x205F || c == 0x3000 -> Bidi.WS
        c == 0x2B || c == 0x2D || c == 0x2212 -> Bidi.ES
        c in 0x23..0x25 || c in 0xA2..0xA5 || c == 0xB0 || c == 0xB1 || c in 0x20A0..0x20CF || c == 0x66A || c == 0x2030 || c == 0x609 || c == 0x60A -> Bidi.ET
        c == 0x2C || c == 0x2E || c == 0x2F || c == 0x3A || c == 0xA0 || c == 0x60C || c == 0x202F -> Bidi.CS
        c == 0x200E -> Bidi.L
        c == 0x200F -> Bidi.R
        // joiners, variation selectors and combining marks take the class of what they follow
        c in 0x200B..0x200D || c == 0xFEFF || c in 0xFE00..0xFE0F || c in 0x300..0x36F -> Bidi.NSM
        c <= 0xFF -> if (c in 0x41..0x5A || c in 0x61..0x7A || (c >= 0xC0 && c != 0xD7 && c != 0xF7) || c == 0xAA || c == 0xB5 || c == 0xBA) Bidi.L else Bidi.ON
        c within HEBREW -> if (c within HEBREW_MARKS) Bidi.NSM else Bidi.R
        c within ARABIC -> if (c within ARABIC_NUMBERS) Bidi.AN else if (c in 0x6F0..0x6F9) Bidi.EN else if (c within ARABIC_MARKS) Bidi.NSM else if (c within ARABIC_SIGNS) Bidi.ON else Bidi.AL
        c in 0x2010..0x2BFF || (c in 0x1F000..0x1FAFF && c !in 0x1F1E6..0x1F1FF) -> Bidi.ON
        else -> Bidi.L
    }

    fun isRtl(c: Int) = bidiType(c).let { it == Bidi.R || it == Bidi.AL }
    fun hasRtl(s: String?) = s != null && s.points().any(::isRtl)
    /** Letters that join, and change with their neighbours. */
    fun isArabic(c: Int) = isRtl(c) && !(c within HEBREW)
    /** Right-to-left letters of scripts that nothing here knows, such as Syriac. */
    fun isUnknownRtl(c: Int) = c >= 0x590 && bidiType(c) == Bidi.L && Character.getDirectionality(c).let { it == Character.DIRECTIONALITY_RIGHT_TO_LEFT || it == Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC }

    private const val MIRROR = "()[]{}<>«»"
    /** A bracket as it is drawn in right-to-left text; anything else stays the same. */
    fun mirrored(s: String): String = (if (s.length == 1) MIRROR.indexOf(s[0]) else -1).let { if (it < 0) s else MIRROR[it xor 1].toString() }

    /** Brackets that come in pairs, each opening one followed by its closing one. */
    private const val BRACKETS = "()[]{}\u2045\u2046\u207D\u207E\u208D\u208E\u3008\u3009\u300A\u300B\u300C\u300D\u300E\u300F\u3010\u3011\u3014\u3015\uFF08\uFF09"

    class Levels(val levels: IntArray, val base: Int)

    /**
     * Embedding levels of one line (0 = left to right, 1 = right to left, 2 = left to right inside right to left): UAX #9 without
     * explicit embeddings or isolates. The base direction comes from the first strong character unless it is [given].
     */
    fun bidiLevels(chars: List<Int>, given: Int? = null, afterArabic: Boolean = false): Levels {
        val types = Array(chars.size) { bidiType(chars[it]) }; val n = types.size
        val base = given ?: types.firstOrNull { it == Bidi.L || it == Bidi.R || it == Bidi.AL }.let { if (it == Bidi.R || it == Bidi.AL) 1 else 0 }
        val edge = if (base == 1) Bidi.R else Bidi.L
        // W1: marks take the class of what they follow
        for (i in 0 until n) if (types[i] == Bidi.NSM) types[i] = if (i > 0) types[i - 1] else edge
        // W2: European digits after Arabic letters are Arabic numbers; W3: AL is R
        var strong = if (afterArabic) Bidi.AL else edge
        for (i in 0 until n) {
            val t = types[i]
            if (t == Bidi.EN && strong == Bidi.AL) types[i] = Bidi.AN
            if (t == Bidi.L || t == Bidi.R || t == Bidi.AL) strong = t
        }
        for (i in 0 until n) if (types[i] == Bidi.AL) types[i] = Bidi.R
        // W4: one separator between two numbers of the same kind joins them (1,000  3.5)
        for (i in 1 until n - 1) {
            val a = types[i - 1]; val t = types[i]; val c = types[i + 1]
            if (t == Bidi.ES && a == Bidi.EN && c == Bidi.EN) types[i] = Bidi.EN
            else if (t == Bidi.CS && (a == Bidi.EN || a == Bidi.AN) && c == a) types[i] = a
        }
        // W5: terminators next to European numbers (50%  $5) are numbers
        for (i in 0 until n) {
            if (types[i] != Bidi.EN) continue
            var j = i - 1
            while (j >= 0 && types[j] == Bidi.ET) types[j--] = Bidi.EN
            j = i + 1
            while (j < n && types[j] == Bidi.ET) types[j++] = Bidi.EN
        }
        // W6: remaining separators and terminators are neutral
        for (i in 0 until n) if (types[i] == Bidi.ES || types[i] == Bidi.ET || types[i] == Bidi.CS) types[i] = Bidi.ON
        // W7: European numbers in a left-to-right context are L
        strong = edge
        for (i in 0 until n) {
            val t = types[i]
            if (t == Bidi.EN && strong == Bidi.L) types[i] = Bidi.L
            if (t == Bidi.L || t == Bidi.R) strong = t
        }
        // for neutrals numbers count as R
        fun direction(t: Bidi): Bidi? = when (t) { Bidi.L -> Bidi.L; Bidi.R, Bidi.EN, Bidi.AN -> Bidi.R; else -> null }
        // N0: a pair of brackets goes the way of the line, unless there are only words of the other way in it and before it
        val pairs = ArrayList<IntArray>(); val opened = ArrayList<IntArray>()
        for (i in 0 until n) {
            val p = if (types[i] == Bidi.ON && chars[i] <= 0xFFFF) BRACKETS.indexOf(chars[i].toChar()) else -1
            if (p < 0) continue
            if (p % 2 == 0) { opened += intArrayOf(BRACKETS[p + 1].code, i); continue }
            val k = opened.indexOfLast { it[0] == chars[i] }
            if (k >= 0) { pairs += intArrayOf(opened[k][1], i); while (opened.size > k) opened.removeAt(opened.size - 1) }
        }
        for ((a, b) in pairs.sortedBy { it[0] }) {
            val inside = (a + 1 until b).map { direction(types[it]) }
            var to = if (edge in inside) edge else inside.firstOrNull { it != null }
            if (to != null && to != edge && ((a - 1 downTo 0).firstNotNullOfOrNull { direction(types[it]) } ?: edge) != to) to = edge
            if (to != null) { types[a] = to; types[b] = to }
        }
        // N1/N2: neutrals between two of the same direction take it, others the base direction
        var i = 0
        while (i < n) {
            if (direction(types[i]) != null) { i++; continue }
            var end = i
            while (end < n && direction(types[end]) == null) end++
            val before = if (i > 0) direction(types[i - 1]) else edge; val after = if (end < n) direction(types[end]) else edge
            types.fill(if (before == after) before!! else edge, i, end)
            i = end
        }
        // I1/I2
        val levels = IntArray(n) { val t = types[it]; if (base == 0) (if (t == Bidi.R) 1 else if (t == Bidi.L) 0 else 2) else if (t == Bidi.R) 1 else 2 }
        // L1: trailing whitespace goes back to the base level
        i = n - 1
        while (i >= 0 && bidiType(chars[i]) == Bidi.WS) levels[i--] = base
        return Levels(levels, base)
    }

    /** Something drawn: its place along the line and what it reads as. */
    class Mark(val text: String, val pos: Double, val end: Double)

    /** One letter with its marks, or what stands for several letters: indexes into the marks it was made of. */
    class Letter(val text: String, val of: List<Int>)

    /** A line in reading order; [open] and [afterArabic] as in [levels]. */
    class Reading(val letters: List<Letter>, val rtl: Boolean, val open: Boolean, val afterArabic: Boolean) {
        val text get() = letters.joinToString("") { it.text }
        fun levels() = levels(letters.map { it.text }, if (rtl) 1 else 0, open, afterArabic)
    }

    /** Letters as they are typed: joined forms and ligatures are taken apart. */
    private fun plain(text: String): String {
        val t = if (text.none { it in '\uFB1D'..'\uFDFF' || it in '\uFE70'..'\uFEFC' }) text else text.map { c ->
            if (c !in '\uFB1D'..'\uFDFF' && c !in '\uFE70'..'\uFEFC') return@map c.toString()
            // a mark that stands alone comes with a space
            val s = Normalizer.normalize(c.toString(), Normalizer.Form.NFKC)
            val i = (0 until s.length - 1).firstOrNull { s[it] == ' ' && isMark(s.codePointAt(it + 1)) }
            if (i == null) s else s.removeRange(i, i + 1)
        }.joinToString("")
        // the ligature of lam and alef, named in the order it is seen
        return if (t.length == 2 && t[1] == '\u0644' && t[0] in "\u0622\u0623\u0625\u0627") "${t[1]}${t[0]}" else t
    }

    /** The brackets of a word that goes one way, and what is between them, from left to right. */
    fun apart(word: String): List<String> {
        val out = ArrayList<String>()
        for (c in word) if (c in MIRROR || out.isEmpty() || out.last()[0] in MIRROR) out += c.toString() else out[out.size - 1] += c
        return if (hasRtl(word)) out.asReversed() else out
    }

    /** Puts pieces with these levels in the order they are seen, or the other way round: UAX #9, rule L2. */
    fun reorder(levels: List<Int>, base: Int): List<Int> {
        var order = levels.indices.toList()
        for (k in (levels.maxOrNull() ?: 0) downTo base + 1) order = turn(order) { levels[it] >= k }
        return order
    }

    /** Pieces in the order they are seen from left to right. */
    fun visual(levels: List<Int>, base: Int): List<Int> = reorder(levels, base).let { if (base == 1) it.asReversed() else it }

    /** Reverses every run of entries for which [goes] holds. */
    private fun turn(order: List<Int>, goes: (Int) -> Boolean): List<Int> {
        val out = ArrayList<Int>(order.size)
        var i = 0
        while (i < order.size) {
            var end = i
            while (end < order.size && goes(order[end])) end++
            if (end == i) out += order[i++] else { for (k in end - 1 downTo i) out += order[k]; i = end }
        }
        return out
    }

    /**
     * The level of each piece of a text: the lowest of its characters. [open]: the words at the end, which go the other way, go on in
     * the next line, so that a comma after them belongs to them.
     */
    fun levels(pieces: List<String>, base: Int, open: Boolean = false, afterArabic: Boolean = false): List<Int> {
        val points = pieces.map { it.points() }
        val all = bidiLevels(points.flatten() + if (open) listOf(if (base == 1) 0x61 else 0x5D0) else emptyList(), base, afterArabic).levels
        var i = 0
        return points.map { p -> var low = if (p.isEmpty()) base else Int.MAX_VALUE; repeat(p.size) { low = min(low, all[i++]) }; low }
    }

    private const val SEPARATORS = ".,:/٫٬،\u00A0+-−"
    private fun blank(s: String) = s.isNotEmpty() && s.all { isWhite(it.code) }
    private fun one(s: String, of: String) = s.length == 1 && s[0] in of

    /**
     * The letters of a line in reading order. [seen] goes from left to right. Null when there is no order that, written again, gives
     * what is seen: then it is better not to touch the line. [given]: the direction of the line, if it is known.
     */
    fun readingOrder(seen: List<Mark>, given: Int? = null): Reading? {
        // a mark belongs to the letter it stands on; what reads as nothing, to what is drawn next to it
        class Part(var text: String, first: Int, val pos: Double, val end: Double) { val of = arrayListOf(first) }
        val parts = ArrayList<Part>(); val own = IntArray(seen.size) { -1 }
        for ((i, m) in seen.withIndex()) if (m.text.isNotEmpty() && !m.text.points().all(::isMark)) { own[i] = parts.size; parts += Part(plain(m.text), i, m.pos, m.end) }
        if (parts.isEmpty()) return null
        for ((i, m) in seen.withIndex()) {
            if (own[i] >= 0) continue
            fun far(pos: Double, end: Double) = max(max(pos - m.pos, m.pos - end), 0.0)
            var best = 0
            if (m.text.isNotEmpty()) {
                for ((k, u) in parts.withIndex()) if (!blank(u.text) && (blank(parts[best].text) || far(u.pos, u.end) <= far(parts[best].pos, parts[best].end))) best = k
                parts[best].text += m.text
            } else {
                var j = i; var k = i
                while (j >= 0 && own[j] < 0) j--
                while (k < seen.size && own[k] < 0) k++
                // the dots of a letter may be drawn before it; what has a width goes on with the letter before
                best = if (j < 0 || (k < seen.size && m.end - m.pos < 1e-6 && !blank(seen[k].text) && far(seen[k].pos, seen[k].end) <= far(seen[j].pos, seen[j].end))) own[k] else own[j]
            }
            parts[best].of += i
        }
        val units = parts.map { Letter(Normalizer.normalize(it.text, Normalizer.Form.NFC), it.of.sorted()) }

        val texts = units.map { it.text }; val letters = texts.flatMap { it.points() }.filter(Character::isLetter)
        // a sentence ends at the edge it is read towards; without that, most letters decide
        val first = one(texts.first(), STOPS); val last = one(texts.last(), STOPS)
        val likely = if (first != last) (if (first) 1 else 0) else if (letters.count(::isRtl) * 2 > letters.size) 1 else 0
        val arabic = letters.any { bidiType(it) == Bidi.AL }
        var fallback: Reading? = null
        for (base in if (given == null) listOf(likely, 1 - likely) else listOf(given)) {
            val ends = endsOpen(texts, base)
            // how a sign or a number next to a word was meant depends on what comes before it, so the likely ways are tried
            for (way in 0 until if (arabic) 128 else 64) {
                val open = (way and 32 > 0) != ends; val after = way and 64 > 0
                val (order, names) = guess(texts, base, way, open, after)
                val read = order.map { names[it] }
                val again = visual(levels(read, base, open, after), base)
                if (!again.withIndex().all { (i, k) -> names[order[k]] == names[i] }) continue
                val found = Reading(order.mapIndexed { k, i -> Letter(read[k], units[i].of) }, base == 1, open, after)
                // brackets that don't fit together, or a line that starts with "%15": there may be a better way
                if (balanced(read.filter { mirrored(it) != it }) && !(base == 1 && arabic && startsWithSign(found.text))) return found
                if (fallback == null) fallback = found
            }
        }
        return fallback
    }

    private const val STOPS = ".!?:؟،,;"

    private fun startsWithSign(s: String): Boolean {
        val i = s.indices.firstOrNull { s[it] in '0'..'9' || Character.isLetter(s.codePointAt(it)) } ?: return false
        return i > 0 && s[i] in '0'..'9' && s[i - 1] in "%٪"
    }

    /** Does the line end with a phrase that goes the other way, and a sign that stands at its last word, not at the edge? */
    private fun endsOpen(seen: List<String>, base: Int): Boolean {
        val s = if (base == 1) seen else seen.asReversed()
        fun other(t: String) = if (base == 1) t.points().any(Character::isLetter) && !hasRtl(t) else hasRtl(t)
        var i = 0
        while (i < s.size && other(s[i])) i++
        var j = i
        while (j < s.size && one(s[j], ".,:;!?،؛؟")) j++
        return i > 0 && j > i && j < s.size && blank(s[j])
    }

    private fun opens(s: String) = s.any { it in "([{<«" }

    /** Does every bracket have its counterpart? */
    private fun balanced(names: List<String>): Boolean {
        val open = ArrayList<String>()
        return names.all { if (opens(it)) open.add(it) else open.removeLastOrNull() == mirrored(it) } && open.isEmpty()
    }

    /**
     * A reading order for what is seen: right-to-left runs turned round, with words and numbers inside them left alone. Each bit of
     * [way] leaves out one of the rules. Also gives what each piece is called then.
     */
    private fun guess(seen: List<String>, base: Int, way: Int, open: Boolean, afterArabic: Boolean): Pair<List<Int>, List<String>> {
        val joins = way and 1 == 0; val signs = way and 2 == 0; val points = way and 4 == 0; val arabic = way and 8 == 0; val pairs = way and 16 == 0
        val n = seen.size; val none = ' '
        val kind = CharArray(n) { i ->
            seen[i].points().firstNotNullOfOrNull { when (bidiType(it)) { Bidi.R, Bidi.AL -> 'R'; Bidi.L -> 'L'; Bidi.EN, Bidi.AN -> 'N'; else -> null } } ?: none
        }
        // Brackets go the other way when what is in them does, and the word before them (UAX #9, N0): "Reader (PDF)". Only their
        // place tells which one opens, as some files name what is seen and others what is meant.
        val names = seen.toMutableList()
        fun opening(i: Int) = if (opens(seen[i])) seen[i] else mirrored(seen[i])
        // a bracket has what is in it on one side only: 1 when that is on the right, as for "(" in a left-to-right line, -1 on the left
        fun full(i: Int) = if (i in 0 until n && kind[i] != none) 1 else 0
        val side = IntArray(n) { if (mirrored(seen[it]) == seen[it] || kind[it] != none) 0 else full(it + 1) - full(it - 1) }
        val with = if (base == 1) 'R' else 'L'; val other = if (base == 1) 'L' else 'R'
        if (pairs) {
            // a phrase that goes the other way is read from its other end, so that is where the word before a bracket is
            class Open(val at: Int, val goes: Boolean)
            val stack = ArrayList<Open>(); var last = none
            for (i in if (base == 1) 0 until n else n - 1 downTo 0) {
                val top = stack.lastOrNull(); val m = mirrored(seen[i])
                if (kind[i] == none && m != seen[i]) {
                    val starts = side[i] * if (base == 1) 1 else -1
                    if (top != null && starts <= 0 && (starts < 0 || seen[top.at] == m || seen[top.at] == seen[i])) {
                        stack.removeAt(stack.size - 1)
                        val a = min(top.at, i); val b = max(top.at, i); val inside = (a + 1 until b).map { kind[it] }.filter { it != none }
                        if (inside.isNotEmpty()) {
                            kind[a] = if (top.goes && with !in inside) other else with
                            kind[b] = kind[a]
                            val o = opening(a); val right = kind[a] == 'R'
                            names[if (right) b else a] = o
                            names[if (right) a else b] = mirrored(o)
                            last = kind[i]
                        }
                    } else if (starts >= 0) stack += Open(i, last == other)
                } else if (kind[i] == 'L' || kind[i] == 'R') last = kind[i]
            }
        }
        // runs that go from left to right inside right-to-left text
        val ltr = BooleanArray(n) { kind[it] == 'L' || kind[it] == 'N' }
        if (points) for (i in 1 until n - 1) if (kind[i] == none && one(seen[i], SEPARATORS) && kind[i - 1] == 'N' && kind[i + 1] == 'N') ltr[i] = true
        fun sign(i: Int) = one(seen[i], "%٪$€£₪°#")
        // a number after an Arabic word keeps to itself: its sign stands on the other side; not one after Latin words, as in "PDF 15%"
        fun isAfterLatin(i: Int) = base == 1 && (i - 1 downTo 0).firstOrNull { !(sign(it) || kind[it] == 'N' || one(seen[it], SEPARATORS) || seen[it].all { c -> isWhite(c.code) }) }?.let { kind[it] == 'L' } ?: false
        fun isAfterArabic(i: Int) = !isAfterLatin(i) && ((i + 1 until n).firstOrNull { kind[it] == 'R' || kind[it] == 'L' }?.let { bidiType(seen[it].codePointAt(0)) == Bidi.AL } ?: afterArabic)
        if (signs) for (i in 0 until n) if (kind[i] == 'N' && !(arabic && isAfterArabic(i))) {
            var j = i - 1
            while (j >= 0 && sign(j)) ltr[j--] = true
            j = i + 1
            while (j < n && sign(j)) ltr[j++] = true
        }
        // what stands between two words that go from left to right goes with them
        var i = 0
        while (i < n) {
            if (ltr[i]) { i++; continue }
            var end = i
            while (end < n && !ltr[end]) end++
            // the number can have a sign before it ("PDF $50"); a comma next to the number was typed after it ("12, PDF")
            var next = end
            while (next < n - 1 && ltr[next] && kind[next] == none) next++
            val apart = base == 1 && end - i > 1 && blank(seen[i]) && one(seen[end - 1], ".,:;،؛")
            if (i > 0 && end < n && (i until end).all { kind[it] == none } && kind[i - 1] == 'L' && (kind[end] == 'L' || (joins && !apart && kind[next] == 'N'))) ltr.fill(true, i, end)
            i = end
        }
        // the line ends in the middle of a phrase that goes the other way: signs after its last word are part of it
        fun loose(i: Int) = i in 0 until n && kind[i] == none && !seen[i].all { isWhite(it.code) }
        if (base == 1 && open && n > 0 && ltr[0]) {
            var end = 0
            while (end < n && ltr[end]) end++
            while (loose(end)) ltr[end++] = true
        }
        // in right-to-left text the bracket that opens is on the right of what it has in it
        fun name(rtl: (Int) -> Boolean) { for (k in 0 until n) if (side[k] != 0) names[k] = opening(k).let { if ((side[k] > 0) != rtl(k)) it else mirrored(it) } }
        if (base == 1) {
            name { !ltr[it] }
            return turn((n - 1 downTo 0).toList()) { ltr[it] } to names
        }
        // left-to-right line: from the first to the last right-to-left letter of a run without Latin words in it
        val inside = BooleanArray(n)
        i = 0
        while (i < n) {
            if (kind[i] != 'R') { i++; continue }
            var last = i; var first = i
            var j = i
            while (j < n && kind[j] != 'L') { if (kind[j] == 'R') last = j; j++ }
            // a number at the left end was typed after the words
            j = i - 1
            while (j >= 0 && kind[j] != 'L' && kind[j] != 'R') { if (kind[j] == 'N') first = j; j-- }
            if (open && last == n - 1) while (loose(first - 1)) first--
            inside.fill(true, first, last + 1)
            i = last + 1
        }
        name { inside[it] && !ltr[it] }
        return turn(turn((0 until n).toList()) { inside[it] }) { inside[it] && ltr[it] } to names
    }
}
