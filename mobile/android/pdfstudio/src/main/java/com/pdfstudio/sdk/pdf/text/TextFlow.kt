package com.pdfstudio.sdk.pdf.text

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

internal fun isWhite(c: Int) = c in 9..13 || c == 32 || c == 0xA0 || c == 0x1680 || c in 0x2000..0x200A || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF
internal fun isMark(c: Int) = Character.getType(c).toByte().let { it == Character.NON_SPACING_MARK || it == Character.COMBINING_SPACING_MARK || it == Character.ENCLOSING_MARK }

/**
 * How the lines of a page make paragraphs, and how the words of a paragraph go into lines. Geometry only: nothing here knows
 * about PDF. The same rules as the web's textFlow.ts.
 */
internal object TextFlow {
    enum class Align { LEFT, RIGHT, CENTER, JUSTIFY }

    class Line(
        /** along the text direction */ val start: Double, val end: Double, /** height on the page, growing upwards */ val y: Double, val height: Double,
        val text: String, /** width of the first word */ val first: Double,
        /** lines with different directions or keys (stream, weight) never belong together */ val dir: String, val key: String,
    )

    data class Shape(
        val align: Align, /** where the first line starts, and the others */ val first: Double, val left: Double, val right: Double,
        /** distance between lines */ val spacing: Double,
    )

    /** Lines of one paragraph, as indexes, and how far their column reaches. */
    class Group(val ids: List<Int>, val right: Double)

    // written out, as \s and \d are not the same on every Android version
    private const val SPACE = "[\\u0009-\\u000d \\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff]"
    private val BULLET = Regex("^(?:[•‣◦▪●○■□◆➢✓*–—-]|\\(?(?:[0-9]{1,3}|[A-Za-z]|[ivxIVX]{1,5})[.)])$SPACE")
    private val LEADER = Regex("\\.{4}|…{2}|(?:\\. ){4}")
    private val SPACES = Regex("$SPACE+")
    private const val CLOSERS = "、。，．・：；？！」』）】〕〉》ー"
    private const val OPENERS = "「『（【〔〈《"

    private fun isCjk(c: Int) = c in 0x3000..0x303F || c in 0xFF00..0xFFEF ||
        Character.UnicodeScript.of(c).let { it == Character.UnicodeScript.HAN || it == Character.UnicodeScript.HIRAGANA || it == Character.UnicodeScript.KATAKANA }
    /** The last character of [s], or -1. */
    private fun last(s: String) = if (s.isEmpty()) -1 else s.codePointBefore(s.length)
    private fun isIn(c: Int, set: String) = c in 0..0xFFFF && c.toChar() in set
    /** Does [s] end with a letter and one of [hyphens]? */
    private fun isHyphenated(s: String, hyphens: String) = s.length > 1 && s.last() in hyphens && Character.isLetter(s.codePointBefore(s.length - 1))

    /** Lines that follow each other as one paragraph. Every line is in exactly one. */
    fun group(lines: List<Line>): List<Group> {
        val next = IntArray(lines.size) { -1 }; val prev = IntArray(lines.size) { -1 }
        for ((i, p) in lines.withIndex()) {
            var best = -1
            for ((j, q) in lines.withIndex()) {
                val d = p.y - q.y
                if (i == j || q.dir != p.dir || d < p.height * 0.5 || d > p.height * 3) continue
                if (min(p.end, q.end) - max(p.start, q.start) <= 0) continue
                if (best < 0 || lines[best].y < q.y) best = j
            }
            if (best >= 0 && (prev[best] < 0 || lines[prev[best]].y > p.y)) {
                if (prev[best] >= 0) next[prev[best]] = -1
                next[i] = best
                prev[best] = i
            }
        }
        val out = ArrayList<Group>()
        for (i in lines.indices) {
            if (prev[i] >= 0) continue
            val run = generateSequence(i) { j -> next[j].takeIf { it >= 0 } }.toList()
            fun reach(k: Int) = run.filter { abs(lines[it].height - lines[k].height) < lines[k].height * 0.15 }.maxOf { lines[it].end }
            var current = arrayListOf(run[0])
            fun done() { out.add(Group(current, reach(current[0]))) }
            for (k in run.drop(1)) {
                if (follows(current.map { lines[it] }, lines[k], reach(k))) current.add(k) else { done(); current = arrayListOf(k) }
            }
            done()
        }
        return out.sortedBy { it.ids[0] }
    }

    /** Does [q] go on with the paragraph [block], in a column that reaches to [right]? */
    private fun follows(block: List<Line>, q: Line, right: Double): Boolean {
        val p = block.last(); val h = q.height; val d = p.y - q.y
        fun near(a: Double, b: Double) = abs(a - b) < h * 0.2
        if (p.dir != q.dir || p.key != q.key || abs(p.height - h) > h * 0.08 || d > h * 2) return false
        if (block.size > 1 && abs(block[block.size - 2].y - p.y - d) > h * 0.12) return false
        if (BULLET.containsMatchIn(q.text) || LEADER.containsMatchIn(p.text) || LEADER.containsMatchIn(q.text)) return false
        // a column of numbers or names is not a paragraph
        val words = if (p.text.points().any(::isCjk)) p.text.length / 2.0 else SPACES.split(p.text).size.toDouble()
        if (words < 3 || p.end - p.start < h * 6) return false
        val flush = if (block.size > 1) near(p.start, q.start) else abs(p.start - q.start) < h * 4
        fun mid(l: Line) = (l.start + l.end) / 2
        val centered = block.all { near(mid(it), mid(q)) }; val ragged = block.all { near(it.end, q.end) }
        if (!flush && !centered && !ragged) return false
        // the first word of the next line would have fitted here: the line was ended on purpose
        val left = min(block.minOf { it.start }, q.start)
        val free = if (near(p.start, q.start) || !(centered || ragged)) right - p.end else right - left - (p.end - p.start)
        return free < q.first + (if (needsSpace(p.text, q.text)) h * 0.22 else 0.0) + h * 0.05
    }

    fun shape(lines: List<Line>, right: Double): Shape {
        val h = lines[0].height
        fun near(a: Double, b: Double) = abs(a - b) < h * 0.2
        fun all(of: List<Line>, v: (Line) -> Double) = of.all { near(v(it), v(of[0])) }
        val rest = lines.drop(1); val edge = max(right, lines.maxOf { it.end })
        var align = Align.LEFT
        if (lines.size > 1 && !(all(lines) { it.start } || (rest.size > 1 && all(rest) { it.start }))) {
            if (all(lines) { (it.start + it.end) / 2 }) align = Align.CENTER else if (all(lines) { it.end }) align = Align.RIGHT
        } else if (lines.size > 2 && all(lines.dropLast(1)) { it.end } && near(lines[0].end, edge)) align = Align.JUSTIFY
        val loose = align == Align.CENTER || align == Align.RIGHT
        val left = (if (rest.isNotEmpty() && !loose) rest else lines).minOf { it.start }
        return Shape(align, if (loose) left else lines[0].start, left, if (loose) lines.maxOf { it.end } else edge,
            if (lines.size > 1) (lines[0].y - lines.last().y) / (lines.size - 1) else h * 1.2)
    }

    /** Is there a space between two lines that are read as one? */
    fun needsSpace(a: String, b: String): Boolean =
        !(a.isNotEmpty() && b.isNotEmpty() && isCjk(last(a)) && isCjk(b.codePointAt(0))) && !isHyphenated(a, "-\u00AD")

    /** May a line end between [before] and the character [c], although there is no space? */
    fun breaksBetween(before: String, c: Int): Boolean {
        val p = last(before)
        if (isIn(c, CLOSERS) || isMark(c) || isIn(p, OPENERS)) return false
        return (p >= 0 && isCjk(p)) || isCjk(c) || (isHyphenated(before, "-") && Character.isLetter(c))
    }

    class Token(
        var text: String, /** follows the one before without a space */ val glue: Boolean,
        /** starts a new line because the text has a line break here */ val brk: Boolean,
        /** part of the same word as the one before: no line ends between them */ val tied: Boolean = false,
        /** direction (UAX #9) of it and of the space before it, in lines with right-to-left text */ val level: Int = 0, val space: Int = 0,
    )

    fun tokens(text: String): List<Token> {
        val out = ArrayList<Token>()
        var current: Token? = null; var brk = false
        for (c in text.points()) {
            if (isWhite(c)) { if (c == 10 && out.isNotEmpty()) brk = true; current = null; continue }
            val t = current
            if (t == null || breaksBetween(t.text, c)) current = Token(string(c), t != null, brk).also(out::add) else t.text += string(c)
            brk = false
        }
        return out
    }

    /** Cuts words where the direction changes, as in "world!" at the end of a right-to-left sentence: each piece has a place of its own. */
    fun byDirection(list: List<Token>, base: Int): List<Token> {
        val parts = arrayListOf(ArrayList<Int>())
        for ((i, w) in list.withIndex()) {
            if (w.brk) parts.add(ArrayList())
            if (i > 0 && !w.glue) parts.last().add(32)
            parts.last().addAll(w.text.points())
        }
        val levels = parts.flatMap { TextDirection.bidiLevels(it, base).levels.toList() }
        val out = ArrayList<Token>(); var p = 0
        for ((i, w) in list.withIndex()) {
            val space = if (i > 0 && !w.glue) levels[p++] else base
            var current: Token? = null
            for (c in w.text.points()) {
                val level = levels[p++]; val t = current
                if (t != null && t.level == level) { t.text += string(c); continue }
                current = if (t != null) Token(string(c), true, false, true, level) else Token(string(c), w.glue, w.brk, false, level, space)
                out.add(current)
            }
        }
        return out
    }

    /** Puts the words of a line where they are seen: words that go from left to right stand that way round inside right-to-left text. */
    fun inSight(l: Placed, words: List<Token>, widths: List<Double>, base: Int): Placed {
        // words and the spaces between them; a space keeps two numbers apart
        class Part(val word: Int, val level: Int, val width: Double)
        val all = ArrayList<Part>()
        for ((i, x) in l.x.withIndex()) {
            val w = words[l.from + i]
            if (i > 0 && !w.glue) all.add(Part(-1, w.space, x - l.x[i - 1] - widths[i - 1]))
            all.add(Part(i, w.level, widths[i]))
        }
        val at = l.x.toMutableList(); var x = l.x[0]
        for (i in TextDirection.reorder(all.map { it.level }, base)) { if (all[i].word >= 0) at[all[i].word] = x; x += all[i].width }
        return Placed(l.from, l.to, at)
    }

    /** For each new word the old word it is, or -1: the longest common sequence, so that several small edits stay small. */
    fun match(old: List<String>, now: List<String>): IntArray {
        val out = IntArray(now.size) { -1 }
        var a = 0; var b = old.size; var c = now.size
        while (a < b && a < c && old[a] == now[a]) { out[a] = a; a++ }
        while (b > a && c > a && old[b - 1] == now[c - 1]) out[--c] = --b
        val n = b - a; val m = c - a
        if (n == 0 || m == 0 || n.toLong() * m > 4_000_000) return out
        val w = m + 1; val t = CharArray((n + 1) * w)
        for (i in n - 1 downTo 0) for (j in m - 1 downTo 0)
            t[i * w + j] = if (old[a + i] == now[a + j]) t[(i + 1) * w + j + 1] + 1 else maxOf(t[(i + 1) * w + j], t[i * w + j + 1])
        var i = 0; var j = 0
        while (i < n && j < m) {
            if (old[a + i] == now[a + j]) out[a + j++] = a + i++
            else if (t[(i + 1) * w + j] >= t[i * w + j + 1]) i++ else j++
        }
        return out
    }

    class Word(val width: Double, /** space before it when it isn't the first of its line */ val gap: Double, val glue: Boolean, val brk: Boolean, val tied: Boolean = false)

    /** Words [from] until [to], and the start of each; [was]: the old line it still is. */
    class Placed(val from: Int, val to: Int, val x: List<Double>, val was: Int? = null)

    /** Puts words into lines. [keep] gives the line that starts at a word and stays as it was, if there is one. */
    fun wrap(words: List<Word>, shape: Shape, keep: (Int) -> Placed?): List<Placed> {
        val out = ArrayList<Placed>()
        val aligned = shape.align == Align.CENTER || shape.align == Align.RIGHT
        var i = 0
        while (i < words.size) {
            val same = keep(i)
            if (same != null) { out.add(same); i = same.to; continue }
            val start = if (aligned || out.isNotEmpty()) shape.left else shape.first; val room = shape.right - start
            var to = i + 1; var width = words[i].width
            while (to < words.size && !words[to].brk && width + words[to].gap + words[to].width <= room + 0.01) { width += words[to].gap + words[to].width; to++ }
            // a word in several pieces goes to the next line as a whole, unless it is alone on this one
            var whole = to
            while (whole > i && whole < words.size && words[whole].tied) whole--
            if (whole > i) while (to > whole) { to--; width -= words[to].gap + words[to].width }
            var x = when (shape.align) { Align.CENTER -> (shape.left + shape.right - width) / 2; Align.RIGHT -> shape.right - width; else -> start }
            val spaces = (i + 1 until to).count { !words[it].glue }
            val extra = if (shape.align == Align.JUSTIFY && to < words.size && !words[to].brk && spaces > 0) (room - width) / spaces else 0.0
            val at = ArrayList<Double>()
            for (k in i until to) {
                if (k > i) x += words[k].gap + if (words[k].glue) 0.0 else extra
                at.add(x)
                x += words[k].width
            }
            out.add(Placed(i, to, at))
            i = to
        }
        return out
    }
}
