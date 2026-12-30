package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Changing the text of a page with the fonts of the device. */
@RunWith(AndroidJUnit4::class)
class TextEditDeviceTest {
    private val ctx = InstrumentationRegistry.getInstrumentation().targetContext
    private val dir = File(ctx.cacheDir, "test-edit").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(ctx)

    private fun sample() = File(dir, "sample.pdf").also { f ->
        PDDocument().use { doc ->
            val page = PDPage(PDRectangle(612f, 792f)); doc.addPage(page)
            PDPageContentStream(doc, page).use { it.beginText(); it.setFont(PDType1Font.HELVETICA, 14f); it.newLineAtOffset(72f, 700f); it.showText("Sample page for PDF Studio"); it.endText() }
            doc.save(f)
        }
    }

    private fun edit(from: File, to: String, name: String): Pair<File, TextEditResult> {
        val out = File(dir, "$name.pdf")
        return out to PdfStudio.replaceText(from, out, 0, PdfStudio.readTextLines(from, 0).single(), to)
    }

    @Test fun writesOtherScriptsWithTheSystemFonts() {
        for ((name, word) in mapOf("hi" to "नमस्ते", "ja" to "日本語", "th" to "สวัสดี", "ta" to "தமிழ்", "ru" to "Привет", "el" to "Ελλάδα")) {
            val (first, r) = edit(sample(), "Sample $word page", name)
            assertNotNull(word, r.substitute)
            val line = PdfStudio.readTextLines(first, 0).single()
            assertEquals("Sample $word page", line.text); assertNull(word, line.locked)
            assertEquals(72.0, line.quad[0].x, 0.01)
            // and once more: the word stays when text around it changes, and goes when it is replaced
            val (more, _) = edit(first, "The sample $word page 2", "$name-more")
            assertEquals("The sample $word page 2", PdfStudio.readTextLines(more, 0).single().text)
            val (gone, _) = edit(more, "The sample page 2", "$name-gone")
            assertEquals("The sample page 2", PdfStudio.readTextLines(gone, 0).single().text)
            assertFalse(word in PdfStudio.extractText(gone).single().text)
        }
    }

    @Test fun refusesWhatItCantWrite() {
        for (text in listOf("Sample مرحبا", "Sample 😀", "Sample \uDBFF\uDFFD")) {
            val e = runCatching { edit(sample(), text, "refused") }.exceptionOrNull()
            assertEquals(text, EditTextException.Reason.NO_FONT, (e as? EditTextException)?.reason)
        }
    }

    @Test fun ownerHasToAllowIt() {
        val f = File(dir, "restricted.pdf").also { out -> InstrumentationRegistry.getInstrumentation().context.assets.open("encrypted/restricted-aes-256.pdf").use { i -> out.outputStream().use { i.copyTo(it) } } }
        val line = PdfStudio.readTextLines(f, 0).first(); val out = File(dir, "allowed.pdf")
        assertTrue(runCatching { PdfStudio.replaceText(f, out, 0, line, "Changed") }.exceptionOrNull() is PdfPermissionException)
        PdfStudio.replaceText(f, out, 0, line, "Changed", "owner")
        assertEquals("Changed", PdfStudio.readTextLines(out, 0).first().text)
        assertTrue(PdfPermission.MODIFY !in PdfStudio.permissions(out))
    }

    private val words = "The quick brown fox jumps over the lazy dog while the small cat sleeps in the warm sun and nobody in the house makes any noise at all today"

    /** [words] in lines 220 wide, 15 apart, the first at 700; [below] is a line of its own further down. */
    private fun paragraph(centred: Boolean = false, below: Double? = null) = File(dir, "paragraph.pdf").also { f ->
        PDDocument().use { doc ->
            val page = PDPage(PDRectangle(612f, 792f)); doc.addPage(page); val font = PDType1Font.HELVETICA
            fun wide(s: String) = font.getStringWidth(s) * 0.012f
            val lines = words.split(' ').fold(listOf<String>()) { l, w -> if (l.isNotEmpty() && wide("${l.last()} $w") <= 220) l.dropLast(1) + "${l.last()} $w" else l + w }
            PDPageContentStream(doc, page).use {
                fun line(s: String, x: Float, y: Float) { it.beginText(); it.setFont(font, 12f); it.newLineAtOffset(x, y); it.showText(s); it.endText() }
                lines.forEachIndexed { i, s -> line(s, 72 + if (centred) (220 - wide(s)) / 2 else 0f, 700f - i * 15) }
                if (below != null) line("Below", 72f, below.toFloat())
            }
            doc.save(f)
        }
    }

    private fun change(from: File, name: String, look: TextLook = TextLook(), text: (String) -> String = { it }): Pair<File, TextEditResult> {
        val out = File(dir, "$name.pdf"); val block = PdfStudio.readTextBlocks(from, 0).first()
        return out to PdfStudio.replaceTextBlock(from, out, 0, block, text(block.text), look)
    }

    /** Is anything dark drawn in this part of the first page (PDF units)? */
    private fun ink(f: File, left: Double, bottom: Double, right: Double, top: Double): Boolean =
        android.os.ParcelFileDescriptor.open(f, android.os.ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> android.graphics.pdf.PdfRenderer(fd).use { r -> r.openPage(0).use { page ->
            val b = android.graphics.Bitmap.createBitmap(1224, 1584, android.graphics.Bitmap.Config.ARGB_8888).apply { eraseColor(android.graphics.Color.WHITE) }
            page.render(b, null, null, android.graphics.pdf.PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            (left.toInt() * 2 until right.toInt() * 2).any { x -> ((792 - top).toInt() * 2 until (792 - bottom).toInt() * 2).any { y -> android.graphics.Color.green(b.getPixel(x, y)) < 128 } }
        } } }

    @Test fun paragraphsWrapAgain() {
        val from = paragraph(); val before = from.readBytes()
        val block = PdfStudio.readTextBlocks(from, 0).single()
        assertEquals(words, block.text); assertEquals(PdfStudio.readTextLines(from, 0).map { it.id }, block.lines)
        val (out, r) = change(from, "wrapped") { it.replace("lazy dog", "lazy and very sleepy old dog").replace("today", "today, and that is how it stays for now") }
        assertNull(r.substitute); assertEquals(1.0, r.narrowed, 0.0)
        val lines = PdfStudio.readTextLines(out, 0)
        assertEquals(block.lines.size + 1, lines.size)
        assertTrue(lines.all { it.quad[0].x > 71.9 && it.quad[1].x < 292.5 })
        assertTrue(lines.map { it.quad[0].y }.sortedDescending().zipWithNext().all { (a, b) -> kotlin.math.abs(a - b - 15) < 0.01 })
        assertEquals(words.replace("lazy dog", "lazy and very sleepy old dog").replace("today", "today, and that is how it stays for now"), PdfStudio.readTextBlocks(out, 0).single().text)
        assertTrue("the source stays as it was", before.contentEquals(from.readBytes()))
        val (gone, _) = change(out, "gone") { "" }
        assertEquals(emptyList<EditableBlock>(), PdfStudio.readTextBlocks(gone, 0))
    }

    @Test fun centredParagraphsStayCentred() {
        val (out, _) = change(paragraph(centred = true), "centred") { it.replace("cat sleeps", "black and white cat sleeps soundly") }
        val lines = PdfStudio.readTextLines(out, 0)
        assertTrue(lines.size > 3)
        for (l in lines) assertEquals(l.text, 182.0, (l.quad[0].x + l.quad[1].x) / 2, 0.6)
    }

    @Test fun aParagraphStopsAtWhatIsBelow() {
        val long = " and so on".repeat(30)
        val e = runCatching { change(paragraph(below = 630.0), "full") { it + long } }.exceptionOrNull()
        assertEquals(EditTextException.Reason.NO_ROOM, (e as? EditTextException)?.reason)
        assertTrue(change(paragraph(), "free") { it + long }.first.length() > 0)
    }

    @Test fun changesTheLookOfAParagraph() {
        val (out, _) = change(paragraph(), "look", TextLook(size = 15.0, color = "#cc0000", family = FontFamilyKind.SERIF, bold = true))
        val b = PdfStudio.readTextBlocks(out, 0).single()
        assertEquals(words, b.text); assertEquals(15.0, b.size, 0.001); assertEquals("#cc0000", b.color); assertEquals("Times-Bold", b.font); assertTrue(b.bold)
        assertTrue(runCatching { TextLook(color = "red") }.isFailure); assertTrue(runCatching { TextLook(size = 0.0) }.isFailure)
        // read before the change: no longer the same text
        val stale = PdfStudio.readTextBlocks(paragraph(), 0).single().copy(text = "Other")
        assertEquals(EditTextException.Reason.CHANGED, (runCatching { PdfStudio.replaceTextBlock(out, File(dir, "stale.pdf"), 0, stale, "x") }.exceptionOrNull() as? EditTextException)?.reason)
    }

    @Test fun paragraphsTakeWordsOfOtherScripts() {
        for ((name, word) in mapOf("hi" to "नमस्ते", "ja" to "日本語", "ta" to "தமிழ்", "ru" to "Привет")) {
            val (out, r) = change(paragraph(), "p-$name") { it.replace("cat", word) }
            assertNotNull(word, r.substitute)
            val lines = PdfStudio.readTextLines(out, 0)
            assertEquals(words.replace("cat", word), lines.sortedByDescending { it.quad[0].y }.joinToString(" ") { it.text })
            // the word is moved far along its line, then gets another size and font: it is still drawn
            val at = lines.first { word in it.text }
            for ((step, look) in listOf(TextLook(), TextLook(size = 14.0), TextLook(bold = true, color = "#0000ff")).withIndex()) {
                val short = File(dir, "p-$name-short.pdf"); PdfStudio.replaceText(out, short, 0, at, "a $word"); val moved = File(dir, "p-$name-$step.pdf")
                val b = PdfStudio.readTextBlocks(short, 0).first { word in it.text }
                PdfStudio.replaceTextBlock(short, moved, 0, b, "wonderful wonderful $word", look)
                val l = PdfStudio.readTextLines(moved, 0).first { word in it.text }
                assertEquals("wonderful wonderful $word", l.text)
                assertTrue("$word $step", ink(moved, l.quad[1].x - 12, l.quad[0].y, l.quad[1].x, l.quad[2].y))
            }
        }
    }

    @Test fun ownerHasToAllowParagraphsToo() {
        val f = File(dir, "restricted-p.pdf").also { out -> InstrumentationRegistry.getInstrumentation().context.assets.open("encrypted/restricted-aes-256.pdf").use { i -> out.outputStream().use { i.copyTo(it) } } }
        val block = PdfStudio.readTextBlocks(f, 0).first(); val out = File(dir, "allowed-p.pdf")
        assertTrue(runCatching { PdfStudio.replaceTextBlock(f, out, 0, block, "Changed") }.exceptionOrNull() is PdfPermissionException)
        PdfStudio.replaceTextBlock(f, out, 0, block, "Changed", password = "owner")
        assertEquals("Changed", PdfStudio.readTextBlocks(out, 0).first().text)
    }
}
