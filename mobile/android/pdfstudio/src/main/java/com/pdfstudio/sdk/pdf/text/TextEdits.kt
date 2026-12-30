package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.EditableBlock
import com.pdfstudio.sdk.EditableLine
import com.pdfstudio.sdk.TextEditResult
import com.pdfstudio.sdk.TextLook
import com.pdfstudio.sdk.pdf.Documents
import com.pdfstudio.sdk.pdf.ShapedText
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.io.Closeable
import java.io.File

internal object TextEdits {
    private fun session(doc: PDDocument) = TextEditSession(doc) { word, rtl, family, bold, italic, color -> ShapedText.word(doc, word, rtl, family, bold, italic, color) }

    /** Changes a line in [doc], which still has to be saved. */
    fun replace(doc: PDDocument, page: Int, line: EditableLine, text: String): TextEditResult = session(doc).replace(page, line.id, line.text, text)

    /** Changes a paragraph in [doc], which still has to be saved. */
    fun replace(doc: PDDocument, page: Int, block: EditableBlock, text: String, look: TextLook): TextEditResult = session(doc).replaceBlock(page, block.id, block.text, text, look)
}

/** The paragraphs of a page, and all of its lines. */
internal class TextOfPage(val blocks: List<EditableBlock> = emptyList(), val lines: List<EditableLine> = emptyList())

/** Reads the text of the pages of [file] as they come into view. */
internal class TextReader(private val file: File) : Closeable {
    private var doc: PDDocument? = null
    private var session: TextEditSession? = null
    private var closed = false

    @Synchronized fun page(page: Int): TextOfPage {
        if (closed) return TextOfPage()
        val s = session ?: TextEditSession(Documents.load(file).also { doc = it }, null).also { session = it }
        return TextOfPage(s.blocks(page), s.lines(page))
    }

    @Synchronized override fun close() { closed = true; session = null; doc?.close(); doc = null }
}
