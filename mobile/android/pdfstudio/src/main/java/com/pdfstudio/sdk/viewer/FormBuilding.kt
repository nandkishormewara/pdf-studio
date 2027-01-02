package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.DialogProperties
import com.pdfstudio.sdk.FormDrawing
import com.pdfstudio.sdk.FormFieldBox
import com.pdfstudio.sdk.FormFieldChange
import com.pdfstudio.sdk.FormFieldType
import com.pdfstudio.sdk.FormRules
import com.pdfstudio.sdk.NewFormField
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.Pt
import com.pdfstudio.sdk.TextWord
import java.io.File
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import com.pdfstudio.sdk.Box as PageBox

/** What a finger is doing with the Build a form tool, on one page. */
internal sealed interface FieldDrag {
    val page: Int
    /** where the field would be now */
    val now: PageBox

    data class Draw(override val page: Int, override val now: PageBox) : FieldDrag
    data class Place(val field: FormFieldBox, override val now: PageBox) : FieldDrag { override val page get() = field.page }
}

/** The state of the Build a form tool: the fields of the file on screen, which one is selected, and what drawing adds. */
@Stable
internal class FormBuilding {
    /** What drawing on the page adds; null adds nothing. */
    var kind by mutableStateOf<FormFieldType?>(FormFieldType.TEXT)
    var fields by mutableStateOf<List<FormFieldBox>>(emptyList())
        private set
    /** the file [fields] were read from; until they are, a touch could miss one */
    var file by mutableStateOf<File?>(null)
        private set
    var selectedId by mutableStateOf<String?>(null)
    var drag by mutableStateOf<FieldDrag?>(null)
    val selected get() = fields.firstOrNull { it.id == selectedId }

    /** Where fields were moved to by changes that are still waiting. */
    private val moves = ArrayList<Pair<String, PageBox>>()

    /** The fields of [from], with the moves that are still waiting: a field that jumped back for a moment would be missed by the next touch. */
    fun show(from: File, now: List<FormFieldBox>) {
        val was = selected
        file = from; fields = moves.fold(now) { all, (id, rect) -> all.map { if (it.id == id) it.copy(rect = rect) else it } }
        // after an undo the id can be that of another field
        if (selected == null || was != null && (selected?.name != was.name || selected?.type != was.type)) selectedId = null
    }

    /** There at once, not only when the new version of the file is ready. Call what it returns when that is ready, before [show]. */
    fun moved(field: FormFieldBox, rect: PageBox): () -> Unit {
        val move = field.id to rect
        moves += move
        fields = fields.map { if (it.id == field.id) it.copy(rect = rect) else it }
        return { moves.removeAll { it === move } }
    }

    fun on(page: Int) = fields.filter { it.page == page }
    fun others(page: Int, but: FormFieldBox? = null) = fields.filter { it.page == page && it.id != but?.id }.map { it.rect }

    /** The field under [p]. [unit]: page units in one dp. */
    fun hit(page: Int, p: Pt, unit: Double): FormFieldBox? {
        // small boxes are hard to hit; while drawing, the space next to them is for new ones
        val slop = (if (kind == null) 10 else 3) * unit
        return on(page).filter { it.rect.inset(-slop).contains(p) }.asReversed()
            .minByOrNull { f -> hypot(max(0.0, max(f.rect.x - p.x, p.x - f.rect.maxX)), max(0.0, max(f.rect.y - p.y, p.y - f.rect.maxY))) }
    }

    /** The selected field when [p] is on the handle at its corner: outside the corner, so that a small field can still be moved. */
    fun handle(page: Int, p: Pt, unit: Double): FormFieldBox? = selected?.takeIf { f ->
        val r = f.rect
        val x = r.maxX - min(8 * unit, r.w / 3); val y = r.maxY - min(8 * unit, r.h / 3)
        f.page == page && !f.signed && p.x in x..x + 30 * unit && p.y in y..y + 30 * unit
    }

    fun drawn(page: Int, a: Pt, b: Pt, g: PageGeometry, unit: Double): PageBox? =
        kind?.let { FormDrawing.inside(FormDrawing.snap(FormDrawing.box(it, a, b, g), others(page), 5 * unit), g) }

    fun movedBy(f: FormFieldBox, dx: Double, dy: Double, g: PageGeometry, unit: Double) = FormDrawing.inside(FormDrawing.snap(f.rect.translated(dx, dy), others(f.page, f), 5 * unit), g)

    fun resizedBy(f: FormFieldBox, dx: Double, dy: Double, g: PageGeometry, unit: Double): PageBox {
        val r = f.rect
        val to = r.copy(w = min(g.width - r.x, max(FormDrawing.MINIMUM, r.w + dx)), h = min(g.height - r.y, max(FormDrawing.MINIMUM, r.h + dy)))
        return FormDrawing.snap(to, others(f.page, f), 5 * unit, resize = true)
    }

    companion object {
        /** What can be added, in the order of the buttons. */
        val KINDS = listOf(FormFieldType.TEXT, FormFieldType.CHECKBOX, FormFieldType.RADIO, FormFieldType.DROPDOWN, FormFieldType.SIGNATURE)

        fun title(t: FormFieldType): String = when (t) {
            FormFieldType.TEXT -> trKey("Text field"); FormFieldType.CHECKBOX -> trKey("Checkbox"); FormFieldType.RADIO -> trKey("Radio button")
            FormFieldType.DROPDOWN -> trKey("Dropdown"); FormFieldType.LIST -> trKey("List"); FormFieldType.SIGNATURE -> trKey("Signature field")
        }

        fun name(f: FormFieldBox) = if (f.type == FormFieldType.RADIO) "${f.name}: ${f.value}" else f.name

        /** A field of [kind] at [rect], named after the [words] next to it. A radio button joins the group of the selected one. */
        fun new(kind: FormFieldType, page: Int, rect: PageBox, words: List<TextWord>, selected: FormFieldBox?, tr: Translator): NewFormField {
            val label = FormDrawing.nearbyLabel(words, rect, kind)
            // names are part of the file, so they are the same in every language
            val name = when (kind) { FormFieldType.TEXT -> "Text"; FormFieldType.CHECKBOX -> "Checkbox"; FormFieldType.RADIO -> "Choice"; FormFieldType.DROPDOWN, FormFieldType.LIST -> "Dropdown"; FormFieldType.SIGNATURE -> "Signature" }
            return if (kind == FormFieldType.RADIO) NewFormField(page, rect, kind, name, value = label.ifEmpty { null }, group = selected?.takeIf { it.type == FormFieldType.RADIO }?.name)
            else NewFormField(page, rect, kind, label.ifEmpty { name }, label, options = (1..2).map { tr("Option {n}", "n" to it) })
        }
    }
}

/**
 * Touches on a page: a drag or tap on an empty place adds a field, a tap selects one, and then a drag moves it or its corner
 * and another tap opens its settings. Other touches are left to the page, which scrolls. [zoom]: how much the page is enlarged.
 */
internal fun Modifier.buildForm(
    form: FormBuilding, page: Int, g: PageGeometry, zoom: () -> Float, ready: () -> Boolean,
    onAdd: (PageBox) -> Unit, onPlace: (FormFieldBox, PageBox) -> Unit, onSettings: (FormFieldBox) -> Unit,
): Modifier = pointerInput(form, page, g) {
    awaitEachGesture {
        val down = awaitFirstDown()
        if (!ready()) return@awaitEachGesture
        fun at(o: Offset) = Pt(o.x * g.width / size.width, o.y * g.width / size.width)
        val from = at(down.position); val unit = g.width / size.width * density / zoom()
        val onHandle = form.handle(page, from, unit)
        val on = onHandle ?: form.hit(page, from, unit)
        if (on == null && form.kind == null) return@awaitEachGesture
        val wasSelected = on != null && on.id == form.selectedId
        val slop = viewConfiguration.touchSlop / zoom()
        var moving = false
        while (true) {
            val event = awaitPointerEvent()
            // a second finger zooms, and whatever else takes the touch has it
            if (event.changes.size > 1 || event.changes.any { it.isConsumed }) { form.drag = null; return@awaitEachGesture }
            val c = event.changes.first()
            if (!moving && (c.position - down.position).getDistance() <= slop) { if (c.pressed) continue; c.consume(); break }
            // a field that wasn't selected yet stays where it is, and the page doesn't move under it either
            moving = true
            c.consume()
            val to = at(c.position); val dx = to.x - from.x; val dy = to.y - from.y
            form.drag = when {
                on == null -> form.drawn(page, from, to, g, unit)?.let { FieldDrag.Draw(page, it) }
                on.signed || !wasSelected -> null
                onHandle != null -> FieldDrag.Place(on, form.resizedBy(on, dx, dy, g, unit))
                else -> FieldDrag.Place(on, form.movedBy(on, dx, dy, g, unit))
            }
            // the finger can still have moved when it is lifted
            if (!c.pressed) break
        }
        val done = form.drag
        form.drag = null
        when {
            done is FieldDrag.Draw -> onAdd(done.now)
            done is FieldDrag.Place -> if (done.now != done.field.rect) onPlace(done.field, done.now)
            moving -> {}
            on == null -> form.drawn(page, from, from, g, unit)?.let(onAdd)
            !wasSelected -> form.selectedId = on.id
            !on.signed -> onSettings(on)
        }
    }
}

/** The fields of a page: outlines to see, and buttons for TalkBack. Touches are taken by the page. [px]: pixels per page unit. */
@Composable
internal fun FieldOutlines(form: FormBuilding, page: Int, px: Double, zoom: Float, onSettings: (FormFieldBox) -> Unit) {
    val tr = translator()
    val blue = Color(0xFF1F6FEB)
    Canvas(Modifier.fillMaxSize()) {
        val line = 1.dp.toPx() / zoom
        fun outline(b: PageBox, fill: Color, color: Color, width: Float, dashed: Boolean = false) {
            val at = Offset((b.x * px).toFloat(), (b.y * px).toFloat()); val size = Size((b.w * px).toFloat(), (b.h * px).toFloat())
            drawRect(fill, at, size)
            drawRect(color, at, size, style = Stroke(width, pathEffect = if (dashed) PathEffect.dashPathEffect(floatArrayOf(4 * line, 3 * line)) else null))
        }
        val drag = form.drag?.takeIf { it.page == page }
        for (f in form.on(page)) {
            val r = (drag as? FieldDrag.Place)?.takeIf { it.field.id == f.id }?.now ?: f.rect
            if (f.id != form.selectedId) { outline(r, if (f.signed) Color.Transparent else Color(0x141F6FEB), if (f.signed) Color(0xFF808080) else blue, line, f.signed); continue }
            outline(r, Color(0x331F6FEB), blue, 2 * line)
            // beside a small box, which it would hide
            val small = min(r.w, r.h) * px < 30 * line
            if (!f.signed) drawCircle(blue, (if (small) 4 else 6) * line, Offset((r.maxX * px).toFloat(), (r.maxY * px).toFloat()) + Offset(1f, 1f) * (if (small) 5 * line else 0f))
        }
        (drag as? FieldDrag.Draw)?.let { outline(it.now, Color(0x141F6FEB), blue, line) }
    }
    val required = tr("Required")
    with(LocalDensity.current) {
        for (f in form.on(page)) Box(Modifier.offset { IntOffset((f.rect.x * px).toInt(), (f.rect.y * px).toInt()) }.size((f.rect.w * px).toFloat().toDp(), (f.rect.h * px).toFloat().toDp())
            .semantics {
                contentDescription = listOfNotNull(tr(FormBuilding.title(f.type)), FormBuilding.name(f), required.takeIf { f.required }).joinToString(", ")
                role = Role.Button; selected = f.id == form.selectedId
                onClick { form.selectedId = f.id; if (!f.signed) onSettings(f); true }
            })
    }
}

/** The kinds of field to add, in place of the colours. [addInMiddle] is for TalkBack, which can't draw on the page. */
@Composable
internal fun FormKinds(form: FormBuilding, addInMiddle: (FormFieldType) -> Unit) {
    val tr = translator()
    val middle = tr("Add to the middle of the page")
    for (k in FormBuilding.KINDS) FilterChip(selected = form.kind == k, onClick = {
        form.kind = if (form.kind == k) null else k
        if (k != FormFieldType.RADIO) form.selectedId = null
    }, label = { Text(tr(FormBuilding.title(k)), maxLines = 1) },
        modifier = Modifier.padding(horizontal = 3.dp).semantics { customActions = listOf(CustomAccessibilityAction(middle) { addInMiddle(k); true }) })
}

/** The selected field with what can be done to it, or what the tool does now. As high in either case, so that nothing jumps. */
@Composable
internal fun FormFieldBar(form: FormBuilding, onSettings: (FormFieldBox) -> Unit, onDuplicate: (FormFieldBox) -> Unit, onDelete: (FormFieldBox) -> Unit) {
    val tr = translator()
    val f = form.selected
    val grouping = form.kind == FormFieldType.RADIO && f?.type == FormFieldType.RADIO

    @Composable
    fun names(f: FormFieldBox) {
        Text(FormBuilding.name(f), style = MaterialTheme.typography.labelLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Text(if (f.signed) tr("This field is signed, so it can't be changed.")
            else if (grouping) tr("The next button joins the group \"{name}\".", "name" to f.name)
            else tr(FormBuilding.title(f.type)), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }

    @Composable
    fun actions(f: FormFieldBox) = Row(Modifier.horizontalScroll(rememberScrollState())) {
        val tight = PaddingValues(horizontal = 10.dp)
        if (!f.signed) TextButton(onClick = { onSettings(f) }, contentPadding = tight) { Text(tr("Field settings"), maxLines = 1) }
        TextButton(onClick = { onDuplicate(f) }, contentPadding = tight) { Text(tr("Duplicate"), maxLines = 1) }
        if (!f.signed) TextButton(onClick = { onDelete(f) }, contentPadding = tight) { Text(tr("Delete field"), color = MaterialTheme.colorScheme.error, maxLines = 1) }
        if (grouping) TextButton(onClick = { form.selectedId = null }, contentPadding = tight) { Text(tr("Start a new group"), maxLines = 1) }
    }

    BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        // a phone on its side has room beside, and little above
        val wide = maxWidth >= 600.dp
        Box(Modifier.fillMaxWidth().height(if (wide) 48.dp else 76.dp), contentAlignment = Alignment.CenterStart) {
            if (f == null) Text(when (form.kind) {
                null -> tr("Tap a field to select it. Then drag it to move it, or drag its corner to change its size.")
                FormFieldType.RADIO -> tr("The next button starts a new group.")
                else -> tr("Drag on the page to add a field, or tap for the usual size.")
            }, style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
            else if (wide) Row(verticalAlignment = Alignment.CenterVertically) { Column(Modifier.weight(1f)) { names(f) }; actions(f) }
            else Column { names(f); actions(f) }
        }
    }
}

/** The rules in the settings of a text field. [minimum] and [maximum] are empty for no limit. */
internal data class RuleDraft(
    val entry: Entry = Entry.TEXT, val decimals: String = "2", private val usesComma: Boolean = false, val pattern: String = FormRules.DATE_PATTERNS[0],
    val minimum: String = "", val maximum: String = "", /** also without [sources], which can't be saved yet */ val operation: FormRules.Operation? = null, val sources: List<String> = emptyList(),
) {
    enum class Entry { TEXT, NUMBER, DATE }

    constructor(r: FormRules?) : this(
        when (r?.format) { is FormRules.Format.Number -> Entry.NUMBER; is FormRules.Format.Date -> Entry.DATE; null -> Entry.TEXT },
        ((r?.format as? FormRules.Format.Number)?.decimals ?: 2).toString(), r?.usesComma == true, (r?.format as? FormRules.Format.Date)?.pattern ?: FormRules.DATE_PATTERNS[0],
        r?.minimum?.let(FormRules::plain).orEmpty(), r?.maximum?.let(FormRules::plain).orEmpty(), r?.calculation?.operation, r?.calculation?.fields.orEmpty(),
    )

    /** A date or any text has no limits and isn't calculated. */
    fun with(new: Entry) = if (new == Entry.NUMBER) copy(entry = new) else copy(entry = new, minimum = "", maximum = "", operation = null, sources = emptyList())

    fun with(new: FormRules.Operation?) =
        if (new == null) copy(operation = null, sources = emptyList()) else if (entry == Entry.NUMBER) copy(operation = new) else copy(operation = new, entry = Entry.NUMBER, decimals = "2", usesComma = false)

    /** Also by the name of its group. */
    fun uses(name: String) = sources.any { it == name || name.startsWith("$it.") }

    fun with(name: String, on: Boolean, all: List<String>) = copy(sources = all.filter { if (it == name) on else uses(it) })

    /** The fields [f] can be calculated from: the other text fields and dropdowns that don't hold dates, and those used already. */
    fun possibleSources(f: FormFieldBox, all: List<FormFieldBox>): List<String> = all.filter {
        it.name != f.name && (uses(it.name) || (it.type == FormFieldType.TEXT || it.type == FormFieldType.DROPDOWN) && it.rules?.format !is FormRules.Format.Date)
    }.map { it.name }.distinct()

    val rules get() = FormRules(
        when (entry) {
            Entry.TEXT -> null
            Entry.NUMBER -> FormRules.Format.Number((decimals.toIntOrNull() ?: 0).coerceIn(0, FormRules.MAX_DECIMALS), usesComma)
            Entry.DATE -> FormRules.Format.Date(pattern)
        },
        limit(minimum), limit(maximum), operation?.takeIf { sources.isNotEmpty() }?.let { FormRules.Calculation(it, sources) },
    )

    companion object {
        /** "1,5" is 1.5 on many phones, and "1,250" stays 1250. */
        private fun limit(s: String): Double? = FormRules.number(s) ?: FormRules.number(s, usesComma = true)
        fun wrong(limit: String) = limit.isNotBlank() && limit(limit) == null
    }
}

/** What is typed and chosen in the settings of a field. */
internal data class FieldDraft(
    val name: String, val label: String, val value: String, /** one per line */ val options: String,
    val required: Boolean, val readOnly: Boolean, val border: Boolean, val multiline: Boolean,
    /** empty: no limit */ val maxLength: String, /** empty: fits the box */ val fontSize: String, val rules: RuleDraft = RuleDraft(),
) {
    constructor(f: FormFieldBox) : this(
        f.name, f.label, f.value, f.options.joinToString("\n"), f.required, f.readOnly, f.border, f.multiline, f.maxLength?.toString().orEmpty(),
        if (f.fontSize > 0) (Math.round(f.fontSize * 10) / 10.0).toString().removeSuffix(".0") else "", RuleDraft(f.rules),
    )

    /** Only what differs from [f]. */
    fun change(f: FormFieldBox): FormFieldChange {
        val old = FieldDraft(f)
        fun <T> new(value: T, was: T): T? = value.takeIf { it != was }
        // some keyboards have only a comma
        fun number(s: String) = s.trim().replace(',', '.').toDoubleOrNull() ?: 0.0
        return FormFieldChange(
            name = new(name, old.name), label = new(label, old.label), value = new(value, old.value), options = new(options, old.options)?.lines(),
            required = new(required, old.required), readOnly = new(readOnly, old.readOnly), border = new(border, old.border), multiline = new(multiline, old.multiline),
            maxLength = new(maxLength, old.maxLength)?.let { number(it).coerceIn(0.0, 100_000.0).toInt() },
            fontSize = new(fontSize, old.fontSize)?.let { s -> number(s).let { if (it > 0) it.coerceIn(4.0, 72.0) else 0.0 } },
            rules = if (f.type == FormFieldType.TEXT) new(rules.rules, old.rules.rules) else null,
        )
    }
}

/** The settings of one field, saved together. */
@Composable
internal fun FieldDialog(f: FormFieldBox, all: List<FormFieldBox>, saving: Boolean, problem: String?, onDismiss: () -> Unit, onChange: () -> Unit, onDone: (FormFieldChange) -> Unit) {
    val tr = translator()
    var draft by remember { mutableStateOf(FieldDraft(f)) }
    fun set(d: FieldDraft) { draft = d; onChange() }
    val change = draft.change(f)
    val radio = f.type == FormFieldType.RADIO; val text = f.type == FormFieldType.TEXT; val choice = f.type == FormFieldType.DROPDOWN || f.type == FormFieldType.LIST

    @Composable
    fun field(label: String, value: String, help: String? = null, number: KeyboardType = KeyboardType.Text, lines: Int = 1, wrong: Boolean = false, set: (String) -> Unit) =
        OutlinedTextField(value, set, Modifier.fillMaxWidth().padding(top = 8.dp), enabled = !saving, singleLine = lines == 1, minLines = lines, maxLines = if (lines == 1) 1 else 8, label = { Text(label) }, isError = wrong,
            supportingText = help?.let { { Text(it) } }, keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = number))

    @Composable
    fun switch(label: String, on: Boolean, set: (Boolean) -> Unit) =
        Row(Modifier.fillMaxWidth().toggleable(on, enabled = !saving, role = Role.Switch, onValueChange = set).padding(top = 4.dp).heightIn(min = 48.dp), Arrangement.SpaceBetween, Alignment.CenterVertically) { Text(label, Modifier.weight(1f)); Switch(on, null, enabled = !saving) }

    @Composable
    fun <T> choice(label: String, options: List<Pair<T, String>>, now: T, set: (T) -> Unit) = Column(Modifier.fillMaxWidth().padding(top = 12.dp)) {
        Text(label, style = MaterialTheme.typography.labelLarge)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) { for ((value, text) in options) FilterChip(selected = value == now, enabled = !saving, onClick = { set(value) }, label = { Text(text) }) }
    }

    @Composable
    fun rules() {
        val r = draft.rules
        fun set(new: RuleDraft) = set(draft.copy(rules = new))
        choice(tr("What can be entered"), listOf(RuleDraft.Entry.TEXT to tr("Any text"), RuleDraft.Entry.NUMBER to tr("Number"), RuleDraft.Entry.DATE to tr("Date")), r.entry) { set(r.with(it)) }
        if (r.entry == RuleDraft.Entry.NUMBER) {
            field(tr("Decimal places"), r.decimals, number = KeyboardType.Number) { set(r.copy(decimals = it)) }
            if (r.operation == null || r.minimum.isNotEmpty() || r.maximum.isNotEmpty()) for ((label, value, put) in listOf<Triple<String, String, (String) -> RuleDraft>>(
                Triple(tr("Smallest number allowed"), r.minimum) { r.copy(minimum = it) }, Triple(tr("Largest number allowed"), r.maximum) { r.copy(maximum = it) },
            )) {
                val wrong = RuleDraft.wrong(value)
                field(label, value, if (value.isBlank()) tr("No limit") else if (wrong) tr("{field}: enter a number.", "field" to label) else null, KeyboardType.Decimal, wrong = wrong) { set(put(it)) }
            }
        }
        if (r.entry == RuleDraft.Entry.DATE) choice(tr("Date format"), (FormRules.DATE_PATTERNS + RuleDraft(f.rules).pattern).distinct().map { it to it }, r.pattern) { set(r.copy(pattern = it)) }
        else {
            choice(tr("Calculation"), listOf(null to tr("No calculation"), FormRules.Operation.SUM to tr("Sum"), FormRules.Operation.PRODUCT to tr("Product"), FormRules.Operation.AVERAGE to tr("Average"),
                FormRules.Operation.MINIMUM to tr("Smallest value"), FormRules.Operation.MAXIMUM to tr("Largest value")), r.operation) { set(r.with(it)) }
            if (r.operation != null) {
                val names = r.possibleSources(f, all)
                Text(tr("Fields to calculate with"), Modifier.padding(top = 12.dp), style = MaterialTheme.typography.labelLarge)
                if (names.isEmpty()) Text(tr("Add the text fields to calculate with first."), style = MaterialTheme.typography.bodySmall)
                for (name in names) switch(name, r.uses(name)) { set(r.with(name, it, names)) }
            }
        }
        if (f.hasOwnScript) Text(tr("This field has a script of its own. PDF Studio keeps it, but doesn't run it."), Modifier.padding(top = 8.dp), style = MaterialTheme.typography.bodySmall)
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        // the buttons stay above the keyboard
        modifier = Modifier.imePadding(), properties = DialogProperties(decorFitsSystemWindows = false, dismissOnClickOutside = change == FormFieldChange()),
        title = { Text(tr(FormBuilding.title(f.type))) },
        text = {
            Column {
                // above what scrolls, so that it is seen
                if (problem != null) Text(problem, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error)
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    field(if (radio) tr("Group name") else tr("Name"), draft.name, if (radio) tr("Only one button of a group can be chosen.") else tr("Used in exported form data. Each field needs its own name.")) { set(draft.copy(name = it)) }
                    if (radio) field(tr("Value of this button"), draft.value) { set(draft.copy(value = it)) }
                    field(tr("Description"), draft.label, tr("Read aloud by screen readers.")) { set(draft.copy(label = it)) }
                    if (choice) field(tr("Options, one per line"), draft.options, lines = 3) { set(draft.copy(options = it)) }
                    if (text && !draft.multiline) rules()
                    switch(tr("Required"), draft.required) { set(draft.copy(required = it)) }
                    switch(tr("Read only"), draft.readOnly) { set(draft.copy(readOnly = it)) }
                    switch(tr("Border"), draft.border) { set(draft.copy(border = it)) }
                    if (text) switch(tr("Several lines"), draft.multiline) { set(draft.copy(multiline = it)) }
                    if (text) field(tr("Longest text (characters)"), draft.maxLength, if (draft.maxLength.isBlank()) tr("No limit") else null, KeyboardType.Number) { set(draft.copy(maxLength = it)) }
                    if (text || choice) field(tr("Text size"), draft.fontSize, if (draft.fontSize.isBlank()) tr("Fits the box") else null, KeyboardType.Decimal) { set(draft.copy(fontSize = it)) }
                }
            }
        },
        confirmButton = { Button(enabled = !saving && change != FormFieldChange() && !RuleDraft.wrong(draft.rules.minimum) && !RuleDraft.wrong(draft.rules.maximum), onClick = { onDone(change) }) { Text(tr("Save")) } },
        dismissButton = { TextButton(enabled = !saving, onClick = onDismiss) { Text(tr("Cancel")) } },
    )
}
