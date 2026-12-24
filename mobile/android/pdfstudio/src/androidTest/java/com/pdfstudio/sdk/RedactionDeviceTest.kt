package com.pdfstudio.sdk

import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.pdf.Documents
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Applying redaction marks. The tests that remove content need a running server: `-e server http://10.0.2.2:8787`. */
@RunWith(AndroidJUnit4::class)
class RedactionDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val dir = File(instrumentation.targetContext.cacheDir, "test-redaction").apply { deleteRecursively(); mkdirs() }
    private val nowhere = PdfStudioServer("http://127.0.0.1:9")

    @Before fun setUp() = PdfStudio.init(instrumentation.targetContext)

    private fun server(): PdfStudioServer {
        val address = InstrumentationRegistry.getArguments().getString("server")
        assumeTrue("no server given", address != null)
        return PdfStudioServer(address!!)
    }

    private fun mark(page: Int, box: Box, kind: AnnotationKind = AnnotationKind.REDACT, id: String = "m$page") =
        Annotation(id = id, page = page, kind = kind, color = "#e5484d", rect = box, author = "User 1")

    /** Two cropped pages turned by [rotation], with a line to remove and a line to keep. */
    private fun sample(rotation: Int) = File(dir, "sample-$rotation.pdf").also { f ->
        PDDocument().use { doc ->
            repeat(2) { n ->
                val page = PDPage(PDRectangle(612f, 792f)).apply { cropBox = PDRectangle(20f, 30f, 560f, 720f); this.rotation = rotation }
                doc.addPage(page)
                PDPageContentStream(doc, page).use { cs ->
                    for ((text, y) in listOf("Secret 4711 on page $n" to 600f, "Public line on page $n" to 300f)) {
                        cs.beginText(); cs.setFont(PDType1Font.HELVETICA, 14f); cs.newLineAtOffset(100f, y); cs.showText(text); cs.endText()
                    }
                }
            }
            doc.documentInformation.author = "Hidden Author"
            doc.save(f)
        }
    }

    private fun page(file: File, index: Int): Bitmap = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd ->
        PdfRenderer(fd).use { r -> r.openPage(index).use { p ->
            Bitmap.createBitmap(p.width, p.height, Bitmap.Config.ARGB_8888).also { it.eraseColor(Color.WHITE); p.render(it, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY) }
        } }
    }

    private fun Bitmap.dark(x: Double, y: Double) = Color.red(getPixel(x.toInt(), y.toInt())) < 60

    @Test fun removesWhatIsUnderTheMarksAndKeepsTheRest() {
        val server = server()
        for (rotation in listOf(0, 90, 180, 270)) {
            val src = sample(rotation)
            val secret = PdfStudio.search(src, "Secret 4711").first { it.page == 0 }.rects.single().inset(-2.0)
            val marks = listOf(mark(0, secret), mark(0, Box(30.0, 30.0, 20.0, 20.0), AnnotationKind.RECT, "kept"),
                mark(0, secret, AnnotationKind.HIGHLIGHT, "over").copy(rect = null, rects = listOf(secret)))
            val marked = File(dir, "marked.pdf").also { PdfStudio.writeAnnotations(src, marks, it) }
            val before = marked.readBytes()
            val out = File(dir, "out-$rotation.pdf")

            val report = PdfStudio.applyRedactions(marked, out, server)
            assertEquals("$rotation", listOf(0) to 1, report.pages to report.regions)
            assertEquals("the highlight on the removed text", 1, report.annotationsRemoved)
            assertTrue("$rotation ${report.sanitized}", "document info" in report.sanitized)

            assertTrue("the original is unchanged", before.contentEquals(marked.readBytes()))
            assertEquals("$rotation", listOf(1), PdfStudio.search(out, "Secret 4711").map { it.page })
            assertEquals(listOf("kept"), PdfStudio.readAnnotations(out).map { it.id })
            assertEquals(null, Documents.load(out).use { it.documentInformation.author })
            page(out, 0).let { bmp ->
                for ((x, y) in listOf(secret.x + 1 to secret.y + 1, secret.maxX - 1 to secret.maxY - 1)) assertTrue("$rotation $x $y", bmp.dark(x, y))
                assertFalse("$rotation", bmp.dark(secret.x - 6, secret.y - 6)); assertFalse("$rotation", bmp.dark(secret.maxX + 6, secret.maxY + 6))
            }
        }
    }

    @Test fun formEntriesAreKept() {
        val filled = File(dir, "form.pdf").also { PdfStudio.fillForm(FormSample.write(File(dir, "empty.pdf")), mapOf("name" to "Asha Rao", "agree" to "true"), it) }
        val out = File(dir, "form-out.pdf")
        // over the heading, away from the fields
        PdfStudio.applyRedactions(filled, out, server(), annotations = listOf(mark(0, Box(50.0, 40.0, 200.0, 30.0))))
        assertEquals("Asha Rao" to "true", PdfStudio.readFormFields(out).associate { it.name to it.value }.let { it["name"] to it["agree"] })
    }

    @Test fun aProtectedFileStaysProtected() {
        val src = File(dir, "aes.pdf").apply { instrumentation.context.assets.open("encrypted/aes-256.pdf").use { i -> outputStream().use { i.copyTo(it) } } }
        val text = PdfStudio.search(File(dir, "open.pdf").also { o -> Documents.load(src, "user").use { d -> Documents.saveOpen(d, o) } }, "Secret page").single()
        val out = File(dir, "aes-out.pdf")
        PdfStudio.applyRedactions(src, out, server(), annotations = listOf(mark(0, text.rects.single())), password = "user")
        assertThrows(PdfPasswordException::class.java) { PdfStudio.readAnnotations(out) }
        for (password in listOf("user", "owner")) assertFalse(password, "Secret" in PdfStudio.extractText(out, password).first().text)
    }

    @Test fun whatCantBeAppliedLeavesNoFiles() {
        val src = sample(0); val out = File(dir, "none.pdf")
        assertEquals("There are no redaction marks to apply.", assertThrows(IllegalArgumentException::class.java) { PdfStudio.applyRedactions(src, out, nowhere) }.message)
        assertThrows(PdfStudioServerException::class.java) { PdfStudio.applyRedactions(src, out, nowhere, annotations = listOf(mark(0, Box(10.0, 10.0, 50.0, 50.0)))) }
        val locked = File(dir, "locked.pdf").apply { instrumentation.context.assets.open("encrypted/restricted-aes-256.pdf").use { i -> outputStream().use { i.copyTo(it) } } }
        assertThrows(PdfPermissionException::class.java) { PdfStudio.applyRedactions(locked, out, nowhere, annotations = listOf(mark(0, Box(10.0, 10.0, 50.0, 50.0)))) }
        assertEquals(setOf(src.name, locked.name), dir.list()!!.toSet())
    }
}
