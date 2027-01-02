package com.pdfstudio.sdk

import com.pdfstudio.sdk.viewer.trKey
import java.math.BigDecimal
import java.math.MathContext
import java.math.RoundingMode

/**
 * What a form asks of an entry: a number or a date, limits, or a value worked out from other fields.
 *
 * PDFs keep these rules as JavaScript. Nothing from a PDF is run: the standard calls that Acrobat writes are recognised
 * by their text, and every other script is left alone. Same rules as `web/src/sdk/formRules.ts`, checked by
 * mobile/shared/form-rules.json.
 */
data class FormRules(
    val format: Format? = null,
    /** the smallest number allowed */
    val minimum: Double? = null,
    /** the largest number allowed */
    val maximum: Double? = null,
    val calculation: Calculation? = null,
) {
    sealed interface Format {
        /** [usesComma]: a comma separates the decimals */
        data class Number(val decimals: Int, val usesComma: Boolean = false) : Format
        /** [pattern]: such as dd/mm/yyyy */
        data class Date(val pattern: String) : Format
    }

    enum class Operation(internal val code: String) { SUM("SUM"), PRODUCT("PRD"), AVERAGE("AVG"), MINIMUM("MIN"), MAXIMUM("MAX") }

    /** [fields]: names of fields; the name of a group stands for all fields in it. */
    data class Calculation(val operation: Operation, val fields: List<String>)

    internal val isEmpty get() = this == FormRules()
    internal val usesComma get() = (format as? Format.Number)?.usesComma == true

    /**
     * The scripts for these rules. Parts that stay the same keep the script they have, which may say more than is
     * understood here (a currency sign, for example).
     */
    internal fun scripts(old: RuleScripts = emptyMap()): RuleScripts {
        val was = read(old).first ?: FormRules()
        val out = HashMap(old)
        if (format != was.format) {
            out -= setOf("K", "F")
            when (format) {
                is Format.Number -> {
                    val decimals = format.decimals.coerceIn(0, MAX_DECIMALS)
                    val keeps = (was.format as? Format.Number)?.usesComma == format.usesComma
                    for ((key, part) in listOf("K" to "Keystroke", "F" to "Format")) {
                        val script = old[key].takeIf { keeps }
                        out[key] = if (script != null) DECIMALS.replaceFirst(script, "$1$decimals") else "AFNumber_$part($decimals, ${if (format.usesComma) 3 else 1}, 0, 0, \"\", true);"
                    }
                }
                is Format.Date -> {
                    out["K"] = "AFDate_KeystrokeEx(${quoted(format.pattern)});"
                    out["F"] = "AFDate_FormatEx(${quoted(format.pattern)});"
                }
                null -> {}
            }
        }
        if (minimum != was.minimum || maximum != was.maximum) {
            if (minimum == null && maximum == null) out -= "V"
            else out["V"] = "AFRange_Validate(${minimum != null}, ${plain(minimum ?: 0.0)}, ${maximum != null}, ${plain(maximum ?: 0.0)});"
        }
        if (calculation != was.calculation) {
            if (calculation == null || calculation.fields.isEmpty()) out -= "C"
            else out["C"] = "AFSimple_Calculate(\"${calculation.operation.code}\", new Array (${calculation.fields.joinToString(", ", transform = ::quoted)}));"
        }
        return out
    }

    internal companion object {
        val DATE_PATTERNS = listOf("dd/mm/yyyy", "mm/dd/yyyy", "yyyy-mm-dd", "dd.mm.yyyy", "dd-mm-yyyy")
        const val MAX_DECIMALS = 6

        // Reading and writing the scripts

        // possessive, or long scripts overflow the stack
        private const val NUMBER = """\s*([-+]?[0-9.]+|"[-+]?[0-9.]*"|'[-+]?[0-9.]*')\s*"""
        private const val TEXT = """(?:"[^"\\]*+(?:\\.[^"\\]*+)*+"|'[^'\\]*+(?:\\.[^'\\]*+)*+')"""
        private const val TEXTS = """$TEXT(?:\s*,\s*$TEXT)*+"""
        private fun call(name: String, arguments: String) = Regex("""\A\s*$name\s*\($arguments\)\s*;?\s*\z""", RegexOption.DOT_MATCHES_ALL)
        private val numberCall = listOf("Format", "Keystroke").map { call("AFNumber_$it", """\s*([0-9]+)\s*,\s*([0-9])\s*(?:,\s*(?:$TEXT|[A-Za-z0-9_]+)\s*)*+""") }
        private val dateCall = listOf("Format", "Keystroke").map { call("AFDate_${it}Ex", """\s*(?:"([^"]*)"|'([^']*)')\s*""") }
        private val rangeCall = call("AFRange_Validate", """\s*(true|false)\s*,$NUMBER,\s*(true|false)\s*,$NUMBER""")
        private val calculateCall = call("AFSimple_Calculate", """\s*["']([A-Za-z0-9_]+)["']\s*,\s*(new\s+Array\s*\(\s*$TEXTS\s*\)|\[\s*$TEXTS\s*\]|$TEXT)\s*""")
        private val oneText = Regex(TEXT, RegexOption.DOT_MATCHES_ALL)
        private val DECIMALS = Regex("""\A(\s*AFNumber_[A-Za-z0-9_]+\s*\(\s*)[0-9]+""")

        private fun unescaped(s: String): String {
            val out = StringBuilder(); var i = 0
            fun hex(count: Int): Char? = s.takeIf { i + 2 + count <= s.length }?.substring(i + 2, i + 2 + count)
                ?.takeIf { d -> d.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' } }?.toInt(16)?.toChar()
            while (i < s.length) {
                if (s[i] != '\\' || i + 1 >= s.length) { out.append(s[i++]); continue }
                val c = s[i + 1]; val count = when (c) { 'u', 'U' -> 4; 'x', 'X' -> 2; else -> 0 }
                val code = if (count > 0) hex(count) else null
                out.append(code ?: when (c) { 'n' -> '\n'; 'r' -> '\r'; 't' -> '\t'; else -> c })
                i += if (code != null) 2 + count else 2
            }
            return out.toString()
        }

        private fun quoted(s: String): String = buildString {
            append('"')
            for (c in s) when (c) {
                '"' -> append("\\\""); '\\' -> append("\\\\"); '\n' -> append("\\n"); '\r' -> append("\\r"); '\t' -> append("\\t"); '\b' -> append("\\b"); '\u000C' -> append("\\f")
                else -> if (c < ' ') append("\\u").append(c.code.toString(16).padStart(4, '0')) else append(c)
            }
            append('"')
        }

        /** The second is true when the field has a script that is none of the standard ones. It stays in the file, but has no effect here. */
        fun read(s: RuleScripts): Pair<FormRules?, Boolean> {
            var unknown = false
            fun script(key: String) = s[key]?.takeIf { !blank(it) }
            val f = script("F") ?: script("K")
            val format: Format? = f?.let {
                val part = if (script("F") == null) 1 else 0
                val n = numberCall[part].find(it)?.groupValues
                if (n != null) Format.Number(minOf(MAX_DECIMALS, n[1].toIntOrNull() ?: MAX_DECIMALS), n[2] == "2" || n[2] == "3")
                else dateCall[part].find(it)?.let { d -> d.groups[1]?.value ?: d.groups[2]?.value }?.takeIf { p -> DatePattern.of(p) != null }?.let(Format::Date)
            }
            if (f != null && format == null) unknown = true
            var minimum: Double? = null; var maximum: Double? = null
            script("V")?.let { v ->
                val r = rangeCall.find(v)?.groupValues
                fun limit(t: String) = t.filter { it != '"' && it != '\'' }.toDoubleOrNull()
                if (r == null) unknown = true else { if (r[1] == "true") minimum = limit(r[2]); if (r[3] == "true") maximum = limit(r[4]) }
            }
            var calculation: Calculation? = null
            script("C")?.let { c ->
                val call = calculateCall.find(c)?.groupValues
                var list = emptyList<String>()
                call?.get(2)?.let { fields ->
                    list = oneText.findAll(fields).map { unescaped(it.value.substring(1, it.value.length - 1)) }.toList()
                    if (!fields.startsWith("new") && !fields.startsWith("[")) list = list.flatMap { it.split(',').map(::stripped) }
                }
                val op = call?.let { k -> Operation.entries.firstOrNull { it.code == k[1].uppercase(java.util.Locale.ROOT) } }
                if (op != null && list.isNotEmpty() && "" !in list) calculation = Calculation(op, list.distinct()) else unknown = true
            }
            return FormRules(format, minimum, maximum, calculation).takeIf { !it.isEmpty } to unknown
        }

        // Numbers and dates

        private fun isSpace(c: Char) = c.isWhitespace() || c == '\u00A0' || c == '\u2007' || c == '\u202F' || c == '\uFEFF'
        fun blank(s: String) = s.all(::isSpace)
        private fun stripped(s: String) = s.trim(::isSpace)

        /** Arabic, Persian and Devanagari digits as 0 to 9. */
        private fun latin(s: String): String = String(CharArray(s.length) {
            when (val c = s[it]) {
                in '\u0660'..'\u0669' -> '0' + (c - '\u0660'); in '\u06F0'..'\u06F9' -> '0' + (c - '\u06F0'); in '\u0966'..'\u096F' -> '0' + (c - '\u0966')
                '\u066B' -> '.'; '\u066C' -> ','; '\u2212' -> '-'
                else -> c
            }
        })

        private val grouped = Regex("""[-+]?[0-9]{1,3}(,[0-9]{2,3})*,[0-9]{3}(\.[0-9]*)?""") // 1,234,567 and 12,34,567
        private val dots = Regex("""\.(?=[0-9]{3}(?:[^0-9]|\z))""")
        private val digits = Regex("""[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)""")
        private val simple = Regex("""-?[0-9]+(\.[0-9]+)?""")

        /** What was typed as a number. null: it isn't one. */
        fun number(typed: String, usesComma: Boolean = false): Double? {
            var s = latin(typed).filterNot(::isSpace)
            if (usesComma) { if (',' in s) s = dots.replace(s, "").replaceFirst(',', '.') } else if (grouped.matches(s)) s = s.replace(",", "")
            return s.takeIf(digits::matches)?.toDouble()?.takeIf { !it.isInfinite() }
        }

        /** In digits only, never as 5e-7. */
        fun plain(v: Double): String = BigDecimal(v.toString()).let { if (it.signum() == 0) "0" else it.stripTrailingZeros().toPlainString() }

        /** Rounded the way people do it on paper: 1.005 with two decimals is 1.01. */
        fun text(v: Double, decimals: Int, usesComma: Boolean = false): String {
            val r = BigDecimal(v).round(MathContext(15, RoundingMode.HALF_UP)).setScale(decimals, RoundingMode.HALF_UP)
            return r.toPlainString().let { if (usesComma) it.replace('.', ',') else it }
        }

        /** For a result without a format: 0.1 + 0.2 is 0.3. */
        fun rounded(v: Double): Double = BigDecimal(v).round(MathContext(12, RoundingMode.HALF_UP)).toDouble()

        private val typedDate = Regex("""([0-9]{1,4})\s*[/.\-\s]\s*([0-9]{1,2})\s*[/.\-\s]\s*([0-9]{1,4})\.?""")
        private val eightDigits = Regex("[0-9]{8}")

        /** A date as the field wants it written. null: it isn't a date, or there is no such day. */
        fun date(typed: String, pattern: String): String? {
            val p = DatePattern.of(pattern) ?: return typed
            val s = stripped(latin(typed)).map { if (isSpace(it)) ' ' else it }.joinToString("")
            val m = typedDate.matchEntire(s)?.groupValues?.drop(1)
            val got = m ?: if (eightDigits.matches(s)) { // 02012027
                var at = 0
                p.order.map { val n = if (it == 'y') 4 else 2; s.substring(at, at + n).also { at += n } }
            } else return null
            // a year written first is unmistakable, whatever the field's own order is
            val order = if (m != null && got[0].length > 2 && p.order[0] != 'y') listOf('y', 'm', 'd') else p.order
            val v = HashMap<Char, Int>()
            order.zip(got).forEach { (o, part) ->
                if (if (o == 'y') part.length != 2 && part.length != 4 else part.length > 2) return null
                var n = part.toInt()
                if (o == 'y' && part.length == 2) n += if (n < 50) 2000 else 1900
                v[o] = n
            }
            val y = v.getValue('y'); val month = v.getValue('m'); val d = v.getValue('d'); val leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
            if (y < 1 || month !in 1..12 || d < 1 || d > listOf(31, if (leap) 29 else 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31)[month - 1]) return null
            val out = p.order.zip(p.widths).map { (o, width) -> "${v.getValue(o)}".padStart(if (o == 'y') 4 else width, '0').let { if (o == 'y') it.takeLast(width) else it } }
            return out[0] + p.between[0] + out[1] + p.between[1] + out[2]
        }

        /**
         * The entry in the field's own way of writing, once it is complete. What isn't right stays as it was typed.
         * [counted]: the field is used in a calculation. Other readers take 1,250 for 1.25, so it is written as 1250.
         */
        fun tidied(typed: String, rules: FormRules?, counted: Boolean = false): String {
            if (blank(typed)) return typed
            return when (val f = rules?.format) {
                is Format.Date -> date(typed, f.pattern) ?: typed
                is Format.Number -> number(typed, f.usesComma)?.let { text(it, f.decimals, f.usesComma) } ?: typed
                null -> if (counted && !simple.matches(typed)) number(typed)?.let(::plain) ?: typed else typed
            }
        }
    }
}

/** A field that is empty although it is required, or whose entry doesn't follow its rules. */
data class FormProblem(
    val name: String,
    /** the first page the field is on (0-based) */
    val page: Int,
    val kind: Kind,
    /** what screen readers and tooltips say */
    val label: String = "",
    val rules: FormRules? = null,
) {
    enum class Kind { REQUIRED, NUMBER, DATE, MINIMUM, MAXIMUM }

    /** What is wrong with the field, and what to enter instead: a text in English with its values, for the viewer to translate. */
    internal fun text(): Pair<String, Map<String, String>> {
        val field = "field" to "\u2068${label.ifEmpty { name }}\u2069" // its own direction, whatever language the sentence is in
        return when (kind) {
            Kind.REQUIRED -> trKey("{field}: this field is required.") to mapOf(field)
            Kind.NUMBER -> trKey("{field}: enter a number.") to mapOf(field)
            Kind.DATE -> trKey("{field}: enter a date as {format}.") to mapOf(field, "format" to "\u2066${(rules?.format as? FormRules.Format.Date)?.pattern.orEmpty()}\u2069")
            Kind.MINIMUM -> trKey("{field}: enter {n} or more.") to mapOf(field, "n" to FormRules.plain(rules?.minimum ?: 0.0))
            Kind.MAXIMUM -> trKey("{field}: enter {n} or less.") to mapOf(field, "n" to FormRules.plain(rules?.maximum ?: 0.0))
        }
    }
}

/** The scripts of a field that hold its rules, by their key in the PDF: K, F, V and C. */
internal typealias RuleScripts = Map<String, String>

/** Only dates written in numbers. Names of months and times are left to the reader that knows them. */
private class DatePattern(val order: List<Char>, val widths: List<Int>, val between: List<String>) {
    companion object {
        private val regex = "(d{1,2}|m{1,2}|yyyy|yy)".let { part -> val gap = "([^A-Za-z0-9_])"; Regex("$part$gap$part$gap$part", RegexOption.DOT_MATCHES_ALL) }
        fun of(pattern: String): DatePattern? {
            val m = regex.matchEntire(pattern)?.groupValues ?: return null
            val parts = listOf(m[1], m[3], m[5])
            return DatePattern(parts.map { it[0] }, parts.map { it.length }, listOf(m[2], m[4])).takeIf { it.order.toSet().size == 3 }
        }
    }
}

// Checking and calculating

/** A field as the rules see it. [value] is what it holds: for a checkbox "" when it is off. */
internal data class RuledField(
    val name: String, val type: FormFieldType, val value: String, val rules: FormRules? = null,
    val required: Boolean = false, val readOnly: Boolean = false, val page: Int = 0, val label: String = "",
) {
    /** Whether the form fills this field in, not people. */
    val calculated get() = type == FormFieldType.TEXT && rules?.calculation != null
    val blank get() = if (type == FormFieldType.CHECKBOX) value in listOf("", "Off", "false") else FormRules.blank(value)
}

internal fun FormField.ruled(value: String = this.value) = RuledField(
    name, when (kind) { FormFieldKind.TEXT -> FormFieldType.TEXT; FormFieldKind.CHECKBOX -> FormFieldType.CHECKBOX; FormFieldKind.RADIO -> FormFieldType.RADIO; FormFieldKind.DROPDOWN -> FormFieldType.DROPDOWN; FormFieldKind.LIST -> FormFieldType.LIST },
    value, rules, required, readOnly, page, label,
)

/** The fields of a form, one for each name: the buttons of a radio group share their value. */
internal class RuledForm(all: List<RuledField>) {
    private val byName = LinkedHashMap<String, RuledField>()
    /** the fields that calculations use */
    val counted: Set<String>
    private val order: List<String>

    init {
        for (f in all) byName[f.name] = byName[f.name]?.let { if (it.blank && !f.blank) it.copy(value = f.value) else it } ?: f
        val calculations = byName.values.filter { it.calculated }.map { it.name to it.rules!!.calculation!!.fields }
        counted = calculations.flatMap { (_, fields) -> fields.flatMap { members(it, byName.keys) } }.toSet()
        order = order(calculations).first
    }

    operator fun get(name: String): RuledField? = byName[name]

    /** Everything that is still missing or wrong, in the order of the document. */
    val problems: List<FormProblem> get() = byName.values.mapNotNull { f -> problem(f, f.name in counted)?.let { FormProblem(f.name, f.page, it, f.label, f.rules) } }

    /** Puts in what was entered. */
    fun set(values: Map<String, String>) { for ((name, value) in values) byName[name]?.let { byName[name] = it.copy(value = value) } }

    /** The entry of a field in its own way of writing. */
    fun tidied(name: String): String? = byName[name]?.takeIf { it.type == FormFieldType.TEXT }?.let { FormRules.tidied(it.value, it.rules, name in counted) }

    private fun result(op: FormRules.Operation, sources: List<RuledField>): Double? {
        val list = sources.filter { !it.blank }.map { FormRules.number(it.value, it.rules?.usesComma == true) ?: return null }
        // a product needs all its parts: a price without a quantity is not an amount
        if (list.isEmpty() || op == FormRules.Operation.PRODUCT && list.size < sources.size) return null
        return when (op) {
            FormRules.Operation.SUM -> list.sum()
            FormRules.Operation.AVERAGE -> list.sum() / list.size
            FormRules.Operation.PRODUCT -> list.fold(1.0) { a, b -> a * b }
            FormRules.Operation.MINIMUM -> list.min()
            FormRules.Operation.MAXIMUM -> list.max()
        }.takeIf { it.isFinite() }
    }

    /**
     * Brings the calculated fields up to date and returns those that changed. Only what depends on an edited field is
     * worked out, and the fields in [force]: opening a form changes nothing in it.
     */
    fun calculate(edited: Set<String>, force: Set<String> = emptySet()): Map<String, String> {
        val touched = HashSet(edited); val out = LinkedHashMap<String, String>()
        for (name in order) {
            val f = byName.getValue(name); val calculation = f.rules!!.calculation!!
            val sources = calculation.fields.map { members(it, byName.keys) - name }
            if (sources.any { it.isEmpty() }) continue // a field that is not in the document: better no answer than a wrong one
            val names = sources.flatten().distinct()
            if (name !in force && names.none { it in touched }) continue
            val v = result(calculation.operation, names.map { byName.getValue(it) })
            val format = f.rules.format as? FormRules.Format.Number
            val text = if (v == null) "" else if (format != null) FormRules.text(v, format.decimals, format.usesComma) else FormRules.plain(FormRules.rounded(v))
            touched += name
            if (f.value != text) { byName[name] = f.copy(value = text); out[name] = text }
        }
        return out
    }

    companion object {
        /** The fields a name in a calculation stands for. */
        fun members(name: String, names: Collection<String>): List<String> = names.filter { it == name || it.startsWith("$name.") }

        /** Calculated fields in an order in which each comes after the ones it needs, and those in a circle. */
        fun order(calculations: List<Pair<String, List<String>>>): Pair<List<String>, List<String>> {
            val names = calculations.map { it.first }; val sources = calculations.toMap()
            val order = ArrayList<String>(); val fine = HashMap<String, Boolean>() // false as well while it is being looked at
            fun visit(name: String): Boolean {
                fine[name]?.let { return it }
                fine[name] = false
                val ok = sources.getValue(name).flatMap { members(it, names) }.map(::visit).all { it }
                fine[name] = ok
                if (ok) order += name
                return ok
            }
            names.forEach(::visit)
            return order to names.filter { fine[it] == false }
        }

        fun problem(f: RuledField, counted: Boolean = false): FormProblem.Kind? {
            if (f.type == FormFieldType.SIGNATURE) return null
            if (f.blank) return if (f.required && !f.readOnly) FormProblem.Kind.REQUIRED else null
            if (f.type != FormFieldType.TEXT) return null
            (f.rules?.format as? FormRules.Format.Date)?.let { return if (FormRules.date(f.value, it.pattern) == null) FormProblem.Kind.DATE else null }
            val low = f.rules?.minimum; val high = f.rules?.maximum
            if (f.rules?.format == null && !counted && low == null && high == null) return null
            val v = FormRules.number(f.value, f.rules?.usesComma == true) ?: return FormProblem.Kind.NUMBER
            return if (low != null && v < low) FormProblem.Kind.MINIMUM else if (high != null && v > high) FormProblem.Kind.MAXIMUM else null
        }
    }
}
