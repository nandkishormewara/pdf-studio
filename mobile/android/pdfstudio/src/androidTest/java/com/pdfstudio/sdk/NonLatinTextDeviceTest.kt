package com.pdfstudio.sdk

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/** Typed text in any script is saved as text with its fonts, not as a picture. The files stay in the cache for textcheck. */
@RunWith(AndroidJUnit4::class)
class NonLatinTextDeviceTest {
    private val ctx = InstrumentationRegistry.getInstrumentation().targetContext
    private val dir = File(ctx.cacheDir, "test-text").apply { mkdirs() }

    @Before fun setUp() = PdfStudio.init(ctx)

    private fun blank(rotation: Int = 0) = File(dir, "blank.pdf").also { f ->
        PDDocument().use { doc -> doc.addPage(PDPage(PDRectangle(612f, 792f)).also { it.rotation = rotation }); doc.save(f) }
    }

    private fun mark(text: String, kind: AnnotationKind, runs: List<TextRun>? = null) = Annotation(id = "t-1", page = 0, kind = kind, color = "#1f6feb",
        strokeWidth = 1.0, rect = Box(100.0, 100.0, 260.0, 60.0), text = text, richText = runs, fontSize = 16.0, author = "User 1")

    private fun images(f: File) = PDDocument.load(f).use { d -> d.document.objects.count { (it.`object` as? COSStream)?.getCOSName(COSName.SUBTYPE) == COSName.IMAGE } }
    private fun fonts(f: File) = PDDocument.load(f).use { d -> d.document.getObjectsByType(COSName.FONT_DESC).size }

    @Test fun everyScriptIsSavedAsText() {
        val samples = mapOf("hi" to "छात्र का उत्तर सही है", "ar" to "إجابة الطالب صحيحة", "zh" to "学生的答案是正确的", "ja" to "正しい答えです", "ko" to "정답입니다", "emoji" to "Good 👍 work", "latin" to "Größe: correct")
        for ((name, text) in samples) for (kind in listOf(AnnotationKind.FREETEXT, AnnotationKind.STAMP)) for (flatten in listOf(false, true)) {
            val out = File(dir, "$name-${kind.json}-${if (flatten) "flattened" else "editable"}.pdf")
            PdfStudio.writeAnnotations(blank(), listOf(mark(text, kind)), out, flatten)
            assertEquals("$name fonts embedded", name != "latin", fonts(out) > 0)
            if (name != "emoji") assertEquals("$name has no picture", 0, images(out))
            if (!flatten) assertEquals(text, PdfStudio.readAnnotations(out).single().text)
            if (flatten && name in listOf("zh", "ja", "ko", "latin")) assertEquals(text, PdfStudio.extractText(out).single().text.trim())
        }
    }

    @Test fun mixedStylesWrapAndTurnWithThePage() {
        val runs = listOf(TextRun("Correct: "), TextRun("बहुत अच्छा काम", bold = true, color = "#e5484d"), TextRun(" keep it up, and check question four again", underline = true))
        for (rotation in listOf(0, 90)) {
            val out = File(dir, "mixed-$rotation.pdf")
            PdfStudio.writeAnnotations(blank(rotation), listOf(mark(runs.joinToString("") { it.text }, AnnotationKind.FREETEXT, runs)), out, flatten = true)
            val glyphs = PdfStudio.extractText(out).single().boxes.filterNotNull()
            assertTrue("inside the box at $rotation: ${glyphs.maxOf { it.maxX }}", glyphs.all { it.x >= 99 && it.maxX <= 362 && it.y >= 99 && it.maxY <= 170 })
            assertTrue("wrapped", glyphs.map { it.y.toInt() / 15 }.toSet().size > 1)
        }
    }
}
