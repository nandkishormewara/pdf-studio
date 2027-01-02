package com.pdfstudio.sdk

import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The rules of form fields against what the web app makes of them (mobile/shared/form-rules.json). */
class FormRulesTest {
    private val folder = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "shared") }.first { File(it, "form-rules.json").exists() }
    private val shared = Json.parseToJsonElement(File(folder, "form-rules.json").readText()).jsonObject
    private fun cases(key: String) = shared.getValue(key).jsonArray.map { it.jsonObject }.also { assertTrue(it.isNotEmpty()) }

    private fun JsonObject.s(k: String) = this[k]?.jsonPrimitive?.contentOrNull
    private fun JsonObject.b(k: String) = this[k]?.jsonPrimitive?.booleanOrNull == true
    private fun JsonObject.n(k: String) = this[k]?.jsonPrimitive?.doubleOrNull
    private fun JsonObject.texts() = mapValues { it.value.jsonPrimitive.content }
    private fun JsonElement.list() = jsonArray.map { it.jsonPrimitive.content }

    companion object {
        fun rules(d: JsonObject) = FormRules(
            d["format"]?.jsonObject?.let { f ->
                if (f.getValue("kind").jsonPrimitive.content == "date") FormRules.Format.Date(f.getValue("pattern").jsonPrimitive.content)
                else FormRules.Format.Number(f.getValue("decimals").jsonPrimitive.int, f["comma"]?.jsonPrimitive?.boolean == true)
            },
            d["min"]?.jsonPrimitive?.double, d["max"]?.jsonPrimitive?.double,
            d["calc"]?.jsonObject?.let { c -> FormRules.Calculation(FormRules.Operation.entries.first { it.code == c.getValue("op").jsonPrimitive.content }, c.getValue("fields").jsonArray.map { it.jsonPrimitive.content }) },
        )

        fun described(r: FormRules) = buildJsonObject {
            when (val f = r.format) {
                is FormRules.Format.Number -> putJsonObject("format") { put("kind", "number"); put("decimals", f.decimals); if (f.usesComma) put("comma", true) }
                is FormRules.Format.Date -> putJsonObject("format") { put("kind", "date"); put("pattern", f.pattern) }
                null -> {}
            }
            r.minimum?.let { put("min", it) }; r.maximum?.let { put("max", it) }
            r.calculation?.let { c -> putJsonObject("calc") { put("op", c.operation.code); putJsonArray("fields") { c.fields.forEach { add(it) } } } }
        }
    }

    private fun field(d: JsonObject, value: String) = RuledField(
        d.s("name").orEmpty(), when (val t = d.s("type") ?: "text") { "select" -> FormFieldType.DROPDOWN; "listbox" -> FormFieldType.LIST; else -> FormFieldType.valueOf(t.uppercase()) },
        value, d["rules"]?.jsonObject?.let(::rules), d.b("required"), d.b("readOnly"),
    )
    private fun code(k: FormProblem.Kind?) = when (k) { null -> null; FormProblem.Kind.MINIMUM -> "min"; FormProblem.Kind.MAXIMUM -> "max"; else -> k.name.lowercase() }

    @Test fun numbers() {
        for (c in cases("numbers")) {
            assertEquals("$c", c.n("value"), FormRules.number(c.s("typed")!!))
            assertEquals("$c", c.n("comma"), FormRules.number(c.s("typed")!!, usesComma = true))
        }
        for (c in cases("written")) assertEquals("$c", c.s("text"), FormRules.text(c.n("value")!!, c.n("decimals")!!.toInt(), c.b("comma")))
    }

    @Test fun dates() { for (c in cases("dates")) assertEquals("$c", c.s("text"), FormRules.date(c.s("typed")!!, c.s("pattern")!!)) }

    @Test fun scripts() {
        for (c in cases("scripts")) assertEquals("$c", c["rules"]?.jsonObject?.let(::rules) to c.b("unknown"), FormRules.read(c.getValue("scripts").jsonObject.texts()))
        for (c in cases("writes")) assertEquals("$c", c.getValue("scripts").jsonObject.texts(), rules(c.getValue("rules").jsonObject).scripts(c.getValue("old").jsonObject.texts()))
    }

    @Test fun entries() {
        for (c in cases("tidy")) assertEquals("$c", c.s("text"), FormRules.tidied(c.s("typed")!!, c["rules"]?.jsonObject?.let(::rules), c.b("counted")))
        for (c in cases("checks")) assertEquals("$c", c.s("problem"), code(RuledForm.problem(field(c, c.s("value")!!), c.b("counted"))))
    }

    @Test fun calculations() {
        for (c in cases("calculations")) {
            val values = c.getValue("values").jsonObject.texts()
            val form = RuledForm(c.getValue("fields").jsonArray.map { field(it.jsonObject, it.jsonObject.s("initial")!!) })
            form.set(values)
            assertEquals("$c", c.getValue("result").jsonObject.texts(), values + form.calculate(values.keys, c["force"]?.list()?.toSet().orEmpty()))
            assertEquals("$c", c.getValue("problems").jsonArray.map { it.list() }, form.problems.map { listOf(it.name, code(it.kind)) })
        }
        for (c in cases("orders")) {
            val (order, loops) = RuledForm.order(c.getValue("calcs").jsonArray.map { it.jsonArray[0].jsonPrimitive.content to it.jsonArray[1].list() })
            assertEquals("$c", c.getValue("order").list(), order)
            assertEquals("$c", c.getValue("loops").list(), loops)
        }
    }
}
