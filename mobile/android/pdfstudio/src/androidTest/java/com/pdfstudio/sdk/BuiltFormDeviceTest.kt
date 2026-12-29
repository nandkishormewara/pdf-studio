package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** A form made with the web app's form builder. */
@RunWith(AndroidJUnit4::class)
class BuiltFormDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val dir = File(instrumentation.targetContext.cacheDir, "test-built-form").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(instrumentation.targetContext)

    @Test fun fillsAFormMadeOnTheWeb() {
        val form = File(dir, "form.pdf").apply { instrumentation.context.assets.open("built-form.pdf").use { i -> outputStream().use { i.copyTo(it) } } }
        val fields = PdfStudio.readFormFields(form).associateBy { it.name }
        assertEquals(
            mapOf(
                "Full name" to FormFieldKind.TEXT, "Date of birth" to FormFieldKind.TEXT, "address.country" to FormFieldKind.DROPDOWN,
                "Choice" to FormFieldKind.RADIO, "I agree to the terms" to FormFieldKind.CHECKBOX,
            ),
            fields.mapValues { it.value.kind },
        )
        assertTrue(fields.getValue("Full name").required)
        assertEquals(listOf("India", "Oman", "भारत"), fields.getValue("address.country").options)
        assertEquals(setOf("Classroom", "Online"), fields.getValue("Choice").options.toSet())

        val out = File(dir, "filled.pdf")
        val values = mapOf("Full name" to "Asha Rao", "address.country" to "Oman", "Choice" to "Classroom", "I agree to the terms" to "true")
        assertEquals(4, PdfStudio.fillForm(form, values, out))
        assertEquals(values + ("Date of birth" to ""), PdfStudio.readFormFields(out).associate { it.name to it.value })
    }
}
