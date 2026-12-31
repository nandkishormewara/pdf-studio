package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.viewer.trKey
import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.FontFamilyKind
import com.pdfstudio.sdk.pdf.text.WordDrawer
import com.pdfstudio.sdk.pdf.text.points
import com.pdfstudio.sdk.pdf.text.string
import com.tom_roush.harmony.awt.geom.AffineTransform
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import com.pdfstudio.sdk.PdfStudio
import com.pdfstudio.sdk.Rgb
import com.pdfstudio.sdk.TextRun
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.io.MemoryUsageSetting
import com.tom_roush.pdfbox.multipdf.LayerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.graphics.form.PDFormXObject
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import kotlin.math.ceil

/**
 * Lines of text in any script as PDF text: Android shapes them and picks the fonts, its PDF writer embeds the letters used,
 * and each line becomes a form to draw in an appearance. `/ActualText` gives readers the exact characters, which the
 * joined letters of Hindi or Arabic don't always tell.
 */
internal object ShapedText {
    /** One line: the drawing, and where its text starts ([left], [baseline] from the bottom) in it. */
    class Line(val form: PDFormXObject, val left: Double, val baseline: Double)

    private fun paint(size: Float) = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).apply { textSize = size; hinting = Paint.HINTING_OFF }

    private fun Paint.style(r: TextRun) = apply {
        typeface = Typeface.create(PdfStudio.helvetica ?: Typeface.SANS_SERIF, when {
            r.bold && r.italic -> Typeface.BOLD_ITALIC; r.bold -> Typeface.BOLD; r.italic -> Typeface.ITALIC; else -> Typeface.NORMAL
        })
        isUnderlineText = r.underline
    }

    private val RTL = setOf(Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC)

    /** Width of [r] at [size]. */
    fun width(r: TextRun, size: Double): Double = paint(100f).style(r).measureText(r.text) * size / 100

    fun lines(doc: PDDocument, lines: List<List<TextRun>>, size: Double, color: String, opacity: Double): List<Line?> {
        val left = size; val above = size * 1.6; val height = ceil(size * 2.6).toInt() + 1
        val bytes = ByteArrayOutputStream()
        val pdf = PdfDocument()
        try {
            lines.filter { it.isNotEmpty() }.forEachIndexed { i, line ->
                val width = ceil(line.sumOf { width(it, size) } + 2 * left).toInt() + 1
                val page = pdf.startPage(PdfDocument.PageInfo.Builder(width, height, i + 1).create())
                var x = left.toFloat()
                for (r in line) {
                    val p = paint(size.toFloat()).style(r).apply { this.color = Rgb.of(r.color ?: color).argb(opacity) }
                    page.canvas.drawText(r.text, x, above.toFloat(), p)
                    x += width(r, size).toFloat()
                }
                pdf.finishPage(page)
            }
            if (lines.any { it.isNotEmpty() }) pdf.writeTo(bytes)
        } finally { pdf.close() }
        if (bytes.size() == 0) return lines.map { null }
        PDDocument.load(ByteArrayInputStream(bytes.toByteArray()), MemoryUsageSetting.setupMainMemoryOnly()).use { made ->
            val importer = LayerUtility(doc)
            var page = 0
            return lines.map { line ->
                if (line.isEmpty()) return@map null
                val form = importer.importPageAsForm(made, page++)
                form.resources?.let { res -> res.fontNames.forEach { n -> (res.cosObject.getCOSDictionary(COSName.FONT)?.getDictionaryObject(n) as? COSDictionary)?.let(::plainIdeographs) } }
                // PDFium puts right-to-left letters in reading order itself, and would turn this text around
                if (line.any { r -> r.text.any { Character.getDirectionality(it) in RTL } }) return@map Line(form, left, height - above)
                val drawing = form.contentStream.toByteArray()
                val text = "FEFF" + line.joinToString("") { it.text }.map { "%04X".format(it.code) }.joinToString("")
                form.contentStream.createOutputStream(COSName.FLATE_DECODE).use {
                    it.write("/Span <</ActualText <$text>>> BDC\n".toByteArray()); it.write(drawing); it.write("\nEMC\n".toByteArray())
                }
                Line(form, left, height - above)
            }
        }
    }

    private const val REACH = 100_000f

    /** One word for the text of a page (see [WordDrawer]), in the fonts of the device. All of it goes one way, so its letters are shaped together. */
    fun word(doc: PDDocument, word: String, rtl: Boolean, family: FontFamilyKind, bold: Boolean, italic: Boolean, color: String): WordDrawer.Word {
        val size = WordDrawer.SIZE.toFloat()
        val paint = paint(size).style(TextRun(word, bold = bold, italic = italic)).apply { this.color = Rgb.of(color).argb(1.0) }
        val style = paint.typeface.style
        if (family == FontFamilyKind.SERIF) paint.typeface = Typeface.create(Typeface.SERIF, style)
        if (family == FontFamilyKind.MONO) paint.typeface = Typeface.create(Typeface.MONOSPACE, style)
        // marks are drawn with their letter; pictures of emoji could not be edited again
        val missing = word.points().filter { c ->
            c in 0x1F000..0x1FBFF || c == 0xFE0F || Character.getType(c).toByte() !in listOf(Character.NON_SPACING_MARK, Character.COMBINING_SPACING_MARK, Character.ENCLOSING_MARK, Character.FORMAT) && !paint.hasGlyph(string(c))
        }
        if (missing.isNotEmpty()) throw EditTextException(EditTextException.Reason.NO_FONT, missing.distinct().joinToString("") { string(it) })
        val advance = paint.getRunAdvance(word, 0, word.length, 0, word.length, rtl, word.length)
        val left = size; val above = size * 2; val height = size * 3.5f
        val bytes = ByteArrayOutputStream()
        val pdf = PdfDocument()
        try {
            val page = pdf.startPage(PdfDocument.PageInfo.Builder(ceil(advance + 2 * left).toInt() + 1, height.toInt(), 1).create())
            page.canvas.drawTextRun(word, 0, word.length, 0, word.length, left, above, rtl, paint)
            pdf.finishPage(page)
            pdf.writeTo(bytes)
        } finally { pdf.close() }
        PDDocument.load(ByteArrayInputStream(bytes.toByteArray()), MemoryUsageSetting.setupMainMemoryOnly()).use { made ->
            val form = LayerUtility(doc).importPageAsForm(made, 0)
            form.resources?.let { res -> res.fontNames.forEach { n -> (res.cosObject.getCOSDictionary(COSName.FONT)?.getDictionaryObject(n) as? COSDictionary)?.let(::plainIdeographs) } }
            form.resources?.let { res -> res.fontNames.forEach { n -> (res.cosObject.getCOSDictionary(COSName.FONT)?.getDictionaryObject(n) as? COSDictionary)?.let { markStyle(it, bold, italic) } } }
            // a later edit can move the word far along its line, or make it larger: its glyphs must not be cut off then
            form.bBox = PDRectangle(-REACH, -REACH, 2 * REACH, 2 * REACH)
            unclip(form.cosObject)
            form.setMatrix(AffineTransform.getTranslateInstance(-left.toDouble(), -(height.toInt() - above).toDouble()))
            return WordDrawer.Word(form.cosObject, advance.toDouble(), trKey("the system font"))
        }
    }

    /** Android makes letters bold or slanted itself where a script has no such font. The font then says so, for the next edit. */
    private fun markStyle(font: COSDictionary, bold: Boolean, italic: Boolean) {
        val part = font.getCOSArray(COSName.DESCENDANT_FONTS)?.getObject(0) as? COSDictionary ?: font
        val about = part.getCOSDictionary(COSName.FONT_DESC) ?: return
        about.setInt(COSName.FLAGS, about.getInt(COSName.FLAGS, 0) or (if (bold) FORCE_BOLD else 0) or if (italic) ITALIC else 0)
    }

    private const val FORCE_BOLD = 0x40000
    private const val ITALIC = 0x40

    private val PAGE_CLIP = Regex("""(?<=\s|^)(?:[-+.\d]+\s+){4}re\s+W\*?\s+n(?=\s)""")

    /** Android cuts what it draws off at the edge of the page it was drawn on. */
    private fun unclip(form: COSStream) {
        val content = form.createInputStream().use { it.readBytes() }.toString(Charsets.ISO_8859_1)
        val clip = PAGE_CLIP.find(content) ?: return
        form.createOutputStream(COSName.FLATE_DECODE).use { it.write(content.removeRange(clip.range).toByteArray(Charsets.ISO_8859_1)) }
    }

    /**
     * Chinese fonts share a glyph between a character and its radical (U+751F and U+2F63), and the character map can name
     * the radical: a search for the character would then find nothing.
     */
    private fun plainIdeographs(font: COSDictionary) {
        val stream = font.getDictionaryObject(COSName.TO_UNICODE) as? COSStream ?: return
        val map = stream.createInputStream().use { it.readBytes() }.toString(Charsets.ISO_8859_1)
        val fixed = Regex("""(?m)^(<[0-9A-Fa-f]+>\s*(?:<[0-9A-Fa-f]+>\s*)?)<(2[EF][0-9A-Fa-f]{2})>""").replace(map) { m ->
            val codes = Regex("<([0-9A-Fa-f]+)>").findAll(m.groupValues[1]).map { it.groupValues[1].toInt(16) }.toList()
            if (codes.size == 2 && codes[0] != codes[1]) return@replace m.value // a run of radicals
            val c = java.text.Normalizer.normalize(m.groupValues[2].toInt(16).toChar().toString(), java.text.Normalizer.Form.NFKC)
            if (c.length != 1) m.value else m.groupValues[1] + "<%04X>".format(c[0].code)
        }
        if (fixed != map) stream.createOutputStream(COSName.FLATE_DECODE).use { it.write(fixed.toByteArray(Charsets.ISO_8859_1)) }
    }
}
