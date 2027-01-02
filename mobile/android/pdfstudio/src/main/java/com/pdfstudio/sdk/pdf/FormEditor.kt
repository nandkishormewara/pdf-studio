package com.pdfstudio.sdk.pdf

import com.pdfstudio.sdk.Box
import com.pdfstudio.sdk.FormBuilderException
import com.pdfstudio.sdk.FormBuilderException.Reason
import com.pdfstudio.sdk.FormDrawing
import com.pdfstudio.sdk.FormFieldBox
import com.pdfstudio.sdk.FormFieldChange
import com.pdfstudio.sdk.FormFieldType
import com.pdfstudio.sdk.FormRules
import com.pdfstudio.sdk.NewFormField
import com.pdfstudio.sdk.PageGeometry
import com.pdfstudio.sdk.PdfRect
import com.pdfstudio.sdk.RuleScripts
import com.pdfstudio.sdk.RuledForm
import com.pdfstudio.sdk.collapsed
import com.pdfstudio.sdk.pdf.text.StandardFonts
import com.pdfstudio.sdk.pdf.text.points
import com.pdfstudio.sdk.pdf.text.string
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSFloat
import com.tom_roush.pdfbox.cos.COSInteger
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNumber
import com.tom_roush.pdfbox.cos.COSStream
import com.tom_roush.pdfbox.cos.COSString
import com.tom_roush.pdfbox.pdmodel.PDDocument
import java.math.BigDecimal
import java.math.RoundingMode
import java.util.IdentityHashMap
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Adds, changes and removes the form fields of [doc], which still has to be saved. Writes the same as
 * `web/src/sdk/formBuilder.ts`; mobile/shared/form-builder.json checks that.
 */
internal class FormEditor(private val doc: PDDocument) {
    // PdfBox's own form model repairs and redraws on its own, so this works on the objects under it
    private val catalog = doc.documentCatalog.cosObject
    private var form: COSDictionary? = catalog.dict(FORM)
    private val pages = (0 until doc.numberOfPages).map { doc.getPage(it).cosObject }
    private val geometries = (0 until doc.numberOfPages).map { AnnotationWriter.geometry(doc.getPage(it)) }

    private class Field(/** holds the field's value */ val node: COSDictionary, val name: String, /** on the pages, in the field's own order; [node] itself when it is one object with its box */ val boxes: List<COSDictionary>) {
        val oneObject get() = boxes.singleOrNull() === node
    }

    // Objects

    private fun COSDictionary.at(key: COSName): COSBase? = getDictionaryObject(key)
    private fun COSDictionary.dict(key: COSName): COSDictionary? = at(key) as? COSDictionary
    private fun COSDictionary.array(key: COSName): COSArray? = at(key) as? COSArray
    private fun COSDictionary.text(key: COSName): String? = (at(key) as? COSString)?.string
    private fun COSArray?.dicts(): List<COSDictionary> = if (this == null) emptyList() else (0 until size()).mapNotNull { getObject(it) as? COSDictionary }
    private fun COSArray?.numbers(): List<Double> = if (this == null) emptyList() else (0 until size()).mapNotNull { (getObject(it) as? COSNumber)?.floatValue()?.toDouble() }
    private fun COSArray.without(d: COSDictionary) { for (i in size() - 1 downTo 0) if (getObject(i) === d) remove(i) }
    private fun append(new: COSDictionary, owner: COSDictionary, key: COSName): COSDictionary {
        (owner.array(key) ?: COSArray().also { owner.setItem(key, it) }).add(new)
        return new
    }

    private fun theForm(): COSDictionary = form ?: COSDictionary().also { it.setItem(COSName.FIELDS, COSArray()); catalog.setItem(FORM, it); form = it }

    /** An entry of a field, or of the groups it is in. */
    private fun inherited(n: COSDictionary, key: COSName): COSBase? {
        var at: COSDictionary? = n
        repeat(64) { val d = at ?: return null; d.at(key)?.let { return it }; at = d.dict(COSName.PARENT) }
        return null
    }

    private fun flags(n: COSDictionary) = (inherited(n, COSName.FF) as? COSNumber)?.intValue() ?: 0
    private fun setFlag(n: COSDictionary, flag: Int, on: Boolean) = n.setInt(COSName.FF, flags(n).let { if (on) it or flag else it and flag.inv() })

    private fun type(n: COSDictionary): FormFieldType? = when ((inherited(n, COSName.FT) as? COSName)?.name) {
        "Tx" -> FormFieldType.TEXT
        "Sig" -> FormFieldType.SIGNATURE
        "Ch" -> if (flags(n) and COMBO != 0) FormFieldType.DROPDOWN else FormFieldType.LIST
        "Btn" -> if (flags(n) and PUSH != 0) null else if (flags(n) and RADIO != 0) FormFieldType.RADIO else FormFieldType.CHECKBOX
        else -> null
    }

    private fun fields(): List<Field> {
        val out = ArrayList<Field>(); val seen = IdentityHashMap<COSDictionary, Boolean>()
        fun walk(n: COSDictionary, group: String, depth: Int) {
            if (seen.put(n, true) != null || depth > 64) return
            val name = listOf(group, n.text(COSName.T).orEmpty()).filter { it.isNotEmpty() }.joinToString(".")
            val kids = n.array(COSName.KIDS).dicts()
            if (n.at(COSName.KIDS) == null) out += Field(n, name, listOf(n))
            else if (kids.any { it.containsKey(COSName.T) }) kids.forEach { walk(it, name, depth + 1) }
            else if (inherited(n, COSName.FT) != null) out += Field(n, name, kids)
        }
        form?.array(COSName.FIELDS).dicts().forEach { walk(it, "", 0) }
        return out
    }

    private fun id(box: COSDictionary): String {
        pages.forEachIndexed { p, page -> page.array(COSName.ANNOTS).let { a -> if (a != null) for (i in 0 until a.size()) if (a.getObject(i) === box) return "$p/$i" } }
        throw FormBuilderException(Reason.NOT_FOUND)
    }

    private fun box(id: String): COSDictionary = id.split('/').mapNotNull { it.toIntOrNull() }.takeIf { it.size == 2 }
        ?.let { (p, i) -> pages.getOrNull(p)?.array(COSName.ANNOTS)?.takeIf { i in 0 until it.size() }?.getObject(i) as? COSDictionary } ?: throw FormBuilderException(Reason.NOT_FOUND)

    private fun find(box: COSDictionary): Pair<Field, Int> {
        for (f in fields()) f.boxes.indexOfFirst { it === box }.let { if (it >= 0) return f to it }
        throw FormBuilderException(Reason.NOT_FOUND)
    }

    /** Every box of every field, page by page. */
    fun boxes(): List<FormFieldBox> {
        val owners = IdentityHashMap<COSDictionary, Pair<Field, Int>>()
        for (f in fields()) f.boxes.forEachIndexed { i, b -> owners[b] = f to i }
        val values = IdentityHashMap<COSDictionary, List<String>>(); val rules = IdentityHashMap<COSDictionary, Pair<FormRules?, Boolean>>()
        return pages.flatMapIndexed { p, page ->
            val annots = page.array(COSName.ANNOTS)
            (0 until (annots?.size() ?: 0)).mapNotNull { i ->
                val d = annots!!.getObject(i) as? COSDictionary ?: return@mapNotNull null
                val (f, at) = owners[d] ?: return@mapNotNull null
                val type = type(f.node) ?: return@mapNotNull null
                val r = rect(d)
                if (f.name.isEmpty() || d.getInt(COSName.F, 0) and 2 != 0 || r == null) return@mapNotNull null
                val bits = flags(f.node); val text = type == FormFieldType.TEXT; val choice = type == FormFieldType.DROPDOWN || type == FormFieldType.LIST
                val options = if (choice) options(f.node) else emptyList()
                val asked = if (text) rules.getOrPut(f.node) { FormRules.read(scripts(f)) } else null
                FormFieldBox(
                    id = "$p/$i", page = p, rect = geometries[p].toPage(r), type = type, name = f.name,
                    label = d.text(COSName.TU) ?: (inherited(f.node, COSName.TU) as? COSString)?.string.orEmpty(), required = bits and REQUIRED != 0, readOnly = bits and READ_ONLY != 0,
                    border = (d.dict(COSName.MK)?.array(COSName.BC)?.size() ?: 0) > 0 && borderWidth(d) != 0.0, multiline = text && bits and MULTILINE != 0, comb = text && bits and COMB != 0,
                    maxLength = (inherited(f.node, COSName.MAX_LEN) as? COSNumber)?.intValue()?.takeIf { text && it > 0 }, fontSize = if (text || choice) size(appearance(d, f.node)) else 0.0,
                    options = options.map { it.second }, optionValues = options.map { it.first },
                    value = if (type == FormFieldType.RADIO) values.getOrPut(f.node) { radioValues(f) }.getOrElse(at) { "" } else "",
                    signed = type == FormFieldType.SIGNATURE && f.node.at(COSName.V) != null, rules = asked?.first, hasOwnScript = asked?.second == true,
                )
            }
        }
    }

    // Names

    /** A name and the names of the groups it is in can't be used twice. */
    private fun taken(name: String, names: List<String>) = names.any { it == name || it.startsWith("$name.") || name.startsWith("$it.") }

    private fun freeName(wanted: String): String {
        val base = wanted.replace('.', ' ').collapsed().ifEmpty { "field" }
        val names = fields().map { it.name }
        var name = base; var i = 2
        while (taken(name, names)) name = "$base ${i++}"
        return name
    }

    // Adding

    /** Returns the id of the new box. */
    fun add(f: NewFormField): String = id(make(f))

    private fun make(f: NewFormField): COSDictionary {
        val page = pages.getOrNull(f.page)
        if (page == null || f.type == FormFieldType.LIST) throw FormBuilderException(Reason.NOT_FOUND)
        val g = geometries[f.page]
        val group = if (f.type == FormFieldType.RADIO && f.group != null) fields().firstOrNull { it.name == f.group } else null
        if (group != null && (type(group.node) != FormFieldType.RADIO || group.oneObject)) throw FormBuilderException(Reason.NAME_TAKEN)
        val options = if (f.type == FormFieldType.DROPDOWN) checked(f.options) else emptyList()
        val form = theForm()
        helvetica()
        val box = COSDictionary().apply {
            setItem(COSName.TYPE, COSName.ANNOT); setItem(COSName.SUBTYPE, COSName.WIDGET); setInt(COSName.F, 4); setItem(COSName.P, page); setItem(COSName.RECT, rectangle(f.rect, g))
            setItem(COSName.MK, COSDictionary().apply { isDirect = true; setItem(COSName.BC, numbers(GREY)); setInt(COSName.R, g.rotation) })
            setItem(COSName.BS, border(0.75))
        }
        if (f.type == FormFieldType.RADIO) {
            val label = group?.node?.text(COSName.TU) ?: if (f.group == null) f.label.trim() else ""
            if (label.isNotEmpty()) box.setItem(COSName.TU, COSString(label))
            val parent = group?.node ?: append(COSDictionary().apply {
                setItem(COSName.FT, COSName.BTN); setInt(COSName.FF, RADIO); setItem(COSName.T, COSString(freeName(f.name))); setItem(COSName.KIDS, COSArray())
                if (label.isNotEmpty()) setItem(COSName.TU, COSString(label))
            }, form, COSName.FIELDS)
            val values = group?.let(::radioValues).orEmpty()
            val base = f.value?.trim().orEmpty().ifEmpty { "Option ${values.size + 1}" }
            var value = base; var i = 2
            while (value in values) value = "$base ${i++}"
            box.setItem(COSName.PARENT, parent)
            append(box, parent, COSName.KIDS)
            drawButton(box, radio = true, state = "${values.size}", on = false)
            writeRadio(Field(parent, "", parent.array(COSName.KIDS).dicts()), values + value)
        } else {
            box.setItem(COSName.T, COSString(freeName(f.name)))
            f.label.trim().let { if (it.isNotEmpty()) box.setItem(COSName.TU, COSString(it)) }
            when (f.type) {
                FormFieldType.TEXT -> { box.setItem(COSName.FT, COSName.TX); box.setItem(COSName.DA, COSString(USUAL)) }
                FormFieldType.DROPDOWN -> {
                    box.setItem(COSName.FT, COSName.CH); box.setInt(COSName.FF, COMBO); box.setItem(COSName.DA, COSString(USUAL))
                    box.setItem(COSName.OPT, COSArray().apply { options.forEach { add(COSString(it)) } })
                }
                FormFieldType.CHECKBOX -> box.setItem(COSName.FT, COSName.BTN)
                else -> box.setItem(COSName.FT, COSName.SIG)
            }
            append(box, form, COSName.FIELDS)
            if (f.type == FormFieldType.CHECKBOX) drawButton(box, radio = false, state = "Yes", on = false) else redraw(Field(box, "", listOf(box)))
        }
        return append(box, page, COSName.ANNOTS)
    }

    private var helv: COSDictionary? = null

    /** Helvetica, listed in the form under the name every reader knows it by, so that others can fill the field too. */
    private fun helvetica(): COSDictionary {
        val form = theForm()
        if (!form.containsKey(COSName.DA)) form.setItem(COSName.DA, COSString(USUAL))
        helv?.let { return it }
        val font = COSDictionary().apply {
            setItem(COSName.TYPE, COSName.FONT); setItem(COSName.SUBTYPE, COSName.TYPE1); setItem(COSName.BASE_FONT, COSName.getPDFName("Helvetica")); setItem(COSName.ENCODING, COSName.WIN_ANSI_ENCODING)
        }
        helv = font
        val dr = form.dict(COSName.DR) ?: COSDictionary().also { form.setItem(COSName.DR, it) }
        val fonts = dr.dict(COSName.FONT) ?: COSDictionary().also { dr.setItem(COSName.FONT, it) }
        if (!fonts.containsKey(HELV)) fonts.setItem(HELV, font)
        return font
    }

    // Options and radio values

    /** The stored value and the text of each option. */
    private fun options(n: COSDictionary): List<Pair<String, String>> {
        val all = inherited(n, COSName.OPT) as? COSArray ?: return emptyList()
        return (0 until all.size()).mapNotNull { i ->
            when (val o = all.getObject(i)) {
                is COSArray -> if (o.size() > 1) (o.getObject(0) as? COSString)?.string.orEmpty() to (o.getObject(1) as? COSString)?.string.orEmpty() else null
                is COSString -> o.string to o.string
                else -> null
            }
        }
    }

    private fun checked(labels: List<String>): List<String> =
        labels.map { it.trim() }.filter { it.isNotEmpty() }.distinct().ifEmpty { throw FormBuilderException(Reason.NO_OPTIONS) }

    private fun chosen(n: COSDictionary): List<String> = when (val v = inherited(n, COSName.V)) {
        is COSArray -> (0 until v.size()).mapNotNull { (v.getObject(it) as? COSString)?.string }
        is COSString -> listOf(v.string)
        else -> emptyList()
    }

    /** Options keep their stored value while their text stays the same. */
    private fun writeOptions(labels: List<String>, n: COSDictionary) {
        val old = options(n).associate { it.second to it.first }
        val now = checked(labels).map { (old[it] ?: it) to it }
        val gone = chosen(n).any { c -> c.isNotEmpty() && now.none { it.first == c } }
        n.setItem(COSName.OPT, COSArray().apply {
            for ((value, label) in now) add(if (value == label) COSString(label) else COSArray().apply { add(COSString(value)); add(COSString(label)) })
        })
        n.removeItem(COSName.I)
        if (gone) n.removeItem(COSName.V)
    }

    private fun states(box: COSDictionary, look: COSName): COSDictionary? = box.dict(COSName.AP)?.dict(look)?.takeIf { it !is COSStream }

    /** The state that means on. */
    private fun onState(box: COSDictionary): COSName? =
        listOf(COSName.N, COSName.D).firstNotNullOfOrNull { look -> states(box, look)?.keySet()?.firstOrNull { it != COSName.Off } }

    /** The value of each button of a group, in the order of its boxes. */
    private fun radioValues(f: Field): List<String> {
        val listed = inherited(f.node, COSName.OPT) as? COSArray
        return f.boxes.mapIndexed { i, b ->
            val o = if (listed != null && i < listed.size()) listed.getObject(i) else null
            ((o as? COSArray)?.takeIf { it.size() > 0 }?.getObject(0) ?: o).let { (it as? COSString)?.string } ?: onState(b)?.name.orEmpty()
        }
    }

    /**
     * Buttons are named after their value, which every reader understands. Names in other scripts are not reliable, so
     * then the buttons are numbered and the values listed next to them.
     */
    private fun writeRadio(f: Field, values: List<String>) {
        val plain = values.all { v -> v.isNotEmpty() && v != "Off" && v.all { it in ' '..'~' } && v.first() != ' ' && v.last() != ' ' }
        val was = inherited(f.node, COSName.V) as? COSName
        var now: COSName? = null
        f.boxes.forEachIndexed { i, b ->
            val old = onState(b); val name = COSName.getPDFName(if (plain) values[i] else "$i")
            val on = old != null && old == was
            if (on) now = name
            val ap = b.dict(COSName.AP) ?: COSDictionary().also { b.setItem(COSName.AP, it) }
            for (look in listOf(COSName.N, COSName.D, COSName.R)) {
                val states = states(b, look)
                if (old == null || states == null || !states.containsKey(old)) continue
                ap.setItem(look, COSDictionary().apply { for ((k, v) in states.entrySet()) setItem(if (k == old) name else k, v) })
            }
            b.setItem(COSName.AS, if (on) name else COSName.Off)
        }
        if (now != null) f.node.setItem(COSName.V, now) else f.node.removeItem(COSName.V)
        if (plain) f.node.removeItem(COSName.OPT) else f.node.setItem(COSName.OPT, COSArray().apply { values.forEach { add(COSString(it)) } })
    }

    // Changing

    fun change(id: String, c: FormFieldChange) = change(box(id), c, geometries[id.substringBefore('/').toInt()])

    private fun change(box: COSDictionary, c: FormFieldChange, g: PageGeometry) {
        val (f, index) = find(box)
        val n = f.node
        val type = type(n) ?: throw FormBuilderException(Reason.NOT_FOUND)
        if (type == FormFieldType.SIGNATURE && n.at(COSName.V) != null) throw FormBuilderException(Reason.SIGNED)
        var again = false
        if (c.rect != null) {
            val was = rect(box)
            box.setItem(COSName.RECT, rectangle(c.rect, g))
            val now = rect(box)
            if (was == null || now == null || abs(was.width - now.width) > 0.02 || abs(was.height - now.height) > 0.02) again = true
        }
        c.label?.trim()?.let { label -> for (d in f.boxes + n) if (label.isEmpty()) d.removeItem(COSName.TU) else d.setItem(COSName.TU, COSString(label)) }
        c.required?.let { setFlag(n, REQUIRED, it) }
        c.readOnly?.let { setFlag(n, READ_ONLY, it) }
        c.border?.let {
            val mk = box.dict(COSName.MK) ?: COSDictionary().also { mk -> box.setItem(COSName.MK, mk) }
            if (it) mk.setItem(COSName.BC, numbers(GREY)) else mk.removeItem(COSName.BC)
            box.setItem(COSName.BS, border(if (it) 0.75 else 0.0))
            box.removeItem(COSName.BORDER)
            again = true
        }
        if (type == FormFieldType.TEXT) {
            c.multiline?.let { setFlag(n, MULTILINE, it); again = true }
            c.maxLength?.let {
                if (it > 0) n.setInt(COSName.MAX_LEN, it) else {
                    n.removeItem(COSName.MAX_LEN)
                    setFlag(n, COMB, false) // one box per character needs a limit
                }
                again = true
            }
        }
        if (type == FormFieldType.DROPDOWN || type == FormFieldType.LIST) c.options?.let { writeOptions(it, n); again = true }
        if (type == FormFieldType.TEXT) c.rules?.let { setRules(it, f) }
        if (type != FormFieldType.SIGNATURE) c.fontSize?.let {
            val now = appearance(box, n); val wanted = "${number(max(0.0, it))} Tf"
            helvetica()
            n.setItem(COSName.DA, COSString(if (SIZE in now) SIZE.replaceFirst(now, wanted) else "/Helv $wanted $now"))
            if (box !== n) box.removeItem(COSName.DA)
            again = true
        }
        if (type == FormFieldType.RADIO) c.value?.trim()?.let { value ->
            val values = radioValues(f)
            if (value.isEmpty()) throw FormBuilderException(Reason.EMPTY_VALUE)
            if (values.withIndex().any { it.index != index && it.value == value }) throw FormBuilderException(Reason.VALUE_TAKEN)
            writeRadio(f, values.mapIndexed { i, v -> if (i == index) value else v })
        }
        // checkboxes and radio buttons grow with their box
        val grows = type == FormFieldType.CHECKBOX || type == FormFieldType.RADIO
        if (again && (!grows || c.border != null)) redraw(f)
        c.name?.let { rename(f, it) }
    }

    private fun rename(f: Field, wanted: String) {
        val parts = wanted.split('.').map { it.trim() }; val name = parts.joinToString(".")
        if ("" in parts) throw FormBuilderException(Reason.EMPTY_NAME)
        if (name == f.name) return
        if (taken(name, fields().map { it.name } - f.name)) throw FormBuilderException(Reason.NAME_TAKEN)
        place(f.node, parts)
        follow(f.name, name)
    }

    /** Puts a field in the groups its new name says. */
    private fun place(n: COSDictionary, parts: List<String>) {
        val now = ArrayList<String>()
        var up = n.dict(COSName.PARENT)
        repeat(64) { up?.let { u -> u.text(COSName.T)?.let { now.add(0, it) }; up = u.dict(COSName.PARENT) } }
        val group = parts.dropLast(1)
        if (group != now) {
            // what the old group said about the field goes with it
            for (key in INHERITED) if (!n.containsKey(key)) inherited(n, key)?.let { n.setItem(key, it) }
            detach(n)
            var owner = theForm(); var key = COSName.FIELDS; var parent: COSDictionary? = null
            for (part in group) {
                val next = owner.array(key).dicts().firstOrNull { it.text(COSName.T) == part && it.at(COSName.KIDS) != null }
                    ?: append(COSDictionary().apply { setItem(COSName.T, COSString(part)); setItem(COSName.KIDS, COSArray()); parent?.let { setItem(COSName.PARENT, it) } }, owner, key)
                owner = next; key = COSName.KIDS; parent = next
            }
            append(n, owner, key)
            if (parent != null) n.setItem(COSName.PARENT, parent) else n.removeItem(COSName.PARENT)
        }
        n.setItem(COSName.T, COSString(parts.last()))
    }

    /** Takes a field out of the form, and the groups that it leaves empty. */
    private fun detach(n: COSDictionary) {
        val parent = n.dict(COSName.PARENT)
        val list = if (parent != null) parent.array(COSName.KIDS) else form?.array(COSName.FIELDS)
        list?.without(n)
        if (parent != null && (list == null || list.size() == 0)) detach(parent)
    }

    // Copying and removing

    /** A copy with the same settings and a name of its own; a radio button's copy joins the same group. Returns its id. */
    fun copy(id: String, page: Int, rect: Box): String {
        val box = box(id); val (f, index) = find(box); val n = f.node
        val type = type(n) ?: throw FormBuilderException(Reason.NOT_FOUND)
        val radio = type == FormFieldType.RADIO; val text = type == FormFieldType.TEXT
        fun withoutNumber(s: String) = s.replace(Regex(" \\d+$"), "")
        val made = make(NewFormField(
            page, rect, if (type == FormFieldType.LIST) FormFieldType.DROPDOWN else type, withoutNumber(f.name.substringAfterLast('.')), n.text(COSName.TU).orEmpty(),
            value = if (radio) withoutNumber(radioValues(f)[index]) else null, group = if (radio) f.name else null, options = options(n).map { it.second },
        ))
        val bits = flags(n)
        change(made, FormFieldChange(
            border = box.dict(COSName.MK)?.at(COSName.BC) != null, required = if (radio) null else bits and REQUIRED != 0, readOnly = if (radio) null else bits and READ_ONLY != 0,
            multiline = if (text) bits and MULTILINE != 0 else null, maxLength = if (text) (inherited(n, COSName.MAX_LEN) as? COSNumber)?.intValue() ?: 0 else null,
            fontSize = if (text || type == FormFieldType.DROPDOWN || type == FormFieldType.LIST) size(appearance(box, n)) else null,
        ), geometries[page])
        val own = if (text) scripts(f) else emptyMap()
        if (own.isNotEmpty()) { write(own, emptyMap(), find(made).first); writeOrder() }
        return id(made)
    }

    fun remove(id: String) {
        val box = box(id); val (f, index) = find(box); val n = f.node
        if (type(n) == FormFieldType.SIGNATURE && n.at(COSName.V) != null) throw FormBuilderException(Reason.SIGNED)
        for (page in pages) page.array(COSName.ANNOTS)?.without(box)
        if (!f.oneObject && f.boxes.size > 1) {
            val values = if (type(n) == FormFieldType.RADIO) radioValues(f) else null
            n.array(COSName.KIDS)?.without(box)
            if (values != null) writeRadio(Field(n, f.name, f.boxes.filter { it !== box }), values.filterIndexed { i, _ -> i != index })
        } else {
            detach(n)
            form?.array(ORDER)?.without(n)
            follow(f.name, null)
        }
    }

    // Rules

    private fun scripts(f: Field): RuleScripts = scripts(listOf(f.node) + f.boxes)

    private fun setRules(rules: FormRules, f: Field) {
        if (rules.minimum != null && rules.maximum != null && rules.minimum > rules.maximum) throw FormBuilderException(Reason.LIMITS)
        val old = scripts(f)
        rules.calculation?.let { c ->
            val all = calculated().map { it.field.name to it.calculation.fields }
            val next = if (all.any { it.first == f.name }) all.map { if (it.first == f.name) f.name to c.fields else it } else all + (f.name to c.fields)
            // one that was there before is not this change's fault
            if (f.name in RuledForm.order(next).second) throw FormBuilderException(Reason.CALCULATION_LOOP)
        }
        write(rules.scripts(old), old, f)
        writeOrder()
    }

    private fun write(next: RuleScripts, old: RuleScripts, f: Field) {
        val all = listOf(f.node) + f.boxes.filter { it !== f.node }
        for (key in SCRIPTS) {
            if (old[key] == next[key]) continue
            val name = COSName.getPDFName(key)
            for (d in all) d.dict(COSName.AA)?.removeItem(name)
            next[key]?.let { code ->
                val aa = f.node.dict(COSName.AA) ?: COSDictionary().also { f.node.setItem(COSName.AA, it) }
                aa.setItem(name, COSDictionary().apply { setItem(COSName.S, COSName.getPDFName("JavaScript")); setItem(COSName.JS, COSString(code)) })
            }
        }
        for (d in all) if (d.dict(COSName.AA)?.size() == 0) d.removeItem(COSName.AA)
    }

    private class Calculated(val field: Field, val scripts: RuleScripts, val rules: FormRules, val calculation: FormRules.Calculation)

    private fun calculated(): List<Calculated> = fields().filter { type(it.node) == FormFieldType.TEXT }.mapNotNull { f ->
        val own = scripts(f)
        val rules = if ("C" in own) FormRules.read(own).first else null
        rules?.calculation?.let { Calculated(f, own, rules, it) }
    }

    /** The order in which readers calculate: each field after the ones it needs. Fields with scripts of their own keep their place. */
    private fun writeOrder() {
        val form = form ?: return
        val all = fields()
        val (order, loops) = RuledForm.order(calculated().map { it.field.name to it.calculation.fields })
        val ours = (order + loops).mapNotNull { name -> all.firstOrNull { it.name == name }?.node }
        fun List<COSDictionary>.has(d: COSDictionary) = any { it === d }
        val scripted = all.filter { "C" in scripts(it) }.map { it.node }; val known = all.map { it.node }
        val kept = form.array(ORDER).dicts().filter { scripted.has(it) || !known.has(it) }
        val next = ours.iterator()
        val sorted = (kept + ours.filter { !kept.has(it) }).map { if (ours.has(it)) next.next() else it }
        if (sorted.isEmpty()) form.removeItem(ORDER) else form.setItem(ORDER, COSArray().apply { sorted.forEach { add(it) } })
    }

    /** Calculations name the fields they use: they follow a new name, and forget a field that is gone. */
    private fun follow(was: String, now: String?) {
        val names = fields().map { it.name }
        for (c in calculated()) {
            if (c.calculation.fields.none { it == was || was.startsWith("$it.") }) continue
            val new = c.calculation.fields.flatMap { f ->
                if (f == was) listOfNotNull(now)
                // a group that the field has left still counts while something is in it
                else if (!was.startsWith("$f.") || now?.startsWith("$f.") == true) listOf(f)
                else listOfNotNull(f.takeIf { names.any { it.startsWith("$f.") } }, now)
            }.distinct()
            write(c.rules.copy(calculation = if (new.isEmpty()) null else c.calculation.copy(fields = new)).scripts(c.scripts), c.scripts, c.field)
        }
        writeOrder()
    }

    // Drawing

    private fun rect(box: COSDictionary): PdfRect? = box.array(COSName.RECT).numbers().takeIf { it.size == 4 }?.let { PdfRect(min(it[0], it[2]), min(it[1], it[3]), max(it[0], it[2]), max(it[1], it[3])) }

    private fun borderWidth(d: COSDictionary): Double {
        d.dict(COSName.BS)?.let { return (it.at(COSName.W) as? COSNumber)?.floatValue()?.toDouble() ?: 1.0 }
        val old = d.array(COSName.BORDER)
        return if (old != null && old.size() > 2) (old.getObject(2) as? COSNumber)?.floatValue()?.toDouble() ?: 1.0 else 1.0
    }

    private fun appearance(box: COSDictionary, field: COSDictionary): String =
        listOf(box.text(COSName.DA), (inherited(field, COSName.DA) as? COSString)?.string, form?.text(COSName.DA)).firstOrNull { !it.isNullOrEmpty() } ?: USUAL

    private fun size(da: String): Double = SIZE.find(da)?.groupValues?.get(1)?.toDoubleOrNull() ?: 0.0

    private class Frame(val w: Double, val h: Double, val line: Double, val outline: String, val fill: String, val turn: Int)

    private fun frame(box: COSDictionary): Frame {
        val r = rect(box) ?: PdfRect(0.0, 0.0, 0.0, 0.0); val mk = box.dict(COSName.MK)
        fun color(key: COSName, ops: List<String>): String {
            val c = mk?.array(key).numbers()
            val op = mapOf(1 to 0, 3 to 1, 4 to 2)[c.size] ?: return ""
            return c.joinToString(" ") { number(it) } + " " + ops[op]
        }
        val line = borderWidth(box); val turn = (((mk?.getInt(COSName.R, 0) ?: 0) % 360) + 360) % 360
        val sideways = turn % 180 != 0
        return Frame(if (sideways) r.height else r.width, if (sideways) r.width else r.height, line, if (line > 0) color(COSName.BC, listOf("G", "RG", "K")) else "", color(COSName.BG, listOf("g", "rg", "k")), turn)
    }

    /** [content] is for an upright box; the stream turns with the page. */
    private fun look(f: Frame, content: String, font: COSDictionary? = null): COSStream {
        val sideways = f.turn % 180 != 0
        val w = if (sideways) f.h else f.w; val h = if (sideways) f.w else f.h
        val turn = when (f.turn) { 90 -> "0 1 -1 0 ${number(w)} 0 cm "; 180 -> "-1 0 0 -1 ${number(w)} ${number(h)} cm "; 270 -> "0 -1 1 0 0 ${number(h)} cm "; else -> "" }
        return doc.document.createCOSStream().apply {
            setItem(COSName.TYPE, COSName.XOBJECT); setItem(COSName.SUBTYPE, COSName.FORM); setItem(COSName.BBOX, numbers(listOf(0.0, 0.0, w, h)))
            setItem(COSName.RESOURCES, COSDictionary().apply { font?.let { setItem(COSName.FONT, COSDictionary().apply { setItem(HELV, it) }) } })
            createOutputStream(COSName.FLATE_DECODE).use { it.write((turn + content).toByteArray(Charsets.ISO_8859_1)) }
        }
    }

    private fun rectangle(f: Frame): String {
        if (f.outline.isEmpty() && f.fill.isEmpty()) return ""
        val i = number(f.line / 2); val paint = if (f.outline.isEmpty()) "f" else if (f.fill.isEmpty()) "S" else "B"
        return "q ${f.fill} ${f.outline} ${number(f.line)} w $i $i ${number(max(0.0, f.w - f.line))} ${number(max(0.0, f.h - f.line))} re $paint Q "
    }

    private fun drawButton(box: COSDictionary, radio: Boolean, state: String, on: Boolean) {
        val f = frame(box); val x = f.w / 2; val y = f.h / 2; val r = max(0.0, min(f.w, f.h) / 2 - f.line / 2)
        fun n(v: Double) = number(v)
        fun circle(r: Double): String {
            val k = r * 0.5523
            return "${n(x - r)} ${n(y)} m ${n(x - r)} ${n(y + k)} ${n(x - k)} ${n(y + r)} ${n(x)} ${n(y + r)} c ${n(x + k)} ${n(y + r)} ${n(x + r)} ${n(y + k)} ${n(x + r)} ${n(y)} c " +
                "${n(x + r)} ${n(y - k)} ${n(x + k)} ${n(y - r)} ${n(x)} ${n(y - r)} c ${n(x - k)} ${n(y - r)} ${n(x - r)} ${n(y - k)} ${n(x - r)} ${n(y)} c h "
        }
        val off: String; val shown: String
        if (radio) {
            val paint = if (f.outline.isEmpty()) (if (f.fill.isEmpty()) null else "f") else if (f.fill.isEmpty()) "S" else "B"
            off = if (paint == null) "" else "q ${f.fill} ${f.outline} ${n(f.line)} w ${circle(r)}$paint Q "
            shown = off + "q 0 g ${circle(r * 0.45)}f Q"
        } else {
            off = rectangle(f)
            shown = off + "q 0 G 1.5 w ${n(x - 0.675 * r)} ${n(y - 0.076 * r)} m ${n(x - 0.25 * r)} ${n(y - 0.49 * r)} l ${n(x + 0.69 * r)} ${n(y + 0.475 * r)} l S Q"
        }
        val name = COSName.getPDFName(state); val onLook = look(f, shown); val offLook = look(f, off)
        fun states() = COSDictionary().apply { setItem(name, onLook); setItem(COSName.Off, offLook) }
        box.setItem(COSName.AP, COSDictionary().apply { setItem(COSName.N, states()); setItem(COSName.D, states()) })
        box.setItem(COSName.AS, if (on) name else COSName.Off)
    }

    /** Draws every box of a field again. */
    private fun redraw(f: Field) {
        val type = type(f.node) ?: return
        fun draw(b: COSDictionary, look: COSStream) = b.setItem(COSName.AP, COSDictionary().apply { setItem(COSName.N, look) })
        for (b in f.boxes) when (type) {
            // an empty signature field has no look of its own; the outline shows where to sign
            FormFieldType.SIGNATURE -> frame(b).let { draw(b, look(it, rectangle(it))) }
            FormFieldType.CHECKBOX, FormFieldType.RADIO -> {
                val on = onState(b)?.name ?: "Yes"
                drawButton(b, type == FormFieldType.RADIO, on, (b.at(COSName.AS) as? COSName)?.name == on)
            }
            else -> {
                val content = text(f, b, type)
                // a value the built-in font can't draw: readers draw it themselves
                if (content == null) theForm().setBoolean(COSName.NEED_APPEARANCES, true)
                else frame(b).let { draw(b, look(it, rectangle(it) + content, helvetica())) }
            }
        }
    }

    private fun text(f: Field, box: COSDictionary, type: FormFieldType): String? {
        val frame = frame(box); val bits = flags(f.node); val da = appearance(box, f.node)
        fun n(v: Double) = number(v)
        val list = type == FormFieldType.LIST; val plain = type == FormFieldType.TEXT
        val all = if (plain) emptyList() else options(f.node)
        var value = chosen(f.node).joinToString("\n")
        if (type == FormFieldType.DROPDOWN) value = all.firstOrNull { it.first == value }?.second ?: value
        var lines = if (list) all.map { it.second } else value.replace("\r\n", "\n").replace('\r', '\n').split('\n')
        val multiline = list || plain && bits and MULTILINE != 0
        if (!multiline) lines = listOf(lines.joinToString(" "))
        if (plain && bits and PASSWORD != 0) lines = listOf("*".repeat(value.length))
        if (!lines.all(StandardFonts::covers)) return null
        if (lines.all { it.isEmpty() }) return ""
        val pad = (if (frame.outline.isEmpty()) 0.0 else frame.line) + 1; val w = max(0.0, frame.w - 2 * pad - 2); val h = max(0.0, frame.h - 2 * pad)
        fun width(s: String) = StandardFonts.width(s, "Helvetica")
        fun wrapped(size: Double): List<String> = if (!multiline || !plain) lines else lines.flatMap { line ->
            val out = ArrayList<String>(); var now = ""
            for (word in line.split(' ')) {
                val next = if (now.isEmpty()) word else "$now $word"
                if (now.isNotEmpty() && width(next) * size > w) { out += now; now = word } else now = next
            }
            out + now
        }
        var size = size(da)
        if (size == 0.0) {
            size = if (multiline) 12.0 else h / 1.15
            while (size > 4 && if (multiline) plain && wrapped(size).size * size * 1.15 > h else width(lines[0]) * size > w) size -= 0.5
        }
        size = max(size, 1.0)
        val tf = "/Helv ${n(size)} Tf"
        val start = if (FONT in da) da.replaceRange(FONT.find(da)!!.range, tf) else "$tf $da"
        val q = (inherited(f.node, COSName.Q) as? COSNumber)?.intValue() ?: 0
        val out = StringBuilder("/Tx BMC q ${n(pad)} ${n(pad)} ${n(max(0.0, frame.w - 2 * pad))} ${n(h)} re W n ")
        if (list) {
            val on = chosen(f.node).toSet()
            all.forEachIndexed { i, o -> if (o.first in on) out.append("0.6 0.757 0.855 rg ${n(pad)} ${n(frame.h - pad - (i + 1) * size * 1.15)} ${n(frame.w - 2 * pad)} ${n(size * 1.15)} re f ") }
        }
        out.append("BT $start ")
        var y = if (multiline) frame.h - pad - size * 0.93 else (frame.h - size * 0.718) / 2
        var x0 = 0.0; var y0 = 0.0
        fun show(s: String, x: Double) {
            out.append("${n(x - x0)} ${n(y - y0)} Td <").append(s.points().joinToString("") { "%02x".format(StandardFonts.glyphs.getValue(it).code) }).append("> Tj ")
            x0 = x; y0 = y
        }
        val cells = (inherited(f.node, COSName.MAX_LEN) as? COSNumber)?.intValue() ?: 0
        if (plain && !multiline && bits and COMB != 0 && cells > 0) {
            val cell = frame.w / cells
            lines[0].points().take(cells).forEachIndexed { i, c -> show(string(c), (i + 0.5) * cell - width(string(c)) * size / 2) }
        } else for (line in wrapped(size)) {
            val space = w - width(line) * size
            show(line, pad + 1 + if (q == 1) space / 2 else if (q == 2) space else 0.0)
            y -= size * 1.15
        }
        return out.append("ET Q EMC").toString()
    }

    companion object {
        const val READ_ONLY = 1; const val REQUIRED = 2; const val MULTILINE = 1 shl 12; const val PASSWORD = 1 shl 13
        const val RADIO = 1 shl 15; const val PUSH = 1 shl 16; const val COMBO = 1 shl 17; const val COMB = 1 shl 24
        const val USUAL = "/Helv 0 Tf 0 g"
        val GREY = listOf(0.45, 0.45, 0.45)
        val FORM: COSName = COSName.ACRO_FORM
        val HELV: COSName = COSName.getPDFName("Helv")
        val ORDER: COSName = COSName.getPDFName("CO")
        private val SCRIPTS = listOf("K", "F", "V", "C")

        /** The scripts of a field. They are kept on the field or, in some files, on its box. */
        fun scripts(nodes: List<COSDictionary>): RuleScripts {
            val out = HashMap<String, String>()
            for (d in nodes) {
                val aa = d.getDictionaryObject(COSName.AA) as? COSDictionary ?: continue
                for (key in SCRIPTS) if (key !in out) when (val js = (aa.getDictionaryObject(COSName.getPDFName(key)) as? COSDictionary)?.getDictionaryObject(COSName.JS)) {
                    is COSStream -> runCatching { COSString(js.createInputStream().use { it.readBytes() }).string }.getOrNull()
                    is COSString -> js.string
                    else -> null
                }?.let { if (it.isNotEmpty()) out[key] = it }
            }
            return out
        }
        val INHERITED = listOf(COSName.FT, COSName.FF, COSName.V, COSName.DV, COSName.DA, COSName.Q, COSName.MAX_LEN, COSName.OPT)
        val SIZE = Regex("([\\d.]+)\\s+Tf")
        val FONT = Regex("/\\S*\\s+[\\d.]+\\s+Tf")

        fun number(v: Double): String = BigDecimal(v).setScale(4, RoundingMode.HALF_UP).let { if (it.signum() == 0) "0" else it.stripTrailingZeros().toPlainString() }
        fun numbers(v: List<Double>) = COSArray().apply { isDirect = true; for (n in v) add(if (n % 1.0 == 0.0) COSInteger.get(n.toLong()) else COSFloat(number(n))) }
        fun border(w: Double) = COSDictionary().apply { isDirect = true; setItem(COSName.W, COSFloat(number(w))); setItem(COSName.S, COSName.S) }
        fun rectangle(b: Box, g: PageGeometry): COSArray {
            val r = g.toPdf(Box(b.x, b.y, max(FormDrawing.MINIMUM, b.w), max(FormDrawing.MINIMUM, b.h)))
            return numbers(listOf(r.left, r.bottom, r.right, r.top).map { Math.round(it * 100) / 100.0 })
        }
    }
}
