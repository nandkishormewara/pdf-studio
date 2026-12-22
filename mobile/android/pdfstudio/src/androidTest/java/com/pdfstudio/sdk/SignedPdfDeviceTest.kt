package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.viewer.DocumentLoader
import com.pdfstudio.sdk.viewer.ViewerConfig
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Signed PDFs (mobile/shared/signed): marks and form entries go after the signed bytes. The files stay in the app's
 * cache; server/tests/check_signed.py checks the signatures themselves.
 */
@RunWith(AndroidJUnit4::class)
class SignedPdfDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val ctx = instrumentation.targetContext
    private val dir = File(ctx.cacheDir, "test-signed").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(ctx)

    private fun sample(name: String) = File(ctx.cacheDir, "$name-src.pdf").apply {
        instrumentation.context.assets.open("signed/$name.pdf").use { i -> outputStream().use { i.copyTo(it) } }
    }

    private val box = Annotation(id = "box-1", page = 0, kind = AnnotationKind.RECT, color = "#e5484d", rect = Box(100.0, 300.0, 80.0, 40.0),
        author = "User 1", comment = "Checked")

    private fun assertContinues(out: File, src: File) =
        assertArrayEquals(src.readBytes(), out.readBytes().copyOf(src.length().toInt()))

    @Test fun marksAndFormEntriesAreAddedAfterTheSignature() {
        for (kind in listOf("signed", "signed-streams")) {
            val src = sample(kind)
            assertTrue(PdfStudio.keepsSignatures(src, annotations = true, formValues = true))
            val marked = File(dir, "$kind-marks.pdf")
            PdfStudio.writeAnnotations(src, listOf(box), marked)
            assertContinues(marked, src)
            assertEquals(listOf("mark-1", "box-1"), PdfStudio.readAnnotations(marked).map { it.id })
            val filled = File(dir, "$kind-form.pdf")
            assertEquals(1, PdfStudio.fillForm(marked, mapOf("name" to "Ravi"), filled))
            assertContinues(filled, marked)
            assertEquals("Ravi", PdfStudio.readFormFields(filled).single { it.name == "name" }.value)
            val merged = File(dir, "$kind-xfdf.pdf")
            PdfStudio.mergeXfdf(src, PdfStudio.exportXfdf(marked), merged)
            assertContinues(merged, src)
            assertEquals(setOf("mark-1", "box-1"), PdfStudio.readAnnotations(merged).map { it.id }.toSet())
        }
    }

    @Test fun theViewerKeepsSignatures() {
        for (kind in listOf("signed", "signed-streams")) {
            val src = sample(kind)
            val doc = DocumentLoader.open(src, ViewerConfig(), ctx.cacheDir)
            val same = File(dir, "$kind-same.pdf")
            assertTrue(DocumentLoader.save(doc, doc.file, doc.annotations, same, pagesEdited = false, dir = ctx.cacheDir))
            assertArrayEquals(src.readBytes(), same.readBytes())
            val filled = File(ctx.cacheDir, "$kind-filled.pdf")
            PdfStudio.fillForm(doc.file, mapOf("name" to "Ravi"), filled)
            val out = File(dir, "$kind-viewer.pdf")
            val marks = listOf(doc.annotations.single().copy(color = "#5ab0ff"), box)
            assertTrue(DocumentLoader.save(doc, filled, marks, out, pagesEdited = false, dir = ctx.cacheDir))
            assertContinues(out, src)
            assertEquals(listOf("mark-1" to "#5ab0ff", "box-1" to "#e5484d"), PdfStudio.readAnnotations(out).map { it.id to it.color })
            assertEquals("Ravi", PdfStudio.readFormFields(out).single { it.name == "name" }.value)
            val again = DocumentLoader.open(out, ViewerConfig(), ctx.cacheDir)
            val removed = File(dir, "$kind-removed.pdf")
            assertTrue(DocumentLoader.save(again, again.file, again.annotations.drop(1), removed, pagesEdited = false, dir = ctx.cacheDir))
            assertEquals(listOf("box-1"), PdfStudio.readAnnotations(removed).map { it.id })
            // a save after one that added no objects must not reuse numbers
            val last = File(dir, "$kind-again.pdf")
            PdfStudio.writeAnnotations(removed, listOf(box.copy(id = "box-2", kind = AnnotationKind.ELLIPSE)), last)
            assertContinues(last, removed)
            assertEquals(listOf("box-1", "box-2"), PdfStudio.readAnnotations(last).map { it.id })
            assertEquals("Ravi", PdfStudio.readFormFields(last).single { it.name == "name" }.value)
            assertFalse(DocumentLoader.save(doc, doc.file, marks, File(ctx.cacheDir, "x.pdf"), pagesEdited = true, dir = ctx.cacheDir))
        }
    }

    @Test fun certifiedDocumentsSayWhatTheyAllow() {
        val certified = sample("certified")
        assertFalse(PdfStudio.keepsSignatures(certified))
        assertTrue(PdfStudio.keepsSignatures(certified, annotations = false, formValues = true))
        assertFalse(PdfStudio.keepsSignatures(sample("locked"), annotations = false, formValues = true))
        PdfStudio.fillForm(certified, mapOf("name" to "Ravi"), File(dir, "certified-form.pdf"))
        val rewritten = File(ctx.cacheDir, "rewritten.pdf")
        PdfStudio.writeAnnotations(certified, listOf(box), rewritten)
        assertFalse(PdfStudio.keepsSignatures(rewritten))
    }
}
