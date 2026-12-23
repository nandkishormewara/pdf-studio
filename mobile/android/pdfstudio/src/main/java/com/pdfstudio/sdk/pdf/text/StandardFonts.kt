package com.pdfstudio.sdk.pdf.text

import com.pdfstudio.sdk.FontFamilyKind
import java.text.Normalizer

/** The characters of [this], as code points. */
internal fun String.points(): List<Int> { val s = this; return buildList { var i = 0; while (i < s.length) { val c = s.codePointAt(i); add(c); i += Character.charCount(c) } } }
internal fun string(c: Int) = String(Character.toChars(c))

/** The metrics of the standard fonts every PDF reader has, and the encodings of simple fonts. */
internal object StandardFonts {
    /**
     * code (WinAnsi), character, glyph name, then the width in Helvetica, Helvetica Bold, Times, Times Bold, Times Italic and
     * Times Bold Italic. The slanted Helvetica is as wide as the upright one, and Courier is 600 throughout.
     */
    private const val DATA =
        "32 32 space 278 278 250 250 250 250;33 33 exclam 278 333 333 333 333 389;34 34 quotedbl 355 474 408 555 420 555;" +
        "35 35 numbersign 556 556 500 500 500 500;36 36 dollar 556 556 500 500 500 500;37 37 percent 889 889 833 1000 833 833;" +
        "38 38 ampersand 667 722 778 833 778 778;39 39 quotesingle 191 238 180 278 214 278;40 40 parenleft 333 333 333 333 333 333;" +
        "41 41 parenright 333 333 333 333 333 333;42 42 asterisk 389 389 500 500 500 500;43 43 plus 584 584 564 570 675 570;" +
        "44 44 comma 278 278 250 250 250 250;45 45 hyphen 333 333 333 333 333 333;46 46 period 278 278 250 250 250 250;47 47 slash 278 278 278 278 278 278;" +
        "48 48 zero 556 556 500 500 500 500;49 49 one 556 556 500 500 500 500;50 50 two 556 556 500 500 500 500;51 51 three 556 556 500 500 500 500;" +
        "52 52 four 556 556 500 500 500 500;53 53 five 556 556 500 500 500 500;54 54 six 556 556 500 500 500 500;55 55 seven 556 556 500 500 500 500;" +
        "56 56 eight 556 556 500 500 500 500;57 57 nine 556 556 500 500 500 500;58 58 colon 278 333 278 333 333 333;59 59 semicolon 278 333 278 333 333 333;" +
        "60 60 less 584 584 564 570 675 570;61 61 equal 584 584 564 570 675 570;62 62 greater 584 584 564 570 675 570;63 63 question 556 611 444 500 500 500;" +
        "64 64 at 1015 975 921 930 920 832;65 65 A 667 722 722 722 611 667;66 66 B 667 722 667 667 611 667;67 67 C 722 722 667 722 667 667;" +
        "68 68 D 722 722 722 722 722 722;69 69 E 667 667 611 667 611 667;70 70 F 611 611 556 611 611 667;71 71 G 778 778 722 778 722 722;" +
        "72 72 H 722 722 722 778 722 778;73 73 I 278 278 333 389 333 389;74 74 J 500 556 389 500 444 500;75 75 K 667 722 722 778 667 667;" +
        "76 76 L 556 611 611 667 556 611;77 77 M 833 833 889 944 833 889;78 78 N 722 722 722 722 667 722;79 79 O 778 778 722 778 722 722;" +
        "80 80 P 667 667 556 611 611 611;81 81 Q 778 778 722 778 722 722;82 82 R 722 722 667 722 611 667;83 83 S 667 667 556 556 500 556;" +
        "84 84 T 611 611 611 667 556 611;85 85 U 722 722 722 722 722 722;86 86 V 667 667 722 722 611 667;87 87 W 944 944 944 1000 833 889;" +
        "88 88 X 667 667 722 722 611 667;89 89 Y 667 667 722 722 556 611;90 90 Z 611 611 611 667 556 611;91 91 bracketleft 278 333 333 333 389 333;" +
        "92 92 backslash 278 278 278 278 278 278;93 93 bracketright 278 333 333 333 389 333;94 94 asciicircum 469 584 469 581 422 570;" +
        "95 95 underscore 556 556 500 500 500 500;96 96 grave 333 333 333 333 333 333;97 97 a 556 556 444 500 500 500;98 98 b 556 611 500 556 500 500;" +
        "99 99 c 500 556 444 444 444 444;100 100 d 556 611 500 556 500 500;101 101 e 556 556 444 444 444 444;102 102 f 278 333 333 333 278 333;" +
        "103 103 g 556 611 500 500 500 500;104 104 h 556 611 500 556 500 556;105 105 i 222 278 278 278 278 278;106 106 j 222 278 278 333 278 278;" +
        "107 107 k 500 556 500 556 444 500;108 108 l 222 278 278 278 278 278;109 109 m 833 889 778 833 722 778;110 110 n 556 611 500 556 500 556;" +
        "111 111 o 556 611 500 500 500 500;112 112 p 556 611 500 556 500 500;113 113 q 556 611 500 556 500 500;114 114 r 333 389 333 444 389 389;" +
        "115 115 s 500 556 389 389 389 389;116 116 t 278 333 278 333 278 278;117 117 u 556 611 500 556 500 556;118 118 v 500 556 500 500 444 444;" +
        "119 119 w 722 778 722 722 667 667;120 120 x 500 556 500 500 444 500;121 121 y 500 556 500 500 444 444;122 122 z 500 500 444 444 389 389;" +
        "123 123 braceleft 334 389 480 394 400 348;124 124 bar 260 280 200 220 275 220;125 125 braceright 334 389 480 394 400 348;" +
        "126 126 asciitilde 584 584 541 520 541 570;128 8364 Euro 556 556 500 500 500 500;130 8218 quotesinglbase 222 278 333 333 333 333;" +
        "131 402 florin 556 556 500 500 500 500;132 8222 quotedblbase 333 500 444 500 556 500;133 8230 ellipsis 1000 1000 1000 1000 889 1000;" +
        "134 8224 dagger 556 556 500 500 500 500;135 8225 daggerdbl 556 556 500 500 500 500;136 710 circumflex 333 333 333 333 333 333;" +
        "137 8240 perthousand 1000 1000 1000 1000 1000 1000;138 352 Scaron 667 667 556 556 500 556;139 8249 guilsinglleft 333 333 333 333 333 333;" +
        "140 338 OE 1000 1000 889 1000 944 944;142 381 Zcaron 611 611 611 667 556 611;145 8216 quoteleft 222 278 333 333 333 333;" +
        "146 8217 quoteright 222 278 333 333 333 333;147 8220 quotedblleft 333 500 444 500 556 500;148 8221 quotedblright 333 500 444 500 556 500;" +
        "149 8226 bullet 350 350 350 350 350 350;150 8211 endash 556 556 500 500 500 500;151 8212 emdash 1000 1000 1000 1000 889 1000;" +
        "152 732 tilde 333 333 333 333 333 333;153 8482 trademark 1000 1000 980 1000 980 1000;154 353 scaron 500 556 389 389 389 389;" +
        "155 8250 guilsinglright 333 333 333 333 333 333;156 339 oe 944 944 722 722 667 722;158 382 zcaron 500 500 444 444 389 389;" +
        "159 376 ydieresis 500 556 500 500 444 444;160 160 space 278 278 250 250 250 250;161 161 exclamdown 333 333 333 333 389 389;" +
        "162 162 cent 556 556 500 500 500 500;163 163 sterling 556 556 500 500 500 500;164 164 currency 556 556 500 500 500 500;" +
        "165 165 yen 556 556 500 500 500 500;166 166 brokenbar 260 280 200 220 275 220;167 167 section 556 556 500 500 500 500;" +
        "168 168 dieresis 333 333 333 333 333 333;169 169 copyright 737 737 760 747 760 747;170 170 ordfeminine 370 370 276 300 276 266;" +
        "171 171 guillemotleft 556 556 500 500 500 500;172 172 logicalnot 584 584 564 570 675 606;173 173 hyphen 333 333 333 333 333 333;" +
        "174 174 registered 737 737 760 747 760 747;175 175 macron 333 333 333 333 333 333;176 176 degree 400 400 400 400 400 400;" +
        "177 177 plusminus 584 584 564 570 675 570;178 178 twosuperior 333 333 300 300 300 300;179 179 threesuperior 333 333 300 300 300 300;" +
        "180 180 acute 333 333 333 333 333 333;181 181 mu 556 611 500 556 500 576;182 182 paragraph 537 556 453 540 523 500;" +
        "183 183 periodcentered 278 278 250 250 250 250;184 184 cedilla 333 333 333 333 333 333;185 185 onesuperior 333 333 300 300 300 300;" +
        "186 186 ordmasculine 365 365 310 330 310 300;187 187 guillemotright 556 556 500 500 500 500;188 188 onequarter 834 834 750 750 750 750;" +
        "189 189 onehalf 834 834 750 750 750 750;190 190 threequarters 834 834 750 750 750 750;191 191 questiondown 611 611 444 500 500 500;" +
        "192 192 Agrave 667 722 722 722 611 667;193 193 Aacute 667 722 722 722 611 667;194 194 Acircumflex 667 722 722 722 611 667;" +
        "195 195 Atilde 667 722 722 722 611 667;196 196 Adieresis 667 722 722 722 611 667;197 197 Aring 667 722 722 722 611 667;" +
        "198 198 AE 1000 1000 889 1000 889 944;199 199 Ccedilla 722 722 667 722 667 667;200 200 Egrave 667 667 611 667 611 667;" +
        "201 201 Eacute 667 667 611 667 611 667;202 202 Ecircumflex 667 667 611 667 611 667;203 203 Edieresis 667 667 611 667 611 667;" +
        "204 204 Igrave 278 278 333 389 333 389;205 205 Iacute 278 278 333 389 333 389;206 206 Icircumflex 278 278 333 389 333 389;" +
        "207 207 Idieresis 278 278 333 389 333 389;208 208 Eth 722 722 722 722 722 722;209 209 Ntilde 722 722 722 722 667 722;" +
        "210 210 Ograve 778 778 722 778 722 722;211 211 Oacute 778 778 722 778 722 722;212 212 Ocircumflex 778 778 722 778 722 722;" +
        "213 213 Otilde 778 778 722 778 722 722;214 214 Odieresis 778 778 722 778 722 722;215 215 multiply 584 584 564 570 675 570;" +
        "216 216 Oslash 778 778 722 778 722 722;217 217 Ugrave 722 722 722 722 722 722;218 218 Uacute 722 722 722 722 722 722;" +
        "219 219 Ucircumflex 722 722 722 722 722 722;220 220 Udieresis 722 722 722 722 722 722;221 221 Yacute 667 667 722 722 556 611;" +
        "222 222 Thorn 667 667 556 611 611 611;223 223 germandbls 611 611 500 556 500 500;224 224 agrave 556 556 444 500 500 500;" +
        "225 225 aacute 556 556 444 500 500 500;226 226 acircumflex 556 556 444 500 500 500;227 227 atilde 556 556 444 500 500 500;" +
        "228 228 adieresis 556 556 444 500 500 500;229 229 aring 556 556 444 500 500 500;230 230 ae 889 889 667 722 667 722;" +
        "231 231 ccedilla 500 556 444 444 444 444;232 232 egrave 556 556 444 444 444 444;233 233 eacute 556 556 444 444 444 444;" +
        "234 234 ecircumflex 556 556 444 444 444 444;235 235 edieresis 556 556 444 444 444 444;236 236 igrave 278 278 278 278 278 278;" +
        "237 237 iacute 278 278 278 278 278 278;238 238 icircumflex 278 278 278 278 278 278;239 239 idieresis 278 278 278 278 278 278;" +
        "240 240 eth 556 611 500 500 500 500;241 241 ntilde 556 611 500 556 500 556;242 242 ograve 556 611 500 500 500 500;" +
        "243 243 oacute 556 611 500 500 500 500;244 244 ocircumflex 556 611 500 500 500 500;245 245 otilde 556 611 500 500 500 500;" +
        "246 246 odieresis 556 611 500 500 500 500;247 247 divide 584 584 564 570 675 570;248 248 oslash 611 611 500 500 500 500;" +
        "249 249 ugrave 556 611 500 556 500 556;250 250 uacute 556 611 500 556 500 556;251 251 ucircumflex 556 611 500 556 500 556;" +
        "252 252 udieresis 556 611 500 556 500 556;253 253 yacute 500 556 500 500 444 444;254 254 thorn 556 611 500 556 500 500;" +
        "255 255 ydieresis 500 556 500 500 444 444"

    /** Codes 128 to 255 of Windows-1252 and Mac Roman, as character numbers. */
    private const val WINDOWS =
        "20ac 81 201a 192 201e 2026 2020 2021 2c6 2030 160 2039 152 8d 17d 8f 90 2018 2019 201c 201d 2022 2013 2014 2dc 2122 161 203a 153 9d 17e 178 a0 a1 a2 " +
        "a3 a4 a5 a6 a7 a8 a9 aa ab ac ad ae af b0 b1 b2 b3 b4 b5 b6 b7 b8 b9 ba bb bc bd be bf c0 c1 c2 c3 c4 c5 c6 c7 c8 c9 ca cb cc cd ce cf d0 d1 d2 d3 d4 " +
        "d5 d6 d7 d8 d9 da db dc dd de df e0 e1 e2 e3 e4 e5 e6 e7 e8 e9 ea eb ec ed ee ef f0 f1 f2 f3 f4 f5 f6 f7 f8 f9 fa fb fc fd fe ff"
    private const val MACINTOSH =
        "c4 c5 c7 c9 d1 d6 dc e1 e0 e2 e4 e3 e5 e7 e9 e8 ea eb ed ec ee ef f1 f3 f2 f4 f6 f5 fa f9 fb fc 2020 b0 a2 a3 a7 2022 b6 df ae a9 2122 b4 a8 2260 c6 " +
        "d8 221e b1 2264 2265 a5 b5 2202 2211 220f 3c0 222b aa ba 3a9 e6 f8 bf a1 ac 221a 192 2248 2206 ab bb 2026 a0 c0 c3 d5 152 153 2013 2014 201c 201d " +
        "2018 2019 f7 25ca ff 178 2044 20ac 2039 203a fb01 fb02 2021 b7 201a 201e 2030 c2 ca c1 cb c8 cd ce cf cc d3 d4 f8ff d2 da db d9 131 2c6 2dc af 2d8 " +
        "2d9 2da b8 2dd 2db 2c7"

    class Glyph(val code: Int, val name: String, val widths: DoubleArray)

    /** By character. */
    val glyphs: Map<Int, Glyph> = DATA.split(";").associate { row ->
        val f = row.split(" ")
        f[1].toInt() to Glyph(f[0].toInt(), f[2], DoubleArray(6) { f[3 + it].toDouble() })
    }

    fun covers(s: String) = s.points().all { it in glyphs }

    private val columns = mapOf("Helvetica" to 0, "Helvetica-Oblique" to 0, "Helvetica-Bold" to 1, "Helvetica-BoldOblique" to 1,
        "Times-Roman" to 2, "Times-Bold" to 3, "Times-Italic" to 4, "Times-BoldItalic" to 5)

    /** Advance in ems; 0 for text the font doesn't have. */
    fun width(s: String, font: String): Double {
        val column = columns[font]
        var w = 0.0
        for (c in s.points()) { val g = glyphs[c] ?: return 0.0; w += if (column == null) 600.0 else g.widths[column] }
        return w / 1000
    }

    /** The standard font closest to a style. */
    fun name(family: FontFamilyKind, bold: Boolean, italic: Boolean): String = when (family) {
        FontFamilyKind.SANS -> listOf("Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique")
        FontFamilyKind.SERIF -> listOf("Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic")
        FontFamilyKind.MONO -> listOf("Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique")
    }[(if (bold) 1 else 0) + (if (italic) 2 else 0)]

    private fun table(high: String): Array<String?> {
        val upper = high.split(" ")
        return Array(256) { if (it < 32) null else if (it < 128) it.toChar().toString() else string(upper[it - 128].toInt(16)) }
    }
    val winAnsi = table(WINDOWS)
    val macRoman = table(MACINTOSH)
    val standard: Array<String?> = Array(256) { if (it < 127) winAnsi[it] else null }.also { t ->
        t[0x27] = "’"; t[0x60] = "‘"
        for ((at, chars) in listOf(
            0xA1 to "¡ ¢ £ ⁄ ¥ ƒ § ¤ ' “ « ‹ › fi fl", 0xB1 to "– † ‡ ·", 0xB6 to "¶ • ‚ „ ” » … ‰", 0xBF to "¿", 0xC1 to "` ´ ˆ ˜ ¯ ˘ ˙ ¨", 0xCA to "˚ ¸",
            0xCD to "˝ ˛ ˇ —", 0xE1 to "Æ", 0xE3 to "ª", 0xE8 to "Ł Ø Œ º", 0xF1 to "æ", 0xF5 to "ı", 0xF8 to "ł ø œ ß",
        )) chars.split(" ").forEachIndexed { i, c -> t[at + i] = c }
    }

    private val accents = mapOf(0x300 to "grave", 0x301 to "acute", 0x302 to "circumflex", 0x303 to "tilde", 0x304 to "macron", 0x306 to "breve", 0x307 to "dotaccent",
        0x308 to "dieresis", 0x30A to "ring", 0x30B to "hungarumlaut", 0x30C to "caron", 0x327 to "cedilla", 0x328 to "ogonek", 0x326 to "commaaccent")

    private val byName: Map<String, String> = HashMap(mapOf(
            "fi" to "fi", "fl" to "fl", "ff" to "ff", "ffi" to "ffi", "ffl" to "ffl", "f_i" to "fi", "f_l" to "fl", "f_f" to "ff", "f_f_i" to "ffi", "f_f_l" to "ffl", "t_t" to "tt", "t_i" to "ti",
            "dotlessi" to "ı", "lslash" to "ł", "Lslash" to "Ł", "hbar" to "ħ", "Hbar" to "Ħ", "eng" to "ŋ", "Eng" to "Ŋ", "minus" to "−", "fraction" to "⁄", "nbspace" to "\u00a0", "nonbreakingspace" to "\u00a0",
            "softhyphen" to "\u00ad", "sfthyphen" to "\u00ad", "rupee" to "₹", "indianrupee" to "₹", "partialdiff" to "∂", "summation" to "∑", "radical" to "√", "infinity" to "∞", "notequal" to "≠",
            "lessequal" to "≤", "greaterequal" to "≥", "approxequal" to "≈", "lozenge" to "◊", "Delta" to "∆", "Omega" to "Ω", "pi" to "π", "middot" to "·", "periodcentered" to "·", "macron" to "¯",
            "hungarumlaut" to "˝", "ogonek" to "˛", "caron" to "ˇ", "breve" to "˘", "dotaccent" to "˙", "ring" to "˚", "circumflex" to "ˆ", "tilde" to "˜", "dotlessj" to "ȷ", "apple" to "\uf8ff",
    )).apply {
        for ((c, g) in glyphs) put(g.name, string(c))
        for (c in 0x100 until 0x250) {
            val s = string(c); val d = Normalizer.normalize(s, Normalizer.Form.NFD).points()
            val accent = (if (d.size == 2) accents[d[1]] else null) ?: continue
            put(string(d[0]) + accent, s)
            if (d[1] == 0x327 || d[1] == 0x326) put(string(d[0]) + "commaaccent", s)
        }
    }

    /** What a glyph name reads as. */
    fun textOfGlyph(name: String): String? {
        byName[name]?.let { return it }
        val dot = name.indexOf('.', 1)
        val base = if (dot > 0) name.substring(0, dot) else name
        byName[base]?.let { return it }
        fun hex(s: String) = s.all { it in '0'..'9' || it in 'A'..'F' }
        if (base.startsWith("uni") && base.length >= 7 && (base.length - 3) % 4 == 0 && hex(base.substring(3)))
            return base.substring(3).chunked(4).map { it.toInt(16).toChar() }.joinToString("")
        if (base.startsWith("u") && base.length in 5..7 && hex(base.substring(1)))
            return base.substring(1).toInt(16).takeIf { Character.isValidCodePoint(it) && it !in 0xD800..0xDFFF }?.let(::string)
        return null
    }
}
