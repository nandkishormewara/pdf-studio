package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.FontFamilyKind
import com.tom_roush.pdfbox.cos.COSArray
import com.tom_roush.pdfbox.cos.COSBase
import com.tom_roush.pdfbox.cos.COSDictionary
import com.tom_roush.pdfbox.cos.COSName
import com.tom_roush.pdfbox.cos.COSNumber
import com.tom_roush.pdfbox.cos.COSObject
import com.tom_roush.pdfbox.cos.COSStream
import java.util.Locale

internal fun COSBase?.direct(): COSBase? = if (this is COSObject) `object` else this
internal fun COSDictionary?.get(key: String): COSBase? = this?.getDictionaryObject(COSName.getPDFName(key))
internal fun COSDictionary?.dict(key: String): COSDictionary? = get(key) as? COSDictionary
internal fun COSDictionary?.array(key: String): COSArray? = get(key) as? COSArray
internal fun COSDictionary?.nameOf(key: String): String? = (get(key) as? COSName)?.name
internal fun COSDictionary?.num(key: String): Double? = get(key).toDouble()
internal fun COSBase?.toDouble(): Double? = (direct() as? COSNumber)?.exact()
/** PdfBox keeps the text of a number, and its float would lose digits. */
private fun COSNumber.exact(): Double {
    if (this is com.tom_roush.pdfbox.cos.COSInteger) return longValue().toDouble()
    val out = java.io.ByteArrayOutputStream()
    (this as? com.tom_roush.pdfbox.cos.COSFloat)?.writePDF(out)
    return out.toString("ISO-8859-1").toDoubleOrNull() ?: doubleValue()
}
/** The decoded data; null when it can't be read. */
internal fun COSStream.content(): ByteArray? = runCatching { createInputStream().use { it.readBytes() } }.getOrNull()

/**
 * What a font in a PDF says about its character codes: what each reads as, how wide it is, and which code writes a given
 * character. Same as the web's pdfFonts.ts.
 */
internal class PdfFontInfo(dict: COSDictionary) {
    /** without the subset tag */
    val name: String
    val bytesPerCode: Int
    val bold: Boolean
    val italic: Boolean
    val family: FontFamilyKind
    /** text in this font can't be edited: the file doesn't say what it reads as */
    val unsupported: Boolean
    /** the file doesn't say what the codes mean; they are taken for plain letters */
    val guessed: Boolean
    /** every code of the encoding can be drawn; otherwise only codes the document already uses are certain */
    val complete: Boolean
    /** the codes that the pages read so far draw */
    val seen = HashSet<Int>()

    private val texts = HashMap<Int, String>()
    private val widths = HashMap<Int, Double>()
    private var defaultWidth = 0.0
    private val reverse = HashMap<String, MutableList<Int>>()

    /** what a code reads as; null when the file doesn't say */
    fun text(code: Int): String? = texts[code]
    /** advance in ems */
    fun width(code: Int): Double = widths[code] ?: defaultWidth
    /** codes that write [ch], the best first. The font may still lack the glyph: see [complete]. */
    fun codes(ch: String): List<Int> = reverse[ch].orEmpty()

    init {
        val subtype = dict.nameOf("Subtype")
        val base = dict.nameOf("BaseFont") ?: ""
        name = base.replace(Regex("^[A-Z]{6}\\+"), "")
        val cid = if (subtype == "Type0") dict.array("DescendantFonts")?.takeIf { it.size() > 0 }?.getObject(0) as? COSDictionary else null
        val fd = (cid ?: dict).dict("FontDescriptor")
        val flags = fd.num("Flags")?.toInt() ?: 0
        val low = name.lowercase(Locale.ROOT)
        fun has(words: String) = words.split("|").any { it in low }
        family = when {
            has("cour|mono|consol|menlo|typewriter") || flags and 1 != 0 -> FontFamilyKind.MONO
            has("arial|helv|sans|verdana|tahoma|calibri|roboto|segoe|inter|open") -> FontFamilyKind.SANS
            has("times|serif|roman|georgia|garamond|cambria|palat|book|minion|cmr|cmb|cmti|lmroman") || flags and 2 != 0 -> FontFamilyKind.SERIF
            else -> FontFamilyKind.SANS
        }
        // Apple's system font has its weight at the end of the name (24E0000 is 590)
        val weight = Regex("_wght([0-9A-Fa-f]+)").find(name)?.groupValues?.get(1)?.toLongOrNull(16) ?: 0
        bold = has("bold|black|heavy|semibold|demi|cmbx") || weight >= 0x2400000 || (fd.num("StemV") ?: 0.0) >= 140 || flags and 0x40000 != 0
        italic = has("ital|obli|cmti") || flags and 0x40 != 0
        val toUnicode = (dict.get("ToUnicode") as? COSStream)?.content()?.let(::toUnicode) ?: LinkedHashMap()

        if (cid != null) {
            cid.array("W")?.let { list ->
                var i = 0
                while (i + 1 < list.size()) {
                    val first = list.get(i).toDouble()?.toInt() ?: break
                    val second = list.getObject(i + 1)
                    if (second is COSArray) {
                        for (j in 0 until second.size()) widths[first + j] = (second.get(j).toDouble() ?: 0.0) / 1000
                        i += 2
                    } else {
                        val last = second.toDouble()?.toInt() ?: break
                        val v = (if (i + 2 < list.size()) list.get(i + 2).toDouble() else null) ?: break
                        for (c in first..minOf(last, first + 0xFFFF)) widths[c] = v / 1000
                        i += 3
                    }
                }
            }
            bytesPerCode = 2
            complete = false
            guessed = false
            unsupported = dict.nameOf("Encoding") != "Identity-H" || toUnicode.isEmpty()
            defaultWidth = (cid.num("DW") ?: 1000.0) / 1000
            for ((c, s) in toUnicode) { if (s.isNotEmpty()) texts[c] = s; reverse.getOrPut(s) { ArrayList() }.add(c) }
        } else {
            // simple fonts: one byte per character
            val embedded = listOf("FontFile", "FontFile2", "FontFile3").any { fd.get(it) != null }
            val encoding = dict.get("Encoding")
            val named = (encoding as? COSName)?.name ?: (encoding as? COSDictionary).nameOf("BaseEncoding")
            val symbolic = listOf("symbol", "zapfdingbats", "wingdings", "webdings").any { low.startsWith(it) }
            // without /Encoding an embedded font uses its own. The codes are then taken for plain letters, unless it is a font
            // of symbols; a line that reads as nonsense is not offered for editing.
            val own = named == null && (symbolic || subtype == "Type3" || (embedded && flags and 4 != 0))
            val table: Array<String?> = when {
                symbolic || (own && subtype == "Type3") -> arrayOfNulls(256)
                named == "WinAnsiEncoding" -> StandardFonts.winAnsi.copyOf()
                named == "MacRomanEncoding" -> StandardFonts.macRoman.copyOf()
                subtype == "TrueType" -> (if (own) StandardFonts.macRoman else StandardFonts.winAnsi).copyOf()
                else -> StandardFonts.standard.copyOf()
            }
            (encoding as? COSDictionary).array("Differences")?.let { list ->
                var c = 0
                for (i in 0 until list.size()) {
                    val x = list.getObject(i)
                    if (x is COSNumber) c = x.intValue() else if (x is COSName) { table[c and 255] = StandardFonts.textOfGlyph(x.name); c++ }
                }
            }
            for (c in 0 until 256) (toUnicode[c]?.takeIf { it.isNotEmpty() } ?: table[c])?.let { texts[c] = it }
            val list = dict.array("Widths")
            if (list != null) {
                val first = dict.num("FirstChar")?.toInt() ?: 0
                val unit = if (subtype == "Type3") dict.array("FontMatrix")?.takeIf { it.size() > 0 }?.get(0).toDouble()?.let { kotlin.math.abs(it) } ?: 0.001 else 0.001
                defaultWidth = (fd.num("MissingWidth") ?: 0.0) * unit
                for (i in 0 until list.size()) list.get(i).toDouble()?.let { widths[first + i] = it * unit }
            } else {
                val standard = StandardFonts.name(family, bold, italic)
                for ((c, s) in texts) widths[c] = StandardFonts.width(s, standard)
            }
            bytesPerCode = 1
            guessed = own && toUnicode.isEmpty()
            unsupported = texts.isEmpty()
            complete = subtype != "Type3" && base == name && !own
            for (c in 0 until 256) texts[c]?.let { reverse.getOrPut(it) { ArrayList() }.add(c) }
        }
    }

    companion object {
        private val TOKEN = Regex("""<<|<([^>]*)>|[\[\]]|[^\s<>\[\](){}/%]+""")

        /** Code to text, from a ToUnicode CMap, in the order the file gives them. */
        fun toUnicode(b: ByteArray): LinkedHashMap<Int, String> {
            val map = LinkedHashMap<Int, String>()
            fun code(h: String) = h.toLongOrNull(16)?.takeIf { it <= Int.MAX_VALUE }?.toInt()
            fun text(h: String): String =
                if (h.length == 2) (h.toIntOrNull(16) ?: 0).toChar().toString()
                else (0..h.length - 4 step 4).map { (h.substring(it, it + 4).toIntOrNull(16) ?: 0).toChar() }.joinToString("")
            val tokens = TOKEN.findAll(String(b, Charsets.ISO_8859_1)).filter { it.value != "<<" }.toList()
            fun hex(i: Int): String? = tokens.getOrNull(i)?.takeIf { it.value[0] == '<' }?.groupValues?.get(1)?.filterNot { it.isWhitespace() || it == '\u0000' }
            var section = ""
            val held = ArrayList<String>()
            var i = 0
            while (i < tokens.size) {
                val t = tokens[i].value; val h = hex(i)
                if (h != null) {
                    held.add(h)
                    if (section == "beginbfchar" && held.size == 2) { code(held[0])?.let { map[it] = text(held[1]) }; held.clear() }
                    else if (section == "beginbfrange" && held.size == 3) {
                        val from = code(held[0]); val to = code(held[1]); val first = text(held[2])
                        if (from != null && to != null && first.isNotEmpty())
                            for (c in from..minOf(to, from + 0xFFFF)) map[c] = first.dropLast(1) + (first.last().code + c - from).toChar()
                        held.clear()
                    }
                } else if (t == "[") {
                    val from = held.getOrNull(0)?.let(::code); val to = held.getOrNull(1)?.let(::code)
                    if (section == "beginbfrange" && held.size == 2 && from != null && to != null) {
                        var c = from
                        while (true) { val v = hex(i + 1) ?: break; if (c <= to) map[c] = text(v); c++; i++ }
                    }
                    held.clear()
                } else if (t == "]") held.clear()
                else {
                    if (t == "beginbfchar" || t == "beginbfrange") section = t else if (t.startsWith("end")) section = ""
                    held.clear()
                }
                i++
            }
            return map
        }
    }
}
