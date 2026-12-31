package com.pdfstudio.sdk

import android.graphics.Color
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.os.Build
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.pdf.PageRenderer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Building a form on a device, together with filling it in. */
@RunWith(AndroidJUnit4::class)
class BuildFormDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()
    private val dir = File(instrumentation.targetContext.cacheDir, "test-build-form").apply { deleteRecursively(); mkdirs() }
    private var n = 0
    private fun next() = File(dir, "${n++}.pdf")

    @Before fun setUp() = PdfStudio.init(instrumentation.targetContext)

    private fun sample() = next().apply { instrumentation.context.assets.open("built-form.pdf").use { i -> outputStream().use { i.copyTo(it) } } }
    private fun values(f: File) = PdfStudio.readFormFields(f).associate { it.name to it.value }
    private fun fill(f: File, vararg v: Pair<String, String>) = next().also { assertEquals(v.size, PdfStudio.fillForm(f, mapOf(*v), it)) }
    private fun change(f: File, name: String, c: FormFieldChange, i: Int = 0) = next().also { PdfStudio.changeFormField(f, it, PdfStudio.readFormBoxes(f).filter { b -> b.name == name }[i], c) }

    @Test fun whatIsFilledInStays() {
        var pdf = fill(sample(), "Full name" to "Asha Rao", "address.country" to "Oman", "Choice" to "Classroom", "I agree to the terms" to "true")
        pdf = change(pdf, "Full name", FormFieldChange(name = "applicant.name", fontSize = 9.0))
        pdf = change(pdf, "I agree to the terms", FormFieldChange(name = "agree"))
        val classroom = PdfStudio.readFormBoxes(pdf).filter { it.name == "Choice" }.indexOfFirst { it.value == "Classroom" }
        pdf = change(pdf, "Choice", FormFieldChange(name = "Mode", value = "At home"), classroom)
        assertEquals("Asha Rao", values(pdf)["applicant.name"])
        assertEquals("true", values(pdf)["agree"])
        assertEquals("At home", values(pdf)["Mode"])
        assertEquals("Oman", values(pdf)["address.country"])
        // a choice that is gone is cleared
        pdf = change(pdf, "address.country", FormFieldChange(options = listOf("India", "Nepal")))
        assertEquals("", values(pdf)["address.country"])
        assertEquals("Asha R.", values(fill(pdf, "applicant.name" to "Asha R."))["applicant.name"])
    }

    /** Dark points inside a box as Android draws the page. */
    private fun ink(pdf: File, b: FormFieldBox, formsAreDrawn: Boolean): Int =
        PageRenderer.open(pdf, formsAreDrawn).use { r -> r.openPage(b.page).use { p ->
            val map = Bitmap.createBitmap(p.width * 2, p.height * 2, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
            p.render(map, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            val i = b.rect.inset(2.0)
            ((i.x * 2).toInt() until (i.maxX * 2).toInt()).sumOf { x -> ((i.y * 2).toInt() until (i.maxY * 2).toInt()).count { y -> Color.red(map.getPixel(x, y)) < 100 } }
        } }

    @Test fun aFormFromNothing() {
        var pdf = next()
        PdfStudio.insertBlankPage(sample(), pdf, 1)
        val new = listOf(
            NewFormField(1, Box(40.0, 100.0, 180.0, 22.0), FormFieldType.TEXT, "Name"),
            NewFormField(1, Box(40.0, 140.0, 14.0, 14.0), FormFieldType.CHECKBOX, "ok"),
            NewFormField(1, Box(40.0, 170.0, 14.0, 14.0), FormFieldType.RADIO, "Kind", value = "Online"),
            NewFormField(1, Box(40.0, 190.0, 14.0, 14.0), FormFieldType.RADIO, "Kind", value = "\u0939\u093e\u0901", group = "Kind"),
            NewFormField(1, Box(40.0, 220.0, 160.0, 22.0), FormFieldType.DROPDOWN, "City", options = listOf("Pune", "\u092a\u0941\u0923\u0947")),
            NewFormField(1, Box(40.0, 260.0, 180.0, 48.0), FormFieldType.SIGNATURE, "Sign"),
        )
        for (f in new) pdf = next().also { out -> assertEquals(f.type, PdfStudio.addFormField(pdf, out, f).type) }
        val made = PdfStudio.readFormBoxes(pdf).filter { it.page == 1 }
        assertEquals(new.map { it.type }, made.map { it.type })
        assertEquals(listOf("Online", "\u0939\u093e\u0901"), made.filter { it.type == FormFieldType.RADIO }.map { it.value })

        val full = fill(pdf, "Name" to "Asha Rao", "ok" to "true", "City" to "Pune", "Kind" to "Online")
        assertEquals("true", values(full)["ok"]); assertEquals("Asha Rao", values(full)["Name"]); assertEquals("Online", values(full)["Kind"])
        // the page Android draws shows them
        for (system in listOf(Build.VERSION.SDK_INT >= 35, false).distinct()) {
            for (i in listOf(0, 1, 2, 4)) assertTrue("field $i, by the system: $system", ink(full, made[i], system) > ink(pdf, made[i], system) + 10)
            assertEquals(ink(pdf, made[3], system), ink(full, made[3], system))
        }
        assertEquals("a copy was left behind", emptyList<String>(), dir.list()!!.filter { it.startsWith("pages") })
    }
}
