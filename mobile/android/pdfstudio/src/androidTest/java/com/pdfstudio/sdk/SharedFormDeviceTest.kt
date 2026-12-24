package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.pdf.FormFields
import com.pdfstudio.sdk.sharing.FormValue
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDChoice
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Form entries of a shared document, as the web app sends them. */
@RunWith(AndroidJUnit4::class)
class SharedFormDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val dir = File(instrumentation.targetContext.cacheDir, "test-shared-form").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(instrumentation.targetContext)

    @Test fun entriesFromTheWeb() {
        val form = File(dir, "form.pdf").apply { instrumentation.context.assets.open("form.pdf").use { i -> outputStream().use { i.copyTo(it) } } }
        val out = File(dir, "filled.pdf")
        FormFields.fillShared(form, mapOf(
            "name" to FormValue.Text("Asha Rao"), "agree" to FormValue.Checked(true), "mode" to FormValue.Text("Campus"),
            "course" to FormValue.Text("Commerce"), "days" to FormValue.Choices(listOf("Mon", "Wed", "Someday")),
            "missing" to FormValue.Text("x"), "agree.no" to FormValue.Checked(true),
        ), out)
        val values = PdfStudio.readFormFields(out).associate { it.name to it.value }
        assertEquals(mapOf("name" to "Asha Rao", "agree" to "true", "mode" to "Campus", "course" to "Commerce", "days" to "Mon"), values)
        assertEquals(listOf("Mon", "Wed"), Documents.load(out).use { (it.documentCatalog.acroForm.getField("days") as PDChoice).value })
        assertEquals(setOf("days"), FormFields.multiSelect(form))
        // a value of the wrong kind changes nothing and does not fail
        FormFields.fillShared(form, mapOf("mode" to FormValue.Text("Nowhere"), "course" to FormValue.Checked(true)), out)
        assertEquals("", PdfStudio.readFormFields(out).first { it.name == "mode" }.value)
    }
}
