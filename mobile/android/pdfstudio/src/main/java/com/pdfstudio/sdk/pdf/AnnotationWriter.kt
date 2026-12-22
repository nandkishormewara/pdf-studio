package com.pdfstudio.sdk.pdf

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationJson
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.Measure
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PdfPoint
import com.pdfstudio.sdk.PdfRect
import com.pdfstudio.sdk.Pt
import com.pdfstudio.sdk.Rgb
import com.pdfstudio.sdk.RichText
import com.pdfstudio.sdk.TextRun
import com.pdfstudio.sdk.Xfdf
import com.pdfstudio.sdk.textLayoutBox
import com.pdfstudio.sdk.textOrigin
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSFloat
import com.tom_roush.pdfbox.cos.COSInteger
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.graphics.blend.BlendMode
import com.tom_roush.pdfbox.pdmodel.graphics.image.LosslessFactory
import com.tom_roush.pdfbox.pdmodel.graphics.state.PDExtendedGraphicsState
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAnnotation
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceDictionary
import com.tom_roush.pdfbox.pdmodel.interactive.annotation.PDAppearanceStream
import com.tom_roush.pdfbox.util.Matrix
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin

/**
 * Writes model annotations into a PDF, either as real (editable) PDF annotations with appearance
 * streams, or flattened into the page content. Same rules as the web SDK (web/src/sdk/pdfAnnots.ts):
 * private `/PDFStudio` JSON for lossless round trips, `/PDFStudioM` = `/M`.
 */
object AnnotationWriter {
    enum class Mode { EDITABLE, FLATTEN }

    internal val KEY: COSName = COSName.getPDFName("PDFStudio")
    internal val KEY_M: COSName = COSName.getPDFName("PDFStudioM")

    fun geometry(page: PDPage): PageGeometry {
        val c = page.cropBox
        return PageGeometry(PdfRect(c.lowerLeftX.toDouble(), c.lowerLeftY.toDouble(), c.upperRightX.toDouble(), c.upperRightY.toDouble()), page.rotation)
    }

    fun write(doc: PDDocument, annotations: List<Annotation>, mode: Mode) {
        for (a in annotations) {
            if (a.page !in 0 until doc.numberOfPages) continue
            if (a.kind == AnnotationKind.REDACT && mode == Mode.FLATTEN) continue // instructions, never content
            val page = doc.getPage(a.page)
            val g = geometry(page)
            val ap = appearance(doc, a, g) ?: continue
            if (mode == Mode.FLATTEN) {
                PDPageContentStream(doc, page, PDPageContentStream.AppendMode.APPEND, true, true).use { it.drawForm(ap) }
            } else {
                page.annotations = page.annotations.apply { add(annotationFor(a, g, ap)) }
            }
        }
    }

    // ------------------------------------------------------------------ annotation dictionary

    private fun annotationFor(a: Annotation, g: PageGeometry, ap: PDAppearanceStream): PDAnnotation {
        val d = COSDictionary()
        val subtype = when (a.kind) {
            AnnotationKind.HIGHLIGHT -> "Highlight"; AnnotationKind.UNDERLINE -> "Underline"; AnnotationKind.STRIKEOUT -> "StrikeOut"
            AnnotationKind.RECT -> "Square"; AnnotationKind.ELLIPSE -> "Circle"
            AnnotationKind.LINE, AnnotationKind.ARROW, AnnotationKind.DISTANCE -> "Line"
            AnnotationKind.INK -> "Ink"; AnnotationKind.FREETEXT -> "FreeText"; AnnotationKind.NOTE -> "Text"
            AnnotationKind.STAMP, AnnotationKind.SIGNATURE -> "Stamp"
            AnnotationKind.PERIMETER -> "PolyLine"; AnnotationKind.AREA -> "Polygon"; AnnotationKind.REDACT -> "Redact"
        }
        val c = Rgb.of(a.color)
        val date = Xfdf.isoToPdfDate(a.modifiedAt)
        d.setItem(COSName.TYPE, COSName.ANNOT)
        d.setItem(COSName.SUBTYPE, COSName.getPDFName(subtype))
        d.setItem(COSName.RECT, ap.bBox.cosArray)
        d.setInt(COSName.F, 4)
        d.setString(COSName.NM, a.id)
        d.setString(COSName.T, a.author)
        d.setString(COSName.M, date)
        d.setString(COSName.getPDFName("CreationDate"), Xfdf.isoToPdfDate(a.createdAt))
        d.setItem(COSName.C, floats(c.r, c.g, c.b))
        d.setFloat(COSName.CA, a.opacity.toFloat())
        d.setItem(COSName.BORDER, floats(0.0, 0.0, a.strokeWidth))
        val contents = when (a.kind) {
            AnnotationKind.FREETEXT, AnnotationKind.STAMP -> a.text
            else -> listOfNotNull(Measure.label(a).ifEmpty { null }, a.comment).joinToString("\n").ifEmpty { null }
        }
        contents?.let { d.setString(COSName.CONTENTS, it) }
        d.setItem(KEY, COSString(AnnotationJson.encode(a)))
        d.setString(KEY_M, date)
        fun pts(list: List<Pt>) = floats(*list.flatMap { val p = g.toPdf(it); listOf(p.x, p.y) }.toDoubleArray())
        when (a.kind) {
            AnnotationKind.HIGHLIGHT, AnnotationKind.UNDERLINE, AnnotationKind.STRIKEOUT ->
                d.setItem(COSName.getPDFName("QuadPoints"), pts(a.rects.orEmpty().flatMap { r ->
                    listOf(Pt(r.x, r.y), Pt(r.maxX, r.y), Pt(r.x, r.maxY), Pt(r.maxX, r.maxY))
                }))
            AnnotationKind.LINE, AnnotationKind.ARROW, AnnotationKind.DISTANCE -> {
                d.setItem(COSName.L, pts(a.points.orEmpty()))
                d.setItem(COSName.LE, COSArray().apply {
                    add(COSName.getPDFName("None")); add(COSName.getPDFName(if (a.kind == AnnotationKind.ARROW) "ClosedArrow" else "None"))
                })
                if (a.kind == AnnotationKind.ARROW) d.setItem(COSName.IC, floats(c.r, c.g, c.b))
                if (a.kind == AnnotationKind.DISTANCE) d.setName(COSName.IT, "LineDimension")
            }
            AnnotationKind.PERIMETER, AnnotationKind.AREA -> {
                d.setItem(COSName.getPDFName("Vertices"), pts(a.points.orEmpty()))
                d.setName(COSName.IT, if (a.kind == AnnotationKind.AREA) "PolygonDimension" else "PolyLineDimension")
            }
            AnnotationKind.RECT, AnnotationKind.ELLIPSE -> {
                // /Rect is the appearance BBox (padded); /RD tells readers where the shape's outer edge is.
                val rd = ap.bBox.width / 2 - (g.toPdf(a.rect ?: a.bounds).width.toFloat() / 2 + a.strokeWidth.toFloat() / 2)
                d.setItem(COSName.getPDFName("RD"), floats(rd.toDouble(), rd.toDouble(), rd.toDouble(), rd.toDouble()))
            }
            AnnotationKind.INK -> d.setItem(COSName.getPDFName("InkList"), COSArray().apply { a.paths.orEmpty().forEach { add(pts(it)) } })
            AnnotationKind.FREETEXT -> {
                d.setString(COSName.DA, "/Helv ${a.fontSize ?: 14.0} Tf ${c.r} ${c.g} ${c.b} rg")
                // Rich content: Acrobat and Apryse read this to show and edit the styling (as the web SDK writes it).
                a.richText?.takeIf { it.isNotEmpty() }?.let { d.setString(COSName.getPDFName("RC"), RichText.toXhtml(it, a.color, a.fontSize ?: 14.0)) }
            }
            AnnotationKind.NOTE -> { d.setName(COSName.NAME, "Comment"); d.setBoolean(COSName.getPDFName("Open"), false) }
            AnnotationKind.STAMP -> d.setName(COSName.NAME, a.text.orEmpty().filter { it.isLetter() && it.code < 128 }.ifEmpty { "Approved" })
            AnnotationKind.SIGNATURE -> d.setName(COSName.NAME, "Signature")
            else -> {}
        }
        val annot = PDAnnotation.createAnnotation(d)
        annot.appearance = PDAppearanceDictionary().apply { setNormalAppearance(ap) }
        return annot
    }

    // ------------------------------------------------------------------ appearance

    private class Ctx(val doc: PDDocument, val g: PageGeometry, val cs: PDPageContentStream) {
        val points = mutableListOf<PdfPoint>()
        fun pdf(p: Pt) = g.toPdf(p).also { points += it }
    }

    /** Builds the appearance in PDF user space. BBox = bounds of everything drawn, so no matrix is needed. */
    fun appearance(doc: PDDocument, a: Annotation, g: PageGeometry): PDAppearanceStream? {
        val ap = PDAppearanceStream(doc)
        ap.resources = com.tom_roush.pdfbox.pdmodel.PDResources()
        // First pass collects geometry for the BBox; PDFBox needs the BBox before content is useful,
        // but the content stream doesn't depend on it, so we compute bounds from the model.
        val bounds = drawBounds(a, g)
        ap.bBox = PDRectangle(bounds.left.toFloat(), bounds.bottom.toFloat(), bounds.width.toFloat(), bounds.height.toFloat())
        PDPageContentStream(doc, ap).use { cs ->
            val ctx = Ctx(doc, g, cs)
            draw(ctx, a)
        }
        return ap
    }

    private fun drawBounds(a: Annotation, g: PageGeometry): PdfRect {
        var box = a.bounds
        if (a.kind.isMeasurement) {
            val c = Measure.labelAnchor(a); val w = Measure.label(a).length * 5.6 + 8
            box = Box.union(listOf(box, Box(c.x - w / 2, c.y - 8, w, 16.0)))!!
        }
        val pad = a.strokeWidth / 2 + 6 // arrow heads, ticks, line caps
        val r = g.toPdf(box)
        return PdfRect(r.left - pad, r.bottom - pad, r.right + pad, r.top + pad)
    }

    private fun gs(ctx: Ctx, opacity: Double, multiply: Boolean = false) {
        val s = PDExtendedGraphicsState()
        s.strokingAlphaConstant = opacity.toFloat()
        s.nonStrokingAlphaConstant = opacity.toFloat()
        if (multiply) s.blendMode = BlendMode.MULTIPLY
        ctx.cs.setGraphicsStateParameters(s)
    }

    private fun stroke(ctx: Ctx, pts: List<Pt>, color: String, width: Double, close: Boolean = false) {
        if (pts.size < 2) return
        val c = Rgb.of(color)
        ctx.cs.setStrokingColor(c.r.toFloat(), c.g.toFloat(), c.b.toFloat())
        ctx.cs.setLineWidth(width.toFloat())
        ctx.cs.setLineCapStyle(1); ctx.cs.setLineJoinStyle(1)
        path(ctx, pts, close)
        ctx.cs.stroke()
    }

    private fun fill(ctx: Ctx, pts: List<Pt>, color: String) {
        val c = Rgb.of(color)
        ctx.cs.setNonStrokingColor(c.r.toFloat(), c.g.toFloat(), c.b.toFloat())
        path(ctx, pts, true)
        ctx.cs.fill()
    }

    private fun path(ctx: Ctx, pts: List<Pt>, close: Boolean) {
        pts.forEachIndexed { i, p -> val q = ctx.pdf(p); if (i == 0) ctx.cs.moveTo(q.x.toFloat(), q.y.toFloat()) else ctx.cs.lineTo(q.x.toFloat(), q.y.toFloat()) }
        if (close) ctx.cs.closePath()
    }

    private fun corners(r: Box) = listOf(Pt(r.x, r.y), Pt(r.maxX, r.y), Pt(r.maxX, r.maxY), Pt(r.x, r.maxY))

    private fun ellipse(r: Box, n: Int = 64) = (0 until n).map {
        val t = it * 2 * Math.PI / n
        Pt(r.x + r.w / 2 + r.w / 2 * cos(t), r.y + r.h / 2 + r.h / 2 * sin(t))
    }

    /** A squiggly underline as a fine line, as high as the viewer draws it. */
    private fun wave(r: Box, y: Double): List<Pt> {
        val amp = max(1.5, r.h * 0.08)
        val n = max(2, (r.w / amp * 3).toInt())
        return (0..n).map { val x = r.w * it / n; Pt(r.x + x, y - amp / 2 * sin(x / (amp * 2) * Math.PI)) }
    }

    private fun arrowHead(a: Pt, b: Pt, width: Double): List<Pt> {
        val len = max(8.0, width * 4); val ang = atan2(b.y - a.y, b.x - a.x); val s = Math.PI / 7
        return listOf(b, Pt(b.x - len * cos(ang - s), b.y - len * sin(ang - s)), Pt(b.x - len * cos(ang + s), b.y - len * sin(ang + s)))
    }

    private fun draw(ctx: Ctx, a: Annotation) {
        val cs = ctx.cs
        cs.saveGraphicsState()
        when (a.kind) {
            AnnotationKind.HIGHLIGHT -> { gs(ctx, a.opacity, true); a.rects.orEmpty().forEach { fill(ctx, corners(it), a.color) } }
            AnnotationKind.UNDERLINE, AnnotationKind.STRIKEOUT -> {
                gs(ctx, a.opacity)
                a.rects.orEmpty().forEach { r ->
                    val y = if (a.kind == AnnotationKind.UNDERLINE) r.y + r.h * 0.92 else r.y + r.h * 0.55
                    stroke(ctx, if (a.subtype == "squiggly") wave(r, y) else listOf(Pt(r.x, y), Pt(r.maxX, y)), a.color, max(1.0, a.strokeWidth))
                }
            }
            AnnotationKind.RECT, AnnotationKind.ELLIPSE -> {
                gs(ctx, a.opacity)
                a.rect?.let { r ->
                    val outline = if (a.kind == AnnotationKind.RECT) corners(r) else ellipse(r)
                    a.fill?.let { fill(ctx, outline, it) }
                    if (a.strokeWidth > 0) stroke(ctx, outline, a.color, a.strokeWidth, true) else outline.forEach { ctx.pdf(it) }
                }
            }
            AnnotationKind.LINE, AnnotationKind.ARROW -> {
                gs(ctx, a.opacity)
                val p = a.points.orEmpty()
                if (p.size == 2) {
                    stroke(ctx, p, a.color, a.strokeWidth)
                    if (a.kind == AnnotationKind.ARROW) fill(ctx, arrowHead(p[0], p[1], a.strokeWidth), a.color)
                }
            }
            AnnotationKind.INK -> {
                gs(ctx, a.opacity)
                a.paths.orEmpty().forEach { p ->
                    // pen tap: a dot the width of the pen
                    if (p.size == 1) { val r = max(0.5, a.strokeWidth / 2); fill(ctx, ellipse(Box(p[0].x - r, p[0].y - r, r * 2, r * 2), 16), a.color) }
                    else stroke(ctx, p, a.color, a.strokeWidth)
                }
            }
            AnnotationKind.DISTANCE, AnnotationKind.PERIMETER, AnnotationKind.AREA -> {
                val p = a.points.orEmpty()
                if (p.size >= 2) {
                    if (a.kind == AnnotationKind.AREA) { gs(ctx, 0.15); fill(ctx, p, a.color) }
                    gs(ctx, a.opacity)
                    stroke(ctx, p, a.color, a.strokeWidth, a.kind == AnnotationKind.AREA)
                    if (a.kind == AnnotationKind.DISTANCE) {
                        val len = max(hypot(p[1].x - p[0].x, p[1].y - p[0].y), 1.0)
                        val nx = -(p[1].y - p[0].y) / len * 6; val ny = (p[1].x - p[0].x) / len * 6
                        for (e in p.take(2)) stroke(ctx, listOf(Pt(e.x - nx, e.y - ny), Pt(e.x + nx, e.y + ny)), a.color, a.strokeWidth)
                    }
                    val label = Measure.label(a); val c = Measure.labelAnchor(a); val w = label.length * 5.6 + 8
                    val box = Box(c.x - w / 2, c.y - 8, w, 16.0)
                    gs(ctx, 0.9); fill(ctx, corners(box), "#ffffff")
                    gs(ctx, 1.0); label(ctx, label, box, 10.0, a.color, bold = false, opacity = 1.0)
                }
            }
            AnnotationKind.FREETEXT -> a.textBox?.let { box ->
                gs(ctx, a.opacity)
                a.fill?.let { fill(ctx, corners(box), it) }
                a.callout?.takeIf { it.size >= 2 }?.let { cl ->
                    stroke(ctx, corners(box), a.color, a.strokeWidth, true)
                    stroke(ctx, cl, a.color, a.strokeWidth)
                    val end = a.calloutEnd.orEmpty()
                    if ("Closed" in end) fill(ctx, arrowHead(cl[1], cl[0], a.strokeWidth), a.color)
                    else if ("Arrow" in end) arrowHead(cl[1], cl[0], a.strokeWidth).let { h -> stroke(ctx, listOf(h[1], h[0], h[2]), a.color, a.strokeWidth) }
                }
                // Rotated text: lay out upright in the turned box, then turn it about the box centre (counter-clockwise).
                val size = a.fontSize ?: 14.0
                val lay = textLayoutBox(box, a.rotation)
                val runs = a.richText?.takeIf { it.isNotEmpty() } ?: listOf(TextRun(a.text.orEmpty()))
                // wrapped between words at the box's right edge, as on screen
                val first = textOrigin(lay, a.rotation, size, 1)
                val wrapped = RichText.wrap(runs, lay.x + lay.w - first.x) { s, run -> width(run.copy(text = s), size) }
                val at = textOrigin(lay, a.rotation, size, wrapped.size)
                a.rotation?.let { deg ->
                    val c = ctx.g.toPdf(Pt(box.x + box.w / 2, box.y + box.h / 2)); val t = Math.toRadians(deg.toDouble())
                    val cs0 = cos(t); val sn = sin(t)
                    cs.transform(Matrix(cs0.toFloat(), sn.toFloat(), (-sn).toFloat(), cs0.toFloat(),
                        (c.x - cs0 * c.x + sn * c.y).toFloat(), (c.y - sn * c.x - cs0 * c.y).toFloat()))
                }
                lines(ctx, wrapped, wrapped.indices.map { Pt(at.x, at.y + size * (it * 1.15 + 0.85)) }, size, a.color, a.opacity)
                a.rect?.let { r -> corners(r).forEach { ctx.pdf(it) } }
            }
            AnnotationKind.NOTE -> a.rect?.let { r ->
                fill(ctx, corners(r), a.color)
                stroke(ctx, corners(r), "#4d4d4d", 0.75, true)
                for ((dy, frac) in listOf(7.0 to 1.0, 12.0 to 1.0, 17.0 to 0.6))
                    stroke(ctx, listOf(Pt(r.x + 5, r.y + dy), Pt(r.x + 5 + (r.w - 10) * frac, r.y + dy)), "#333333", 1.4)
            }
            AnnotationKind.STAMP -> a.rect?.let { r ->
                gs(ctx, a.opacity)
                stroke(ctx, corners(r), a.color, a.strokeWidth, true)
                label(ctx, a.text ?: "APPROVED", r, r.h * 0.55, a.color, bold = true, opacity = a.opacity)
            }
            AnnotationKind.SIGNATURE -> {
                val r = a.rect; val url = a.image
                if (r != null && url != null) decodeDataUrl(url)?.let { bmp -> image(ctx, bmp, r) }
            }
            AnnotationKind.REDACT -> a.rect?.let { r ->
                ctx.cs.setLineDashPattern(floatArrayOf(4f, 2f), 0f)
                stroke(ctx, corners(r), "#ff0000", 1.0, true)
            }
        }
        cs.restoreGraphicsState()
    }

    private fun isLatin(s: String) = s.all { it.code in 0x20..0x7e || it.code in 0xa0..0xff }

    /** One line of text, upright on screen, in the middle of [box] and shrunk to fit it. */
    private fun label(ctx: Ctx, text: String, box: Box, size: Double, color: String, bold: Boolean, opacity: Double) {
        val run = TextRun(text.replace('\n', ' ').trim(), bold = bold)
        if (run.text.isEmpty()) return
        val w = width(run, size)
        val fs = if (w > box.w * 0.9) size * box.w * 0.9 / w else size
        lines(ctx, listOf(listOf(run)), listOf(Pt(box.x + (box.w - width(run, fs)) / 2, box.y + box.h / 2 + fs * 0.35)), fs, color, opacity)
    }

    private fun font(r: TextRun) = when {
        r.bold && r.italic -> PDType1Font.HELVETICA_BOLD_OBLIQUE; r.bold -> PDType1Font.HELVETICA_BOLD
        r.italic -> PDType1Font.HELVETICA_OBLIQUE; else -> PDType1Font.HELVETICA
    }

    private fun width(r: TextRun, size: Double): Double {
        val t = r.text.replace('\t', ' ')
        return if (isLatin(t)) font(r).getStringWidth(t) / 1000 * size else ShapedText.width(r, size)
    }

    /**
     * Styled lines, each with its baseline starting at the point given: Helvetica per run with its colour and underline,
     * same as the web SDK. A line with other letters is shaped by Android, with its fonts embedded.
     */
    private fun lines(ctx: Ctx, all: List<List<TextRun>>, starts: List<Pt>, size: Double, baseColor: String, opacity: Double) {
        val text = all.map { line -> line.map { it.copy(text = it.text.replace('\t', ' ')) } }
        val other = text.withIndex().filter { (_, line) -> line.any { !isLatin(it.text) } }
        val shaped = ShapedText.lines(ctx.doc, other.map { it.value }, size, baseColor, opacity)
        val shapedAt = other.mapIndexed { k, l -> l.index to shaped[k] }.toMap()
        text.zip(starts).forEachIndexed { i, (line, at) ->
            shapedAt[i]?.let { s ->
                ctx.cs.saveGraphicsState()
                ctx.cs.transform(basis(ctx.g, at))
                ctx.cs.transform(Matrix.getTranslateInstance(-s.left.toFloat(), -s.baseline.toFloat()))
                ctx.cs.drawForm(s.form)
                ctx.cs.restoreGraphicsState()
                return@forEachIndexed
            }
            var x = at.x
            for (r in line) {
                val color = r.color ?: baseColor
                val c = Rgb.of(color)
                ctx.cs.beginText()
                ctx.cs.setFont(font(r), size.toFloat())
                ctx.cs.setNonStrokingColor(c.r.toFloat(), c.g.toFloat(), c.b.toFloat())
                ctx.cs.setTextMatrix(basis(ctx.g, Pt(x, at.y)))
                ctx.cs.showText(r.text)
                ctx.cs.endText()
                val w = width(r, size)
                if (r.underline) stroke(ctx, listOf(Pt(x, at.y + size * 0.12), Pt(x + w, at.y + size * 0.12)), color, max(0.6, size / 16))
                x += w
            }
        }
    }

    private fun image(ctx: Ctx, bmp: Bitmap, box: Box) {
        val img = LosslessFactory.createFromImage(ctx.doc, bmp)
        // unit square → box, upright as displayed
        val o = ctx.g.toPdf(Pt(box.x, box.maxY)); val px = ctx.g.toPdf(Pt(box.maxX, box.maxY)); val py = ctx.g.toPdf(Pt(box.x, box.y))
        ctx.cs.drawImage(img, Matrix((px.x - o.x).toFloat(), (px.y - o.y).toFloat(), (py.x - o.x).toFloat(), (py.y - o.y).toFloat(), o.x.toFloat(), o.y.toFloat()))
    }

    /** Text matrix whose x axis points "right" and y axis "up" as displayed, origin at `origin` (page units). */
    private fun basis(g: PageGeometry, origin: Pt): Matrix {
        val o = g.toPdf(origin); val r = g.toPdf(Pt(origin.x + 1, origin.y)); val u = g.toPdf(Pt(origin.x, origin.y - 1))
        return Matrix((r.x - o.x).toFloat(), (r.y - o.y).toFloat(), (u.x - o.x).toFloat(), (u.y - o.y).toFloat(), o.x.toFloat(), o.y.toFloat())
    }

    internal fun decodeDataUrl(url: String): Bitmap? = runCatching {
        val bytes = Base64.decode(url.substringAfter(','), Base64.DEFAULT)
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }.getOrNull()

    private fun floats(vararg v: Double) = COSArray().apply { v.forEach { add(COSFloat(it.toFloat())) } }

    @Suppress("unused") private fun ints(vararg v: Int) = COSArray().apply { v.forEach { add(COSInteger.get(it.toLong())) } }
}
