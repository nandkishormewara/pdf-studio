package com.pdfstudio.sdk.viewer

import com.pdfstudio.sdk.Annotation
import com.pdfstudio.sdk.AnnotationKind
import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PdfRect
import com.pdfstudio.sdk.PdfStudio
import com.pdfstudio.sdk.PdfStudioServer
import com.pdfstudio.sdk.PdfStudioServer.RedactRegion
import com.pdfstudio.sdk.PdfStudioServer.RedactText
import com.pdfstudio.sdk.Pt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class RedactionTest {
    private fun mark(page: Int, box: Box, text: String? = null, kind: AnnotationKind = AnnotationKind.REDACT) =
        Annotation(page = page, kind = kind, color = "#e5484d", rect = box, text = text, author = "User 1")

    @Test fun aDragMarksAnArea() {
        val a = Editing.shape(Tool.REDACT, 1, listOf(Pt(200.0, 160.0), Pt(100.0, 100.0)), "#1f6feb", "User 1")!!
        assertEquals(AnnotationKind.REDACT, a.kind); assertEquals(Box(100.0, 100.0, 100.0, 60.0), a.rect); assertEquals(1, a.page)
        assertEquals("the chosen colour is not used", "#e5484d", a.color)
        assertNull(Editing.shape(Tool.REDACT, 0, listOf(Pt(10.0, 10.0), Pt(11.0, 11.0)), "#000000", "User 1"))
    }

    /** The same marks and numbers as the iOS test `testRegionsAreGroupedByPageInPDFUserSpace`. */
    @Test fun regionsAreGroupedByPageInPdfUserSpace() {
        val marks = listOf(
            mark(1, Box(10.0, 20.0, 100.0, 30.0)), mark(0, Box(50.0, 60.0, 80.0, 12.0), "John Doe"), mark(1, Box(200.0, 300.0, 40.0, 40.0)),
            mark(0, Box(300.0, 300.0, 50.0, 50.0), kind = AnnotationKind.RECT), mark(7, Box(1.0, 1.0, 9.0, 9.0)),
        )
        val crop = PdfRect(20.0, 30.0, 580.0, 750.0)
        assertEquals(listOf(
            RedactRegion(1, listOf(listOf(30.0, 700.0, 130.0, 730.0), listOf(220.0, 410.0, 260.0, 450.0))),
            RedactRegion(0, listOf(listOf(70.0, 678.0, 150.0, 690.0)), listOf(RedactText("John Doe", listOf(70.0, 678.0, 150.0, 690.0)))),
        ), PdfStudio.redactionRegions(marks, List(2) { PageGeometry(crop, 0) }))
        assertEquals(listOf(40.0, 40.0, 70.0, 140.0), PdfStudio.redactionRegions(marks, List(2) { PageGeometry(crop, 90) })[0].rects[0])
    }

    @Test fun regionsAsTheServerReadsThem() = assertEquals(
        """[{"page":0,"rects":[[1.0,2.0,3.0,4.5]],"texts":[{"text":"a\"/b","near":[1.0,2.0,3.0,4.5]}]},{"page":2,"rects":[],"texts":[]}]""",
        PdfStudioServer.regionsJson(listOf(RedactRegion(0, listOf(listOf(1.0, 2.0, 3.0, 4.5)), listOf(RedactText("a\"/b", listOf(1.0, 2.0, 3.0, 4.5)))), RedactRegion(2, emptyList()))),
    )

    @Test fun words() {
        assertEquals("Report-redacted.pdf", Redaction.fileName("Report.PDF")); assertEquals("Contract-redacted.pdf", Redaction.fileName("Contract"))
        assertEquals("1 redaction", Redaction.count(1)); assertEquals("3 redactions", Redaction.count(3))
        assertEquals("Redacted 1 area on 1 page. Tap Save to keep the redacted copy.",
            Redaction.describe(PdfStudioServer.RedactReport(listOf(0), 1, 0, emptyList(), emptyList())))
        assertEquals("Redacted 3 areas on 2 pages. 1 overlapping mark or form field removed. Hidden information cleaned: document info, JavaScript. Tap Save to keep the redacted copy.",
            Redaction.describe(PdfStudioServer.RedactReport(listOf(0, 1), 3, 1, listOf("document info", "JavaScript"), emptyList())))
    }
}
