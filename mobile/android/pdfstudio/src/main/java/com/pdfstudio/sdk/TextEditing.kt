package com.pdfstudio.sdk

import com.pdfstudio.sdk.viewer.UserText
import com.pdfstudio.sdk.viewer.trKey

/** The kind of typeface, for choosing a similar font. */
enum class FontFamilyKind { SANS, SERIF, MONO }

/** A line of text on a page, as [PdfStudio.readTextLines] finds it. */
data class EditableLine(
    val id: Int,
    val text: String,
    /** corners in PDF user space: start of the lower side, its end, end of the upper side, its start */
    val quad: List<PdfPoint>,
    /** height of the text in user space units */
    val size: Double,
    val font: String,
    val family: FontFamilyKind,
    val bold: Boolean,
    val italic: Boolean,
    /** #rrggbb of the first character */
    val color: String,
    /** set when the line can't be edited */
    val locked: Lock? = null,
    /** it reads from right to left */
    val rtl: Boolean = false,
) {
    /** Why a line can be seen but not edited. */
    enum class Lock { /** it has right-to-left letters other than Arabic and Hebrew ones, for example Syriac */ RIGHT_TO_LEFT, UNREADABLE }
}

/** A paragraph on a page, or a line that stands alone, as [PdfStudio.readTextBlocks] finds it. */
data class EditableBlock(
    val id: Int,
    /** its lines read as one */
    val text: String,
    /** ids of its lines ([EditableLine.id]), from top to bottom */
    val lines: List<Int>,
    /** corners in PDF user space: start of the lower side, its end, end of the upper side, its start */
    val quad: List<PdfPoint>,
    /** height of the text in user space units; like the font and colour, that of the first line */
    val size: Double,
    val font: String,
    val family: FontFamilyKind,
    val bold: Boolean,
    val italic: Boolean,
    /** #rrggbb of the first character */
    val color: String,
    /** set when it can't be edited */
    val locked: EditableLine.Lock? = null,
    /** it reads from right to left */
    val rtl: Boolean = false,
)

/** What to change about the look of a paragraph; what is left out stays as it is. */
data class TextLook(
    /** in user space units, like [EditableBlock.size] */
    val size: Double? = null,
    /** #rrggbb */
    val color: String? = null,
    /** Helvetica, Times or Courier */
    val family: FontFamilyKind? = null,
    val bold: Boolean? = null,
    val italic: Boolean? = null,
) {
    init {
        require(size == null || (size > 0 && size.isFinite())) { "The size must be more than 0" }
        require(color == null || Regex("#[0-9A-Fa-f]{6}").matches(color)) { "The colour must be #rrggbb" }
    }
}

/** What a change of text needed. */
data class TextEditResult(
    /** the font used for characters the text's own font lacks, or for another font that was asked for */
    val substitute: String?,
    /** less than 1 when the text was narrowed to stay on the page or clear of the text next to it */
    val narrowed: Double,
)

private fun noFont(characters: String) = UserText(trKey("These characters can't be written into this PDF: {chars}"), "chars" to characters)

class EditTextException(val reason: Reason, /** with [Reason.NO_FONT]: the characters no font can write */ val characters: String = "") : Exception(
    when (reason) {
        Reason.TOO_LONG -> trKey("This text is too long for the line. Shorten it, or put part of it on another line.")
        Reason.NO_ROOM -> trKey("There is no room for this much text here. Shorten it, or choose a smaller size.")
        Reason.NO_FONT -> noFont(characters).toString()
        Reason.LINE_BREAK -> trKey("A line can't contain a line break.")
        Reason.NOT_EDITABLE -> trKey("This text can't be edited.")
        Reason.CHANGED -> trKey("The document has changed. Try again.")
    },
) {
    /** The message with its values apart, to show it translated; null when it has none. */
    internal val text get() = if (reason == Reason.NO_FONT) noFont(characters) else null

    enum class Reason { TOO_LONG, /** a paragraph would run into what is below it, or off the page */ NO_ROOM, NO_FONT, LINE_BREAK, NOT_EDITABLE, /** the document is not what the text was read from */ CHANGED }
}
