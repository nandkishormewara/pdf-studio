package com.pdfstudio.sdk

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** mobile/shared/compare/cases.json: the same cases the web and iOS tests run. */
class TextCompareTest {
    private fun box(o: JsonObject) = Box(o["x"]!!.jsonPrimitive.double, o["y"]!!.jsonPrimitive.double, o["w"]!!.jsonPrimitive.double, o["h"]!!.jsonPrimitive.double)
    private fun pages(e: JsonElement) = (e as JsonArray).map { it.jsonObject }.map { p ->
        ComparePage(p["width"]!!.jsonPrimitive.double, p["height"]!!.jsonPrimitive.double, p["lines"]!!.jsonArray.map { it.jsonObject }.map { l ->
            TextLine(l["text"]!!.jsonPrimitive.content, box(l["box"]!!.jsonObject), "", 0.0,
                l["words"]!!.jsonArray.map { it.jsonObject }.map { w -> TextWord(w["text"]!!.jsonPrimitive.content, box(w["box"]!!.jsonObject)) })
        })
    }
    private fun page(lines: List<String>) = ComparePage(612.0, 792.0, lines.mapIndexed { i, text ->
        var x = 72.0
        val words = text.split(' ').map { w -> TextWord(w, Box(x, 150.0 + i * 14, w.length * 6.0, 12.0)).also { x += (w.length + 1) * 6 } }
        TextLine(text, Box(72.0, 150.0 + i * 14, x - 78, 12.0), "", 0.0, words)
    })

    @Test fun sharedCases() {
        val file = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "shared/compare/cases.json") }.first { it.exists() }
        val cases = Json.parseToJsonElement(file.readText()).jsonObject["cases"]!!.jsonArray.map { it.jsonObject }
        assertEquals(19, cases.size)
        for (c in cases) {
            val name = c["name"]!!.jsonPrimitive.content
            val r = TextCompare.comparePages(pages(c["before"]!!), pages(c["after"]!!), c["ignoreCase"]!!.jsonPrimitive.boolean)
            assertEquals(name, c["expected"]!!.jsonArray.map { e -> e.jsonArray.map { it.jsonPrimitive.content } },
                r.changes.map { listOf(it.kind.name.lowercase(), it.before.text, it.after.text) })
            val none = c["noText"]!!.jsonObject
            assertEquals(name, none["before"]!!.jsonArray.map { it.jsonPrimitive.int }, r.noTextBefore)
            assertEquals(name, none["after"]!!.jsonArray.map { it.jsonPrimitive.int }, r.noTextAfter)
        }
    }

    @Test fun marksOneBoxPerLineAndSaysWhereAMissingWordWouldBe() {
        val r = TextCompare.comparePages(listOf(page(listOf("one two", "three four"))), listOf(page(listOf("one", "four"))))
        assertEquals(listOf(TextChange(TextChange.Kind.REMOVED,
            CompareSide("two three", 2, listOf(CompareMark(0, Box(96.0, 150.0, 18.0, 12.0)), CompareMark(0, Box(72.0, 164.0, 30.0, 12.0))), 0, 150.0),
            CompareSide("", 0, emptyList(), 0, 150.0))), r.changes)
        assertEquals(listOf(0, 2), listOf(r.added, r.removed))
    }

    @Test fun longDocumentsAreQuick() {
        val text = List(6000) { "clause $it says that the parties agree on item ${it * 7}" }
        val edited = text.flatMapIndexed { i, l -> if (i % 500 == 250) listOf(l.replace("agree", "disagree")) else if (i % 1000 == 3) emptyList() else listOf(l) }
        val start = System.nanoTime()
        val r = TextCompare.comparePages(listOf(page(text)), listOf(page(edited)))
        assertTrue((System.nanoTime() - start) / 1e9 < 5)
        assertEquals(18, r.changes.size)
    }
}
