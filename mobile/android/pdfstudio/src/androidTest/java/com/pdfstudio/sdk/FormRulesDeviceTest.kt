package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.pdfstudio.sdk.FormProblem.Kind
import com.pdfstudio.sdk.FormRules.Calculation
import com.pdfstudio.sdk.FormRules.Format
import com.pdfstudio.sdk.FormRules.Operation
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** The rules of a form in a file: totals follow what is filled in, entries are tidied, and what is missing or wrong is listed. */
@RunWith(AndroidJUnit4::class)
class FormRulesDeviceTest {
    private val context = InstrumentationRegistry.getInstrumentation().targetContext
    private val dir = File(context.cacheDir, "test-form-rules").apply { deleteRecursively(); mkdirs() }

    @Before fun setUp() = PdfStudio.init(context)

    private val two = FormRules(Format.Number(2))
    private fun total(op: Operation, vararg fields: String) = two.copy(calculation = Calculation(op, fields.toList()))

    /** quantity × price on two lines, their sum, a date and a required name */
    private fun invoice(): File {
        var at = File(dir, "0.pdf")
        PDDocument().use { d -> repeat(2) { d.addPage(PDPage(PDRectangle(300f, 400f))) }; d.save(at) }
        val fields = listOf(
            "total" to FormFieldChange(rules = total(Operation.SUM, "amount 1", "amount 2"), readOnly = true), "amount 1" to FormFieldChange(rules = total(Operation.PRODUCT, "quantity 1", "price 1")),
            "amount 2" to FormFieldChange(rules = total(Operation.PRODUCT, "quantity 2", "price 2")), "quantity 1" to FormFieldChange(rules = FormRules(Format.Number(0), 1.0, 100.0)),
            "price 1" to FormFieldChange(rules = two), "quantity 2" to FormFieldChange(), "price 2" to FormFieldChange(rules = two),
            "date" to FormFieldChange(rules = FormRules(Format.Date("dd/mm/yyyy"))), "name" to FormFieldChange(required = true),
        )
        fun next(edit: (File, File) -> Unit) { val to = File(dir, "${at.nameWithoutExtension.toInt() + 1}.pdf"); edit(at, to); at = to }
        fields.forEachIndexed { i, (name, _) -> next { from, to -> PdfStudio.addFormField(from, to, NewFormField(0, Box(40.0, 20.0 + 30 * i, 120.0, 20.0), FormFieldType.TEXT, name)) } }
        for ((name, change) in fields) next { from, to -> PdfStudio.changeFormField(from, to, PdfStudio.readFormBoxes(from).first { it.name == name }, change) }
        return at
    }
    private fun values(f: File) = PdfStudio.readFormFields(f).associate { it.name to it.value }
    private fun out(name: String) = File(dir, name)

    @Test fun totalsFollowWhatIsFilledIn() {
        val form = invoice(); val a = out("a.pdf"); val b = out("b.pdf")
        assertEquals(listOf("name" to Kind.REQUIRED), PdfStudio.checkForm(form).map { it.name to it.kind })
        assertEquals("quantity, price, amount and the total, which is read-only", 4, PdfStudio.fillForm(form, mapOf("quantity 1" to "3", "price 1" to "1250.50"), a))
        assertEquals("3751.50", values(a)["total"])
        assertEquals(1, PdfStudio.fillForm(a, mapOf("name" to "Asha"), b))
        PdfStudio.fillForm(b, mapOf("quantity 1" to "101", "price 2" to "x", "quantity 2" to "2", "date" to "soon"), a)
        assertEquals("126300.50", values(a)["total"])
        assertEquals(listOf(Kind.MAXIMUM, Kind.NUMBER, Kind.DATE), PdfStudio.checkForm(a).map { it.kind })
        // another program's total stays when nothing it needs has changed
        PdfStudio.fillForm(a, mapOf("amount 2" to "7"), b)
        PdfStudio.fillForm(b, mapOf("name" to "Ravi"), a)
        assertEquals(values(b) + ("name" to "Ravi"), values(a))
    }

    @Test fun aNewCalculationShowsItsResult() {
        val form = invoice(); val a = out("a.pdf"); val b = out("b.pdf")
        PdfStudio.fillForm(form, mapOf("quantity 1" to "2", "price 1" to "4"), a)
        PdfStudio.changeFormField(a, b, PdfStudio.readFormBoxes(a).first { it.name == "total" }, FormFieldChange(name = "highest", rules = total(Operation.MAXIMUM, "quantity 1", "price 1")))
        assertEquals("4.00", values(b)["highest"])
    }

    @Test fun rulesSurvivePageChanges() {
        val form = invoice(); val a = out("a.pdf"); val b = out("b.pdf")
        PdfStudio.insertBlankPage(form, a, 0)
        assertEquals(PdfStudio.readFormBoxes(form).map { it.rules }, PdfStudio.readFormBoxes(a).map { it.rules })
        PdfStudio.fillForm(a, mapOf("quantity 2" to "2", "price 2" to "5"), b)
        assertEquals("10.00", values(b)["total"])
        PdfStudio.insertPages(out("blank.pdf").also { f -> PDDocument().use { it.addPage(PDPage()); it.save(f) } }, form, a, 1)
        PdfStudio.fillForm(a, mapOf("quantity 2" to "3", "price 2" to "5"), b)
        assertEquals("the form of inserted pages", "15.00", values(b)["total"])
    }
}
