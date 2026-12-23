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
}
