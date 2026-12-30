package com.pdfstudio.sdk

import com.pdfstudio.sdk.pdf.text.TextEditSession
import com.pdfstudio.sdk.pdf.text.content
import com.pdfstudio.sdk.pdf.text.dict
import com.pdfstudio.sdk.pdf.text.get
import com.pdfstudio.sdk.pdf.text.nameOf
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.double
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.Base64
import kotlin.math.abs

/** Editing the text of a page writes the same page content as the web and iOS (mobile/shared/edit-text.json, edit-paragraph.json). */
class TextEditTest {
    private val shared = generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "shared") }.first { File(it, "edit-text.json").exists() }
    private val failures = ArrayList<String>()

    private fun check(what: String, want: Any?, have: Any?) { if (want != have) failures += "$what\n  want $want\n  have $have" }
    private fun JsonObject.text(k: String) = get(k)?.jsonPrimitive?.contentOrNull

    private fun contents(doc: PDDocument, page: Int): Map<String, String> {
        val out = sortedMapOf<String, String>()
        val node = doc.getPage(page)
        fun text(s: COSStream) = String(s.content() ?: ByteArray(0), Charsets.ISO_8859_1)
        out[""] = when (val c = node.cosObject.get("Contents")) {
            is COSArray -> (0 until c.size()).mapNotNull { (c.getObject(it) as? COSStream)?.let(::text) }.joinToString("\n")
            is COSStream -> text(c)
            else -> ""
        }
        fun forms(res: COSDictionary?, path: String, depth: Int) {
            val x = res.dict("XObject") ?: return
            if (depth > 4) return
            for (k in x.keySet()) {
                val f = x.getDictionaryObject(k) as? COSStream ?: continue
                if (f.nameOf("Subtype") != "Form") continue
                out[path + k.name] = text(f)
                forms(f.dict("Resources"), path + k.name + "/", depth + 1)
            }
        }
        forms(node.resources?.cosObject, "", 0)
        return out
    }

    /** Runs what the web engine recorded for lines, or for paragraphs; returns how many edits were compared. */
    private fun compare(cases: JsonElement, blocks: Boolean, pdf: (JsonObject) -> ByteArray): Int {
        var count = 0
        for (c in cases.jsonObject["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c.text("name")!!; val page = c["page"]!!.jsonPrimitive.int; val bytes = pdf(c)
            val want = c[if (blocks) "blocks" else "lines"]!!.jsonArray.map { it.jsonObject }
            val found = PDDocument.load(bytes).use { doc ->
                val s = TextEditSession(doc, null)
                if (blocks) s.blocks(page) else s.lines(page).map { EditableBlock(it.id, it.text, listOf(it.id), it.quad, it.size, it.font, it.family, it.bold, it.italic, it.color, it.locked) }
            }
            check(name, want.map { it.text("text") }, found.map { it.text })
            if (want.size != found.size) continue
            for ((w, l) in want.zip(found)) {
                check("$name: ${l.text}", listOf(w.text("font"), w.text("family"), w["bold"]!!.jsonPrimitive.boolean, w["italic"]!!.jsonPrimitive.boolean, w.text("color"), w.text("locked")),
                    listOf(l.font, l.family.name.lowercase(), l.bold, l.italic, l.color, l.locked?.name?.lowercase()?.replace('_', '-')))
                if (blocks) check("$name: ${l.text}", w["lines"]!!.jsonArray.map { it.jsonPrimitive.int }, l.lines)
                val quad = w["quad"]!!.jsonArray.map { it.jsonPrimitive.double } + w["size"]!!.jsonPrimitive.double
                val have = l.quad.flatMap { listOf(it.x, it.y) } + l.size
                if (quad.zip(have).any { (a, b) -> abs(a - b) > 0.002 }) failures += "$name: ${l.text}\n  want $quad\n  have $have"
            }
            for (e in c["edits"]!!.jsonArray.map { it.jsonObject }) {
                count++
                val id = e[if (blocks) "block" else "line"]!!.jsonPrimitive.int; val was = want[id].text("text")!!; val now = e.text("now")!!
                val look = e["look"]?.jsonObject; val what = "$name: $was → $now ${look ?: ""}"
                try {
                    PDDocument.load(bytes).use { doc ->
                        val s = TextEditSession(doc, null)
                        val r = if (blocks) s.replaceBlock(page, id, was, now, TextLook(look!!["size"]?.jsonPrimitive?.double, look.text("color"),
                            look.text("family")?.let { FontFamilyKind.valueOf(it.uppercase()) }, look["bold"]?.jsonPrimitive?.boolean, look["italic"]?.jsonPrimitive?.boolean)) else s.replace(page, id, was, now)
                        check(what, e.text("error"), null)
                        if (e.text("error") != null) return@use
                        check(what, e.text("substitute"), r.substitute)
                        check(what, e["narrowed"]!!.jsonPrimitive.double.toFloat(), r.narrowed.toFloat())
                        val saved = ByteArrayOutputStream().also { doc.save(it) }.toByteArray()
                        val content = PDDocument.load(saved).use { contents(it, page) }
                        val expected = e["content"]!!.jsonObject.mapValues { it.value.jsonPrimitive.content }
                        check(what, expected.keys.sorted(), content.keys.toList())
                        for ((k, v) in expected) check("$what in \"$k\"", v, content[k])
                    }
                } catch (x: EditTextException) {
                    check(what, e.text("error"), x.reason.name.lowercase().replace('_', '-'))
                    if (blocks) check(what, e.text("chars"), x.characters)
                }
            }
        }
        assertTrue("${failures.size} of $count\n" + failures.take(12).joinToString("\n") { it.take(900) }, failures.isEmpty())
        return count
    }

    private fun shared(name: String, blocks: Boolean) = compare(Json.parseToJsonElement(File(shared, name).readText()), blocks) { Base64.getDecoder().decode(it.text("pdf")!!) }

    @Test fun writesTheSamePageContentAsTheWeb() {
        val n = shared("edit-text.json", false)
        assertTrue("$n", n > 30)
    }

    @Test fun writesTheSameParagraphsAsTheWeb() {
        val n = shared("edit-paragraph.json", true)
        assertTrue("$n", n > 50)
    }

    /** See edit-text-fixtures.test.ts for making the file from your own PDFs. Folders are separated by commas. */
    @Test fun writesTheSamePageContentAsTheWebForAFolder() {
        val folders = System.getenv("EDIT_TEXT_CORPUS")
        assumeTrue(folders != null)
        for (folder in folders!!.split(",")) for ((file, blocks) in listOf("edit-text-corpus.json" to false, "edit-paragraph-corpus.json" to true)) if (File(folder, file).exists())
            println("compared " + compare(Json.parseToJsonElement(File(folder, file).readText()), blocks) { File(folder, it.text("file")!!).readBytes() } + " edits of $file")
    }

    @Test fun readsNamesAndNumbers() {
        assertEquals(listOf("é", "a b"), com.pdfstudio.sdk.pdf.text.ContentParser.parse("/#C3#A9 /a#20b --3.5 .5 x".toByteArray()).single().args.take(2).map { (it as com.pdfstudio.sdk.pdf.text.Operand.Name).v })
    }
}
