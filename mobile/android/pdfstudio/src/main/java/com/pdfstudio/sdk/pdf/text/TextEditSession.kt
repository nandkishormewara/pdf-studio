package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.EditTextException.Reason
import com.pdfstudio.sdk.EditableBlock
import com.pdfstudio.sdk.EditableLine
import com.pdfstudio.sdk.FontFamilyKind
import com.pdfstudio.sdk.PdfPoint
import com.pdfstudio.sdk.TextEditResult
import com.pdfstudio.sdk.TextLook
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

    /** All of [word] goes one way, given by [rtl]. @throws EditTextException with NO_FONT when no font has the characters. */
    fun draw(word: String, rtl: Boolean, family: FontFamilyKind, bold: Boolean, italic: Boolean, color: String): Word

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
 * Editing the text that is already in a PDF: a line, or a paragraph whose words then go into lines anew. The same steps as the
 * web's editText.ts, which explains them; both write the same page content (mobile/shared/edit-text.json, edit-paragraph.json,
 * edit-rtl.json).
 *
 * 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
 * 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
 * 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew, in the
 *    same font when it has the characters, otherwise as whole words in a standard font of the same kind. Words the standard
 *    fonts can't write are drawn by the [WordDrawer] with the device's fonts.
 * 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and leaves
 *    the text position as it was, so nothing else on the page moves. All other bytes stay the same.
 *
 * In a paragraph the unit is a word. Words that stay the same keep their glyphs, wherever they go: a glyph moves to another line
 * with the text rise, so it never leaves its operator. See [TextFlow] for what makes a paragraph and how it wraps.
 *
 * A line with right-to-left text is always edited word by word. Its places are counted from the right edge (as negative numbers),
 * so that the same rules wrap it. See [TextDirection] for the order of its letters.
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
        /** it holds a word drawn by an earlier edit, which belongs to the text around it */
        val drawn = parent != null && via!!.args.getOrNull(0).name.orEmpty().startsWith(DRAWN)
        val home: Stream = if (drawn) parent!!.home else this
    }

    /** Marked content; [dict] is there when it has an /ActualText. */
    private class Label(val stream: Stream, val dict: Operand.Dict?)

    /** A text-showing operator. */
    private class Show(
        val stream: Stream, val op: ContentOp, val font: PdfFontInfo, val fontName: String, val size: Double, val tc: Double, val tw: Double,
        /** horizontal scaling, 1 = 100% */ val th: Double, val rise: Double, /** text space to user space at the start of the operator */ val m: Matrix,
        val color: String, /** the operators that set its colour */ val paint: String, /** marked content around it that says with /ActualText how it reads */ val labels: List<Label>,
    ) {
        val glyphs = ArrayList<Glyph>()
        /** total advance in text space */
        var advance = 0.0
        /** user space length of one unit of advance; negative with a negative font size, which writes the other way */
        val unit = hypot(m[0], m[1]) * if (size < 0) -1 else 1
        val height get() = abs(size) * hypot(m[2], m[3])
        /** where the operator starts, along the line */
        val origin get() = glyphs[0].pos - glyphs[0].x * unit
    }

    private class Glyph(
        val show: Show, val code: Int, val raw: ByteArray, var text: String?,
        /** advance from the start of the operator, and of the glyph itself, in text space */ val x: Double, val w: Double,
        /** along and across the text direction in user space */ val pos: Double, val end: Double, val base: Double,
    ) {
        /** [text] comes from an /ActualText instead of the font */
        var labelled = false
        /** right-to-left text: the letter that this mark, or this part of a word, goes with */
        var head: Glyph? = null
        /** the same glyph drawn again on (nearly) the same place, as some programs do for bold or shadowed text */
        val twins = ArrayList<Glyph>()
        val all get() = listOf(this) + twins
        val hex get() = "<" + raw.joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') } + ">"
    }

    /** One unit of a line: a glyph, or a space that is only a gap. */
    private class Item(val g: Glyph?, val text: String, val pos: Double, val end: Double) {
        constructor(g: Glyph) : this(g, g.text ?: "\uFFFD", g.pos, g.end)
        val isSpace = isSpace(text)
    }

    private class Line(
        val items: List<Item>, val dirX: Double, val dirY: Double, val base: Double, val height: Double, var pub: EditableLine,
        /** with right-to-left text: its letters in reading order, made of [items] */ var reading: TextDirection.Reading?,
    ) {
        // with right-to-left text the outer glyph can be a mark, and a word wider than its first glyph
        val start = if (reading != null) items.minOf { it.pos } else items.first().pos
        val end = if (reading != null) items.maxOf { it.end } else items.last().end
        /** the ends, counted in the direction the line is read */
        val from get() = if (pub.rtl) -end else start
        val to get() = if (pub.rtl) -start else end
        val home get() = items.first { it.g != null }.g!!.show.stream.home
        /** -1 for text on a flipped page, whose lines go the other way */
        val up = items.first { it.g != null }.g!!.show.m.let { m -> if (m[0] * m[3] - m[1] * m[2] < 0) -1 else 1 }

        /** What the line would cover in user space with another place and height. */
        fun area(start: Double = this.start, end: Double = this.end, base: Double = this.base, height: Double = this.height): Area =
            Area.around(listOf(start, end).flatMap { x -> listOf(base - 0.2 * height * up, base + 0.75 * height * up).map { y -> PdfPoint(x * dirX - y * dirY, x * dirY + y * dirX) } })
    }

    private class Block(val pub: EditableBlock, val shape: TextFlow.Shape)

    private class Area(val x0: Double, val y0: Double, val x1: Double, val y1: Double) {
        fun inside(b: Area) = x0 >= b.x0 - 0.5 && y0 >= b.y0 - 0.5 && x1 <= b.x1 + 0.5 && y1 <= b.y1 + 0.5
        fun overlaps(b: Area) = x0 < b.x1 - 0.2 && b.x0 < x1 - 0.2 && y0 < b.y1 && b.y0 < y1

        companion object {
            fun around(l: List<PdfPoint>) = Area(l.minOf { it.x }, l.minOf { it.y }, l.maxOf { it.x }, l.maxOf { it.y })
            fun union(l: List<Area>) = Area(l.minOf { it.x0 }, l.minOf { it.y0 }, l.maxOf { it.x1 }, l.maxOf { it.y1 })
        }
    }

    private class PageData(
        val shows: List<Show>, val lines: List<Line>, val blocks: List<Block>, /** around each picture and drawing, in user space */ val drawn: List<Area>,
        /** fonts that name a bracket in right-to-left text by what is meant (true) or by what is seen */ val brackets: Map<PdfFontInfo, Boolean>,
    )

    private val pageCount = doc.numberOfPages
    private val pages = arrayOfNulls<PageData>(pageCount)
    private val fonts = IdentityHashMap<COSDictionary, PdfFontInfo>()
    private var used = false

    /** The lines of text on a page (0-based) that can be seen, in the order the file draws them. */
    fun lines(page: Int): List<EditableLine> = if (page in 0 until pageCount) read(page).lines.map { it.pub } else emptyList()

    /** The paragraphs of a page, and the lines that belong to none. */
    fun blocks(page: Int): List<EditableBlock> = if (page in 0 until pageCount) read(page).blocks.map { it.pub } else emptyList()

    private fun read(i: Int): PageData = pages[i] ?: run {
        val drawn = ArrayList<Area>()
        val shows = shows(i, drawn); val lines = makeLines(shows)
        PageData(shows, lines, makeBlocks(lines), drawn, bracketNames(lines))
    }.also { pages[i] = it }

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

    private fun shows(page: Int, drawn: MutableList<Area>): List<Show> {
        val bytes = ByteArrayOutputStream()
        when (val c = node(page).get("Contents")) {
            is COSStream -> { c.content()?.let(bytes::write); bytes.write(10) }
            is COSArray -> for (i in 0 until c.size()) (c.getObject(i) as? COSStream)?.let { s -> s.content()?.let(bytes::write); bytes.write(10) }
            else -> {}
        }
        val out = ArrayList<Show>()
        walk(Stream(bytes.toByteArray(), inherited(page, "Resources") as? COSDictionary, doubleArrayOf(1.0, 0.0, 0.0, 1.0, 0.0, 0.0)), "#000000", "0 g", out, 0, emptyList(), drawn)
        return out
    }

    private data class State(
        val ctm: Matrix, val color: String, val paint: String, val font: PdfFontInfo? = null, val fontName: String = "", val size: Double = 0.0, val tc: Double = 0.0, val tw: Double = 0.0,
        val th: Double = 1.0, val tl: Double = 0.0, val rise: Double = 0.0, val mode: Double = 0.0, val space: String = "",
    )

    private fun walk(stream: Stream, color0: String, paint0: String, out: MutableList<Show>, depth: Int, outer: List<Label>, drawn: MutableList<Area>) {
        var s = State(stream.base, color0, paint0)
        val stack = ArrayList<State>()
        var tm = doubleArrayOf(1.0, 0.0, 0.0, 1.0, 0.0, 0.0); var tlm = tm
        val marked = ArrayList<Label>()
        val path = ArrayList<PdfPoint>()
        fun at(x: Double, y: Double) = s.ctm.let { PdfPoint(it[0] * x + it[2] * y + it[4], it[1] * x + it[3] * y + it[5]) }
        fun square() = drawn.add(Area.around(listOf(at(0.0, 0.0), at(1.0, 0.0), at(0.0, 1.0), at(1.0, 1.0))))
        fun move(x: Double, y: Double) { tlm = mul(doubleArrayOf(1.0, 0.0, 0.0, 1.0, x, y), tlm); tm = tlm }
        fun hex(vararg c: Double) = "#" + c.joinToString("") { round(min(1.0, max(0.0, it)) * 255).toInt().toString(16).padStart(2, '0') }
        fun show(op: ContentOp, items: List<Operand>) {
            val font = s.font ?: return
            val sh = Show(stream, op, font, s.fontName, s.size, s.tc, s.tw, s.th, s.rise, mul(tm, s.ctm), s.color, s.paint, (outer + marked).filter { it.dict != null })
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
            fun written() = String(stream.bytes, op.start, op.end - op.start, Charsets.ISO_8859_1)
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
                "g" -> s = s.copy(paint = written(), color = hex(v(0), v(0), v(0)))
                "rg" -> s = s.copy(paint = written(), color = hex(v(0), v(1), v(2)))
                "k" -> { val k = 1 - v(3); s = s.copy(paint = written(), color = hex((1 - v(0)) * k, (1 - v(1)) * k, (1 - v(2)) * k)) }
                "cs" -> s = written().let { s.copy(paint = it, space = it, color = "#000000") }
                "sc", "scn" -> {
                    s = s.copy(paint = "${s.space} ${written()}")
                    when (op.args.count { it is Operand.Num }) {
                        1 -> s = s.copy(color = hex(v(0), v(0), v(0)))
                        3 -> s = s.copy(color = hex(v(0), v(1), v(2)))
                    }
                }
                "m", "l" -> path += at(v(0), v(1))
                "c" -> { path += at(v(0), v(1)); path += at(v(2), v(3)); path += at(v(4), v(5)) }
                "v", "y" -> { path += at(v(0), v(1)); path += at(v(2), v(3)) }
                "re" -> for (x in 0..1) for (y in 0..1) path += at(v(0) + x * v(2), v(1) + y * v(3))
                "S", "s", "f", "F", "f*", "B", "B*", "b", "b*" -> { if (path.isNotEmpty()) drawn.add(Area.around(path)); path.clear() }
                "n" -> path.clear()
                "BI", "EI" -> square()
                "BMC" -> marked.add(Label(stream, null))
                "BDC" -> marked.add(Label(stream, (op.args.getOrNull(1) as? Operand.Dict)?.takeIf { "ActualText" in it.v }))
                "EMC" -> marked.removeLastOrNull()
                "Do" -> {
                    val form = op.args.getOrNull(0).name?.let { stream.resources.dict("XObject").get(it) } as? COSStream
                    if (form?.nameOf("Subtype") == "Image") square()
                    if (depth > 8 || form == null || form.nameOf("Subtype") != "Form") continue
                    val bytes = form.content() ?: continue
                    val matrix = form.array("Matrix")?.takeIf { it.size() == 6 }?.let { a -> DoubleArray(6) { a.get(it).toDouble() ?: 0.0 } }
                    walk(Stream(bytes, form.dict("Resources") ?: stream.resources, if (matrix == null) s.ctm else mul(matrix, s.ctm), stream, op, form), s.color, if (PLAIN_PAINT.containsMatchIn(s.paint)) s.paint else rgb(s.color), out, depth + 1, outer + marked, drawn)
                }
            }
        }
    }

    // --- lines ---

    private class Piece(val glyphs: MutableList<Glyph>, val dirX: Double, val dirY: Double, val base: Double, val height: Double, var order: Int, val marks: Map<Glyph, List<Glyph>>) {
        private fun alike(qx: Double, qy: Double, qb: Double, qh: Double) =
            abs(dirX - qx) < 0.01 && abs(dirY - qy) < 0.01 && min(height, qh).let { h -> abs(base - qb) < h * 0.1 && max(height, qh) < h * 1.6 }

        /** Takes in a word drawn by an earlier edit, which comes after the text it stands in. */
        fun takes(p: Piece): Boolean {
            val at = p.glyphs[0].pos
            if (!p.glyphs.all { it.show.stream.drawn } || at > glyphs.last().end || !alike(p.dirX, p.dirY, p.base, p.height)) return false
            glyphs.addAll(glyphs.indexOfFirst { it.pos >= at }.let { if (it < 0) glyphs.size else it }, p.glyphs)
            return true
        }

        private val reach get() = glyphs.last().let { g -> if (g.labelled) max(g.end, marks[g]?.maxOf { it.end } ?: g.end) else g.end }
        private val hasRtl get() = glyphs.any { TextDirection.hasRtl(it.text) }

        /** Takes in what stands in a gap between these glyphs: a word that moved can leave its letters in operators of other words. */
        fun surrounds(p: Piece): Boolean {
            val start = p.glyphs[0].pos; val end = p.glyphs.maxOf { it.end }; val slack = height * 0.3
            if (!alike(p.dirX, p.dirY, p.base, p.height) || !(hasRtl || p.hasRtl) || glyphs[0].pos >= start || reach <= end - slack ||
                !glyphs.all { min(it.end, end) - max(it.pos, start) < slack }) return false
            for (g in p.glyphs) glyphs.add(glyphs.indexOfFirst { it.pos > g.pos + height * 0.05 }.let { if (it < 0) glyphs.size else it }, g)
            order = min(order, p.order)
            return true
        }

        fun joins(qx: Double, qy: Double, qb: Double, qh: Double, pos: Double): Boolean {
            // a word that reads as one can be wider than its first glyph
            val h = min(height, qh); val gap = pos - reach
            return alike(qx, qy, qb, qh) && gap < h * 1.2 &&
                // the tail of an Arabic letter reaches under the next word
                (gap > -h * 0.5 || (gap > -h && hasRtl))
        }
    }

    /** Marks and dots of right-to-left letters are glyphs of their own, drawn anywhere around the letter: they go where it goes. */
    private fun attachMarks(shows: List<Show>) {
        fun loose(g: Glyph) = !g.labelled && abs(g.end - g.pos) < 1e-6 && g.text.orEmpty().points().all(::isMark)
        val letters = shows.flatMap { s -> s.glyphs.filter { TextDirection.hasRtl(it.text) && !loose(it) && it.head == null } }
        if (letters.isEmpty()) return
        for (show in shows) for (g in show.glyphs) {
            if (!loose(g)) continue
            val size = show.height
            fun far(o: Glyph) = max(max(o.pos - g.pos, g.pos - o.end), 0.0)
            for (o in letters)
                if (abs(o.base - g.base) < size && far(o) < size && g.head.let { it == null || far(o) <= far(it) }
                    && abs(o.show.m[0] / o.show.unit - show.m[0] / show.unit) < 0.01 && abs(o.show.m[1] / o.show.unit - show.m[1] / show.unit) < 0.01) g.head = o
            if (g.head != null && g.text == null) g.text = "" // many files give the dots no name
        }
    }

    /** The glyphs of a line, with the marks of each letter next to it; with right-to-left text sorted from left to right. */
    private fun inPlace(glyphs: List<Glyph>, marks: Map<Glyph, List<Glyph>>): List<Glyph> {
        if (glyphs.none { TextDirection.hasRtl(it.text) }) return glyphs
        return glyphs.map { g -> listOf(g) + marks[g].orEmpty() }.sortedBy { l -> l.filter { it === l[0] || it.labelled }.minOf { it.pos } + 0.0 }.flatten()
    }

    private data class Cell(val x: Double, val y: Double, val code: Int)

    private fun makeLines(shows: List<Show>): List<Line> {
        applyLabels(shows)
        attachMarks(shows)
        val marks = IdentityHashMap<Glyph, MutableList<Glyph>>()
        val pieces = ArrayList<Piece>()
        val grid = HashMap<Cell, MutableList<Glyph>>()
        for (s in shows) {
            val dx = s.m[0] / s.unit; val dy = s.m[1] / s.unit; val height = s.height
            var current: Piece? = null
            val last = pieces.lastOrNull()
            for (g in s.glyphs) {
                g.head?.let { marks.getOrPut(it) { ArrayList() }.add(g) }
                if (g.head != null) continue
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
                else { current = Piece(arrayListOf(g), dx, dy, g.base, height, pieces.size, marks); pieces.add(current) }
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
            if (prev != null && prev.joins(p.dirX, p.dirY, p.base, p.height, p.glyphs[0].pos)) { prev.glyphs.addAll(p.glyphs); prev.order = min(prev.order, p.order) } else if (prev == null || !(prev.takes(p) || prev.surrounds(p))) joined.add(p)
        }
        val lines = joined.sortedBy { it.order }.mapIndexed { id, p -> finish(p, inPlace(p.glyphs, marks), id) }
        // the direction of a number, or of a line with as many Latin letters as others, shows in the lines around it: they end at the same edge
        for (l in lines) if (l.pub.locked == null && !l.pub.rtl && (l.reading != null || l.pub.text.points().none(Character::isLetter)) &&
            lines.any { o -> (o.pub.rtl || (o.reading != null && l.reading != null)) && (below(l, o) || (l.reading != null && below(o, l))) })
            readingOrder(l.items, 1)?.let { l.reading = it; l.pub = l.pub.copy(rtl = true, text = it.text) }
        return lines
    }

    /** [TextDirection.readingOrder] of a line, where words with a label stay whole. */
    private fun readingOrder(items: List<Item>, given: Int? = null): TextDirection.Reading? {
        // the glyphs of a labelled word go with its first one, whatever stands next to them
        val rest = HashMap<Glyph, MutableList<Int>>()
        for ((i, item) in items.withIndex()) item.g?.head?.takeIf { it.labelled }?.let { rest.getOrPut(it) { ArrayList() }.add(i) }
        // a bracket in a drawn word has its counterpart in another word: they are matched as pieces of their own first
        for (split in listOf(true, false)) {
            val marks = ArrayList<TextDirection.Mark>(); val from = ArrayList<Int>()
            for ((i, item) in items.withIndex()) {
                if (item.g?.head?.labelled == true) continue
                val parts = if (split && item.g != null && item.g.labelled && item.g.show.stream.drawn) TextDirection.apart(item.text) else listOf(item.text)
                for (p in parts) { marks += TextDirection.Mark(p, item.pos, item.end); from += i }
            }
            val r = TextDirection.readingOrder(marks, given) ?: continue
            val letters = ArrayList<TextDirection.Letter>()
            for (u in r.letters) {
                val of = u.of.map { from[it] }; val last = letters.lastOrNull()
                if (last != null && of.any { it in last.of }) letters[letters.size - 1] = TextDirection.Letter(last.text + u.text, (last.of + of).distinct()) else letters += TextDirection.Letter(u.text, of)
            }
            if (split && marks.size > items.size - rest.values.sumOf { it.size } && letters.any { u -> u.of.any { i -> items[i].g.let { it != null && it.labelled && it.show.stream.drawn && items[i].text != u.text } } }) continue
            return TextDirection.Reading(letters.map { u -> TextDirection.Letter(u.text, (u.of + u.of.flatMap { items[it].g?.let(rest::get).orEmpty() }).sorted()) }, r.rtl, r.open, r.afterArabic)
        }
        return null
    }

    /** How the fonts name brackets in right-to-left text. */
    private fun bracketNames(lines: List<Line>): Map<PdfFontInfo, Boolean> {
        val found = HashMap<PdfFontInfo, Boolean>()
        for (l in lines) {
            val letters = l.reading?.letters ?: continue; val levels = l.reading!!.levels()
            for ((i, u) in letters.withIndex()) {
                val item = l.items[u.of[0]]; val g = item.g ?: continue
                if (levels[i] % 2 == 1 && u.of.size == 1 && TextDirection.mirrored(u.text) != u.text && !g.labelled && g.show.font !in found) found[g.show.font] = item.text == u.text
            }
        }
        return found
    }

    /** Is [l] the next line of a paragraph that [o] is in, by its right edge? */
    private fun below(l: Line, o: Line): Boolean {
        val d = (o.base - l.base) * o.up; val h = l.height
        return abs(l.dirX - o.dirX) < 0.01 && abs(l.dirY - o.dirY) < 0.01 && abs(o.height - h) < h * 0.08 && d > h * 0.5 && d < h * 2 && abs(l.end - o.end) < h * 0.2 && abs(l.start - o.start) > h * 0.2
    }

    private fun finish(p: Piece, all: List<Glyph>, id: Int): Line {
        val glyphs = all.dropLastWhile { isSpace(it.text) }.dropWhile { isSpace(it.text) }
        val items = ArrayList<Item>()
        for ((i, g) in glyphs.withIndex()) {
            if (i > 0 && g.head == null) {
                var k = i - 1
                while (k > 0 && glyphs[k].head != null) k--
                // a word can be wider than its first glyph
                val q = glyphs[k]; val end = if (q.labelled) (k until i).maxOf { glyphs[it].end } else q.end
                if (g.pos - end > p.height * 0.15 && !isSpace(q.text) && !isSpace(g.text) && g.text != "") items.add(Item(null, " ", end, g.pos))
            }
            items.add(Item(g))
        }
        val seen = items.joinToString("") { it.text }; val rtl = TextDirection.hasRtl(seen)
        val reading = if (rtl) readingOrder(items) else null
        val text = reading?.text ?: seen
        val first = glyphs.first(); val font = first.show.font; val m = first.show.m
        // text drawn upside down (a flipped page) has its upper side the other way
        val flip = if (m[0] * m[3] - m[1] * m[2] < 0) -1 else 1
        fun point(along: Double, up: Double) = PdfPoint(along * p.dirX - (p.base + up * p.height * flip) * p.dirY, along * p.dirY + (p.base + up * p.height * flip) * p.dirX)
        val chars = text.points()
        // such codes come from broken ToUnicode maps
        val strange = glyphs.count { g -> g.text?.any { it == '\uFFFD' || it.code <= 8 } ?: true }
        val locked = when {
            chars.any(TextDirection::isUnknownRtl) -> EditableLine.Lock.RIGHT_TO_LEFT
            (rtl && reading == null) || glyphs.any { it.show.font.unsupported && !it.labelled } || strange > glyphs.size * 0.3 || (strange > 0 && isComplex(text)) ||
                (glyphs.any { it.show.font.guessed && !it.labelled } && chars.count { isWordOrSpace(it) } < chars.size * 0.7) -> EditableLine.Lock.UNREADABLE
            else -> null
        }
        val start = if (reading != null) glyphs.minOf { it.pos } else first.pos; val end = if (reading != null) glyphs.maxOf { it.end } else glyphs.last().end
        return Line(items, p.dirX, p.dirY, p.base, p.height, EditableLine(
            id, text, listOf(point(start, -0.22), point(end, -0.22), point(end, 0.85), point(start, 0.85)),
            p.height, font.name, font.family, font.bold, font.italic, first.show.color, locked, reading?.rtl ?: false,
        ), reading)
    }

    private fun flowLine(l: Line, id: Int): TextFlow.Line {
        val glyphs = l.items.filter { !it.isSpace }.mapNotNull { it.g }
        val n = l.items.indexOfFirst { it.isSpace }
        val alone = l.pub.locked != null || glyphs.any { it.show.stream.home !== glyphs[0].show.stream.home }
        // a device may have no bold font for a script, so drawn words count only where there is nothing else
        val bold = glyphs.filter { !it.show.stream.drawn }.ifEmpty { glyphs }.all { it.show.font.bold }
        // the first word can be in several pieces
        val pieces = if (l.reading != null && l.pub.locked == null) oldWords(listOf(l)) else emptyList()
        val word = pieces.filterIndexed { i, _ -> (1..i).none { pieces[it].sep.isNotEmpty() || pieces[it].level == pieces[it - 1].level } }
        val first = if (word.isNotEmpty()) word.maxOf { it.end } - word.minOf { it.start } else (if (n > 0) l.items[n - 1] else l.items.last()).end - l.start
        return TextFlow.Line(l.from, l.to, l.base * l.up, l.height, l.pub.text, first,
            "${round(l.dirX * 100).toInt()},${round(l.dirY * 100).toInt()},${l.up}${if (l.pub.rtl) "r" else ""}", if (alone) "alone$id" else "$bold")
    }

    private fun makeBlocks(lines: List<Line>): List<Block> {
        val flow = lines.mapIndexed { id, l -> flowLine(l, id) }
        val groups = TextFlow.group(flow).flatMap { g -> if (g.ids.all { lines[it].home === lines[g.ids[0]].home }) listOf(g) else g.ids.map { TextFlow.Group(listOf(it), g.right) } }
        return groups.sortedBy { it.ids[0] }.mapIndexed { id, g ->
            val own = g.ids.map { lines[it] }; val first = own.first(); val last = own.last(); val p = first.pub
            val text = own.fold("") { s, l -> val t = l.pub.text.replace('\u00AD', '-'); s + (if (s.isNotEmpty() && TextFlow.needsSpace(s, t)) " " else "") + t }
            val a = own.minOf { it.start }; val b = own.maxOf { it.end }
            val low = last.base - 0.22 * last.height * first.up; val high = first.base + 0.85 * first.height * first.up
            fun point(along: Double, base: Double) = PdfPoint(along * first.dirX - base * first.dirY, along * first.dirY + base * first.dirX)
            Block(EditableBlock(id, if (own.size > 1) text else p.text, g.ids, listOf(point(a, low), point(b, low), point(b, high), point(a, high)), p.size, p.font, p.family, p.bold, p.italic, p.color, p.locked, p.rtl),
                TextFlow.shape(g.ids.map { flow[it] }, if (own.size > 1) g.right else first.to))
        }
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
        val rise: Double = 0.0, /** font size and colour, when they are not the operator's own */ val size: Double? = null, val color: String? = null,
        /** the word it is part of, written as /ActualText */ val span: Span? = null,
    )
    private class Span(val text: String)
    private class Word(val x: Double, val text: String, val name: String)
    /** How new text looks. */
    private class Style(val size: Double, val family: FontFamilyKind, val bold: Boolean, val italic: Boolean, val color: String) {
        constructor(sh: Show) : this(sh.size, sh.font.family, sh.font.bold, sh.font.italic, sh.color)
    }
    /** New text, laid out from position 0 along the line, in user space. */
    private class Laid(val draws: List<Draw>, val words: List<Word>, val width: Double)

    private class Edits {
        val all = LinkedHashMap<Stream, MutableList<Edit>>()
        private val stale = HashSet<Operand.Dict>()

        fun add(s: Stream, start: Int, end: Int, text: String) { all.getOrPut(s) { ArrayList() }.add(Edit(start, end, text)) }

        /** Takes out what an /ActualText around the operator says, which is no longer true. */
        fun dropLabels(show: Show) {
            for (label in show.labels) {
                val at = label.dict?.takeIf(stale::add)?.at?.get("ActualText") ?: continue
                add(label.stream, at.first, at.last + 1, "")
            }
        }

        /** Words drawn with a font of the device are forms, which can't stand inside a text object: they follow the content. */
        fun draw(s: Stream, words: List<Pair<Word, /** text space at [WordDrawer.SIZE] to user space */ Matrix>>) {
            if (words.isEmpty()) return
            val back = inverse(s.base) ?: throw EditTextException(Reason.NOT_EDITABLE)
            add(s, 0, 0, "q")
            add(s, s.bytes.size, s.bytes.size, "\nQ" + words.joinToString("") { (w, m) ->
                "\nq ${mul(m, back).joinToString(" ") { decimal(it, 8) }} cm /Span <</ActualText ${textHex(w.text)}>> BDC /${w.name} Do EMC Q"
            })
        }
    }

    /**
     * Replaces the text of line [id] (from [lines]) in the document. [was] guards against editing another line than the one that
     * was shown. An empty text removes the line. The session can't be used afterwards.
     */
    fun replace(page: Int, id: Int, was: String, now: String): TextEditResult {
        val line = (if (used || page !in 0 until pageCount) null else read(page).lines.getOrNull(id))?.takeIf { it.pub.text == was } ?: throw EditTextException(Reason.CHANGED)
        if (line.pub.locked != null) throw EditTextException(Reason.NOT_EDITABLE)
        if (now.any { it == '\n' || it == '\r' || it == '\u2028' || it == '\u2029' }) throw EditTextException(Reason.LINE_BREAK)
        val text = clean(now)
        if (line.reading != null || TextDirection.hasRtl(text)) return rewrap(page, listOf(line), TextFlow.shape(listOf(flowLine(line, id)), line.to), text, TextLook(), true)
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
            return (items.subList(from, to).firstOrNull { it.g != null && !it.isSpace && !it.g.show.stream.drawn } ?: before.lastOrNull(::free) ?: after.firstOrNull(::free)
                ?: before.lastOrNull { it.g != null } ?: after.first { it.g != null }).g!!
        }
        var anchor = findAnchor()
        val changed = text.substring(a, b)
        val inFont = !anchor.show.stream.drawn && changed.points().all { it == 32 || code(anchor.show.font, string(it)) != null }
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
        val added = AddedFonts()
        val laid = layOut(text.substring(a, b), sh, Style(sh), space, added); val width = laid.width
        val lineStart = line.start; val lineEnd = line.end
        val m0 = if (from < to) items[from].pos else if (from > 0) items[from - 1].end else lineStart
        val shift = m0 + width - if (from < to) items[to - 1].end else m0
        val newEnd = if (to < items.size) lineEnd + shift else m0 + width
        val limit = max(lineEnd, room(page, line))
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
        if (laid.draws.isNotEmpty())
            for (g in listOf(anchor) + anchor.twins.filter { it.show.stream === sh.stream && it.show.font === sh.font && it.show.size == sh.size })
                into.getOrPut(g.show) { ArrayList() }.add(place(m0) + if (g === anchor) 0.0 else g.pos - anchor.pos)

        // rewrite the operators
        val edits = Edits()
        for (show in affected) {
            val starts = into[show].orEmpty()
            val moved = show.glyphs.any { g -> g in target && target[g].let { it == null || abs(it - g.pos) > 1e-6 } }
            if (!moved && narrow == 1.0 && starts.isEmpty()) continue
            edits.add(show.stream, show.op.start, show.op.end, write(show, target, laid.draws, starts, narrow))
            // a label stays true when its glyphs only moved
            if (starts.isNotEmpty() || show.glyphs.any { it in target && target[it] == null }) edits.dropLabels(show)
        }
        edits.draw(sh.stream.home, laid.words.map { it to at(sh, (place(m0) + it.x * narrow - sh.origin) / sh.unit, 0.0, sh.size, narrow) })
        write(page, edits.all, added)
        return TextEditResult(added.substitute, narrow)
    }

    /** Where a drawn word goes that starts at [x] in the text space of [sh]. */
    private fun at(sh: Show, x: Double, rise: Double, size: Double, narrow: Double): Matrix =
        (size / WordDrawer.SIZE).let { z -> mul(doubleArrayOf(z * sh.th * narrow, 0.0, 0.0, z, x, sh.rise + rise), sh.m) }

    /** A word of a paragraph as it is on the page. */
    private class OldWord(var text: String, val line: Int, var start: Double, var end: Double, /** spaces before it on its line */ val sep: List<Item>, val level: Int = 0) {
        val items = ArrayList<Item>()
        val glyphs get() = items.mapNotNull { it.g }
    }

    private fun oldWords(lines: List<Line>): List<OldWord> {
        val out = ArrayList<OldWord>()
        for ((n, l) in lines.withIndex()) {
            var current: OldWord? = null; var sep = ArrayList<Item>()
            val reading = l.reading
            if (reading != null) {
                val levels = reading.levels(); val own = ArrayList<OldWord>()
                for ((k, u) in reading.letters.withIndex()) {
                    val of = u.of.map { l.items[it] }
                    if (isSpace(u.text)) { current = null; sep.addAll(of); continue }
                    val text = u.text.replace('\u00AD', '-')
                    val w = current?.takeIf { it.level == levels[k] && !TextFlow.breaksBetween(it.text, text.codePointAt(0)) }
                        ?: OldWord("", n, Double.POSITIVE_INFINITY, Double.NEGATIVE_INFINITY, sep, levels[k]).also { own.add(it); sep = ArrayList() }
                    current = w
                    w.text += text
                    w.items += of
                    w.start = min(w.start, of.minOf { it.pos }); w.end = max(w.end, of.maxOf { it.end })
                }
                // glyphs are written from left to right, as they were
                val at = IdentityHashMap<Item, Int>()
                l.items.forEachIndexed { k, i -> at[i] = k }
                for (w in own) w.items.sortBy { at[it] }
                out += own
                continue
            }
            for (i in l.items) {
                if (i.isSpace) { current = null; sep.add(i); continue }
                val text = i.text.replace('\u00AD', '-')
                val w = current?.takeIf { text.isEmpty() || !TextFlow.breaksBetween(it.text, text.codePointAt(0)) }
                if (w != null) { w.text += text; w.items.add(i); w.end = max(w.end, i.end); continue }
                current = OldWord(text, n, i.pos, i.end, sep).also { it.items.add(i); out.add(it) }
                sep = ArrayList()
            }
        }
        return out
    }

    /**
     * Replaces the text of paragraph [id] (from [blocks]), its look, or both. The words go into lines anew from the change on; a
     * line break in [now] stays one. The paragraph may grow into free space below it. Like [replace] otherwise.
     */
    fun replaceBlock(page: Int, id: Int, was: String, now: String, look: TextLook = TextLook()): TextEditResult {
        val data = if (used || page !in 0 until pageCount) null else read(page)
        val block = data?.blocks?.getOrNull(id)?.takeIf { it.pub.text == was } ?: throw EditTextException(Reason.CHANGED)
        if (block.pub.locked != null) throw EditTextException(Reason.NOT_EDITABLE)
        val lines = block.pub.lines.map { data.lines[it] }
        val text = clean(now)
        val bare = text.trim { isWhite(it.code) }
        if (lines.size == 1 && look == TextLook() && '\n' !in bare && lines[0].reading == null && !TextDirection.hasRtl(text)) {
            try { return replace(page, block.pub.lines[0], was, if (bare.isEmpty()) "" else text.replace("\n", "")) } catch (e: EditTextException) {
                if (e.reason != Reason.TOO_LONG) throw e // a longer text may take a second line
                used = false
            }
        }
        return rewrap(page, lines, block.shape, text, look, false)
    }

    /** The direction of a word, all of which goes one way, and whether the last letter before it is Arabic. */
    private class Side(val base: Int, val afterArabic: Boolean) {
        /** The characters of [word] from left to right. */
        fun order(word: String): List<String> {
            val chars = word.points(); val levels = TextDirection.bidiLevels(chars, base, afterArabic).levels
            return TextDirection.visual(levels.toList(), base).map { i -> string(chars[i]).let { if (levels[i] % 2 == 1) TextDirection.mirrored(it) else it } }
        }
    }

    /** Puts the words of [text] in the place of [lines]; [one]: they stay on one line. */
    private fun rewrap(page: Int, lines: List<Line>, was: TextFlow.Shape, text: String, look: TextLook, one: Boolean): TextEditResult {
        val data = read(page); val restyled = look != TextLook()
        val old = oldWords(lines)
        val rtl = lines[0].pub.rtl; val mixed = TextDirection.hasRtl(text) || lines.any { it.reading != null }; val direction = if (rtl) 1 else 0
        val next = TextFlow.tokens(text).let { if (mixed) TextFlow.byDirection(it, direction) else it }
        var strong = -1
        val sides = next.map { w ->
            val side = Side(w.level % 2, strong >= 0 && TextDirection.isArabic(strong))
            w.text.points().lastOrNull(Character::isLetter)?.let { strong = it }
            side.takeIf { mixed }
        }
        // the same word is drawn another way when its direction changes
        fun key(text: String, level: Int) = if (mixed && level % 2 == 1) "$text\n" else text
        val kept = TextFlow.match(old.map { key(it.text, it.level) }, next.map { key(it.text, it.level) })
        val main = lines[0]; val up = main.up; val justified = was.align == TextFlow.Align.JUSTIFY
        val ratio = look.size?.let { it / main.height } ?: 1.0
        val newFont = look.family != null || look.bold != null || look.italic != null
        val added = AddedFonts()
        fun lay(text: String, sh: Show, side: Side? = null) = layOut(text, sh, Style(sh.size * ratio, look.family ?: sh.font.family, look.bold ?: sh.font.bold, look.italic ?: sh.font.italic, look.color ?: sh.color), 0.0, added, !newFont, side, data.brackets)

        // the operator each new word goes into: that of the word it replaces, or of one next to it
        fun glyph(w: OldWord, free: Boolean) = w.items.firstOrNull { it.g != null && it.text.isNotEmpty() && !(free && it.g.show.labels.isNotEmpty()) }?.g
        val anchors = next.indices.map { j ->
            if (kept[j] >= 0) return@map glyph(old[kept[j]], false)!!
            var p = j - 1; var q = j + 1
            while (p >= 0 && kept[p] < 0) p--
            while (q < next.size && kept[q] < 0) q++
            val from = if (p < 0) 0 else kept[p] + 1; val to = if (q < next.size) kept[q] else old.size
            val near = ArrayList<OldWord>()
            if (from < to) near += old[min(from + (j - p - 1), to - 1)]
            var d = 1
            while (d <= old.size && near.size < 40) { old.getOrNull(from - d)?.let(near::add); old.getOrNull(to + d - 1)?.let(near::add); d++ }
            near.firstNotNullOfOrNull { glyph(it, true) } ?: near.firstNotNullOfOrNull { glyph(it, false) } ?: throw EditTextException(Reason.NOT_EDITABLE)
        }

        // measure
        val gaps = (if (!mixed) old.filter { it.sep.isNotEmpty() && !(justified && it.line < lines.size - 1) }.map { it.start - it.sep[0].pos }
            else lines.indices.filter { !(justified && it < lines.size - 1) }.flatMap { l ->
                old.filter { it.line == l }.sortedBy { it.start }.zipWithNext { a, b -> b.start - a.end }.filter { it > lines[l].height * 0.05 }
            }).sorted()
        class NewWord(val laid: Laid?, val flow: TextFlow.Word)
        val words = next.mapIndexed { j, w ->
            val o = old.getOrNull(kept[j]); val before = if (j > 0) old.getOrNull(kept[j - 1]) else null
            val sh = anchors[j].show
            val laid = if (o == null || newFont) lay(w.text, sh, sides[j]) else null
            val natural = if (gaps.isNotEmpty()) gaps[gaps.size shr 1] * ratio else lay(" ", sh).width.takeIf { it != 0.0 } ?: (main.height * 0.25 * ratio)
            val together = o != null && before != null && kept[j] == kept[j - 1] + 1 && o.line == before.line && !newFont && !mixed && !(justified && o.line < lines.size - 1)
            NewWord(laid, TextFlow.Word(laid?.width ?: ((o!!.end - o.start) * ratio), if (together) (o!!.start - before!!.end) * ratio else if (w.glue) 0.0 else natural, w.glue, w.brk, w.tied))
        }

        // the lines before the change stay, and so do those after it once a line starts where one started
        val limit = if (lines.size == 1) max(was.right, room(page, main)) else was.right
        val shape = was.copy(spacing = was.spacing * ratio, right = if (one) Double.POSITIVE_INFINITY else limit)
        val firstOf = lines.indices.map { l -> old.indexOfFirst { it.line == l } }
        fun keep(i: Int): TextFlow.Placed? {
            val l = if (kept[i] >= 0) firstOf.indexOf(kept[i]) else -1
            if (l < 0 || ratio != 1.0 || newFont) return null
            val end = firstOf.getOrElse(l + 1) { old.size }; val to = i + end - kept[i]
            for (j in i until to) if (kept.getOrNull(j) != kept[i] + j - i || (j > i && next[j].brk)) return null
            val goesOn = if (to == next.size) end == old.size else next[to].brk || (end < old.size && kept[to] == end)
            return if (goesOn) TextFlow.Placed(i, to, old.subList(kept[i], end).map { if (rtl) -it.end else it.start }, l) else null
        }
        val height = main.height * ratio; val y0 = main.base * up
        val taken = lines.map { it.area() }
        val whole = Area.union(taken); val box = box(page)
        val texts = data.lines.filter { it !in lines }.map { it.area() }.filter { o -> taken.none { it.overlaps(o) } }
        // a frame or ground around the paragraph holds its new lines too; a rule or marking on it is no obstacle
        class Drawing(val area: Area, val on: Boolean, val around: Boolean)
        val drawings = data.drawn.map { o -> Drawing(o, taken.any { it.overlaps(o) }, whole.inside(o)) }
        fun fits(l: TextFlow.Placed, n: Int, s: Double): Boolean {
            var start = l.x.first(); var end = l.x.last() + words[l.to - 1].flow.width * s
            if (mixed) { start = l.x.min(); end = l.x.indices.maxOf { l.x[it] + words[l.from + it].flow.width * s } }
            val a = if (rtl) main.area(-end, -start, (y0 - n * shape.spacing) * up, height) else main.area(start, end, (y0 - n * shape.spacing) * up, height)
            if (taken.any { a.inside(it) }) return true
            if (a.x0 < box[0] - 0.5 || a.y0 < box[1] + 6 || a.x1 > box[2] + 0.5 || a.y1 > box[3] + 0.5) return false
            return texts.none { a.overlaps(it) } && drawings.none { a.overlaps(it.area) && if (it.around) !a.inside(it.area) else !it.on }
        }
        var narrow = 1.0; var placed = emptyList<TextFlow.Placed>()
        while (words.isNotEmpty()) {
            if (narrow < NARROWEST) throw EditTextException(if (one) Reason.TOO_LONG else Reason.NO_ROOM)
            val s = narrow
            placed = TextFlow.wrap(words.map { TextFlow.Word(it.flow.width * s, it.flow.gap * s, it.flow.glue, it.flow.brk, it.flow.tied) }, shape) { if (s == 1.0) keep(it) else null }
            val wide = placed.any { it.to - it.from == 1 && words[it.from].flow.width * s > shape.right - shape.left + 0.5 && !(s == 1.0 && keep(it.from) != null) }
            if (if (one) placed[0].x.withIndex().all { (k, x) -> x + words[k].flow.width * s <= limit + 0.01 } else !wide && placed.withIndex().all { (n, l) -> fits(l, n, s) }) break
            narrow = round((narrow - 0.02) * 100) / 100
        }
        if (mixed) placed = placed.map { l -> if (l.was != null) l else TextFlow.inSight(l, next, words.subList(l.from, l.to).map { it.flow.width * narrow }, direction) }
        used = true

        // what each operator draws now, in reading order
        val draws = HashMap<Show, MutableList<Draw>>()
        val drawn = LinkedHashMap<Stream, MutableList<Pair<Word, Matrix>>>()
        val changed = HashSet<Show>()
        val mine = LinkedHashSet<Glyph>()
        for (l in lines) for (i in l.items) i.g?.let { mine += it.all }
        // spaces drawn on their own belong to no line; they would stay behind when the words move
        if (mixed) for (sh in data.shows) {
            if (sh.stream.home !== main.home || !sh.glyphs.all { isSpace(it.text) } || abs(sh.m[0] / sh.unit - main.dirX) >= 0.01 || abs(sh.m[1] / sh.unit - main.dirY) >= 0.01) continue
            if (sh.glyphs.all { g -> lines.any { abs(g.base - it.base) < it.height * 0.1 && g.pos > it.start - it.height && g.end < it.end + it.height } }) mine += sh.glyphs
        }
        /** The place of a point of the page in the text space of [sh]: along it, and its rise. */
        fun local(sh: Show, pos: Double, base: Double): Pair<Double, Double> {
            val across = sh.m[3] * main.dirX - sh.m[2] * main.dirY; val rise = (base - sh.glyphs[0].base) / across
            val lean = rise * (sh.m[2] * main.dirX + sh.m[3] * main.dirY)
            return (pos - lean - sh.origin) / sh.unit to if (abs(rise) < 1e-6) 0.0 else rise
        }
        fun put(sh: Show, pos: Double, base: Double, d: Draw) {
            val (x, rise) = local(sh, pos, base)
            draws.getOrPut(sh) { ArrayList() }.add(d.copy(x = x, rise = rise, size = if (ratio == 1.0) null else sh.size * ratio, color = look.color))
        }
        fun putGlyph(g: Glyph, pos: Double, base: Double, span: Span? = null) {
            for (t in g.all) {
                val w = if (t.show.th != 0.0) t.w / t.show.th else 0.0; val spacing = w - t.show.font.width(t.code) * t.show.size
                put(t.show, pos + (t.pos - g.pos) * ratio, base + (t.base - g.base) * ratio, Draw(0.0, t.hex, w + (ratio - 1) * (w - spacing), span = span))
            }
        }
        fun gone(w: OldWord) { for (g in w.glyphs) for (t in g.all) changed += t.show }
        /** Draws a space that starts at [pos] in the font of [sh], if that has one. */
        fun putSpace(sh: Show, pos: Double, base: Double) {
            val code = (if (newFont || sh.stream.drawn) null else code(sh.font, " ")) ?: return
            put(sh, pos, base, Draw(0.0, codeHex(sh.font, code), sh.font.width(code) * sh.size * ratio + sh.tc + if (sh.font.bytesPerCode == 1 && code == 32) sh.tw else 0.0))
        }
        /** Draws word [j], which is new, at [x]. */
        fun putNew(j: Int, laid: Laid, x: Double, base: Double) {
            val g = anchors[j]
            for (t in g.all) {
                if (t !== g && !(t.show.stream === g.show.stream && t.show.font === g.show.font && t.show.size == g.show.size)) continue
                if (laid.draws.isNotEmpty()) changed += t.show
                for (d in laid.draws) put(t.show, x + d.x * narrow + (t.pos - g.pos), base + (t.base - g.base), d)
            }
            for (w in laid.words) {
                val (at, rise) = local(g.show, x + w.x * narrow, base)
                drawn.getOrPut(g.show.stream.home) { ArrayList() }.add(w to at(g.show, at, rise, g.show.size * ratio, narrow))
            }
            old.getOrNull(kept[j])?.let(::gone)
        }
        for ((n, l) in placed.withIndex()) {
            val base = (y0 - n * shape.spacing) * up
            if (mixed) {
                if (l.was != null) { for (i in lines[l.was].items) i.g?.let { putGlyph(it, it.pos, base) }; continue }
                // from left to right, as the file has it
                fun left(j: Int) = l.x[j - l.from].let { if (rtl) -it - words[j].flow.width * narrow else it }
                var before = -1
                for (j in (l.from until l.to).sortedBy(::left)) {
                    val x = left(j); val laid = words[j].laid
                    if (before >= 0) {
                        val end = left(before) + words[before].flow.width * narrow
                        val sh = (if (words[before].laid != null) anchors[before] else old[kept[before]].glyphs.last { it.head == null }).show
                        if (x - end > height * 0.05) putSpace(sh, end, base)
                    }
                    before = j
                    if (laid != null) { putNew(j, laid, x, base); continue }
                    // its label goes with it, because the one around the operator may go; that of a drawn word never does
                    val o = old[kept[j]]; val span = if (o.glyphs.any { it.labelled && !it.show.stream.drawn }) Span(o.text) else null
                    for (g in o.glyphs) putGlyph(g, x + (g.pos - o.start) * ratio * narrow, base, span)
                }
                continue
            }
            for (j in l.from until l.to) {
                val x = l.x[j - l.from]; val o = old.getOrNull(kept[j]); val laid = words[j].laid
                // the space before it: the one that was there, or a new one
                if (j > l.from) {
                    val p = words[j - 1]; val end = l.x[j - 1 - l.from] + p.flow.width * narrow
                    val same = if (o != null && kept[j - 1] == kept[j] - 1 && !newFont) o.sep.filter { it.g != null } else emptyList()
                    if (same.isNotEmpty()) {
                        val s0 = o!!.sep[0].pos; val k = (x - end) / max(1e-6, o.start - s0)
                        for (i in same) putGlyph(i.g!!, end + (i.pos - s0) * k, base)
                    } else if (!next[j].glue) {
                        putSpace((if (p.laid != null) anchors[j - 1] else old[kept[j - 1]].glyphs.last()).show, end, base)
                    }
                }
                if (laid == null) for (g in o!!.glyphs) putGlyph(g, x + (g.pos - o.start) * ratio * narrow, base) else putNew(j, laid, x, base)
            }
        }
        val stays = kept.toHashSet()
        for ((i, w) in old.withIndex()) if (i !in stays) gone(w)

        val edits = Edits()
        for (sh in mine.mapTo(LinkedHashSet()) { it.show }) {
            val l = draws[sh].orEmpty(); val own = sh.glyphs.filter { it in mine }
            fun place(g: Glyph) = (g.pos - sh.origin) / sh.unit
            if (!restyled && narrow == 1.0 && sh !in changed && l.size == own.size && own.indices.all { l[it].rise == 0.0 && abs(l[it].x - place(own[it])) < 1e-4 }) continue
            // glyphs of the operator that are not part of the paragraph stay; spaces at the end of a line go
            val (before, after) = sh.glyphs.filter { it !in mine && !isSpace(it.text) }.map { Draw(place(it), it.hex, it.w / sh.th, squeeze = false) }
                .partition { (it.x - place(own[0])) * (if (sh.unit < 0) -1 else 1) < 0 }
            edits.add(sh.stream, sh.op.start, sh.op.end, emit(sh, before + l + after, narrow))
            if (sh in changed) edits.dropLabels(sh)
        }
        for ((s, l) in drawn) edits.draw(s, l)
        write(page, edits.all, added)
        return TextEditResult(added.substitute, narrow)
    }

    /** What the page shows: left, bottom, right and top. */
    private fun box(page: Int): DoubleArray =
        ((inherited(page, "CropBox") ?: inherited(page, "MediaBox")) as? COSArray)?.takeIf { it.size() == 4 }?.let { a -> DoubleArray(4) { a.get(it).toDouble() ?: 0.0 } }
            ?: doubleArrayOf(0.0, 0.0, 612.0, 792.0)

    /** How far along its direction a line may reach: up to the text next to it, or a right margin like the left one. */
    private fun room(page: Int, line: Line): Double {
        val r = box(page)
        val side = listOf(r[0] to r[1], r[2] to r[1], r[0] to r[3], r[2] to r[3]).map { (x, y) -> x * line.dirX + y * line.dirY }
        // for a line that goes to the left everything is counted the other way
        val low = if (line.pub.rtl) -side.max() else side.min(); val high = if (line.pub.rtl) -side.min() else side.max()
        fun from(l: Line) = if (line.pub.rtl) -l.end else l.start
        fun to(l: Line) = if (line.pub.rtl) -l.start else l.end
        val same = read(page).lines.filter { abs(it.dirX - line.dirX) < 0.01 && abs(it.dirY - line.dirY) < 0.01 }
        val margin = max(0.0, same.minOf(::from) - low)
        var limit = max(high - margin, same.map(::to).filter { it <= high }.maxOrNull() ?: Double.NEGATIVE_INFINITY)
        for (l in same) if (l !== line && from(l) >= to(line) - 0.01 && l.base < line.base + line.height * 0.9 && l.base + l.height * 0.9 > line.base) limit = min(limit, from(l) - line.height * 0.5)
        return limit
    }

    /** Lays out new text. [own]: in the font of [sh] where that has the characters. [side]: for a word of a line with right-to-left text. */
    private fun layOut(text: String, sh: Show, style: Style, space: Double, added: AddedFonts, own: Boolean = true, side: Side? = null, brackets: Map<PdfFontInfo, Boolean> = emptyMap()): Laid {
        val draws = ArrayList<Draw>(); val words = ArrayList<Word>()
        var x = 0.0
        val k = sh.th * sh.unit; val font = sh.font; val size = style.size
        // next to nothing but drawn words new ones are drawn too: other text among the glyphs of a word would make its label untrue
        val own = own && !sh.stream.drawn
        val blank = if (own && ' ' in text) code(font, " ") else null
        // word by word: a word with a character the font lacks is written in the other font as a whole
        for ((i, word) in text.split(' ').withIndex()) {
            if (i > 0) {
                val natural = if (blank != null) font.width(blank) * size + sh.tc + (if (font.bytesPerCode == 1 && blank == 32) sh.tw else 0.0) else 0.25 * size
                if (blank != null) draws.add(Draw(x, codeHex(font, blank), natural))
                x += if (space > 0) space + sh.tc * k else natural * k
            }
            if (word.isEmpty()) continue
            val points = word.points(); val complex = isComplex(word) || (side != null && points.any(TextDirection::isArabic))
            val chars = if (side != null && !complex) side.order(word) else points.map(::string)
            val codes = chars.map { ch ->
                // in right-to-left text the glyph for a bracket can have the name of its counterpart
                val meant = if (side?.base == 1 && TextDirection.mirrored(ch) != ch) brackets[font] else false
                if (!own || meant == null) null else code(font, if (meant) TextDirection.mirrored(ch) else ch)
            }
            if (!complex && null !in codes) {
                for (c in codes) {
                    val advance = font.width(c!!) * size + sh.tc
                    draws.add(Draw(x, codeHex(font, c), advance))
                    x += advance * k
                }
            } else if (!complex && !sh.stream.drawn && StandardFonts.covers(word)) {
                val standard = StandardFonts.name(style.family, style.bold, style.italic); val name = added.standard(sh.stream, standard)
                for (c in chars) {
                    val advance = StandardFonts.width(c, standard) * size + sh.tc
                    draws.add(Draw(x, "<" + "%02X".format(StandardFonts.glyphs.getValue(c.codePointAt(0)).code) + ">", advance, name))
                    x += advance * k
                }
            } else {
                val w = (drawer ?: throw EditTextException(Reason.NO_FONT, points.filter { it !in StandardFonts.glyphs }.ifEmpty { points }.distinct().joinToString("") { string(it) }))
                    .draw(word, side?.base == 1, style.family, style.bold, style.italic, style.color)
                words.add(Word(x, word, added.drawn(sh.stream.home, w)))
                x += (w.width / WordDrawer.SIZE * size + sh.tc) * k
            }
        }
        if ((draws.isNotEmpty() || words.isNotEmpty()) && !isSpace(text.takeLast(1))) x -= sh.tc * k // spacing after the last character is not part of the line
        return Laid(draws, words, x)
    }

    // --- writing ---

    /** The operator with its glyphs at their new places. It ends where the original ended. */
    private fun write(sh: Show, target: Map<Glyph, Double?>, draws: List<Draw>, starts: List<Double>, narrow: Double): String {
        fun local(pos: Double) = (pos - sh.origin) / sh.unit
        val all = ArrayList<Draw>()
        for (g in sh.glyphs) {
            val t = target[g]
            if (t == null && g in target) continue
            all.add(Draw(local(t ?: g.pos), g.hex, g.w / sh.th, squeeze = t != null))
        }
        for (from in starts) for (d in draws) all.add(d.copy(x = local(from + d.x * narrow)))
        val sign = if (sh.unit < 0) -1 else 1
        all.sortBy { it.x * sign + 0.0 }
        return emit(sh, all, narrow)
    }

    /** An operator that draws [all], each at its place in text space, and ends where [sh] ended. */
    private fun emit(sh: Show, all: List<Draw>, narrow: Double): String {
        val out = StringBuilder(); val arr = StringBuilder()
        var font: String? = null; var th = sh.th; var x = 0.0; var rise = 0.0; var size = sh.size; var color: String? = null
        fun flush() { if (arr.isNotEmpty()) { out.append("[$arr] TJ "); arr.setLength(0) } }
        fun gap(to: Double) {
            val n = -((to - x) * 1000) / (size * th)
            if (abs(n) > 0.05) { arr.append(decimal(n)).append(' '); x -= round(n * 1e4) / 1e4 / 1000 * size * th }
        }
        fun state(nextFont: String?, nextRise: Double, nextTh: Double, nextSize: Double, nextColor: String?) {
            if (nextFont != font || nextSize != size) { flush(); out.append("/${nextFont ?: escaped(sh.fontName)} ${decimal(nextSize)} Tf "); font = nextFont; size = nextSize }
            if (nextColor != color) { flush(); out.append("${nextColor?.let(::rgb) ?: sh.paint} "); color = nextColor }
            if (nextRise != rise) { flush(); out.append("${decimal(sh.rise + nextRise)} Ts "); rise = nextRise }
            if (nextTh != th) { flush(); out.append("${decimal(nextTh * 100)} Tz "); th = nextTh }
        }
        var span: Span? = null
        fun label(next: Span?) {
            if (next === span) return
            flush()
            if (span != null) out.append("EMC ")
            if (next != null) out.append("/Span <</ActualText ${textHex(next.text)}>> BDC ")
            span = next
        }
        for (d in all) {
            label(d.span)
            state(d.font, d.rise, if (d.squeeze) sh.th * narrow else sh.th, d.size ?: sh.size, d.color)
            gap(d.x)
            arr.append(d.hex)
            x += d.advance * th
        }
        label(null)
        state(null, 0.0, sh.th, sh.size, null)
        gap(sh.advance)
        flush()
        val before = when (sh.op.op) { "'" -> "T* "; "\"" -> "${decimal(sh.op.num(0))} Tw ${decimal(sh.op.num(1))} Tc T* "; else -> "" }
        return before + out.toString().trimEnd().ifEmpty { "[] TJ" }
    }

    private fun write(page: Int, all: LinkedHashMap<Stream, MutableList<Edit>>, added: AddedFonts) {
        // deepest forms first: a changed form is written as a copy, which its parent then draws instead of the original
        val renames = HashMap<Stream, LinkedHashMap<String, COSBase>>()
        // each drawn word is used once: what it was before must not stay behind in the resources
        val gone = HashMap<Stream, HashSet<String>>()
        while (all.isNotEmpty()) {
            val stream = all.keys.maxByOrNull { it.depth }!!
            val bytes = ContentParser.splice(stream.bytes, all.remove(stream)!!)
            val resources = extended(stream.resources, added.fonts[stream].orEmpty(), renames[stream].orEmpty() + added.forms[stream].orEmpty(), gone[stream].orEmpty())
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
            // a drawn word stays one; the X keeps its name apart from those of new words
            if (stream.drawn) gone.getOrPut(parent) { HashSet() }.add(stream.via!!.args[0].name!!)
            val prefix = if (stream.drawn) "${DRAWN}X" else "PSX"
            var k = names.size
            while (taken.get("$prefix$k") != null || "$prefix$k" in names) k++
            names["$prefix$k"] = out
            all.getOrPut(parent) { ArrayList() }.add(Edit(stream.via!!.start, stream.via.end, "/$prefix$k Do"))
        }
    }

    /** The resources with entries added, as a copy: the original may be shared with other pages. */
    private fun extended(resources: COSDictionary?, fonts: Map<String, COSBase>, forms: Map<String, COSBase>, gone: Set<String>): COSDictionary? {
        if (fonts.isEmpty() && forms.isEmpty()) return null
        val out = if (resources == null) COSDictionary() else COSDictionary(resources)
        for ((kind, add) in listOf("Font" to fonts, "XObject" to forms)) if (add.isNotEmpty())
            out.setItem(COSName.getPDFName(kind), (resources.dict(kind)?.let { COSDictionary(it) } ?: COSDictionary()).apply { if (kind == "XObject") gone.forEach { removeItem(COSName.getPDFName(it)) }; add.forEach { (n, v) -> setItem(COSName.getPDFName(n), v) } })
        return out
    }

    /** Fonts and drawn words added for characters the line's own font lacks, by the stream that uses them. */
    private class AddedFonts {
        val fonts = HashMap<Stream, LinkedHashMap<String, COSBase>>()
        val forms = HashMap<Stream, LinkedHashMap<String, COSBase>>()
        private val names = LinkedHashSet<String>()
        private val standards = HashMap<Pair<Stream, String>, String>()

        val substitute: String? get() = if (names.isEmpty()) null else names.joinToString(", ")

        private fun add(stream: Stream, prefix: String, kind: String, to: HashMap<Stream, LinkedHashMap<String, COSBase>>, value: COSBase): String {
            val taken = stream.resources.dict(kind); val mine = to.getOrPut(stream) { LinkedHashMap() }
            var i = mine.size
            while (taken.get("$prefix$i") != null || "$prefix$i" in mine) i++
            mine["$prefix$i"] = value
            return "$prefix$i"
        }

        fun standard(stream: Stream, font: String): String = standards.getOrPut(stream to font) {
            names.add(font)
            // an object of its own, as fonts have to be
            add(stream, "PSE", "Font", fonts, COSObject(COSDictionary().apply {
                setName(COSName.TYPE, "Font"); setName(COSName.SUBTYPE, "Type1"); setName(COSName.BASE_FONT, font); setName(COSName.ENCODING, "WinAnsiEncoding")
            }))
        }

        fun drawn(stream: Stream, w: WordDrawer.Word): String {
            names.add(w.font)
            return add(stream, DRAWN, "XObject", forms, w.form)
        }
    }

    companion object {
        /** Text narrower than this share of its natural width is no longer accepted. */
        private const val NARROWEST = 0.8

        /** Names of drawn words start with this. */
        private const val DRAWN = "PSW"

        /** A colour that means the same inside a form, whose colour spaces can have other names. */
        private val PLAIN_PAINT = Regex("(?:^|[\\s\\u00a0])(?:g|rg|k)$")
        private fun rgb(hex: String) = listOf(1, 3, 5).joinToString(" ") { decimal(hex.substring(it, it + 2).toInt(16) / 255.0) } + " rg"
        private fun codeHex(font: PdfFontInfo, code: Int) = "<" + code.toString(16).padStart(font.bytesPerCode * 2, '0') + ">"

        /** What was typed, as it can be drawn. */
        private fun clean(now: String): String {
            val text = Normalizer.normalize(now, Normalizer.Form.NFC).replace('\t', ' ').replace("\r\n", "\n").map { if (it == '\r' || it == '\u2028' || it == '\u2029') '\n' else it }
                .filter { it == '\n' || (it.code >= 32 && it.code != 127) }.joinToString("")
            text.points().firstOrNull(TextDirection::isUnknownRtl)?.let { throw EditTextException(Reason.NO_FONT, string(it)) }
            // marks that steer the direction have no glyph, and a PDF keeps none
            return if (TextDirection.hasRtl(text)) text.filterNot { it in "\u061C\u200E\u200F" || it in '\u202A'..'\u202E' || it in '\u2066'..'\u2069' } else text
        }

        private fun isSpace(s: String?) = !s.isNullOrEmpty() && s.all { isWhite(it.code) }

        /** Devanagari, or letters with marks: they join or move when drawn. */
        private fun isComplex(s: String) = s.points().any { (it in 0x900..0x97F && it != 0x964 && it != 0x965) || it in 0xA8E0..0xA8FF || it in 0x11B00..0x11B09 || isMark(it) }

        private fun isWordOrSpace(c: Int) = isWhite(c) || Character.isLetter(c) || Character.getType(c).toByte().let { it == Character.DECIMAL_DIGIT_NUMBER || it == Character.LETTER_NUMBER || it == Character.OTHER_NUMBER }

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
                // a word drawn by an earlier edit always has a label that is true; the names of its joined letters often are not
                val rtl = TextDirection.hasRtl(label); val sure = rtl && glyphs.isNotEmpty() && glyphs.all { it.show.stream.drawn }
                if (label.isEmpty() || glyphs.isEmpty() || glyphs.any { it.labelled } || !(glyphs.any { it.text == null } || (text != label && (isComplex(label) || radical || sure)))) continue
                if (text == label) { for (g in glyphs) if (g.text == null) g.text = ""; continue }
                // one word at a time: a label that spans lines or words can't be told apart
                val first = glyphs[0]; val height = first.show.height
                if (label.any { isWhite(it.code) } || glyphs.any { abs(it.base - first.base) > height * 0.6 }) continue
                // in right-to-left text the first glyph is often a mark above or below the line
                val head = if (rtl) glyphs.firstOrNull { abs(it.end - it.pos) > 1e-6 } ?: first else first
                for (g in glyphs) { g.text = if (g === head) label else ""; g.labelled = true; if (rtl && g !== head) g.head = head }
            }
        }
    }
}
