package com.pdfstudio.sdk.viewer

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.EditTextException
import com.pdfstudio.sdk.PdfPasswordException
import com.pdfstudio.sdk.PdfStudioServerException
import com.pdfstudio.sdk.ReviewStatus
import com.pdfstudio.sdk.SignatureCheck
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class TranslationsTest {
    @Test fun valuesGoIntoTheHoles() {
        assertEquals("Page 2 of 10", fillHoles("Page {n} of {total}", mapOf("total" to 10, "n" to 2)))
        assertEquals("a hole without a value stays", "Page {n}", fillHoles("Page {n}", mapOf("x" to 1)))
        assertEquals("a value is not filled again", "{b} \$1 2", fillHoles("{a} {b}", mapOf("a" to "{b} \$1", "b" to 2)))
    }

    @Test fun anUnknownTextIsShownAsItIs() {
        assertEquals("Not a text of the viewer", ENGLISH("Not a text of the viewer"))
        assertEquals("Hello Asha", ENGLISH("Hello {name}", "name" to "Asha"))
    }

    @Test fun errorsKeepTheirEnglishMessage() {
        val e = PdfStudioServerException(UserText("Server error {status}", "status" to 500), 500)
        assertEquals("Server error 500", e.message); assertEquals(500, e.status); assertEquals("Server error 500", ENGLISH.error(e))
        assertEquals("Said by the server", ENGLISH.error(PdfStudioServerException("Said by the server", 400)))
        assertEquals("The document could not be converted: Server error 500", ENGLISH.error(DocumentLoadException(UserText("The document could not be converted: {msg}", "msg" to e.text!!))))
        assertEquals("These characters can't be written into this PDF: ॐ", EditTextException(EditTextException.Reason.NO_FONT, "ॐ").let { ENGLISH.error(it).also { m -> assertEquals(m, it.message) } })
    }

    @Test fun textsFromTablesAreKnownToTheTranslators() {
        fun check(level: String? = null, intact: Boolean = true, valid: Boolean = true, trusted: Boolean = true, coverage: String? = null, allowed: Boolean? = null) =
            SignatureCheck("f", intact, valid, trusted, coverage = coverage, modificationLevel = level, changesAllowed = allowed)
        val checks = listOf(check(intact = false), check(valid = false), check(allowed = false), check(trusted = false), check(coverage = "ENTIRE_FILE"), check())
        val shown = Tool.entries.map { it.label } + MARK_COLOR_NAMES.values + "White" + "Keep" + Redaction.CLEANED +
            ReviewStatus.entries.map(Editing::statusName) +
            AnnotationKind.entries.map { Editing.title(Annotation(page = 0, kind = it, color = "#000000", author = ""), ENGLISH) } +
            checks.map { it.headline } + listOf("ANNOTATIONS", "FORM_FILLING", "OTHER", "LTA_UPDATES").map { check(it).laterChanges!! } +
            EditTextException.Reason.entries.map { r -> EditTextException(r).let { it.text?.key ?: it.message!! } } +
            listOf(true, false).map { PdfPasswordException(it).message!! }
        assertEquals(emptyList<String>(), shown.filter { it !in TRANSLATION_KEYS })
        assertEquals("every headline was tried", 6, checks.map { it.headline }.toSet().size)
        assertTrue(TRANSLATION_KEYS.values.toSet().size == TRANSLATION_KEYS.size)
    }
}
