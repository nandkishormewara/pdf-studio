package com.pdfstudio.sdk

import com.pdfstudio.sdk.FormProblem.Kind
import com.pdfstudio.sdk.FormRules.Calculation
import com.pdfstudio.sdk.FormRules.Format
import com.pdfstudio.sdk.FormRules.Operation
import com.pdfstudio.sdk.viewer.FieldDraft
import com.pdfstudio.sdk.viewer.FormEntries
import com.pdfstudio.sdk.viewer.RuleDraft
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Filling in a form with rules in the viewer, and setting the rules. FormRulesDeviceTest does it with files. */
class FormFillingTest {
    private val two = FormRules(Format.Number(2))
    private fun total(op: Operation, vararg fields: String) = two.copy(calculation = Calculation(op, fields.toList()))

    /** quantity × price on two lines, their sum, a date and a required name */
    private val form = listOf(
        "total" to FormFieldChange(rules = total(Operation.SUM, "amount 1", "amount 2"), readOnly = true), "amount 1" to FormFieldChange(rules = total(Operation.PRODUCT, "quantity 1", "price 1")),
        "amount 2" to FormFieldChange(rules = total(Operation.PRODUCT, "quantity 2", "price 2")), "quantity 1" to FormFieldChange(rules = FormRules(Format.Number(0), 1.0, 100.0)),
        "price 1" to FormFieldChange(rules = two), "quantity 2" to FormFieldChange(), "price 2" to FormFieldChange(rules = two),
        "date" to FormFieldChange(rules = FormRules(Format.Date("dd/mm/yyyy"))), "name" to FormFieldChange(required = true),
    )

    @Test fun whileTyping() {
        val fields = form.map { (name, c) -> FormField(name, FormFieldKind.TEXT, "", required = c.required == true, readOnly = c.readOnly == true, rules = c.rules) }; val e = FormEntries(fields)
        fun f(name: String) = fields.first { it.name == name }
        assertEquals(emptyMap<String, String>(), e.changes())
        e.enter(f("quantity 1"), " 3"); e.enter(f("price 1"), "1,250.5")
        assertEquals("3751.50", e["total"])
        assertEquals("1,250.5", e["price 1"])
        e.leave("price 1")
        assertEquals("1250.50", e["price 1"])
        e.enter(f("date"), "30.2")
        assertNull("not wrong while it is typed", e.problem(f("date")))
        e.leave("date")
        assertEquals(Kind.DATE, e.problem(f("date"))?.kind)
        assertNull("only once it was asked about", e.problem(f("name")))
        assertEquals(Kind.REQUIRED, FormEntries(fields, asked = true).problem(f("name"))?.kind)
        assertTrue(e.isNumber(f("quantity 2"))); assertFalse(e.isNumber(f("name")))
        e.enter(f("quantity 2"), "1,000"); e.enter(f("price 2"), "1")
        assertEquals(mapOf("quantity 1" to "3", "price 1" to "1250.50", "amount 1" to "3751.50", "quantity 2" to "1000", "price 2" to "1.00", "amount 2" to "1000.00", "total" to "4751.50", "date" to "30.2"), e.changes())
    }

    @Test fun settings() {
        val all = form.mapIndexed { i, (name, c) -> FormFieldBox("0/$i", 0, Box(40.0, 20.0 + 30 * i, 120.0, 20.0), FormFieldType.TEXT, name, required = c.required == true, readOnly = c.readOnly == true, rules = c.rules) }
        fun f(name: String) = all.first { it.name == name }
        for (b in all) assertEquals(b.name, FormFieldChange(), FieldDraft(b).change(b))
        val field = f("quantity 2"); val draft = FieldDraft(field)
        fun change(r: RuleDraft) = draft.copy(rules = r).change(field).rules
        var r = draft.rules.with(Operation.AVERAGE)
        assertEquals("no fields yet", two, change(r))
        val names = r.possibleSources(field, all)
        assertEquals("not itself, not the date", listOf("total", "amount 1", "amount 2", "quantity 1", "price 1", "price 2", "name"), names)
        r = r.with("price 1", true, names).with("amount 1", true, names).with("name", true, names).with("name", false, names)
        assertEquals(total(Operation.AVERAGE, "amount 1", "price 1"), change(r))
        r = r.copy(minimum = "1,5", maximum = "1,250")
        assertEquals(1.5 to 1250.0, change(r)!!.let { it.minimum to it.maximum })
        assertTrue(RuleDraft.wrong("many")); assertFalse(RuleDraft.wrong(" "))
        assertEquals(FormRules(Format.Date("dd/mm/yyyy")), change(r.with(RuleDraft.Entry.DATE)))
        val q = f("quantity 1")
        assertEquals(FormFieldChange(rules = FormRules()), FieldDraft(q).let { it.copy(rules = it.rules.with(RuleDraft.Entry.TEXT)) }.change(q))
    }
}
