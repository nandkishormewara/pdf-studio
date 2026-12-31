package com.pdfstudio.sdk.viewer

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.EditableBlock
import com.pdfstudio.sdk.FontFamilyKind
import com.pdfstudio.sdk.MeasureScale
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PdfPoint
import com.pdfstudio.sdk.Pt
import com.pdfstudio.sdk.ReviewStatus
import com.pdfstudio.sdk.TextEditResult
import com.pdfstudio.sdk.TextLook
import kotlin.math.max
import kotlin.math.min

/** Viewer tools. Drag tools draw while the finger moves; tap tools ask for text where the page is tapped. */
internal enum class Tool(val label: String, val drag: Boolean = true) {
    VIEW(trKey("Select"), drag = false), PEN(trKey("Pen")), HIGHLIGHTER(trKey("Highlighter")), RECT(trKey("Box")), ELLIPSE(trKey("Oval")),
    LINE(trKey("Line")), ARROW(trKey("Arrow")), TEXT(trKey("Text"), drag = false), NOTE(trKey("Note"), drag = false),
    DISTANCE(trKey("Distance")), PERIMETER(trKey("Perimeter"), drag = false), AREA(trKey("Area"), drag = false),
    /** Changes the text that is already on the page. */
    EDIT_TEXT(trKey("Edit text"), drag = false),
    /** Marks an area whose content a server removes. */
    REDACT(trKey("Redact")),
    /** Adds, moves and changes the form's fields. */
    BUILD_FORM(trKey("Build a form"), drag = false);

    /** Changes the file itself, not the marks on it. */
    val changesFile get() = this == EDIT_TEXT || this == BUILD_FORM
    val asksForText get() = this == TEXT || this == NOTE
    /** Tap to add points, then finish (Done, or tap the first point). */
    val placesPoints get() = this == PERIMETER || this == AREA
    val measures get() = this == DISTANCE || placesPoints
}

/** The colours offered for new marks, as on the web toolbar. */
internal val MARK_COLOR_NAMES = mapOf("#e5484d" to trKey("Red"), "#1f6feb" to trKey("Blue"), "#2f9e44" to trKey("Green"), "#7c3aed" to trKey("Purple"), "#111111" to trKey("Black"), "#ffd84d" to trKey("Yellow"))
internal val MARK_COLORS = listOf("#e5484d", "#1f6feb", "#2f9e44", "#7c3aed", "#111111", "#ffd84d")

/** The look of a paragraph as it is being chosen; [look] is what differs from how [block] is. */
internal data class LookDraft(
    private val block: EditableBlock, val size: String = shown(block.size), val color: String = block.color,
    /** null: the font it has */ val family: FontFamilyKind? = null, val bold: Boolean = block.bold, val italic: Boolean = block.italic,
) {
    /** some keyboards have only a comma */
    private val points get() = size.trim().replace(',', '.').toDoubleOrNull()
    val sizeValid get() = size == shown(block.size) || points?.let { it in 2.0..200.0 } == true

    val look get() = TextLook(
        size = points?.takeIf { sizeValid && size != shown(block.size) && kotlin.math.abs(it - block.size) > 0.05 },
        color = color.takeIf { it != block.color }, family = family, bold = bold.takeIf { it != block.bold }, italic = italic.takeIf { it != block.italic },
    )

    /** The colours to choose from with their names: the text's own first. */
    val colors get() = listOf(block.color to trKey("Keep")) + TEXT_COLORS.filter { it.first != block.color }

    companion object {
        val FAMILIES = listOf(null to trKey("Keep"), FontFamilyKind.SANS to "Helvetica", FontFamilyKind.SERIF to "Times", FontFamilyKind.MONO to "Courier")
        private val TEXT_COLORS = listOf("#000000" to trKey("Black"), "#ffffff" to trKey("White")) + MARK_COLORS.filter { it != "#111111" }.map { it to MARK_COLOR_NAMES.getValue(it) }

        private fun shown(size: Double): String = (Math.round(size * 10) / 10.0).toString().removeSuffix(".0")
    }
}

/** Pure editing rules for the Android viewer: what each tool makes, which mark a tap picks, undo. */
internal object Editing {
    const val NOTE_SIZE = 22.0
    const val TEXT_SIZE = 14.0

    /** The mark a drag with [tool] makes from [pts] (page units), or null when the drag is too small. */
    fun shape(tool: Tool, page: Int, pts: List<Pt>, color: String, author: String, measure: MeasureScale? = null): Annotation? {
        if (pts.size < 2) return null
        val a = pts.first(); val b = pts.last()
        val span = Box.spanning(a, b)
        return when (tool) {
            Tool.PEN -> Annotation(page = page, kind = AnnotationKind.INK, color = color, strokeWidth = 2.0, paths = listOf(pts), author = author)
            Tool.HIGHLIGHTER -> Annotation(page = page, kind = AnnotationKind.INK, color = "#ffd84d", opacity = 0.45, strokeWidth = 12.0, paths = listOf(pts), author = author)
            Tool.RECT, Tool.ELLIPSE -> if (span.w < 3 && span.h < 3) null else Annotation(
                page = page, kind = if (tool == Tool.RECT) AnnotationKind.RECT else AnnotationKind.ELLIPSE,
                color = color, strokeWidth = 2.0, rect = span, author = author,
            )
            Tool.LINE, Tool.ARROW -> if (kotlin.math.hypot(b.x - a.x, b.y - a.y) < 4) null else Annotation(
                page = page, kind = if (tool == Tool.LINE) AnnotationKind.LINE else AnnotationKind.ARROW,
                color = color, strokeWidth = 2.0, points = listOf(a, b), author = author,
            )
            Tool.DISTANCE -> if (measure == null || kotlin.math.hypot(b.x - a.x, b.y - a.y) < 4) null else Annotation(
                page = page, kind = AnnotationKind.DISTANCE, color = color, strokeWidth = 2.0, points = listOf(a, b), measure = measure, author = author,
            )
            Tool.REDACT -> if (span.w < 3 && span.h < 3) null else Annotation(
                page = page, kind = AnnotationKind.REDACT, color = "#e5484d", strokeWidth = 1.0, rect = span, author = author,
            )
            Tool.VIEW, Tool.TEXT, Tool.NOTE, Tool.PERIMETER, Tool.AREA, Tool.EDIT_TEXT, Tool.BUILD_FORM -> null
        }
    }

    /**
     * The perimeter or area measurement through the tapped [pts], or null with too few points (2 for a perimeter,
     * 3 for an area). Points within 2 units of the previous one (a double tap) count once. Same as the web viewer.
     */
    fun polygon(tool: Tool, page: Int, pts: List<Pt>, color: String, author: String, measure: MeasureScale): Annotation? {
        val clean = pts.filterIndexed { i, p -> i == 0 || kotlin.math.hypot(p.x - pts[i - 1].x, p.y - pts[i - 1].y) > 2 }
        val kind = when (tool) { Tool.PERIMETER -> AnnotationKind.PERIMETER; Tool.AREA -> AnnotationKind.AREA; else -> return null }
        if (clean.size < (if (kind == AnnotationKind.AREA) 3 else 2)) return null
        return Annotation(page = page, kind = kind, color = color, strokeWidth = 2.0, points = clean, measure = measure, author = author)
    }

    /** True when a tap at [p] closes the shape: it lands within [slop] units of the first of at least 3 [pts]. */
    fun closesPolygon(pts: List<Pt>, p: Pt, slop: Double): Boolean =
        pts.size >= 3 && kotlin.math.hypot(p.x - pts[0].x, p.y - pts[0].y) <= slop

    /**
     * A text box with its top-left at [at], sized to [text] (14 pt, about 0.55 em per character) and kept on a page
     * [pageWidth] × [pageHeight] units.
     */
    fun textBox(page: Int, at: Pt, text: String, color: String, author: String, pageWidth: Double, pageHeight: Double): Annotation? {
        val clean = text.trimEnd()
        if (clean.isBlank()) return null
        val lines = clean.lines()
        val w = min(pageWidth - 8, max(60.0, lines.maxOf { it.length } * TEXT_SIZE * 0.55 + 12))
        val h = lines.size * TEXT_SIZE * 1.2 + 8
        val x = at.x.coerceIn(4.0, max(4.0, pageWidth - w - 4))
        val y = at.y.coerceIn(4.0, max(4.0, pageHeight - h - 4))
        return Annotation(
            page = page, kind = AnnotationKind.FREETEXT, color = color, strokeWidth = 0.0,
            rect = Box(x, y, w, h), text = clean, fontSize = TEXT_SIZE, author = author,
        )
    }

    /** A sticky note centred on [at] carrying [comment]. */
    fun note(page: Int, at: Pt, comment: String, author: String, pageWidth: Double, pageHeight: Double): Annotation? {
        if (comment.isBlank()) return null
        val s = NOTE_SIZE
        val x = (at.x - s / 2).coerceIn(0.0, max(0.0, pageWidth - s))
        val y = (at.y - s / 2).coerceIn(0.0, max(0.0, pageHeight - s))
        return Annotation(page = page, kind = AnnotationKind.NOTE, color = "#ffcd45", rect = Box(x, y, s, s), comment = comment.trim(), author = author)
    }

    /**
     * The mark under [p] on [page]: of the marks whose bounds (grown by [slop] units, so thin lines can be hit) contain
     * the point, the one with the smallest area, so a small mark inside a big box stays reachable. Later marks win ties.
     */
    fun hit(annotations: List<Annotation>, page: Int, p: Pt, slop: Double = 8.0): Annotation? =
        annotations.withIndex()
            .filter { (_, a) -> a.page == page && a.bounds.inset(-slop).contains(p) }
            .minWithOrNull(compareBy<IndexedValue<Annotation>> { (_, a) -> a.bounds.w * a.bounds.h }.thenByDescending { it.index })
            ?.value

    /** The box around the corners [quad] of a text on its page, in page units. */
    fun bounds(quad: List<PdfPoint>, g: PageGeometry): Box {
        val c = quad.map { g.toPage(it) }
        return Box.spanning(Pt(c.minOf { it.x }, c.minOf { it.y }), Pt(c.maxOf { it.x }, c.maxOf { it.y }))
    }

    /** The paragraph or line nearest to [p], at most [slop] units away. */
    fun <T> nearest(texts: List<T>, g: PageGeometry, p: Pt, slop: Double, quad: (T) -> List<PdfPoint>): T? =
        texts.map { l -> l to bounds(quad(l), g).let { b -> kotlin.math.hypot(max(0.0, max(b.x - p.x, p.x - b.maxX)), max(0.0, max(b.y - p.y, p.y - b.maxY))) } }
            .filter { it.second <= slop }.minByOrNull { it.second }?.first

    /** What TalkBack says for a paragraph or line of the page's own text. */
    fun outlineLabel(block: EditableBlock, tr: Translator = ENGLISH): String =
        if (block.locked != null) tr("This text can't be edited: {text}", "text" to block.text)
        else if (block.lines.size > 1) tr("Edit paragraph: {text}", "text" to block.text) else tr("Edit line: {text}", "text" to block.text)

    /** What to tell after a change of the page's own text; null when it came out as asked. */
    fun editNote(r: TextEditResult, look: TextLook, tr: Translator = ENGLISH): String? = listOfNotNull(
        // another font that was asked for is no news
        r.substitute?.takeIf { look.family == null && look.bold == null && look.italic == null }?.let { tr("The PDF's own font lacks some of these characters, so part of the text is in {font}.", "font" to it.split(", ").joinToString(", ") { name -> tr(name) }) },
        if (r.narrowed < 1) tr("The text was made narrower to fit.") else null,
    ).joinToString(" ").ifEmpty { null }

    /** [a] with a new comment and review status, stamped as modified now. Unchanged values return [a] itself. */
    fun annotate(a: Annotation, comment: String?, status: ReviewStatus): Annotation {
        val c = comment?.trim()?.ifEmpty { null }
        if (c == a.comment && status == a.status) return a
        return a.copy(comment = c, status = status, modifiedAt = Annotation.now())
    }

    /** Short name of a mark for the details sheet. */
    fun title(a: Annotation, tr: Translator): String = when (a.kind) {
        AnnotationKind.HIGHLIGHT -> tr("Highlight"); AnnotationKind.UNDERLINE -> if (a.subtype == "squiggly") tr("Squiggly") else tr("Underline")
        AnnotationKind.STRIKEOUT -> tr("Strikeout"); AnnotationKind.RECT -> tr("Box"); AnnotationKind.ELLIPSE -> tr("Oval")
        AnnotationKind.LINE -> tr("Line"); AnnotationKind.ARROW -> tr("Arrow"); AnnotationKind.INK -> tr("Drawing")
        AnnotationKind.FREETEXT -> tr("Text"); AnnotationKind.NOTE -> tr("Note"); AnnotationKind.STAMP -> tr("Stamp")
        AnnotationKind.SIGNATURE -> tr("Signature"); AnnotationKind.DISTANCE -> tr("Distance"); AnnotationKind.PERIMETER -> tr("Perimeter")
        AnnotationKind.AREA -> tr("Area"); AnnotationKind.REDACT -> tr("Redaction mark")
    }

    /** Name of a review status, in English. */
    fun statusName(s: ReviewStatus): String = when (s) {
        ReviewStatus.NONE -> trKey("None"); ReviewStatus.ACCEPTED -> trKey("Accepted")
        ReviewStatus.REJECTED -> trKey("Rejected"); ReviewStatus.COMPLETED -> trKey("Completed")
    }
}

/** Undo for the viewer: snapshots (the mark list, and the pages when they change) taken before each change. */
internal class EditHistory<T>(private val limit: Int = 100) {
    private val past = ArrayDeque<T>()
    val canUndo get() = past.isNotEmpty()
    /** oldest first */
    val states: List<T> get() = past.toList()

    fun replace(states: List<T>) { past.clear(); past.addAll(states) }

    fun record(before: T) {
        past.addLast(before)
        while (past.size > limit) past.removeFirst()
    }

    /** The state to go back to, or null when there is nothing to undo. */
    fun undo(): T? = past.removeLastOrNull()
}
