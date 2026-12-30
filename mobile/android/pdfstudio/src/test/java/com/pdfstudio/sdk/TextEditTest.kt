package com.pdfstudio.sdk

import com.pdfstudio.sdk.pdf.text.TextDirection
import com.pdfstudio.sdk.pdf.text.TextEditSession
import com.pdfstudio.sdk.pdf.text.WordDrawer
import com.pdfstudio.sdk.pdf.text.content
import com.pdfstudio.sdk.pdf.text.dict
import com.pdfstudio.sdk.pdf.text.get
import com.pdfstudio.sdk.pdf.text.nameOf
import com.pdfstudio.sdk.pdf.text.points
import com.pdfstudio.sdk.pdf.text.string
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSInteger
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.booleanOrNull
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

    private fun look(o: JsonObject) = TextLook(o["size"]?.jsonPrimitive?.double, o.text("color"), o.text("family")?.let { FontFamilyKind.valueOf(it.uppercase()) }, o["bold"]?.jsonPrimitive?.boolean, o["italic"]?.jsonPrimitive?.boolean)

    /** Runs what the web engine recorded for lines, or for paragraphs; returns how many edits were compared. */
    private fun compare(cases: JsonElement, blocks: Boolean, pdf: (JsonObject) -> ByteArray): Int {
        var count = 0
        for (c in cases.jsonObject["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c.text("name")!!; val page = c["page"]!!.jsonPrimitive.int; val bytes = pdf(c)
            val want = c[if (blocks) "blocks" else "lines"]!!.jsonArray.map { it.jsonObject }
            val found = PDDocument.load(bytes).use { doc ->
                val s = TextEditSession(doc, null)
                if (blocks) s.blocks(page) else s.lines(page).map { EditableBlock(it.id, it.text, listOf(it.id), it.quad, it.size, it.font, it.family, it.bold, it.italic, it.color, it.locked, it.rtl) }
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
                        val r = if (blocks) s.replaceBlock(page, id, was, now, look(look!!)) else s.replace(page, id, was, now)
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

    private val rightToLeft = Json.parseToJsonElement(File(shared, "edit-rtl.json").readText()).jsonObject

    @Test fun readsLinesInTheOrderTheWebDoes() {
        val orders = rightToLeft["orders"]!!.jsonArray.map { it.jsonObject }
        for (o in orders) {
            val r = TextDirection.readingOrder(o.text("shown")!!.points().mapIndexed { i, c -> TextDirection.Mark(string(c), i.toDouble(), i + 1.0) })
            check(o.text("shown")!!, o.text("read") to o["rtl"]!!.jsonPrimitive.booleanOrNull, r?.text to r?.rtl)
        }
        assertTrue("${failures.size} of ${orders.size}\n" + failures.take(12).joinToString("\n"), failures.isEmpty() && orders.size == 250)
    }

    /** Stands in for the fonts of a device: letters 50 wide in the order they are seen, which only their label names. */
    private fun drawer(doc: PDDocument) = WordDrawer { word, _, _, bold, _, _ ->
        fun dict(vararg e: Pair<String, COSBase>) = COSDictionary().apply { for ((k, v) in e) setItem(COSName.getPDFName(k), v) }
        fun name(s: String) = COSName.getPDFName(s)
        val part = dict("Type" to name("Font"), "Subtype" to name("CIDFontType2"), "BaseFont" to name(if (bold) "Device-Bold" else "Device"), "DW" to COSInteger.get(500))
        val font = dict("Type" to name("Font"), "Subtype" to name("Type0"), "BaseFont" to name(if (bold) "Device-Bold" else "Device"), "Encoding" to name("Identity-H"), "DescendantFonts" to COSArray().apply { add(part) })
        val form = doc.document.createCOSStream()
        for ((k, v) in dict("Type" to name("XObject"), "Subtype" to name("Form"), "Resources" to dict("Font" to dict("F0" to font))).entrySet()) form.setItem(k, v)
        val n = word.points().size
        // two operators, as a device may write a word in several
        form.createOutputStream().use { it.write("BT /F0 100 Tf <${"0001".repeat(n - n / 2)}> Tj <${"0001".repeat(n / 2)}> Tj ET".toByteArray()) }
        WordDrawer.Word(form, 50.0 * n, "Device")
    }

    private fun edited(pdf: ByteArray, change: (TextEditSession) -> TextEditResult): Pair<ByteArray, TextEditResult> = PDDocument.load(pdf).use { doc ->
        val r = change(TextEditSession(doc, drawer(doc)))
        ByteArrayOutputStream().also { doc.save(it) }.toByteArray() to r
    }
    private fun <T> read(pdf: ByteArray, what: TextEditSession.() -> T): T = PDDocument.load(pdf).use { TextEditSession(it, null).what() }

    /**
     * Words the PDF's own font can't write have the widths of [drawer] here and of another font on the web: only what the page reads
     * as is compared for them, and not the number of lines. Everything else is the same, byte for byte.
     */
    @Test fun editsRightToLeftTextLikeTheWeb() {
        var count = 0; var exact = 0
        for (c in rightToLeft["cases"]!!.jsonArray.map { it.jsonObject }) {
            val name = c.text("name")!!; val pdf = Base64.getDecoder().decode(c.text("pdf")!!)
            val lines = read(pdf) { lines(0) }; val blocks = read(pdf) { blocks(0) }
            fun same(what: String, want: List<JsonObject>, have: List<Triple<String, Boolean, List<Double>>>) {
                check("$name $what", want.map { it.text("text") to it["rtl"]!!.jsonPrimitive.boolean }, have.map { it.first to it.second })
                for ((w, h) in want.zip(have)) {
                    val numbers = w["quad"]!!.jsonArray.map { it.jsonPrimitive.double } + w["size"]!!.jsonPrimitive.double
                    if (numbers.zip(h.third).any { (a, b) -> abs(a - b) > 0.002 }) failures += "$name $what\n  want $numbers\n  have ${h.third}"
                }
            }
            fun numbers(quad: List<PdfPoint>, size: Double) = quad.flatMap { listOf(it.x, it.y) } + size
            same("lines", c["lines"]!!.jsonArray.map { it.jsonObject }, lines.map { Triple(it.text, it.rtl, numbers(it.quad, it.size)) })
            same("blocks", c["blocks"]!!.jsonArray.map { it.jsonObject }, blocks.map { Triple(it.text, it.rtl, numbers(it.quad, it.size)) })
            check("$name blocks", c["blocks"]!!.jsonArray.map { b -> b.jsonObject["lines"]!!.jsonArray.map { it.jsonPrimitive.int } }, blocks.map { it.lines })
            for (e in c["edits"]!!.jsonArray.map { it.jsonObject }) {
                count++
                val id = e["id"]!!.jsonPrimitive.int; val now = e.text("now")!!; val what = "$name: $now ${e["look"]}"; val content = e.text("content")
                val (out, r) = runCatching { edited(pdf) { if (e.text("kind") == "line") it.replace(0, id, lines[id].text, now) else it.replaceBlock(0, id, blocks[id].text, now, look(e["look"]!!.jsonObject)) } }
                    .getOrElse { failures += "$what: $it"; null } ?: continue
                val after = read(out) { blocks(0) }
                check(what, e["text"]!!.jsonArray.map { it.jsonPrimitive.content }, after.map { it.text })
                check(what, e["rtl"]!!.jsonArray.map { it.jsonPrimitive.boolean }, after.map { it.rtl })
                check(what, content == null, r.substitute != null)
                if (content == null) continue
                exact++
                check(what, e["lines"]!!.jsonPrimitive.int, read(out) { lines(0) }.size)
                check(what, e["narrowed"]!!.jsonPrimitive.double.toFloat(), r.narrowed.toFloat())
                check(what, content, PDDocument.load(out).use { contents(it, 0) }[""])
            }
        }
        assertTrue("${failures.size} of $count\n" + failures.take(12).joinToString("\n") { it.take(1500) }, failures.isEmpty())
        assertTrue("$count $exact", count > 25 && exact > 20)
    }

    /** Changes the first paragraph of a shared case again and again; each time it has to read back as it was typed. */
    @Test fun drawnWordsCanBeEditedAgain() {
        for (c in rightToLeft["cases"]!!.jsonArray.map { it.jsonObject }) {
            // nothing tells which way a line goes that has only the "Hello, world!" of this one
            if (c.text("name") == "Latin at the start and end") continue
            var pdf = Base64.getDecoder().decode(c.text("pdf")!!)
            fun step(what: String, look: TextLook = TextLook(), change: (String) -> String) {
                if (failures.isNotEmpty()) return
                val b = read(pdf) { blocks(0).first() }; val now = change(b.text)
                pdf = edited(pdf) { it.replaceBlock(0, b.id, b.text, now, look) }.first
                val after = read(pdf) { blocks(0).first() }
                if (failures.isEmpty()) check("${c.text("name")}: $what", now to b.rtl, after.text to after.rtl)
            }
            if (failures.isNotEmpty()) continue
            // a line of an English paragraph with more Arabic than Latin letters would count as right to left
            val rtl = read(pdf) { blocks(0).first().rtl }
            fun String.words(change: MutableList<String>.() -> Unit) = split(' ').toMutableList().apply(change).joinToString(" ")
            step("bold", TextLook(bold = true)) { it }
            repeat(if (rtl) 10 else 1) { n -> step("replaced $n") { it.words { this[if (rtl) n % 3 else 4] = if (n % 2 == 0) "\u062C\u062F\u064A\u062F" else "\u05D7\u05D3\u05E9" } } }
            step("removed") { it.words { removeAt(1) } }
            step("smaller", TextLook(size = 9.0)) { it }
            val content = PDDocument.load(pdf).use { contents(it, 0) }
            for (form in content.keys) if (form != "" && "/$form Do" !in content.getValue("")) failures += "${c.text("name")}: $form is left behind"
            if (!rtl) continue
            step("Latin in it") { it.words { add(2, "PDF"); add(4, "\u0643\u062A\u0627\u0628") } }
            step("moved") { it.words { add(3, "\u05E1\u05E4\u05E8") } }
        }
        assertTrue("${failures.size}\n" + failures.take(12).joinToString("\n"), failures.isEmpty())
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
