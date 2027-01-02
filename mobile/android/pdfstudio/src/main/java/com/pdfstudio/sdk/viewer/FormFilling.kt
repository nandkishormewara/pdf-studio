package com.pdfstudio.sdk.viewer

import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.Checkbox
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import com.pdfstudio.sdk.FormField
import com.pdfstudio.sdk.FormFieldKind
import com.pdfstudio.sdk.FormProblem
import com.pdfstudio.sdk.FormRules
import com.pdfstudio.sdk.RuledForm
import com.pdfstudio.sdk.ruled

internal fun Translator.problem(p: FormProblem): String = p.text().let { (text, values) -> this(text, *values.map { it.toPair() }.toTypedArray()) }

/** What is being filled into the form's fields. Totals follow while typing; an entry is tidied when its field is left. [asked]: also show which required fields are still empty. */
@Stable
internal class FormEntries(val fields: List<FormField>, private val asked: Boolean = false) {
    private val form = RuledForm(fields.map { it.ruled() })
    private val values = mutableStateMapOf<String, String>().apply { fields.forEach { put(it.name, it.value) } }
    /** Entries that are still being typed aren't wrong yet. */
    private val left = mutableStateListOf<String>().apply { addAll(fields.map { it.name }) }

    operator fun get(name: String): String = values[name].orEmpty()

    fun enter(f: FormField, value: String) {
        put(f.name, f.maxLength?.takeIf { f.kind == FormFieldKind.TEXT }?.let { value.take(it) } ?: value)
        if (f.kind == FormFieldKind.TEXT) left -= f.name
        values += form.calculate(setOf(f.name))
    }

    fun leave(name: String) {
        if (name in left) return
        left += name
        form.tidied(name)?.let { if (it != values[name]) put(name, it) }
    }

    private fun put(name: String, value: String) { values[name] = value; form.set(mapOf(name to value)) }

    fun isNumber(f: FormField) = f.rules?.format is FormRules.Format.Number || f.kind == FormFieldKind.TEXT && f.name in form.counted

    fun problem(f: FormField): FormProblem? {
        if (f.name !in left) return null
        val now = f.copy(value = this[f.name]).ruled()
        return RuledForm.problem(now, f.name in form.counted)?.takeIf { asked || it != FormProblem.Kind.REQUIRED }?.let { FormProblem(f.name, f.page, it, f.label, f.rules) }
    }

    /** What to fill in. */
    fun changes(): Map<String, String> {
        fields.forEach { leave(it.name) }
        return fields.filter { (!it.readOnly || it.calculated) && values[it.name] != it.value }.associate { it.name to this[it.name] }
    }
}

/** The form as a list. [start]: the field to begin with, because something is wrong with it. */
@Composable
internal fun FormSheet(fields: List<FormField>, start: String?, onCancel: () -> Unit, onApply: (Map<String, String>) -> Unit) {
    val tr = translator()
    val entries = remember(fields) { FormEntries(fields, asked = start != null) }
    // the fields and buttons stay above the keyboard
    Column(Modifier.fillMaxWidth().imePadding().padding(horizontal = 20.dp).padding(bottom = 24.dp)) {
        Text(tr("Form"), style = MaterialTheme.typography.titleLarge)
        LazyColumn(Modifier.fillMaxWidth().weight(1f, fill = false).heightIn(max = 460.dp).padding(vertical = 8.dp), rememberLazyListState(fields.indexOfFirst { it.name == start }.coerceAtLeast(0))) {
            items(fields.size) { i ->
                val f = fields[i]
                val label = f.name.substringAfterLast('.') + if (f.required) " *" else ""
                val problem = entries.problem(f)?.let { tr.problem(it) }
                Column(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                    when (f.kind) {
                        FormFieldKind.TEXT -> {
                            val pattern = (f.rules?.format as? FormRules.Format.Date)?.pattern
                            val help = problem ?: if (f.calculated) tr("{field}: calculated from other fields", "field" to f.label.ifEmpty { f.name }) else null
                            OutlinedTextField(
                                value = entries[f.name], enabled = !f.readOnly || f.calculated, readOnly = f.calculated, label = { Text(label) },
                                onValueChange = { entries.enter(f, it) }, isError = problem != null,
                                placeholder = pattern?.let { { Text(it) } }, supportingText = help?.let { { Text(it) } },
                                keyboardOptions = if (entries.isNumber(f)) KeyboardOptions(keyboardType = KeyboardType.Decimal) else KeyboardOptions.Default,
                                singleLine = !f.multiline, modifier = Modifier.fillMaxWidth().onFocusChanged { if (!it.isFocused) entries.leave(f.name) },
                            )
                        }
                        FormFieldKind.CHECKBOX -> Row(verticalAlignment = Alignment.CenterVertically) {
                            Checkbox(checked = entries[f.name] == "true", enabled = !f.readOnly, onCheckedChange = { entries.enter(f, it.toString()) })
                            Text(label)
                        }
                        FormFieldKind.RADIO, FormFieldKind.DROPDOWN, FormFieldKind.LIST -> {
                            Text(label, style = MaterialTheme.typography.labelLarge)
                            Row(Modifier.horizontalScroll(rememberScrollState()).padding(top = 4.dp)) {
                                f.options.forEachIndexed { j, opt ->
                                    FilterChip(selected = entries[f.name] == opt, enabled = !f.readOnly,
                                        onClick = { entries.enter(f, if (entries[f.name] == opt && f.kind != FormFieldKind.DROPDOWN) "" else opt) },
                                        label = { Text(f.optionLabels.getOrElse(j) { opt }) }, modifier = Modifier.padding(end = 6.dp))
                                }
                            }
                        }
                    }
                    if (problem != null && f.kind != FormFieldKind.TEXT) Text(problem, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
        Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.weight(1f))
            TextButton(onClick = onCancel) { Text(tr("Cancel")) }
            Button(onClick = { onApply(entries.changes()) }) { Text(tr("Apply")) }
        }
    }
}
