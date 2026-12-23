package com.pdfstudio.sdk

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
) {
    /** Why a line can be seen but not edited. */
    enum class Lock { RIGHT_TO_LEFT, UNREADABLE }
}

/** What a change of text needed. */
data class TextEditResult(
    /** the font used for characters the line's own font lacks */
    val substitute: String?,
    /** less than 1 when the line was narrowed to stay on the page or clear of the text next to it */
    val narrowed: Double,
)

class EditTextException(val reason: Reason, /** with [Reason.NO_FONT]: the characters no font can write */ val characters: String = "") : Exception(
    when (reason) {
        Reason.TOO_LONG -> "This text is too long for the line. Shorten it, or put part of it on another line."
        Reason.NO_FONT -> "These characters can't be written into this PDF: $characters"
        Reason.LINE_BREAK -> "A line can't contain a line break."
        Reason.NOT_EDITABLE -> "This text can't be edited."
        Reason.CHANGED -> "The document has changed. Try again."
    },
) {
    enum class Reason { TOO_LONG, NO_FONT, LINE_BREAK, NOT_EDITABLE, /** the document is not what the line was read from */ CHANGED }
}
