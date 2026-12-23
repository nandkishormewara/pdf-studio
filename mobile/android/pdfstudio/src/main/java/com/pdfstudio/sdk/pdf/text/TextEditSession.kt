package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.EditTextException.Reason
import com.pdfstudio.sdk.EditableLine
import com.pdfstudio.sdk.FontFamilyKind
import com.pdfstudio.sdk.PdfPoint
import com.pdfstudio.sdk.TextEditResult
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSObject
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.io.ByteArrayOutputStream
import java.text.Normalizer
import java.util.IdentityHashMap
import kotlin.math.abs
import kotlin.math.floor
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min

/** Draws words the standard fonts can't write, with the fonts of the device. */
internal fun interface WordDrawer {
    /** [form] has the start of the baseline at (0, 0) and is drawn at [SIZE] units. */
    class Word(val form: COSStream, val width: Double, val font: String)

    /** @throws EditTextException with NO_FONT when no font has the characters. */
    fun draw(word: String, family: FontFamilyKind, bold: Boolean, italic: Boolean, color: String): Word

    companion object { const val SIZE = 100.0 }
}

private typealias Matrix = DoubleArray

private fun mul(a: Matrix, b: Matrix) = doubleArrayOf(
    a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
    a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5],
)
private fun inverse(m: Matrix): Matrix? {
    val d = m[0] * m[3] - m[1] * m[2]
    if (abs(d) <= 1e-12) return null
    return doubleArrayOf(m[3] / d, -m[1] / d, -m[2] / d, m[0] / d, (m[2] * m[5] - m[3] * m[4]) / d, (m[1] * m[4] - m[0] * m[5]) / d)
}
private fun round(x: Double) = floor(x + 0.5)

/** A number with at most [places] decimals. */
private fun decimal(x: Double, places: Int = 4): String {
    val scale = if (places == 4) 10_000L else 100_000_000L
    val v = round(x * scale)
    if (!(abs(v) < 9e15)) return (if (x.isNaN()) 0L else x.coerceIn(-1e15, 1e15).toLong()).toString()
    val n = abs(v).toLong()
    val part = (n % scale).toString().padStart(places, '0').trimEnd('0')
    return (if (v < 0) "-" else "") + n / scale + if (part.isEmpty()) "" else ".$part"
}

/**
 * Editing the text that is already in a PDF, one line at a time. The same steps as the web's editText.ts, which explains them;
 * both write the same page content (mobile/shared/edit-text.json).
 *
 * 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
 * 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
 * 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew, in the
 *    same font when it has the characters, otherwise as whole words in a standard font of the same kind. Words the standard
 *    fonts can't write are drawn by the [WordDrawer] with the device's fonts.
 * 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and leaves
 *    the text position as it was, so nothing else on the page moves. All other bytes stay the same.
 */
internal class TextEditSession(private val doc: PDDocument, private val drawer: WordDrawer?) {
    // --- what is read ---

    private class Stream(
        val bytes: ByteArray, val resources: COSDictionary?, /** its own space to user space */ val base: Matrix,
        /** how the page gets here: the form and the operator that draws it */
        val parent: Stream? = null, val via: ContentOp? = null, val form: COSStream? = null,
    ) {
        val ops = ContentParser.parse(bytes)
        val depth: Int = if (parent == null) 0 else parent.depth + 1
    }

    /** Marked content; [dict] is there when it has an /ActualText. */
    private class Label(val stream: Stream, val dict: Operand.Dict?)

    /** A text-showing operator. */
    private class Show(
        val stream: Stream, val op: ContentOp, val font: PdfFontInfo, val fontName: String, val size: Double, val tc: Double, val tw: Double,
        /** horizontal scaling, 1 = 100% */ val th: Double, val rise: Double, /** text space to user space at the start of the operator */ val m: Matrix,
        val color: String, /** marked content around it that says with /ActualText how it reads */ val labels: List<Label>,
    ) {
        val glyphs = ArrayList<Glyph>()
        /** total advance in text space */
        var advance = 0.0
        /** user space length of one unit of advance; negative with a negative font size, which writes the other way */
        val unit = hypot(m[0], m[1]) * if (size < 0) -1 else 1
        val height get() = abs(size) * hypot(m[2], m[3])
    }

    private class Glyph(
        val show: Show, val code: Int, val raw: ByteArray, var text: String?,
        /** advance from the start of the operator, and of the glyph itself, in text space */ val x: Double, val w: Double,
        /** along and across the text direction in user space */ val pos: Double, val end: Double, val base: Double,
    ) {
        /** [text] comes from an /ActualText instead of the font */
        var labelled = false
        /** the same glyph drawn again on (nearly) the same place, as some programs do for bold or shadowed text */
        val twins = ArrayList<Glyph>()
    }

    /** One unit of a line: a glyph, or a space that is only a gap. */
    private class Item(val g: Glyph?, val text: String, val pos: Double, val end: Double) {
        constructor(g: Glyph) : this(g, g.text ?: "\uFFFD", g.pos, g.end)
        val isSpace = isSpace(text)
    }

    private class Line(val items: List<Item>, val dirX: Double, val dirY: Double, val base: Double, val height: Double, val pub: EditableLine) {
        val start get() = items.first().pos
        val end get() = items.last().end
    }

    private class PageData(val lines: List<Line>)

    private val pageCount = doc.numberOfPages
    private val pages = arrayOfNulls<PageData>(pageCount)
    private val fonts = IdentityHashMap<COSDictionary, PdfFontInfo>()
    private var used = false

    /** The lines of text on a page (0-based) that can be seen, in the order the file draws them. */
    fun lines(page: Int): List<EditableLine> = if (page in 0 until pageCount) read(page).lines.map { it.pub } else emptyList()

    private fun read(i: Int): PageData = pages[i] ?: PageData(makeLines(shows(i))).also { pages[i] = it }

    private fun node(page: Int): COSDictionary = doc.getPage(page).cosObject

    /** An entry of a page, or of the page tree above it for those that are inherited. */
    private fun inherited(page: Int, key: String): COSBase? {
        var at: COSDictionary? = node(page)
        for (i in 0 until 64) { val n = at ?: return null; n.get(key)?.let { return it }; at = n.dict("Parent") }
        return null
    }

    private fun font(resources: COSDictionary?, name: String): PdfFontInfo? {
        val dict = resources.dict("Font").dict(name) ?: return null
        return fonts.getOrPut(dict) { PdfFontInfo(dict) }
    }

    private fun shows(page: Int): List<Show> {
        val bytes = ByteArrayOutputStream()
        when (val c = node(page).get("Contents")) {
            is COSStream -> { c.content()?.let(bytes::write); bytes.write(10) }
            is COSArray -> for (i in 0 until c.size()) (c.getObject(i) as? COSStream)?.let { s -> s.content()?.let(bytes::write); bytes.write(10) }
            else -> {}
        }
        val out = ArrayList<Show>()
        walk(Stream(bytes.toByteArray(), inherited(page, "Resources") as? COSDictionary, doubleArrayOf(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)), "#000000", out, 0, emptyList())
        return out
    }

    private data class State(
        val ctm: Matrix, val color: String, val font: PdfFontInfo? = null, val fontName: String = "", val size: Double = 0.0, val tc: Double = 0.0, val tw: Double = 0.0,
        val th: Double = 1.0, val tl: Double = 0.0, val rise: Double = 0.0, val mode: Double = 0.0,
    )

    private fun walk(stream: Stream, color0: String, out: MutableList<Show>, depth: Int, outer: List<Label>) {
        var s = State(stream.base, color0)
        val stack = ArrayList<State>()
        var tm = doubleArrayOf(1.0, 0.0, 0.0, 1.0, 0.0, 0.0); var tlm = tm
        val marked = ArrayList<Label>()
        fun move(x: Double, y: Double) { tlm = mul(doubleArrayOf(1.0, 0.0, 0.0, 1.0, x, y), tlm); tm = tlm }
        fun hex(vararg c: Double) = "#" + c.joinToString("") { round(min(1.0, max(0.0, it)) * 255).toInt().toString(16).padStart(2, '0') }
        fun show(op: ContentOp, items: List<Operand>) {
            val font = s.font ?: return
            val sh = Show(stream, op, font, s.fontName, s.size, s.tc, s.tw, s.th, s.rise, mul(tm, s.ctm), s.color, (outer + marked).filter { it.dict != null })
            val unit = if (sh.unit == 0.0) 1.0 else sh.unit
            val dx = sh.m[0] / unit; val dy = sh.m[1] / unit
            val px = sh.m[2] * s.rise + sh.m[4]; val py = sh.m[3] * s.rise + sh.m[5]
            val along = px * dx + py * dy; val base = py * dx - px * dy
            var x = 0.0
            val n = font.bytesPerCode
            for (item in items) {
                item.number?.let { x -= it / 1000 * s.size * s.th }
                val b = (item as? Operand.Str)?.v ?: continue
                var i = 0
                while (i + n <= b.size) {
                    val code = if (n == 2) (b[i].toInt() and 255) * 256 + (b[i + 1].toInt() and 255) else b[i].toInt() and 255
                    font.seen.add(code)
                    val w = (font.width(code) * s.size + s.tc + (if (n == 1 && code == 32) s.tw else 0.0)) * s.th
                    sh.glyphs.add(Glyph(sh, code, b.copyOfRange(i, i + n), font.text(code), x, w, along + x * sh.unit, along + (x + w - s.tc * s.th) * sh.unit, base))
                    x += w
                    i += n
                }
            }
            sh.advance = x
            tm = mul(doubleArrayOf(1.0, 0.0, 0.0, 1.0, x, 0.0), tm)
            // invisible text (behind a scan) and clipping text are not what the reader sees
            if (sh.glyphs.isNotEmpty() && sh.unit != 0.0 && s.size != 0.0 && s.th > 0 && s.mode != 3.0 && s.mode < 7) out.add(sh)
        }
        for (op in stream.ops) {
            fun v(i: Int) = op.num(i)
            when (op.op) {
                "q" -> stack.add(s)
                "Q" -> s = stack.removeLastOrNull() ?: s
                "cm" -> s = s.copy(ctm = mul(DoubleArray(6, ::v), s.ctm))
                "BT" -> { tm = doubleArrayOf(1.0, 0.0, 0.0, 1.0, 0.0, 0.0); tlm = tm }
                "Tf" -> {
                    op.args.getOrNull(0).name?.let { s = s.copy(fontName = it, font = font(stream.resources, it)) }
                    s = s.copy(size = v(1))
                }
                // a font set through a graphics state has no resource name to come back to: leave such text alone
                "gs" -> op.args.getOrNull(0).name?.let { if (stream.resources.dict("ExtGState").dict(it).get("Font") != null) s = s.copy(font = null) }
                "Tc" -> s = s.copy(tc = v(0))
                "Tw" -> s = s.copy(tw = v(0))
                "Tz" -> s = s.copy(th = v(0) / 100)
                "TL" -> s = s.copy(tl = v(0))
                "Ts" -> s = s.copy(rise = v(0))
                "Tr" -> s = s.copy(mode = v(0))
                "Td" -> move(v(0), v(1))
                "TD" -> { s = s.copy(tl = -v(1)); move(v(0), v(1)) }
                "T*" -> move(0.0, -s.tl)
                "Tm" -> { tm = DoubleArray(6, ::v); tlm = tm }
                "Tj" -> show(op, op.args)
                "TJ" -> (op.args.getOrNull(0) as? Operand.Arr)?.let { show(op, it.v) }
                "'" -> { move(0.0, -s.tl); show(op, op.args) }
                "\"" -> { s = s.copy(tw = v(0), tc = v(1)); move(0.0, -s.tl); show(op, op.args.drop(2)) }
                "g" -> s = s.copy(color = hex(v(0), v(0), v(0)))
                "rg" -> s = s.copy(color = hex(v(0), v(1), v(2)))
                "k" -> { val k = 1 - v(3); s = s.copy(color = hex((1 - v(0)) * k, (1 - v(1)) * k, (1 - v(2)) * k)) }
                "cs" -> s = s.copy(color = "#000000")
                "sc", "scn" -> when (op.args.count { it is Operand.Num }) {
                    1 -> s = s.copy(color = hex(v(0), v(0), v(0)))
                    3 -> s = s.copy(color = hex(v(0), v(1), v(2)))
                }
                "BMC" -> marked.add(Label(stream, null))
                "BDC" -> marked.add(Label(stream, (op.args.getOrNull(1) as? Operand.Dict)?.takeIf { "ActualText" in it.v }))
                "EMC" -> marked.removeLastOrNull()
                "Do" -> {
                    val form = op.args.getOrNull(0).name?.let { stream.resources.dict("XObject").get(it) } as? COSStream
                    if (depth > 8 || form == null || form.nameOf("Subtype") != "Form") continue
                    val bytes = form.content() ?: continue
                    val matrix = form.array("Matrix")?.takeIf { it.size() == 6 }?.let { a -> DoubleArray(6) { a.get(it).toDouble() ?: 0.0 } }
                    walk(Stream(bytes, form.dict("Resources") ?: stream.resources, if (matrix == null) s.ctm else mul(matrix, s.ctm), stream, op, form), s.color, out, depth + 1, outer + marked)
                }
            }
        }
    }

    // --- lines ---

    private class Piece(val glyphs: MutableList<Glyph>, val dirX: Double, val dirY: Double, val base: Double, val height: Double, var order: Int) {
        fun joins(qx: Double, qy: Double, qb: Double, qh: Double, pos: Double): Boolean {
            val h = min(height, qh); val gap = pos - glyphs.last().end
            return abs(dirX - qx) < 0.01 && abs(dirY - qy) < 0.01 && abs(base - qb) < h * 0.1 && max(height, qh) < h * 1.6 && gap > -h * 0.5 && gap < h * 1.2
        }
    }

    private data class Cell(val x: Double, val y: Double, val code: Int)

    private fun makeLines(shows: List<Show>): List<Line> {
        applyLabels(shows)
        val pieces = ArrayList<Piece>()
        val grid = HashMap<Cell, MutableList<Glyph>>()
        for (s in shows) {
            val dx = s.m[0] / s.unit; val dy = s.m[1] / s.unit; val height = s.height
            var current: Piece? = null
            val last = pieces.lastOrNull()
            for (g in s.glyphs) {
                // drawn again on the same spot?
                if (!isSpace(g.text)) {
                    // + 0.0: no negative zero, which would be another key
                    val x = round(g.pos / 2) + 0.0; val y = round(g.base / 2) + 0.0
                    val twin = (-1..1).firstNotNullOfOrNull { cx -> (-1..1).firstNotNullOfOrNull { cy ->
                        grid[Cell(x + cx + 0.0, y + cy + 0.0, g.code)]?.firstOrNull { it.show !== s && it.show.font === s.font && abs(it.pos - g.pos) < height * 0.1 && abs(it.base - g.base) < height * 0.1 }
                    } }
                    if (twin != null) { twin.twins.add(g); continue }
                    grid.getOrPut(Cell(x, y, g.code)) { ArrayList() }.add(g)
                }
                val prev = current ?: last
                if (prev != null && prev.joins(dx, dy, g.base, height, g.pos)) { current = prev; prev.glyphs.add(g) }
                else { current = Piece(arrayListOf(g), dx, dy, g.base, height, pieces.size); pieces.add(current) }
            }
        }
        // pieces drawn out of order: join what follows on the same baseline
        val rows = pieces.filter { p -> p.glyphs.any { !isSpace(it.text) } }
            .sortedWith(compareBy<Piece> { round(it.dirX * 100) + 0.0 }.thenBy { round(it.dirY * 100) + 0.0 }.thenBy { it.base + 0.0 })
        val sorted = ArrayList<Piece>()
        var i = 0
        while (i < rows.size) {
            var to = i + 1
            while (to < rows.size && abs(rows[to].dirX - rows[i].dirX) < 0.01 && abs(rows[to].base - rows[to - 1].base) < 0.5) to++
            sorted += rows.subList(i, to).sortedBy { it.glyphs[0].pos + 0.0 }
            i = to
        }
        val joined = ArrayList<Piece>()
        for (p in sorted) {
            val prev = joined.lastOrNull()
            if (prev != null && prev.joins(p.dirX, p.dirY, p.base, p.height, p.glyphs[0].pos)) { prev.glyphs.addAll(p.glyphs); prev.order = min(prev.order, p.order) } else joined.add(p)
        }
        return joined.sortedBy { it.order }.mapIndexed { id, p -> finish(p, id) }
    }

    private fun finish(p: Piece, id: Int): Line {
        val glyphs = p.glyphs.dropLastWhile { isSpace(it.text) }.dropWhile { isSpace(it.text) }
        val items = ArrayList<Item>()
        for ((i, g) in glyphs.withIndex()) {
            if (i > 0) {
                val q = glyphs[i - 1]
                if (g.pos - q.end > p.height * 0.15 && !isSpace(q.text) && !isSpace(g.text) && g.text != "") items.add(Item(null, " ", q.end, g.pos))
            }
            items.add(Item(g))
        }
        val text = items.joinToString("") { it.text }
        val first = glyphs.first(); val last = glyphs.last(); val font = first.show.font; val m = first.show.m
        // text drawn upside down (a flipped page) has its upper side the other way
        val flip = if (m[0] * m[3] - m[1] * m[2] < 0) -1 else 1
        fun point(along: Double, up: Double) = PdfPoint(along * p.dirX - (p.base + up * p.height * flip) * p.dirY, along * p.dirY + (p.base + up * p.height * flip) * p.dirX)
        val chars = text.points()
        // such codes come from broken ToUnicode maps
        val strange = glyphs.count { g -> g.text?.any { it == '\uFFFD' || it.code <= 8 } ?: true }
        val locked = when {
            chars.any(::isRightToLeft) -> EditableLine.Lock.RIGHT_TO_LEFT
            glyphs.any { it.show.font.unsupported && !it.labelled } || strange > glyphs.size * 0.3 || (strange > 0 && isComplex(text)) ||
                (glyphs.any { it.show.font.guessed && !it.labelled } && chars.count { isWordOrSpace(it) } < chars.size * 0.7) -> EditableLine.Lock.UNREADABLE
            else -> null
        }
        return Line(items, p.dirX, p.dirY, p.base, p.height, EditableLine(
            id, text, listOf(point(first.pos, -0.22), point(last.end, -0.22), point(last.end, 0.85), point(first.pos, 0.85)),
            p.height, font.name, font.family, font.bold, font.italic, first.show.color, locked,
        ))
    }

    // --- editing ---

    /** A code of [font] that writes [ch] and is certain to have a glyph. */
    private fun code(font: PdfFontInfo, ch: String): Int? {
        val codes = font.codes(ch)
        if (codes.isEmpty()) return null
        codes.firstOrNull { it in font.seen }?.let { return it }
        if (font.complete) codes.firstOrNull { font.width(it) > 0 }?.let { return it }
        // a subset font has only the characters the document uses: look for this one on the other pages
        for (i in 0 until min(pageCount, 300)) if (pages[i] == null) { read(i); codes.firstOrNull { it in font.seen }?.let { return it } }
        return null
    }

    private data class Draw(
        /** where it starts: along the line (from the start of the new text), or in text space */ val x: Double, val hex: String,
        /** natural advance in text space before horizontal scaling */ val advance: Double,
        /** resource name, or null for the operator's own font */ val font: String? = null, val squeeze: Boolean = true,
    )
    private class Word(val x: Double, val text: String, val name: String)

    /**
     * Replaces the text of line [id] (from [lines]) in the document. [was] guards against editing another line than the one that
     * was shown. An empty text removes the line. The session can't be used afterwards.
     */
    fun replace(page: Int, id: Int, was: String, now: String): TextEditResult {
        val line = (if (used || page !in 0 until pageCount) null else read(page).lines.getOrNull(id))?.takeIf { it.pub.text == was } ?: throw EditTextException(Reason.CHANGED)
        val all = read(page).lines
        if (line.pub.locked != null) throw EditTextException(Reason.NOT_EDITABLE)
        if (now.any { it == '\n' || it == '\r' || it == '\u2028' || it == '\u2029' }) throw EditTextException(Reason.LINE_BREAK)
        val text = Normalizer.normalize(now, Normalizer.Form.NFC).replace('\t', ' ').filter { it.code >= 32 && it.code != 127 }
        text.points().firstOrNull(::isRightToLeft)?.let { throw EditTextException(Reason.NO_FONT, string(it)) }
        used = true

        val items = line.items
        var from = 0; var to = items.size; var a = 0; var b = text.length
        // a glyph that reads as nothing (a mark drawn apart from its letter) belongs to the glyph before it
        while (from < to && a + items[from].text.length <= b && text.startsWith(items[from].text, a)) a += items[from++].text.length
        while (to > from && b - items[to - 1].text.length >= a && text.startsWith(items[to - 1].text, b - items[to - 1].text.length)) b -= items[--to].text.length
        while (to < items.size && items[to].text.isEmpty()) to++

        // where the new characters go: into the operator of the first glyph they replace, or of the one before
        fun findAnchor(): Glyph {
            // not into a labelled word that stays: its label would no longer be true
            fun free(i: Item) = i.g != null && i.g.show.labels.isEmpty()
            val before = items.subList(0, from); val after = items.subList(from, items.size)
            return (items.subList(from, to).firstOrNull { it.g != null && !it.isSpace } ?: before.lastOrNull(::free) ?: after.firstOrNull(::free)
                ?: before.lastOrNull { it.g != null } ?: after.first { it.g != null }).g!!
        }
        var anchor = findAnchor()
        val changed = text.substring(a, b)
        val inFont = changed.points().all { it == 32 || code(anchor.show.font, string(it)) != null }
        if (!inFont || isComplex(changed) || isComplex(items.subList(from, to).joinToString("") { it.text })) {
            // another font, or letters that join: replace whole words, so that no word is written in two fonts
            while (from > 0 && !items[from - 1].isSpace) a -= items[--from].text.length
            while (to < items.size && !items[to].isSpace) b += items[to++].text.length
            anchor = findAnchor()
        }

        // measure
        val sh = anchor.show
        val spaces = (1 until items.size - 1).filter { items[it].isSpace }.mapNotNull { i ->
            val p = items[i - 1]; val q = items[i + 1]
            if (p.g != null && q.g != null && !p.isSpace && !q.isSpace) q.pos - p.end else null
        }
        val space = if (spaces.isEmpty()) 0.0 else spaces.fold(0.0) { s, v -> s + v } / spaces.size
        val added = AddedFonts(sh.stream)
        val draws = ArrayList<Draw>(); val words = ArrayList<Word>()
        val width = layOut(text.substring(a, b), sh, space, added, draws, words)
        val lineStart = line.start; val lineEnd = line.end
        val m0 = if (from < to) items[from].pos else if (from > 0) items[from - 1].end else lineStart
        val shift = m0 + width - if (from < to) items[to - 1].end else m0
        val newEnd = if (to < items.size) lineEnd + shift else m0 + width
        val limit = max(lineEnd, room(page, all, id))
        var narrow = 1.0
        if (newEnd > limit + 0.01) {
            narrow = (limit - lineStart) / (newEnd - lineStart)
            if (narrow < NARROWEST) throw EditTextException(Reason.TOO_LONG)
        }
        fun place(p: Double) = lineStart + (p - lineStart) * narrow

        // the new place of every glyph of the line; null: removed
        val target = IdentityHashMap<Glyph, Double?>()
        val affected = LinkedHashSet<Show>()
        fun aim(g: Glyph, at: Double?) { target[g] = at; affected.add(g.show) }
        for ((i, item) in items.withIndex()) {
            val g = item.g ?: continue
            val at = if (i < from) place(g.pos) else if (i < to) null else place(g.pos + shift)
            aim(g, at)
            for (t in g.twins) aim(t, at?.plus(t.pos - g.pos))
        }
        val into = IdentityHashMap<Show, MutableList<Double>>()
        if (draws.isNotEmpty() || words.isNotEmpty())
            for (g in listOf(anchor) + anchor.twins.filter { it.show.stream === sh.stream && it.show.font === sh.font && it.show.size == sh.size })
                into.getOrPut(g.show) { ArrayList() }.add(place(m0) + if (g === anchor) 0.0 else g.pos - anchor.pos)

        // rewrite the operators
        val edits = LinkedHashMap<Stream, MutableList<Edit>>()
        fun edit(s: Stream, e: Edit) { edits.getOrPut(s) { ArrayList() }.add(e) }
        val stale = HashSet<Operand.Dict>()
        for (show in affected) {
            val starts = into[show].orEmpty()
            val moved = show.glyphs.any { g -> g in target && target[g].let { it == null || abs(it - g.pos) > 1e-6 } }
            if (!moved && narrow == 1.0 && starts.isEmpty()) continue
            edit(show.stream, Edit(show.op.start, show.op.end, write(show, target, draws, starts, narrow)))
            // a label stays true when its glyphs only moved
            if (starts.isEmpty() && show.glyphs.none { it in target && target[it] == null }) continue
            for (label in show.labels) {
                val at = label.dict?.takeIf(stale::add)?.at?.get("ActualText") ?: continue
                edit(label.stream, Edit(at.first, at.last + 1, ""))
            }
        }
        if (words.isNotEmpty()) {
            // words drawn with a font of the device are forms, which can't stand inside a text object: they follow the content
            val back = inverse(sh.stream.base) ?: throw EditTextException(Reason.NOT_EDITABLE)
            val origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit
            val tail = StringBuilder("\nQ")
            for (w in words) {
                val z = sh.size / WordDrawer.SIZE; val x = (place(m0) + w.x * narrow - origin) / sh.unit
                val m = mul(mul(doubleArrayOf(z * sh.th * narrow, 0.0, 0.0, z, x, sh.rise), sh.m), back)
                tail.append("\nq ${m.joinToString(" ") { decimal(it, 8) }} cm /Span <</ActualText ${textHex(w.text)}>> BDC /${w.name} Do EMC Q")
            }
            edit(sh.stream, Edit(0, 0, "q"))
            edit(sh.stream, Edit(sh.stream.bytes.size, sh.stream.bytes.size, tail.toString()))
        }
        write(page, edits, added)
        return TextEditResult(added.substitute, narrow)
    }

    /** How far along its direction a line may reach: up to the text next to it, or a right margin like the left one. */
    private fun room(page: Int, lines: List<Line>, id: Int): Double {
        val line = lines[id]
        val r = ((inherited(page, "CropBox") ?: inherited(page, "MediaBox")) as? COSArray)?.takeIf { it.size() == 4 }?.let { a -> DoubleArray(4) { a.get(it).toDouble() ?: 0.0 } }
            ?: doubleArrayOf(0.0, 0.0, 612.0, 792.0)
        val side = listOf(r[0] to r[1], r[2] to r[1], r[0] to r[3], r[2] to r[3]).map { (x, y) -> x * line.dirX + y * line.dirY }
        val low = side.min(); val high = side.max()
        val same = lines.filter { abs(it.dirX - line.dirX) < 0.01 && abs(it.dirY - line.dirY) < 0.01 }
        val margin = max(0.0, same.minOf { it.start } - low)
        var limit = max(high - margin, same.map { it.end }.filter { it <= high }.maxOrNull() ?: Double.NEGATIVE_INFINITY)
        for (l in same) if (l !== line && l.start >= line.end - 0.01 && l.base < line.base + line.height * 0.9 && l.base + l.height * 0.9 > line.base) limit = min(limit, l.start - line.height * 0.5)
        return limit
    }

    /** Lays out new text from position 0 along the line, in user space, and returns its width. */
    private fun layOut(text: String, sh: Show, space: Double, added: AddedFonts, draws: MutableList<Draw>, words: MutableList<Word>): Double {
        var x = 0.0
        val k = sh.th * sh.unit; val font = sh.font
        val blank = if (' ' in text) code(font, " ") else null
        fun hex(c: Int) = "<" + c.toString(16).padStart(font.bytesPerCode * 2, '0') + ">"
        // word by word: a word with a character the font lacks is written in the other font as a whole
        for ((i, word) in text.split(' ').withIndex()) {
            if (i > 0) {
                val natural = if (blank != null) font.width(blank) * sh.size + sh.tc + (if (font.bytesPerCode == 1 && blank == 32) sh.tw else 0.0) else 0.25 * sh.size
                if (blank != null) draws.add(Draw(x, hex(blank), natural))
                x += if (space > 0) space + sh.tc * k else natural * k
            }
            if (word.isEmpty()) continue
            val points = word.points(); val codes = points.map { code(font, string(it)) }
            if (!isComplex(word) && null !in codes) {
                for (c in codes) {
                    val advance = font.width(c!!) * sh.size + sh.tc
                    draws.add(Draw(x, hex(c), advance))
                    x += advance * k
                }
            } else if (!isComplex(word) && StandardFonts.covers(word)) {
                val standard = StandardFonts.name(font.family, font.bold, font.italic); val name = added.standard(standard)
                for (c in points) {
                    val advance = StandardFonts.width(string(c), standard) * sh.size + sh.tc
                    draws.add(Draw(x, "<" + "%02X".format(StandardFonts.glyphs.getValue(c).code) + ">", advance, name))
                    x += advance * k
                }
            } else {
                val w = (drawer ?: throw EditTextException(Reason.NO_FONT, points.filter { it !in StandardFonts.glyphs }.ifEmpty { points }.distinct().joinToString("") { string(it) }))
                    .draw(word, font.family, font.bold, font.italic, sh.color)
                words.add(Word(x, word, added.drawn(w)))
                x += (w.width / WordDrawer.SIZE * sh.size + sh.tc) * k
            }
        }
        if ((draws.isNotEmpty() || words.isNotEmpty()) && !isSpace(text.takeLast(1))) x -= sh.tc * k // spacing after the last character is not part of the line
        return x
    }

    // --- writing ---

    /** The operator with its glyphs at their new places. It ends where the original ended. */
    private fun write(sh: Show, target: Map<Glyph, Double?>, draws: List<Draw>, starts: List<Double>, narrow: Double): String {
        val origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit
        fun local(pos: Double) = (pos - origin) / sh.unit
        val all = ArrayList<Draw>()
        for (g in sh.glyphs) {
            val t = target[g]
            if (t == null && g in target) continue
            all.add(Draw(local(t ?: g.pos), "<" + g.raw.joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') } + ">", g.w / sh.th, squeeze = t != null))
        }
        for (from in starts) for (d in draws) all.add(d.copy(x = local(from + d.x * narrow)))
        val sign = if (sh.unit < 0) -1 else 1
        all.sortBy { it.x * sign + 0.0 }

        val out = StringBuilder(); val arr = StringBuilder()
        var font: String? = null; var th = sh.th; var x = 0.0
        fun flush() { if (arr.isNotEmpty()) { out.append("[$arr] TJ "); arr.setLength(0) } }
        fun gap(to: Double) {
            val n = -((to - x) * 1000) / (sh.size * th)
            if (abs(n) > 0.05) { arr.append(decimal(n)).append(' '); x -= round(n * 1e4) / 1e4 / 1000 * sh.size * th }
        }
        fun state(nextFont: String?, nextTh: Double) {
            if (nextFont != font) { flush(); out.append("/${nextFont ?: escaped(sh.fontName)} ${decimal(sh.size)} Tf "); font = nextFont }
            if (nextTh != th) { flush(); out.append("${decimal(nextTh * 100)} Tz "); th = nextTh }
        }
        for (d in all) {
            state(d.font, if (d.squeeze) sh.th * narrow else sh.th)
            gap(d.x)
            arr.append(d.hex)
            x += d.advance * th
        }
        state(null, sh.th)
        gap(sh.advance)
        flush()
        val before = when (sh.op.op) { "'" -> "T* "; "\"" -> "${decimal(sh.op.num(0))} Tw ${decimal(sh.op.num(1))} Tc T* "; else -> "" }
        return before + out.toString().trimEnd().ifEmpty { "[] TJ" }
    }

    private fun write(page: Int, all: LinkedHashMap<Stream, MutableList<Edit>>, added: AddedFonts) {
        // deepest forms first: a changed form is written as a copy, which its parent then draws instead of the original
        val renames = HashMap<Stream, LinkedHashMap<String, COSBase>>()
        while (all.isNotEmpty()) {
            val stream = all.keys.maxByOrNull { it.depth }!!
            val bytes = ContentParser.splice(stream.bytes, all.remove(stream)!!)
            val own = stream === added.stream
            val resources = extended(stream.resources, if (own) added.fonts else emptyMap(), renames[stream].orEmpty() + if (own) added.forms else emptyMap())
            val out = doc.document.createCOSStream()
            stream.form?.let { f -> for ((k, v) in f.entrySet()) if (k != COSName.FILTER && k != COSName.DECODE_PARMS && k != COSName.LENGTH) out.setItem(k, v) }
            out.createOutputStream(COSName.FLATE_DECODE).use { it.write(bytes) }
            val parent = stream.parent
            if (parent == null) {
                val node = node(page)
                node.setItem(COSName.CONTENTS, out)
                if (resources != null) node.setItem(COSName.RESOURCES, resources)
                continue
            }
            if (resources != null) out.setItem(COSName.RESOURCES, resources)
            val names = renames.getOrPut(parent) { LinkedHashMap() }
            val taken = parent.resources.dict("XObject")
            var k = names.size
            while (taken.get("PSX$k") != null) k++
            names["PSX$k"] = out
            all.getOrPut(parent) { ArrayList() }.add(Edit(stream.via!!.start, stream.via.end, "/PSX$k Do"))
        }
    }

    /** The resources with entries added, as a copy: the original may be shared with other pages. */
    private fun extended(resources: COSDictionary?, fonts: Map<String, COSBase>, forms: Map<String, COSBase>): COSDictionary? {
        if (fonts.isEmpty() && forms.isEmpty()) return null
        val out = if (resources == null) COSDictionary() else COSDictionary(resources)
        for ((kind, add) in listOf("Font" to fonts, "XObject" to forms)) if (add.isNotEmpty())
            out.setItem(COSName.getPDFName(kind), (resources.dict(kind)?.let { COSDictionary(it) } ?: COSDictionary()).apply { add.forEach { (n, v) -> setItem(COSName.getPDFName(n), v) } })
        return out
    }

    /** Fonts and drawn words added for characters the line's own font lacks. */
    private class AddedFonts(val stream: Stream) {
        val fonts = LinkedHashMap<String, COSBase>()
        val forms = LinkedHashMap<String, COSBase>()
        private val names = LinkedHashSet<String>()
        private val standards = HashMap<String, String>()

        val substitute: String? get() = if (names.isEmpty()) null else names.joinToString(", ")

        private fun free(prefix: String, kind: String, mine: Map<String, COSBase>): String {
            val taken = stream.resources.dict(kind)
            var i = mine.size
            while (taken.get("$prefix$i") != null || "$prefix$i" in mine) i++
            return "$prefix$i"
        }

        fun standard(font: String): String = standards.getOrPut(font) {
            names.add(font)
            free("PSE", "Font", fonts).also {
                // an object of its own, as fonts have to be
                fonts[it] = COSObject(COSDictionary().apply {
                    setName(COSName.TYPE, "Font"); setName(COSName.SUBTYPE, "Type1"); setName(COSName.BASE_FONT, font); setName(COSName.ENCODING, "WinAnsiEncoding")
                })
            }
        }

        fun drawn(w: WordDrawer.Word): String {
            names.add(w.font)
            return free("PSW", "XObject", forms).also { forms[it] = w.form }
        }
    }

    companion object {
        /** Text narrower than this share of its natural width is no longer accepted. */
        private const val NARROWEST = 0.8

        private fun isWhite(c: Int) = c in 9..13 || c == 32 || c == 0xA0 || c == 0x1680 || c in 0x2000..0x200A || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF
        private fun isSpace(s: String?) = !s.isNullOrEmpty() && s.all { isWhite(it.code) }

        private fun isMark(c: Int) = Character.getType(c).toByte().let { it == Character.NON_SPACING_MARK || it == Character.COMBINING_SPACING_MARK || it == Character.ENCLOSING_MARK }
        /** Devanagari, or letters with marks: they join or move when drawn. */
        private fun isComplex(s: String) = s.points().any { (it in 0x900..0x97F && it != 0x964 && it != 0x965) || it in 0xA8E0..0xA8FF || it in 0x11B00..0x11B09 || isMark(it) }

        private fun isWordOrSpace(c: Int) = isWhite(c) || Character.isLetter(c) || Character.getType(c).toByte().let { it == Character.DECIMAL_DIGIT_NUMBER || it == Character.LETTER_NUMBER || it == Character.OTHER_NUMBER }

        private fun isRightToLeft(c: Int): Boolean {
            if (c in 0x660..0x669 || c in 0x6F0..0x6F9) return false
            if (!(c in 0x590..0x8FF || c == 0x200F || c in 0xFB1D..0xFDFF || c in 0xFE70..0xFEFE || c in 0x10800..0x10FFF || c in 0x1E800..0x1EFFF)) return false
            return Character.isLetter(c) || Character.getType(c).toByte().let { it == Character.OTHER_PUNCTUATION || it == Character.FORMAT }
        }

        private fun textHex(s: String) = "<FEFF" + s.map { "%04X".format(it.code) }.joinToString("") + ">"

        private fun escaped(name: String) = name.toByteArray().joinToString("") { b ->
            val c = b.toInt() and 255
            if (c in 48..57 || c in 65..90 || c in 97..122 || c.toChar() in "_.+-*") c.toChar().toString() else "#" + c.toString(16).padStart(2, '0')
        }

        private fun labelText(o: Operand?): String {
            val b = (o as? Operand.Str)?.v ?: return ""
            return if (b.size >= 2 && b[0] == 0xFE.toByte() && b[1] == 0xFF.toByte()) String(b, 2, (b.size - 2) / 2 * 2, Charsets.UTF_16BE) else String(b, Charsets.ISO_8859_1)
        }

        /** See applyLabels in editText.ts: an /ActualText says how glyphs read that the font leaves unnamed. */
        private fun applyLabels(shows: List<Show>) {
            val within = LinkedHashMap<Operand.Dict, MutableList<Glyph>>()
            for (show in shows) for (l in show.labels) within.getOrPut(l.dict!!) { ArrayList() }.addAll(show.glyphs)
            // as the font reads them, before any label is used
            val texts = within.mapValues { (_, glyphs) -> glyphs.joinToString("") { it.text ?: "" } }
            for ((dict, glyphs) in within) {
                val text = texts.getValue(dict); val label = labelText(dict.v["ActualText"])
                val radical = text.any { it in '\u2E80'..'\u2FDF' } // look-alikes of Chinese characters that some programs name instead
                // a label inside a label that was used already says nothing new
                if (label.isEmpty() || glyphs.isEmpty() || glyphs.any { it.labelled } || !(glyphs.any { it.text == null } || (text != label && (isComplex(label) || radical)))) continue
                if (text == label) { for (g in glyphs) if (g.text == null) g.text = ""; continue }
                // one word at a time: a label that spans lines or words can't be told apart
                val first = glyphs[0]; val height = first.show.height
                if (label.any { isWhite(it.code) } || glyphs.any { abs(it.base - first.base) > height * 0.6 }) continue
                for ((i, g) in glyphs.withIndex()) { g.text = if (i == 0) label else ""; g.labelled = true }
            }
        }
    }
}
