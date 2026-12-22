package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import com.tom_roush.pdfbox.pdmodel.interactive.action.PDActionGoTo
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageFitDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.destination.PDPageXYZDestination
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDDocumentOutline
import com.tom_roush.pdfbox.pdmodel.interactive.documentnavigation.outline.PDOutlineItem
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Inserting, joining and extracting pages, and reading the outline. */
@RunWith(AndroidJUnit4::class)
class InsertExtractDeviceTest {
    private val ctx = InstrumentationRegistry.getInstrumentation().targetContext
    private val dir = File(ctx.cacheDir, "test-insert").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(ctx)

    /** [n] pages saying "[name] 1", "[name] 2"…, an outline with a chapter per page, and a mark on the first page. */
    private fun sample(name: String, n: Int): File {
        val plain = File(dir, "$name-plain.pdf")
        PDDocument().use { doc ->
            val outline = PDDocumentOutline(); doc.documentCatalog.documentOutline = outline
            for (i in 1..n) {
                val p = PDPage(PDRectangle(612f, 792f)); doc.addPage(p)
                PDPageContentStream(doc, p).use { cs ->
                    cs.beginText(); cs.setFont(PDType1Font.HELVETICA, 14f); cs.newLineAtOffset(72f, 500f); cs.showText("$name $i"); cs.endText()
                }
                val item = PDOutlineItem().apply {
                    title = "$name chapter $i"
                    if (i % 2 == 1) destination = PDPageXYZDestination().apply { page = p; left = 0; top = 592 }
                    else action = PDActionGoTo().apply { destination = PDPageFitDestination().apply { page = p } }
                }
                item.addLast(PDOutlineItem().apply { title = "no target" })
                outline.addLast(item)
            }
            doc.save(plain)
        }
        val f = File(dir, "$name.pdf")
        PdfStudio.writeAnnotations(plain, listOf(Annotation(id = "box", page = 0, kind = AnnotationKind.RECT, color = "#e5484d", rect = Box(70.0, 70.0, 100.0, 40.0), author = "User 1")), f)
        return f
    }

    private fun texts(f: File) = PdfStudio.extractText(f).map { it.text.trim() }

    @Test fun readsTheOutline() {
        val o = PdfStudio.readOutline(sample("A", 2))
        assertEquals(listOf("A chapter 1", "no target", "A chapter 2", "no target"), o.map { it.title })
        assertEquals(listOf(0, 1, 0, 1), o.map { it.level })
        assertEquals(listOf(0, null, 1, null), o.map { it.page })
        assertEquals(200.0, o[0].y!!, 0.01)
        assertTrue(PdfStudio.readOutline(FormSample.write(File(dir, "form.pdf"))).isEmpty())
    }

    @Test fun insertsPagesWithTheirMarksAndOutline() {
        val a = sample("A", 3); val b = sample("B", 2); val out = File(dir, "inserted.pdf")
        assertEquals(2, PdfStudio.insertPages(a, b, out, 1))
        assertEquals(listOf("A 1", "B 1", "B 2", "A 2", "A 3"), texts(out))
        val marks = PdfStudio.readAnnotations(out)
        assertEquals(listOf(0, 1), marks.map { it.page }.sorted())
        assertEquals("ids stay unique", 2, marks.map { it.id }.toSet().size)
        assertEquals(1, PdfStudio.readOutline(out).first { it.title == "B chapter 1" }.page)
        assertEquals(3, PdfStudio.readOutline(out).first { it.title == "A chapter 2" }.page)
        PdfStudio.insertBlankPage(out, File(dir, "blank.pdf"), 0)
        assertEquals(listOf("", "A 1", "B 1", "B 2", "A 2", "A 3"), texts(File(dir, "blank.pdf")))
        assertEquals(listOf(1, 2), PdfStudio.readAnnotations(File(dir, "blank.pdf")).map { it.page }.sorted())
        assertThrows(IllegalArgumentException::class.java) { PdfStudio.insertBlankPage(a, File(dir, "x.pdf"), 4) }
    }

    @Test fun joinsFilesAndKeepsBothForms() {
        val form = FormSample.write(File(dir, "form.pdf"))
        val out = PdfStudio.mergePdfs(listOf(form, sample("A", 1), form), File(dir, "joined.pdf"))
        assertEquals(3, texts(out).size)
        val names = PdfStudio.readFormFields(out).map { it.name }
        assertEquals(2 * PdfStudio.readFormFields(form).size, names.toSet().size)
        // the first form's page removed: its fields go with it
        val cut = File(dir, "cut.pdf")
        PdfStudio.editPages(out, cut, listOf(PageOp.Delete(0)))
        assertEquals(PdfStudio.readFormFields(form).size, PdfStudio.readFormFields(cut).size)
        PdfStudio.editPages(cut, File(dir, "cut2.pdf"), listOf(PageOp.Delete(1)))
        assertTrue(PdfStudio.readFormFields(File(dir, "cut2.pdf")).isEmpty())
    }

    @Test fun extractedFilesHoldOnlyTheirPages() {
        val a = sample("A", 3); val out = File(dir, "extracted.pdf")
        PdfStudio.extractPages(a, listOf(2, 0), out)
        assertEquals(listOf("A 3", "A 1"), texts(out))
        assertEquals(listOf(1), PdfStudio.readAnnotations(out).map { it.page })
        PdfStudio.editPages(a, File(dir, "deleted.pdf"), listOf(PageOp.Delete(1)))
        // the outline still names the deleted page, but nothing of it may stay in the file
        for (f in listOf(out, File(dir, "deleted.pdf"))) PDDocument.load(f).use { doc ->
            val pages = doc.document.objects.mapNotNull { it.`object` as? COSDictionary }.count { it.getCOSName(COSName.TYPE) == COSName.PAGE }
            assertEquals(doc.numberOfPages, pages)
        }
        assertEquals(null, PdfStudio.readOutline(File(dir, "deleted.pdf")).first { it.title == "A chapter 2" }.page)
        assertThrows(IllegalArgumentException::class.java) { PdfStudio.extractPages(a, listOf(3), out) }
    }

    @Test fun protectedFilesKeepTheirProtection() {
        fun asset(name: String) = File(dir, name).also { f -> InstrumentationRegistry.getInstrumentation().context.assets.open("encrypted/$name").use { i -> f.outputStream().use { i.copyTo(it) } } }
        val locked = asset("aes-256.pdf"); val out = File(dir, "locked-out.pdf")
        val n = PdfStudio.extractText(locked, "user").size
        assertThrows(PdfPermissionException::class.java) { PdfStudio.insertBlankPage(asset("restricted-aes-256.pdf"), out, 0) }
        assertEquals(1, PdfStudio.insertPages(locked, sample("A", 1), out, 0, password = "owner"))
        assertThrows(PdfPasswordException::class.java) { PdfStudio.readAnnotations(out) }
        assertEquals(n + 1, PdfStudio.extractText(out, "user").size)
        // and a protected file can be added to an open one
        assertEquals(n, PdfStudio.insertPages(sample("A", 1), locked, out, 1, otherPassword = "user"))
        assertEquals(n + 1, texts(out).size)
        assertFalse(PDDocument.load(out).use { it.isEncrypted })
    }
}
