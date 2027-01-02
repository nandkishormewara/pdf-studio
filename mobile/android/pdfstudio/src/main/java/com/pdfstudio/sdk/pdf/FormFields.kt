package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.FormField
import com.pdfstudio.sdk.FormFieldKind
import com.pdfstudio.sdk.FormProblem
import com.pdfstudio.sdk.FormRules
import com.pdfstudio.sdk.PdfPermission
import com.pdfstudio.sdk.RuledForm
import com.pdfstudio.sdk.ruled
import com.pdfstudio.sdk.sharing.FormValue
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDCheckBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDChoice
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDComboBox
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDRadioButton
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDSignatureField
import com.tom_roush.pdfbox.pdmodel.interactive.form.PDTextField
import java.io.File

/** AcroForm fields: read them, fill them, keep the file's own widgets (PdfBox). Mirrors the web SDK's forms. */
internal object FormFields {

    fun read(file: File, password: String = ""): List<FormField> =
        Documents.load(file, password).use { doc -> read(doc) }

    fun read(doc: PDDocument): List<FormField> {
        val form = doc.documentCatalog.acroForm ?: return emptyList()
        val pageOf: Map<COSDictionary, Int> = doc.pages.withIndex().flatMap { (i, p) -> p.annotations.map { it.cosObject to i } }.toMap()
        return form.fieldTree.mapNotNull { f -> describe(f, pageOf) }
    }

    /**
     * Writes a copy of [source] with [values] (field name → value) filled in. Checkboxes take "true"/"false" (or their
     * on-value), radio groups and choices take an option's export value. Unknown names and read-only fields are skipped.
     * Returns how many fields changed. With [flatten], the filled fields become page content.
     */
    fun fill(source: File, values: Map<String, String>, output: File, flatten: Boolean = false, password: String = ""): Int =
        fill(source, output, flatten, password) { doc -> apply(doc, values) }

    /** The entries of a shared document; unlike [fill] with texts, a list keeps several choices. */
    fun fillShared(source: File, values: Map<String, FormValue>, output: File, password: String = ""): Int = fill(source, output, false, password) { doc ->
        val form = doc.documentCatalog.acroForm
        val filled = values.mapNotNull { (name, value) ->
            form?.getField(name)?.takeIf { f ->
                !f.isReadOnly && runCatching {
                    when (value) {
                        is FormValue.Text -> set(f, value.text)
                        is FormValue.Checked -> set(f, value.on.toString())
                        is FormValue.Choices -> if (f is PDChoice && f.isMultiSelect && value.list.size > 1) {
                            val before = f.valueAsString
                            f.setValue(value.list.filter { it in f.optionsExportValues.ifEmpty { f.options } })
                            f.valueAsString != before
                        } else set(f, value.list.firstOrNull().orEmpty())
                    }
                }.getOrDefault(false)
            }
        }
        filled + calculate(doc, filled)
    }

    /** What is missing or wrong in the form, in the order of its fields. */
    fun problems(file: File, password: String): List<FormProblem> = RuledForm(read(file, password).map { it.ruled() }).problems

    /** Names of the lists that take several choices. */
    fun multiSelect(file: File): Set<String> = Documents.load(file).use { doc ->
        doc.documentCatalog.acroForm?.fieldTree?.filter { it is PDChoice && it.isMultiSelect }?.map { it.fullyQualifiedName }?.toSet().orEmpty()
    }

    private fun fill(source: File, output: File, flatten: Boolean, password: String, set: (PDDocument) -> List<PDField>): Int =
        Documents.load(source, password).use { doc ->
            Documents.require(doc, if (flatten) PdfPermission.MODIFY else PdfPermission.FILL_FORMS)
            val form = doc.documentCatalog.acroForm ?: return@use 0.also { Documents.save(doc, output) }
            val filled = set(doc)
            val changed = filled.size
            if (!flatten && Signatures.state(source, doc).run { signed && fillForms }) {
                Signatures.append(doc, objects(filled), output)
                return@use changed
            }
            // Viewers that can't draw a field (e.g. text in a font the form lacks) regenerate it from the value.
            runCatching { form.refreshAppearances() }
            form.needAppearances = true
            if (flatten) runCatching { form.needAppearances = false; form.flatten() }
            Documents.save(doc, output)
            changed
        }

    /**
     * Works out the calculated fields that depend on [edited], and those in [force]. Returns the ones that changed.
     * They are often read-only in the file, which only keeps people from typing in them.
     */
    fun calculate(doc: PDDocument, edited: List<PDField>, force: Set<String> = emptySet()): List<PDField> {
        val acroForm = doc.documentCatalog.acroForm
        if (acroForm == null || edited.isEmpty() && force.isEmpty()) return emptyList()
        val all = read(doc)
        if (all.none { it.calculated }) return emptyList()
        return RuledForm(all.map { it.ruled() }).calculate(edited.map { it.fullyQualifiedName }.toSet(), force)
            .mapNotNull { (name, value) -> acroForm.getField(name)?.takeIf { runCatching { set(it, value) }.getOrDefault(false) } }
    }

    /** Sets [values] and what is calculated from them; returns the fields that changed. */
    fun apply(doc: PDDocument, values: Map<String, String>): List<PDField> {
        val form = doc.documentCatalog.acroForm ?: return emptyList()
        val filled = values.mapNotNull { (name, value) -> form.getField(name)?.takeIf { !it.isReadOnly && set(it, value) } }
        return (filled + calculate(doc, filled)).distinctBy { it.cosObject }
    }

    /** What filling in [fields] changed: the field, its widgets and their appearances. */
    fun objects(fields: List<PDField>): Set<COSDictionary> = fields.flatMap { f ->
        listOf(f.cosObject) + f.widgets.flatMap { w ->
            listOfNotNull(w.cosObject, w.cosObject.getCOSDictionary(COSName.AP), w.cosObject.getCOSDictionary(COSName.AP)?.getCOSStream(COSName.N))
        }
    }.toSet()

    private fun describe(f: PDField, pageOf: Map<COSDictionary, Int>): FormField? {
        val page = f.widgets.firstNotNullOfOrNull { pageOf[it.cosObject] } ?: 0
        val common = { kind: FormFieldKind, value: String, options: List<String>, labels: List<String> ->
            FormField(
                name = f.fullyQualifiedName, kind = kind, value = value, options = options, optionLabels = labels,
                readOnly = f.isReadOnly, required = f.isRequired, page = page,
                multiline = (f as? PDTextField)?.isMultiline == true, maxLength = (f as? PDTextField)?.maxLen?.takeIf { it > 0 },
                label = f.alternateFieldName ?: f.widgets.firstNotNullOfOrNull { it.cosObject.getString(COSName.TU) }.orEmpty(),
                rules = if (f is PDTextField) FormRules.read(FormEditor.scripts(listOf(f.cosObject) + f.widgets.map { it.cosObject })).first else null,
            )
        }
        return when (f) {
            is PDTextField -> common(FormFieldKind.TEXT, f.value.orEmpty(), emptyList(), emptyList())
            is PDCheckBox -> common(FormFieldKind.CHECKBOX, if (f.isChecked) "true" else "false", emptyList(), emptyList())
            is PDRadioButton -> {
                val opts = f.onValues.toList().sorted()
                common(FormFieldKind.RADIO, f.value.takeIf { it != "Off" }.orEmpty(), opts, opts)
            }
            is PDChoice -> {
                val exports = f.optionsExportValues.ifEmpty { f.options }
                val labels = f.optionsDisplayValues.ifEmpty { exports }
                common(if (f is PDComboBox) FormFieldKind.DROPDOWN else FormFieldKind.LIST, f.value.firstOrNull().orEmpty(), exports, labels)
            }
            is PDSignatureField -> null // signing is a server feature
            else -> null
        }
    }

    /** Names of the signature fields nobody has signed yet. */
    fun emptySignatures(file: File): List<String> = Documents.load(file).use { doc ->
        doc.documentCatalog.acroForm?.fieldTree?.filterIsInstance<PDSignatureField>()?.filter { it.signature == null }?.map { it.fullyQualifiedName }.orEmpty()
    }

    private fun set(f: PDField, value: String): Boolean {
        val before = f.valueAsString
        when (f) {
            is PDTextField -> f.setValue(value)
            is PDCheckBox -> if (value.equals("true", true) || value == f.onValue) f.check() else f.unCheck()
            is PDRadioButton -> f.setValue(value.ifEmpty { "Off" }.takeIf { it == "Off" || it in f.onValues } ?: return false)
            is PDChoice -> {
                val exports = f.optionsExportValues.ifEmpty { f.options }
                if (value.isNotEmpty() && value !in exports && !(f is PDComboBox && f.isEdit)) return false
                if (value.isEmpty()) f.setValue(emptyList<String>()) else f.setValue(value)
            }
            else -> return false
        }
        return f.valueAsString != before
    }
}
