package com.pdfstudio.sdk

import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.viewer.DocumentLoader
import com.pdfstudio.sdk.viewer.ViewerConfig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Password-protected PDFs (mobile/shared/encrypted): opened, changed and saved with the same protection. */
@RunWith(AndroidJUnit4::class)
class ProtectedPdfDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val ctx = instrumentation.targetContext
    private val dir = File(ctx.cacheDir, "test-protected").apply { deleteRecursively(); mkdirs() }
    private val kinds = listOf("rc4-40", "rc4-128", "aes-128", "aes-256-r5", "aes-256")

    @Before fun setUp() = PdfStudio.init(ctx)

    private fun sample(name: String) = File(dir, "$name.pdf").apply {
        instrumentation.context.assets.open("encrypted/$name.pdf").use { i -> outputStream().use { i.copyTo(it) } }
    }

    private fun box() = Annotation(id = "box-1", page = 0, kind = AnnotationKind.RECT, color = "#e5484d", rect = Box(70.0, 70.0, 100.0, 40.0),
        author = "User 1", comment = "Größe (ok)")

    private fun check(file: File, password: String, kind: String) {
        assertEquals(kind, "Secret page (one)", PdfStudio.extractText(file, password).first().text.trim())
        val marks = PdfStudio.readAnnotations(file, password).associateBy { it.id }
        assertEquals(kind, "Größe (ok)", marks.getValue("box-1").comment)
        assertEquals(kind, "Asha", PdfStudio.readFormFields(file, password).single { it.name == "name" }.value)
    }

    @Test fun copiesKeepThePasswords() {
        for (kind in kinds) {
            val src = sample(kind)
            assertEquals("शाबाश (good)", PdfStudio.readAnnotations(src, "user").single().let { it.comment ?: it.text })
            val out = File(dir, "$kind-out.pdf")
            PdfStudio.writeAnnotations(src, listOf(box()), out, password = "user")
            check(out, "user", kind); check(out, "owner", kind)
            assertFalse(kind, String(out.readBytes(), Charsets.ISO_8859_1).contains("box-1"))
            assertFalse(kind, assertThrows(PdfPasswordException::class.java) { PdfStudio.readAnnotations(out) }.wrong)
            assertTrue(kind, assertThrows(PdfPasswordException::class.java) { PdfStudio.readAnnotations(out, "nope") }.wrong)
        }
    }

    @Test fun theViewersPlainCopyIsProtectedAgain() {
        for (kind in kinds) {
            val src = sample(kind)
            assertThrows(PdfPasswordException::class.java) { DocumentLoader.open(src, ViewerConfig(), dir) }
            val doc = DocumentLoader.open(src, ViewerConfig(), dir, "user")
            ParcelFileDescriptor.open(doc.file, ParcelFileDescriptor.MODE_READ_ONLY).use { fd -> PdfRenderer(fd).use { assertEquals(1, it.pageCount) } }
            val plain = File(dir, "$kind-plain.pdf"); val out = File(dir, "$kind-viewer.pdf")
            PdfStudio.writeAnnotations(doc.file, doc.annotations + box(), plain)
            Documents.protectLike(doc.original, doc.password, plain, out)
            check(out, "user", kind); check(out, "owner", kind)
            assertThrows(PdfPasswordException::class.java) { PdfStudio.readAnnotations(out) }
        }
    }

    @Test fun restrictionsNeedTheOwnerPassword() {
        for (kind in listOf("restricted-aes-128", "restricted-aes-256")) {
            val src = sample(kind); val out = File(dir, "$kind-out.pdf")
            assertTrue(kind, PdfStudio.permissions(src).isEmpty())
            assertThrows(PdfPermissionException::class.java) { PdfStudio.writeAnnotations(src, listOf(box()), out) }
            assertThrows(PdfPermissionException::class.java) { PdfStudio.fillForm(src, mapOf("name" to "Ravi"), out) }
            assertThrows(PdfPermissionException::class.java) { PdfStudio.editPages(src, out, listOf(PageOp.Rotate(0))) }
            PdfStudio.writeAnnotations(src, listOf(box()), out, password = "owner")
            check(out, "", kind) // still opens without a password, still restricted
            assertTrue(kind, PdfStudio.permissions(out).isEmpty())
        }
    }
}
