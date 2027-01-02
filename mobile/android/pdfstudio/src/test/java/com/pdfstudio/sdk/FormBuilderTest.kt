package com.pdfstudio.sdk

import com.pdfstudio.sdk.FormBuilderException.Reason
import com.pdfstudio.sdk.pdf.FormEditor
import com.pdfstudio.sdk.viewer.FieldDraft
import com.pdfstudio.sdk.viewer.FormBuilding
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import kotlinx.serialization.json.*
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64
import kotlin.math.floor

/** The form builder against what the web builder does (mobile/shared/form-builder.json). */
class FormBuilderTest {
    private val folder = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "shared") }.first { File(it, "form-builder.json").exists() }
    private val shared = Json.parseToJsonElement(File(folder, "form-builder.json").readText()).jsonObject

    private fun JsonObject.s(k: String) = this[k]?.jsonPrimitive?.contentOrNull
    private fun JsonObject.b(k: String) = this[k]?.jsonPrimitive?.booleanOrNull
    private fun box(e: JsonElement?) = e?.jsonObject?.let { o -> listOf("x", "y", "w", "h").map { o.getValue(it).jsonPrimitive.double }.let { (x, y, w, h) -> Box(x, y, w, h) } }
    private fun type(s: String?) = when (s) { "select" -> FormFieldType.DROPDOWN; "listbox" -> FormFieldType.LIST; null -> FormFieldType.TEXT; else -> FormFieldType.valueOf(s.uppercase()) }

    /** As the web test writes them: without what is as usual. */
    private fun described(doc: PDDocument, b: FormFieldBox): JsonObject = buildJsonObject {
        put("type", when (b.type) { FormFieldType.DROPDOWN -> "select"; FormFieldType.LIST -> "listbox"; else -> b.type.name.lowercase() })
        put("name", b.name)
        putJsonArray("rect") { listOf(b.rect.x, b.rect.y, b.rect.w, b.rect.h).forEach { add(floor(it * 10 + 0.5) / 10) } }
        if (b.page > 0) put("page", b.page)
        if (b.label.isNotEmpty()) put("label", b.label)
        for ((k, v) in listOf("required" to b.required, "readOnly" to b.readOnly, "border" to b.border, "multiline" to b.multiline, "comb" to b.comb, "signed" to b.signed)) if (v) put(k, true)
        b.maxLength?.let { put("maxLen", it) }
        if (b.fontSize > 0) put("fontSize", b.fontSize)
        if (b.type == FormFieldType.DROPDOWN || b.type == FormFieldType.LIST) putJsonArray("options") {
            b.options.zip(b.optionValues).forEach { (label, value) -> if (label == value) add(label) else addJsonArray { add(value); add(label) } }
        }
        if (b.type == FormFieldType.RADIO) put("value", b.value)
        b.rules?.let { put("rules", FormRulesTest.described(it)) }
        if (b.hasOwnScript) put("ownScript", true)
        // the rest from the file itself
        val d = doc.getPage(b.page).cosObject.getCOSArray(COSName.ANNOTS).getObject(b.id.substringAfter('/').toInt()) as COSDictionary
        if (!d.containsKey(COSName.KIDS) && d.containsKey(COSName.T)) put("one", true)
        d.getCOSDictionary(COSName.MK)?.getInt(COSName.R, 0)?.let { if (it != 0) put("turned", it) }
        d.getCOSDictionary(COSName.AP)?.getCOSDictionary(COSName.N)?.takeIf { it !is COSStream }?.let { looks ->
            putJsonArray("states") { looks.keySet().filter { it.name != "Off" }.forEach { add(it.name) } }
            assertEquals(2, looks.size())
            assertTrue(looks.keySet().all { looks.getDictionaryObject(it) is COSStream })
        }
        d.getCOSName(COSName.AS)?.let { put("shown", it.name) }
        if (b.type == FormFieldType.TEXT) {
            val field = if (d.containsKey(COSName.T)) d else d.getCOSDictionary(COSName.PARENT) ?: d
            val kids = field.getCOSArray(COSName.KIDS)?.let { k -> (0 until k.size()).map { k.getObject(it) as COSDictionary } }.orEmpty()
            val own = (listOf(field) + kids).flatMap { n ->
                val aa = n.getCOSDictionary(COSName.AA)
                aa?.keySet()?.mapNotNull { k -> (aa.getCOSDictionary(k)?.getDictionaryObject(COSName.JS) as? COSString)?.let { k.name to it.string } }.orEmpty()
            }.toMap()
            if (own.isNotEmpty()) putJsonObject("scripts") { own.forEach { (k, v) -> put(k, v) } }
        }
    }

    /** Numbers are compared as numbers: 14 is 14.0. */
    private fun same(e: JsonElement): Any? = when (e) {
        is JsonObject -> e.mapValues { same(it.value) }
        is JsonArray -> e.map(::same)
        is JsonPrimitive -> if (e.isString) e.content else e.booleanOrNull ?: e.doubleOrNull
    }

    private fun check(pdf: ByteArray, expected: JsonElement?, at: String) = PDDocument.load(pdf).use { doc ->
        val found = FormEditor(doc).boxes().map { described(doc, it) }; val wanted = expected!!.jsonArray
        assertEquals(at, wanted.size, found.size)
        found.zip(wanted).forEachIndexed { i, (f, w) -> assertEquals("$at, field $i", same(JsonObject(w.jsonObject - "filled")), same(f)) }
    }

    /** Names of the fields in the order they are calculated in; null without one. */
    private fun order(pdf: ByteArray): List<String>? = PDDocument.load(pdf).use { doc ->
        val list = doc.documentCatalog.cosObject.getCOSDictionary(COSName.ACRO_FORM)?.getCOSArray(COSName.getPDFName("CO")) ?: return@use null
        (0 until list.size()).map { i ->
            generateSequence(list.getObject(i) as COSDictionary) { it.getCOSDictionary(COSName.PARENT) }.mapNotNull { it.getString(COSName.T) }.toList().reversed().joinToString(".")
        }
    }

    private fun saved(doc: PDDocument) = ByteArrayOutputStream().also { doc.save(it) }.toByteArray()

    @Test fun doesWhatTheWebBuilderDoes() {
        val sources = shared.getValue("sources").jsonObject
        val codes = mapOf("name-empty" to Reason.EMPTY_NAME, "name-taken" to Reason.NAME_TAKEN, "value-empty" to Reason.EMPTY_VALUE, "value-taken" to Reason.VALUE_TAKEN, "no-options" to Reason.NO_OPTIONS, "signed" to Reason.SIGNED, "min-max" to Reason.LIMITS, "calc-loop" to Reason.CALCULATION_LOOP, "not-found" to Reason.NOT_FOUND)
        for (c in shared.getValue("cases").jsonArray.map { it.jsonObject }) {
            val name = c.s("name")
            var pdf = Base64.getDecoder().decode(sources.s(c.s("source")!!))
            check(pdf, c["start"], "$name: start")
            c.getValue("steps").jsonArray.map { it.jsonObject }.forEachIndexed { i, step ->
                val at = "$name, step ${i + 1}"
                fun n(k: String) = step[k]?.jsonPrimitive?.intOrNull
                PDDocument.load(pdf).use { doc ->
                    val editor = FormEditor(doc); val now = editor.boxes()
                    val made = try {
                        val a = step["add"]?.jsonObject; val s = step["set"]?.jsonObject
                        when {
                            a != null -> editor.add(NewFormField(0, box(a["rect"])!!, type(a.s("type")), a.s("name")!!, a.s("label").orEmpty(), a.s("value"), a.s("group"), a["options"]?.jsonArray?.map { it.jsonPrimitive.content }.orEmpty()))
                            s != null -> (now.getOrNull(n("change")!!)?.id ?: "0/999").also {
                                editor.change(it, FormFieldChange(
                                    box(s["rect"]), s.s("name"), s.s("label"), s.b("required"), s.b("readOnly"), s.b("border"), s.b("multiline"), s["maxLen"]?.let { m -> m.jsonPrimitive.intOrNull ?: 0 },
                                    s["fontSize"]?.jsonPrimitive?.double, s["options"]?.jsonArray?.map { o -> o.jsonPrimitive.content }, s.s("value"), s["rules"]?.jsonObject?.let(FormRulesTest::rules)))
                            }
                            n("copy") != null -> now[n("copy")!!].let { editor.copy(it.id, it.page, box(step["rect"])!!) }
                            else -> { editor.remove(now[n("remove")!!].id); null }
                        }
                    } catch (e: FormBuilderException) {
                        assertEquals(at, codes[step.s("error")], e.reason)
                        return@forEachIndexed
                    }
                    assertNull(at, step["error"])
                    pdf = saved(doc)
                    check(pdf, step["fields"], at)
                    assertEquals(at, step["order"]?.jsonArray?.map { it.jsonPrimitive.content }, order(pdf))
                    if (made != null) assertEquals(at, n("at"), PDDocument.load(pdf).use { d -> FormEditor(d).boxes().indexOfFirst { it.id == made } })
                }
            }
        }
    }

    @Test fun helpWithDrawing() {
        val words = shared.getValue("words").jsonArray.map { TextWord(it.jsonObject.s("str")!!, box(it.jsonObject["rect"])!!) }
        for (l in shared.getValue("labels").jsonArray.map { it.jsonObject }) assertEquals("$l", l.s("label"), FormDrawing.nearbyLabel(words, box(l["box"])!!, type(l.s("type"))))
        for (s in shared.getValue("snaps").jsonArray.map { it.jsonObject }) assertEquals("$s", box(s["to"]),
            FormDrawing.snap(box(s["box"])!!, s.getValue("others").jsonArray.map { box(it)!! }, s.getValue("tolerance").jsonPrimitive.double, s.b("resize")!!))
    }

    @Test fun settingsSaveOnlyWhatDiffers() {
        val f = FormFieldBox("0/0", 0, Box(0.0, 0.0, 10.0, 10.0), FormFieldType.TEXT, "a", maxLength = 5, fontSize = 9.5)
        val draft = FieldDraft(f)
        assertEquals(FormFieldChange(), draft.change(f))
        assertEquals(FormFieldChange(maxLength = 0, fontSize = 72.0, required = true), draft.copy(maxLength = "", fontSize = "100", required = true).change(f))
        assertEquals(FormFieldChange(name = "b", fontSize = 10.5), draft.copy(name = "b", fontSize = "10,5").change(f))
    }

    @Test fun aWaitingMoveStaysInPlace() {
        val form = FormBuilding(); val f = FormFieldBox("0/0", 0, Box(0.0, 0.0, 50.0, 20.0), FormFieldType.TEXT, "a"); val g = f.copy(id = "0/1", name = "b")
        val first = Box(10.0, 0.0, 50.0, 20.0); val second = Box(20.0, 0.0, 50.0, 20.0)
        form.show(File("0"), listOf(f, g))
        val one = form.moved(f, first); val two = form.moved(f, second)
        one(); form.show(File("1"), listOf(f.copy(rect = first), g))
        assertEquals(second, form.fields[0].rect)
        two(); form.show(File("2"), listOf(f, g))
        assertEquals(f.rect, form.fields[0].rect)
        // the same id, but another field
        form.selectedId = g.id
        form.show(File("3"), listOf(g.copy(id = "0/0"), f.copy(id = "0/1")))
        assertNull(form.selectedId)
    }

    @Test fun filesOnDisk() {
        val dir = java.nio.file.Files.createTempDirectory("form").toFile(); val source = File(folder, "built-form.pdf"); val out = File(dir, "a.pdf"); val next = File(dir, "b.pdf")
        try {
            val made = PdfStudio.addFormField(source, out, NewFormField(0, Box(20.0, 20.0, 100.0, 20.0), FormFieldType.TEXT, "New"))
            assertEquals("New", made.name)
            assertTrue(made in PdfStudio.readFormBoxes(out))
            val copy = PdfStudio.copyFormField(out, next, made, Box(20.0, 60.0, 100.0, 20.0))
            assertEquals("New 2", copy.name)
            PdfStudio.removeFormField(next, out, copy)
            // the box is from another version of the file
            assertEquals(Reason.CHANGED, assertThrows(FormBuilderException::class.java) { PdfStudio.changeFormField(out, next, copy, FormFieldChange(name = "x")) }.reason)
        } finally { dir.deleteRecursively() }
    }
}
