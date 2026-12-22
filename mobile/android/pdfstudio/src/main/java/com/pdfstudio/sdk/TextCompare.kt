package com.pdfstudio.sdk

import java.text.Normalizer

/** Something to mark on a page (0-based). */
data class CompareMark(val page: Int, val box: Box)

/**
 * One document's part of a change: its words joined ([text], empty when it has nothing here), what to mark (one box per
 * line, in page units), and where to scroll to, also when there is nothing to mark.
 */
data class CompareSide(val text: String, val words: Int, val marks: List<CompareMark>, val page: Int, val y: Double)

data class TextChange(val kind: Kind, val before: CompareSide, val after: CompareSide) {
    enum class Kind { ADDED, REMOVED, CHANGED }
}

/** [added] and [removed] count words. Pages (0-based) without any text, for example scans, were not compared. */
data class TextComparison(val changes: List<TextChange>, val added: Int, val removed: Int, val noTextBefore: List<Int>, val noTextAfter: List<Int>)

/** One page's lines in reading order. */
data class ComparePage(val width: Double, val height: Double, val lines: List<TextLine>)

/**
 * Compares the text of two documents word by word, in reading order. The same steps as the web SDK's `compare.ts`
 * (explained there) and iOS's `TextCompare.swift`; `mobile/shared/compare/cases.json` keeps the three in step.
 */
object TextCompare {
    /** Compares pages from [PdfStudio.extractText]. Annotations, form entries and pictures are not compared. */
    fun compare(before: List<PageText>, after: List<PageText>, ignoreCase: Boolean = false): TextComparison =
        comparePages(before.map { it.forCompare() }, after.map { it.forCompare() }, ignoreCase)

    fun comparePages(before: List<ComparePage>, after: List<ComparePage>, ignoreCase: Boolean = false): TextComparison {
        val runBefore = runningLines(before, ignoreCase)
        val runAfter = runningLines(after, ignoreCase)
        val a = tokens(before, runBefore.filterKeys { it in runAfter }.values.flatten().toSet(), ignoreCase)
        val b = tokens(after, runAfter.filterKeys { it in runBefore }.values.flatten().toSet(), ignoreCase)
        settleHyphens(a, b)
        settleHyphens(b, a)
        // whole numbers compare faster than strings
        val ids = HashMap<String, Int>()
        fun numbers(list: List<Token>) = IntArray(list.size) { i -> ids.getOrPut(list[i].key) { ids.size } }
        val changes = join(diff(numbers(a), numbers(b))).map { h ->
            TextChange(if (h.a0 == h.a1) TextChange.Kind.ADDED else if (h.b0 == h.b1) TextChange.Kind.REMOVED else TextChange.Kind.CHANGED,
                side(a, h.a0, h.a1), side(b, h.b0, h.b1))
        }
        fun empty(pages: List<ComparePage>) = pages.indices.filter { i -> pages[i].lines.all { it.words.isEmpty() } }
        return TextComparison(changes, changes.sumOf { it.after.words }, changes.sumOf { it.before.words }, empty(before), empty(after))
    }

    private data class LineRef(val page: Int, val line: Int)
    private class Token(
        var key: String,
        var text: String,
        val boxes: MutableList<Pair<LineRef, Box>>,
        /** no space before it: it continues the character before */
        val glued: Boolean,
        /** a word joined over a line end: the key if its hyphen belongs to the word */
        var hyphenKey: String? = null,
    )
    /** a[a0 until a1] was replaced by b[b0 until b1] */
    private data class Hunk(var a0: Int, var a1: Int, var b0: Int, var b1: Int)

    /** lines in this share of the page at the top and bottom can be headers and footers */
    private const val MARGIN = 0.12
    /** biggest table (words × words) worked out in full */
    private const val MAX_TABLE = 4_000_000L
    private val LIGATURES = listOf("ff", "fi", "fl", "ffi", "ffl", "st", "st") // U+FB00 to U+FB06

    /** What two words are compared by: ligatures, curly quotes and invisible characters make no difference. */
    private fun keyOf(text: String, ignoreCase: Boolean): String {
        val k = buildString {
            for (c in Normalizer.normalize(text, Normalizer.Form.NFC)) when (c) {
                in '\uFB00'..'\uFB06' -> append(LIGATURES[c - '\uFB00'])
                '\u2018', '\u2019' -> append('\'')
                '\u201C', '\u201D' -> append('"')
                '\u00AD', '\u200B', '\uFEFF' -> Unit
                else -> append(c)
            }
        }
        return if (ignoreCase) k.lowercase() else k
    }

    private fun isCjk(c: Int) = c in 0x3000..0x30ff || c in 0x3400..0x4dbf || c in 0x4e00..0x9fff ||
        c in 0xf900..0xfaff || c in 0xff00..0xff60 || c in 0x20000..0x3ffff

    /** The word, cut so that every Chinese or Japanese character stands alone; boxes are shared out by character count. */
    private fun pieces(w: TextWord): List<TextWord> {
        val chars = ArrayList<Int>()
        var at = 0
        while (at < w.text.length) { val c = w.text.codePointAt(at); chars += c; at += Character.charCount(c) }
        if (chars.none { isCjk(it) }) return listOf(w)
        val n = chars.size
        val b = w.box
        val tall = b.h > b.w && n > 1
        val out = ArrayList<TextWord>()
        var i = 0
        while (i < n) {
            var j = i + 1
            if (!isCjk(chars[i])) while (j < n && !isCjk(chars[j])) j++
            val from = i.toDouble() / n
            val size = (j - i).toDouble() / n
            val text = buildString { for (k in i until j) appendCodePoint(chars[k]) }
            out += TextWord(text, if (tall) Box(b.x, b.y + b.h * from, b.w, b.h * size) else Box(b.x + b.w * from, b.y, b.w * size, b.h))
            i = j
        }
        return out
    }

    /** Text and numbers in turn: odd places are numbers. */
    private fun parts(text: String): List<String> {
        val out = arrayListOf(StringBuilder())
        for (c in text) {
            if ((c in '0'..'9') != (out.size % 2 == 0)) out += StringBuilder()
            out.last().append(c)
        }
        if (out.size % 2 == 0) out += StringBuilder()
        return out.map { it.toString() }
    }

    /**
     * The document's repeated header and footer lines, as text and where they are. Numbers that count up with the pages,
     * and the page count, become "#". A line whose numbers change in any other way is not a header.
     */
    private fun runningLines(pages: List<ComparePage>, ignoreCase: Boolean): Map<String, List<LineRef>> {
        val groups = LinkedHashMap<String, MutableList<Pair<LineRef, List<String>>>>()
        pages.forEachIndexed { page, p ->
            p.lines.forEachIndexed { line, l ->
                val cy = l.box.y + l.box.h / 2
                if (cy <= p.height * MARGIN || cy >= p.height * (1 - MARGIN)) {
                    val found = parts(l.words.joinToString(" ") { keyOf(it.text, ignoreCase) })
                    val shape = found.mapIndexed { i, s -> if (i % 2 == 1) "#" else s }.joinToString("")
                    groups.getOrPut(shape) { ArrayList() } += LineRef(page, line) to found
                }
            }
        }
        val out = LinkedHashMap<String, List<LineRef>>()
        for (lines in groups.values) {
            if (lines.map { it.first.page }.toSet().size < 2) continue
            val (first, firstParts) = lines[0]
            var steady = true
            val text = firstParts.mapIndexed { i, s ->
                when {
                    i % 2 == 0 -> s
                    lines.all { it.second[i] == s } -> if (s == pages.size.toString()) "#" else s
                    lines.all { (at, own) -> own[i].length < 10 && s.length < 10 && own[i].toInt() - at.page == s.toInt() - first.page } -> "#"
                    else -> { steady = false; s }
                }
            }.joinToString("")
            if (steady) out[text] = lines.map { it.first }
        }
        return out
    }

    private fun tokens(pages: List<ComparePage>, skip: Set<LineRef>, ignoreCase: Boolean): List<Token> {
        val out = ArrayList<Token>()
        pages.forEachIndexed { page, p ->
            p.lines.forEachIndexed { line, l ->
                val at = LineRef(page, line)
                if (at !in skip) l.words.forEachIndexed { wi, w ->
                    pieces(w).forEachIndexed { pi, piece ->
                        val key = keyOf(piece.text, ignoreCase)
                        val last = out.lastOrNull()
                        if (key.isEmpty()) Unit
                        // "agree-" at a line end and "ment" at the start of the next
                        else if (wi == 0 && pi == 0 && last != null && endsWithHyphen(last.text) &&
                            Character.getType(piece.text.codePointAt(0)) == Character.LOWERCASE_LETTER.toInt()) {
                            val stem = last.key.dropLast(1)
                            last.hyphenKey = "$stem-$key"
                            last.key = stem + key
                            last.text = last.text.dropLast(1) + piece.text
                            last.boxes += at to piece.box
                        } else out += Token(key, piece.text, arrayListOf(at to piece.box), glued = pi > 0)
                    }
                }
            }
        }
        return out
    }

    private fun endsWithHyphen(s: String) = s.length > 1 && (s.last() == '-' || s.last() == '\u2010') && Character.isLetter(s.codePointBefore(s.length - 1))

    /** Gives joined words their hyphen back when the other document has the word with it ("well-known"). */
    private fun settleHyphens(list: List<Token>, other: List<Token>) {
        val known = other.filter { it.hyphenKey == null }.mapTo(HashSet()) { it.key }
        for (t in list) t.hyphenKey?.let { if (t.key !in known && it in known) t.key = it }
    }

    /** Positions of words that occur once in both ranges, in the longest order-keeping run. */
    private fun anchors(a: IntArray, b: IntArray, h: Hunk): List<Pair<Int, Int>> {
        val inA = HashMap<Int, Int>()
        val inB = HashMap<Int, Int>() // position, or -1 when repeated
        for (i in h.a0 until h.a1) inA[a[i]] = if (a[i] in inA) -1 else i
        for (j in h.b0 until h.b1) inB[b[j]] = if (b[j] in inB) -1 else j
        val pairs = ArrayList<Pair<Int, Int>>()
        for (i in h.a0 until h.a1) {
            val j = inB[a[i]] ?: -1
            if (inA[a[i]] == i && j >= 0) pairs += i to j
        }
        val tails = ArrayList<Int>()
        val back = IntArray(pairs.size) { -1 }
        for (k in pairs.indices) {
            var lo = 0
            var hi = tails.size
            while (lo < hi) {
                val mid = (lo + hi) / 2
                if (pairs[tails[mid]].second < pairs[k].second) lo = mid + 1 else hi = mid
            }
            if (lo > 0) back[k] = tails[lo - 1]
            if (lo == tails.size) tails += k else tails[lo] = k
        }
        val run = ArrayList<Pair<Int, Int>>()
        var k = tails.lastOrNull() ?: -1
        while (k >= 0) { run += pairs[k]; k = back[k] }
        return run.asReversed()
    }

    private fun diff(a: IntArray, b: IntArray): List<Hunk> {
        val out = ArrayList<Hunk>()
        val todo = arrayListOf(Hunk(0, a.size, 0, b.size))
        while (todo.isNotEmpty()) {
            val h = todo.removeAt(todo.size - 1)
            while (h.a0 < h.a1 && h.b0 < h.b1 && a[h.a0] == b[h.b0]) { h.a0++; h.b0++ }
            while (h.a0 < h.a1 && h.b0 < h.b1 && a[h.a1 - 1] == b[h.b1 - 1]) { h.a1--; h.b1-- }
            val n = h.a1 - h.a0
            val m = h.b1 - h.b0
            if (n == 0 && m == 0) continue
            if (n == 0 || m == 0) { out += h; continue }
            val run = anchors(a, b, h)
            if (run.isNotEmpty()) {
                // added last to first, so changes come out in order
                var ea = h.a1
                var eb = h.b1
                for ((i, j) in run.asReversed()) { todo += Hunk(i + 1, ea, j + 1, eb); ea = i; eb = j }
                todo += Hunk(h.a0, ea, h.b0, eb)
                continue
            }
            if (n.toLong() * m > MAX_TABLE) { out += h; continue }
            val w = m + 1
            val lcs = IntArray((n + 1) * w)
            for (i in n - 1 downTo 0) for (j in m - 1 downTo 0)
                lcs[i * w + j] = if (a[h.a0 + i] == b[h.b0 + j]) lcs[(i + 1) * w + j + 1] + 1 else maxOf(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
            var i = 0
            var j = 0
            fun same() = i < n && j < m && a[h.a0 + i] == b[h.b0 + j]
            while (i < n || j < m) {
                if (same()) { i++; j++; continue }
                val si = i
                val sj = j
                while ((i < n || j < m) && !same()) if (j == m || (i < n && lcs[(i + 1) * w + j] >= lcs[i * w + j + 1])) i++ else j++
                out += Hunk(h.a0 + si, h.a0 + i, h.b0 + sj, h.b0 + j)
            }
        }
        return out
    }

    /** Joins changes that touch, and larger ones with only a word or two between them. */
    private fun join(hunks: List<Hunk>): List<Hunk> {
        fun size(h: Hunk) = maxOf(h.a1 - h.a0, h.b1 - h.b0)
        val out = ArrayList<Hunk>()
        for (h in hunks) {
            val last = out.lastOrNull()
            val gap = if (last == null) 0 else h.a0 - last.a1
            if (last != null && (gap == 0 || (gap <= 2 && minOf(size(last), size(h)) >= 2 && maxOf(size(last), size(h)) >= 3))) { last.a1 = h.a1; last.b1 = h.b1 }
            else out += h.copy()
        }
        return out
    }

    private fun side(list: List<Token>, from: Int, to: Int): CompareSide {
        val text = StringBuilder()
        val boxes = ArrayList<Pair<LineRef, Box>>()
        for (i in from until to) {
            val t = list[i]
            if (i > from && !t.glued) text.append(' ')
            text.append(t.text)
            for (b in t.boxes) {
                val last = boxes.lastOrNull()
                if (last != null && last.first == b.first) boxes[boxes.size - 1] = last.first to Box.union(listOf(last.second, b.second))!!
                else boxes += b
            }
        }
        val near = boxes.firstOrNull() ?: list.getOrNull(from - 1)?.boxes?.last() ?: list.getOrNull(to)?.boxes?.first()
        return CompareSide(text.toString(), to - from, boxes.map { CompareMark(it.first.page, it.second) }, near?.first?.page ?: 0, near?.second?.y ?: 0.0)
    }
}
