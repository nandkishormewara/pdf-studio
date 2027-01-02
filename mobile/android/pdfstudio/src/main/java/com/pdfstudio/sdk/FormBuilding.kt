package com.pdfstudio.sdk

import com.pdfstudio.sdk.viewer.trKey
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** The kinds of field in a form. [LIST] can be changed, but not added. */
enum class FormFieldType { TEXT, CHECKBOX, RADIO, DROPDOWN, SIGNATURE, LIST }

/** One box of a form field on a page. A group of radio buttons, or a field that is shown several times, has more than one. */
data class FormFieldBox(
    /** Finds the box again in the file it was read from. Removing a box, or changing pages, can give others new ids. */
    val id: String,
    val page: Int,
    /** in page units, as displayed */
    val rect: Box,
    val type: FormFieldType,
    /** the full name, with dots between its parts */
    val name: String,
    /** what screen readers and tooltips say */
    val label: String = "",
    val required: Boolean = false,
    val readOnly: Boolean = false,
    val border: Boolean = false,
    val multiline: Boolean = false,
    /** one cell for each character */
    val comb: Boolean = false,
    /** null: no limit */
    val maxLength: Int? = null,
    /** 0 fits the text to the box */
    val fontSize: Double = 0.0,
    /** dropdown and list: what the form shows */
    val options: List<String> = emptyList(),
    /** what is stored for each of [options] */
    val optionValues: List<String> = options,
    /** radio: the value of this button */
    val value: String = "",
    /** a signature field that has been signed; it can't be changed */
    val signed: Boolean = false,
    /** text: what an entry has to be, or how the value is calculated */
    val rules: FormRules? = null,
    /** text: the field has a script that is none of the standard ones. It stays in the file, but is never run. */
    val hasOwnScript: Boolean = false,
)

/** A field to add with [PdfStudio.addFormField]. */
data class NewFormField(
    val page: Int,
    /** in page units, as displayed */
    val rect: Box,
    /** every type except [FormFieldType.LIST] */
    val type: FormFieldType,
    /** A number is added when the document already has a field with this name. */
    val name: String,
    val label: String = "",
    /** radio: the value of this button */
    val value: String? = null,
    /** radio: the name of an existing group to add the button to */
    val group: String? = null,
    /** dropdown */
    val options: List<String> = emptyList(),
)

/** What to change about a field; null leaves it as it is. */
data class FormFieldChange(
    val rect: Box? = null,
    /** the full name, with dots between its parts; for a radio button, the name of its whole group */
    val name: String? = null,
    val label: String? = null,
    val required: Boolean? = null,
    val readOnly: Boolean? = null,
    val border: Boolean? = null,
    /** text */
    val multiline: Boolean? = null,
    /** text: 0 for no limit */
    val maxLength: Int? = null,
    /** text, dropdown and list: 0 fits the text to the box */
    val fontSize: Double? = null,
    /** dropdown and list */
    val options: List<String>? = null,
    /** radio: the value of this button */
    val value: String? = null,
    /** text: `FormRules()` takes the rules away */
    val rules: FormRules? = null,
)

/** A form field can't be added or changed like this. */
class FormBuilderException(val reason: Reason) : Exception(
    when (reason) {
        Reason.EMPTY_NAME -> trKey("A field needs a name. Dots divide a name into groups, so there must be text on both sides.")
        Reason.NAME_TAKEN -> trKey("Another field or group already has this name.")
        Reason.EMPTY_VALUE -> trKey("A radio button needs a value.")
        Reason.VALUE_TAKEN -> trKey("Another button of this group already has this value.")
        Reason.NO_OPTIONS -> trKey("Enter at least one option.")
        Reason.LIMITS -> trKey("The smallest number allowed is larger than the largest one.")
        Reason.CALCULATION_LOOP -> trKey("A field can't be calculated from its own result.")
        Reason.SIGNED -> trKey("This field is signed, so it can't be changed.")
        Reason.NOT_FOUND -> trKey("This field can't be changed.")
        Reason.CHANGED -> trKey("The document has changed. Try again.")
    },
) {
    enum class Reason {
        EMPTY_NAME, NAME_TAKEN, EMPTY_VALUE, VALUE_TAKEN, NO_OPTIONS, /** the signature field has been signed */ SIGNED, NOT_FOUND, /** the document is not what the field was read from */ CHANGED,
        /** the smallest number allowed is larger than the largest */ LIMITS, /** the field is part of its own calculation */ CALCULATION_LOOP,
    }
}

/** Help with drawing fields. Same rules as `web/src/sdk/formBuilder.ts`, checked by mobile/shared/form-builder.json. */
internal object FormDrawing {
    const val MINIMUM = 6.0

    fun defaultSize(type: FormFieldType): Pair<Double, Double> = when (type) {
        FormFieldType.TEXT -> 180.0 to 22.0
        FormFieldType.CHECKBOX, FormFieldType.RADIO -> 14.0 to 14.0
        FormFieldType.DROPDOWN, FormFieldType.LIST -> 160.0 to 22.0
        FormFieldType.SIGNATURE -> 180.0 to 48.0
    }

    /** The box for a drag from [a] to [b], or for a tap: the usual size of the field, on the page. */
    fun box(type: FormFieldType, a: Pt, b: Pt, g: PageGeometry): Box {
        var r = Box.spanning(a, b)
        if (r.w < 5 && r.h < 5) {
            val (w, h) = defaultSize(type)
            r = Box(a.x, if (h < 30) a.y - h / 2 else a.y, w, h)
        }
        return inside(r, g)
    }

    fun inside(b: Box, g: PageGeometry): Box {
        val w = min(max(MINIMUM, b.w), g.width); val h = min(max(MINIMUM, b.h), g.height)
        return Box(min(max(0.0, b.x), g.width - w), min(max(0.0, b.y), g.height - h), w, h)
    }

    /** Where the copy of a field goes: under it, or above it at the end of the page. */
    fun placeForCopy(r: Box, g: PageGeometry): Box {
        val down = r.maxY + 8
        return r.copy(y = if (down + r.h <= g.height) down else max(0.0, r.y - r.h - 8))
    }

    /** The words printed next to a new field, such as "Full name:", to name it after. Empty when there are none close by. */
    fun nearbyLabel(items: List<TextWord>, box: Box, type: FormFieldType): String {
        val words = items.filter { (s, b) -> s.isNotBlank() && b.w > 0 }
        val middle = box.y + box.h / 2
        // beside a tall box, its first line counts
        val beside = words.filter { (_, b) ->
            val y = b.y + b.h / 2
            abs(y - middle) < max(box.h / 2, b.h * 0.6) || abs(y - (box.y + b.h / 2)) < b.h * 0.8
        }
        fun collect(list: List<TextWord>, right: Boolean, from: Double, reach: Double): String {
            // from the box outwards, up to the first wide gap
            val dir = if (right) 1 else -1
            fun edge(b: Box) = if (right) b.x else b.maxX
            val found = ArrayList<TextWord>()
            var at = from
            for (i in list.filter { (edge(it.box) - from) * dir > -3 }.sortedBy { edge(it.box) * dir }) {
                val b = i.box
                if ((edge(b) - at) * dir > (if (found.isEmpty()) reach else b.h * 0.9)) break
                val first = found.firstOrNull()?.box
                if (first != null && abs(b.y + b.h / 2 - (first.y + first.h / 2)) > b.h * 0.6) continue
                found += i
                at = if (right) b.maxX else b.x
            }
            found.sortBy { it.box.x }
            val out = StringBuilder()
            found.forEachIndexed { k, (s, b) ->
                if (k > 0 && b.x - found[k - 1].box.maxX > b.h * 0.12) out.append(' ')
                out.append(s)
            }
            return out.trimEnd { it.isWhitespace() || it in ":._…*" }.toString().collapsed()
        }
        val small = type == FormFieldType.CHECKBOX || type == FormFieldType.RADIO
        val left = { collect(beside, false, box.x, 160.0) }
        val right = { collect(beside, true, box.maxX, if (small) 40.0 else 60.0) }
        val above = {
            val over = words.filter { (_, b) -> b.maxY <= box.y + 3 && box.y - b.maxY < b.h * 1.2 && b.x < box.maxX && b.maxX > box.x }
            over.minByOrNull { it.box.x }?.let { collect(over, true, it.box.x, 10.0) }.orEmpty()
        }
        val found = (if (small) sequenceOf(right, left) else sequenceOf(left, above, right)).map { it() }.firstOrNull { it.isNotEmpty() }.orEmpty()
        return if (found.length > 60) "" else found
    }

    /** Moves the edges of a box onto those of nearby fields, so that rows and columns line up. */
    fun snap(box: Box, others: List<Box>, tolerance: Double, resize: Boolean = false): Box {
        fun best(edges: List<Double>, lines: List<Double>): Double {
            var d = 0.0; var near = tolerance
            for (e in edges) for (l in lines) if (abs(l - e) < near) { near = abs(l - e); d = l - e }
            return d
        }
        val xs = others.flatMap { listOf(it.x, it.maxX) }; val ys = others.flatMap { listOf(it.y, it.maxY) }
        return if (resize) box.copy(w = max(MINIMUM, box.w + best(listOf(box.maxX), xs)), h = max(MINIMUM, box.h + best(listOf(box.maxY), ys)))
        else box.copy(x = box.x + best(listOf(box.x, box.maxX), xs), y = box.y + best(listOf(box.y, box.maxY), ys))
    }
}

/** One space between words, none around them. */
internal fun String.collapsed(): String = split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString(" ")
