package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.EditableLine
import com.pdfstudio.sdk.TextEditResult
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.pdf.ShapedText
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.io.Closeable
import java.io.File

internal object TextEdits {
    /** Changes a line in [doc], which still has to be saved. */
    fun replace(doc: PDDocument, page: Int, line: EditableLine, text: String): TextEditResult =
        TextEditSession(doc) { word, family, bold, italic, color -> ShapedText.word(doc, word, family, bold, italic, color) }.replace(page, line.id, line.text, text)
}

/** Reads the lines of the pages of [file] as they come into view. */
internal class LineReader(private val file: File) : Closeable {
    private var doc: PDDocument? = null
    private var session: TextEditSession? = null
    private var closed = false

    @Synchronized fun lines(page: Int): List<EditableLine> {
        if (closed) return emptyList()
        val s = session ?: TextEditSession(Documents.load(file).also { doc = it }, null).also { session = it }
        return s.lines(page)
    }

    @Synchronized override fun close() { closed = true; session = null; doc?.close(); doc = null }
}
