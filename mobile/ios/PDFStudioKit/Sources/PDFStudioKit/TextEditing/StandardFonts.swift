import Foundation

/// The metrics of the standard fonts every PDF reader has, and the encodings of simple fonts.
enum StandardFonts {
    /// code (WinAnsi), character, glyph name, then the width in Helvetica, Helvetica Bold, Times, Times Bold, Times Italic
    /// and Times Bold Italic. The slanted Helvetica is as wide as the upright one, and Courier is 600 throughout.
    static let data = """
    32 32 space 278 278 250 250 250 250;33 33 exclam 278 333 333 333 333 389;34 34 quotedbl 355 474 408 555 420 555;\
    35 35 numbersign 556 556 500 500 500 500;36 36 dollar 556 556 500 500 500 500;37 37 percent 889 889 833 1000 833 833;\
    38 38 ampersand 667 722 778 833 778 778;39 39 quotesingle 191 238 180 278 214 278;\
    40 40 parenleft 333 333 333 333 333 333;41 41 parenright 333 333 333 333 333 333;\
    42 42 asterisk 389 389 500 500 500 500;43 43 plus 584 584 564 570 675 570;44 44 comma 278 278 250 250 250 250;\
    45 45 hyphen 333 333 333 333 333 333;46 46 period 278 278 250 250 250 250;47 47 slash 278 278 278 278 278 278;\
    48 48 zero 556 556 500 500 500 500;49 49 one 556 556 500 500 500 500;50 50 two 556 556 500 500 500 500;\
    51 51 three 556 556 500 500 500 500;52 52 four 556 556 500 500 500 500;53 53 five 556 556 500 500 500 500;\
    54 54 six 556 556 500 500 500 500;55 55 seven 556 556 500 500 500 500;56 56 eight 556 556 500 500 500 500;\
    57 57 nine 556 556 500 500 500 500;58 58 colon 278 333 278 333 333 333;59 59 semicolon 278 333 278 333 333 333;\
    60 60 less 584 584 564 570 675 570;61 61 equal 584 584 564 570 675 570;62 62 greater 584 584 564 570 675 570;\
    63 63 question 556 611 444 500 500 500;64 64 at 1015 975 921 930 920 832;65 65 A 667 722 722 722 611 667;\
    66 66 B 667 722 667 667 611 667;67 67 C 722 722 667 722 667 667;68 68 D 722 722 722 722 722 722;\
    69 69 E 667 667 611 667 611 667;70 70 F 611 611 556 611 611 667;71 71 G 778 778 722 778 722 722;\
    72 72 H 722 722 722 778 722 778;73 73 I 278 278 333 389 333 389;74 74 J 500 556 389 500 444 500;\
    75 75 K 667 722 722 778 667 667;76 76 L 556 611 611 667 556 611;77 77 M 833 833 889 944 833 889;\
    78 78 N 722 722 722 722 667 722;79 79 O 778 778 722 778 722 722;80 80 P 667 667 556 611 611 611;\
    81 81 Q 778 778 722 778 722 722;82 82 R 722 722 667 722 611 667;83 83 S 667 667 556 556 500 556;\
    84 84 T 611 611 611 667 556 611;85 85 U 722 722 722 722 722 722;86 86 V 667 667 722 722 611 667;\
    87 87 W 944 944 944 1000 833 889;88 88 X 667 667 722 722 611 667;89 89 Y 667 667 722 722 556 611;\
    90 90 Z 611 611 611 667 556 611;91 91 bracketleft 278 333 333 333 389 333;92 92 backslash 278 278 278 278 278 278;\
    93 93 bracketright 278 333 333 333 389 333;94 94 asciicircum 469 584 469 581 422 570;\
    95 95 underscore 556 556 500 500 500 500;96 96 grave 333 333 333 333 333 333;97 97 a 556 556 444 500 500 500;\
    98 98 b 556 611 500 556 500 500;99 99 c 500 556 444 444 444 444;100 100 d 556 611 500 556 500 500;\
    101 101 e 556 556 444 444 444 444;102 102 f 278 333 333 333 278 333;103 103 g 556 611 500 500 500 500;\
    104 104 h 556 611 500 556 500 556;105 105 i 222 278 278 278 278 278;106 106 j 222 278 278 333 278 278;\
    107 107 k 500 556 500 556 444 500;108 108 l 222 278 278 278 278 278;109 109 m 833 889 778 833 722 778;\
    110 110 n 556 611 500 556 500 556;111 111 o 556 611 500 500 500 500;112 112 p 556 611 500 556 500 500;\
    113 113 q 556 611 500 556 500 500;114 114 r 333 389 333 444 389 389;115 115 s 500 556 389 389 389 389;\
    116 116 t 278 333 278 333 278 278;117 117 u 556 611 500 556 500 556;118 118 v 500 556 500 500 444 444;\
    119 119 w 722 778 722 722 667 667;120 120 x 500 556 500 500 444 500;121 121 y 500 556 500 500 444 444;\
    122 122 z 500 500 444 444 389 389;123 123 braceleft 334 389 480 394 400 348;124 124 bar 260 280 200 220 275 220;\
    125 125 braceright 334 389 480 394 400 348;126 126 asciitilde 584 584 541 520 541 570;\
    128 8364 Euro 556 556 500 500 500 500;130 8218 quotesinglbase 222 278 333 333 333 333;\
    131 402 florin 556 556 500 500 500 500;132 8222 quotedblbase 333 500 444 500 556 500;\
    133 8230 ellipsis 1000 1000 1000 1000 889 1000;134 8224 dagger 556 556 500 500 500 500;\
    135 8225 daggerdbl 556 556 500 500 500 500;136 710 circumflex 333 333 333 333 333 333;\
    137 8240 perthousand 1000 1000 1000 1000 1000 1000;138 352 Scaron 667 667 556 556 500 556;\
    139 8249 guilsinglleft 333 333 333 333 333 333;140 338 OE 1000 1000 889 1000 944 944;\
    142 381 Zcaron 611 611 611 667 556 611;145 8216 quoteleft 222 278 333 333 333 333;\
    146 8217 quoteright 222 278 333 333 333 333;147 8220 quotedblleft 333 500 444 500 556 500;\
    148 8221 quotedblright 333 500 444 500 556 500;149 8226 bullet 350 350 350 350 350 350;\
    150 8211 endash 556 556 500 500 500 500;151 8212 emdash 1000 1000 1000 1000 889 1000;\
    152 732 tilde 333 333 333 333 333 333;153 8482 trademark 1000 1000 980 1000 980 1000;\
    154 353 scaron 500 556 389 389 389 389;155 8250 guilsinglright 333 333 333 333 333 333;\
    156 339 oe 944 944 722 722 667 722;158 382 zcaron 500 500 444 444 389 389;159 376 ydieresis 500 556 500 500 444 444;\
    160 160 space 278 278 250 250 250 250;161 161 exclamdown 333 333 333 333 389 389;162 162 cent 556 556 500 500 500 500;\
    163 163 sterling 556 556 500 500 500 500;164 164 currency 556 556 500 500 500 500;165 165 yen 556 556 500 500 500 500;\
    166 166 brokenbar 260 280 200 220 275 220;167 167 section 556 556 500 500 500 500;\
    168 168 dieresis 333 333 333 333 333 333;169 169 copyright 737 737 760 747 760 747;\
    170 170 ordfeminine 370 370 276 300 276 266;171 171 guillemotleft 556 556 500 500 500 500;\
    172 172 logicalnot 584 584 564 570 675 606;173 173 hyphen 333 333 333 333 333 333;\
    174 174 registered 737 737 760 747 760 747;175 175 macron 333 333 333 333 333 333;\
    176 176 degree 400 400 400 400 400 400;177 177 plusminus 584 584 564 570 675 570;\
    178 178 twosuperior 333 333 300 300 300 300;179 179 threesuperior 333 333 300 300 300 300;\
    180 180 acute 333 333 333 333 333 333;181 181 mu 556 611 500 556 500 576;182 182 paragraph 537 556 453 540 523 500;\
    183 183 periodcentered 278 278 250 250 250 250;184 184 cedilla 333 333 333 333 333 333;\
    185 185 onesuperior 333 333 300 300 300 300;186 186 ordmasculine 365 365 310 330 310 300;\
    187 187 guillemotright 556 556 500 500 500 500;188 188 onequarter 834 834 750 750 750 750;\
    189 189 onehalf 834 834 750 750 750 750;190 190 threequarters 834 834 750 750 750 750;\
    191 191 questiondown 611 611 444 500 500 500;192 192 Agrave 667 722 722 722 611 667;\
    193 193 Aacute 667 722 722 722 611 667;194 194 Acircumflex 667 722 722 722 611 667;\
    195 195 Atilde 667 722 722 722 611 667;196 196 Adieresis 667 722 722 722 611 667;\
    197 197 Aring 667 722 722 722 611 667;198 198 AE 1000 1000 889 1000 889 944;199 199 Ccedilla 722 722 667 722 667 667;\
    200 200 Egrave 667 667 611 667 611 667;201 201 Eacute 667 667 611 667 611 667;\
    202 202 Ecircumflex 667 667 611 667 611 667;203 203 Edieresis 667 667 611 667 611 667;\
    204 204 Igrave 278 278 333 389 333 389;205 205 Iacute 278 278 333 389 333 389;\
    206 206 Icircumflex 278 278 333 389 333 389;207 207 Idieresis 278 278 333 389 333 389;\
    208 208 Eth 722 722 722 722 722 722;209 209 Ntilde 722 722 722 722 667 722;210 210 Ograve 778 778 722 778 722 722;\
    211 211 Oacute 778 778 722 778 722 722;212 212 Ocircumflex 778 778 722 778 722 722;\
    213 213 Otilde 778 778 722 778 722 722;214 214 Odieresis 778 778 722 778 722 722;\
    215 215 multiply 584 584 564 570 675 570;216 216 Oslash 778 778 722 778 722 722;\
    217 217 Ugrave 722 722 722 722 722 722;218 218 Uacute 722 722 722 722 722 722;\
    219 219 Ucircumflex 722 722 722 722 722 722;220 220 Udieresis 722 722 722 722 722 722;\
    221 221 Yacute 667 667 722 722 556 611;222 222 Thorn 667 667 556 611 611 611;\
    223 223 germandbls 611 611 500 556 500 500;224 224 agrave 556 556 444 500 500 500;\
    225 225 aacute 556 556 444 500 500 500;226 226 acircumflex 556 556 444 500 500 500;\
    227 227 atilde 556 556 444 500 500 500;228 228 adieresis 556 556 444 500 500 500;\
    229 229 aring 556 556 444 500 500 500;230 230 ae 889 889 667 722 667 722;231 231 ccedilla 500 556 444 444 444 444;\
    232 232 egrave 556 556 444 444 444 444;233 233 eacute 556 556 444 444 444 444;\
    234 234 ecircumflex 556 556 444 444 444 444;235 235 edieresis 556 556 444 444 444 444;\
    236 236 igrave 278 278 278 278 278 278;237 237 iacute 278 278 278 278 278 278;\
    238 238 icircumflex 278 278 278 278 278 278;239 239 idieresis 278 278 278 278 278 278;\
    240 240 eth 556 611 500 500 500 500;241 241 ntilde 556 611 500 556 500 556;242 242 ograve 556 611 500 500 500 500;\
    243 243 oacute 556 611 500 500 500 500;244 244 ocircumflex 556 611 500 500 500 500;\
    245 245 otilde 556 611 500 500 500 500;246 246 odieresis 556 611 500 500 500 500;\
    247 247 divide 584 584 564 570 675 570;248 248 oslash 611 611 500 500 500 500;249 249 ugrave 556 611 500 556 500 556;\
    250 250 uacute 556 611 500 556 500 556;251 251 ucircumflex 556 611 500 556 500 556;\
    252 252 udieresis 556 611 500 556 500 556;253 253 yacute 500 556 500 500 444 444;\
    254 254 thorn 556 611 500 556 500 500;255 255 ydieresis 500 556 500 500 444 444
    """

    /// Codes 128 to 255 of Windows-1252 and Mac Roman, as character numbers.
    static let windows = """
    20ac 81 201a 192 201e 2026 2020 2021 2c6 2030 160 2039 152 8d 17d 8f 90 2018 2019 201c 201d 2022 2013 2014 2dc 2122 \
    161 203a 153 9d 17e 178 a0 a1 a2 a3 a4 a5 a6 a7 a8 a9 aa ab ac ad ae af b0 b1 b2 b3 b4 b5 b6 b7 b8 b9 ba bb bc bd be \
    bf c0 c1 c2 c3 c4 c5 c6 c7 c8 c9 ca cb cc cd ce cf d0 d1 d2 d3 d4 d5 d6 d7 d8 d9 da db dc dd de df e0 e1 e2 e3 e4 e5 \
    e6 e7 e8 e9 ea eb ec ed ee ef f0 f1 f2 f3 f4 f5 f6 f7 f8 f9 fa fb fc fd fe ff
    """
    static let macintosh = """
    c4 c5 c7 c9 d1 d6 dc e1 e0 e2 e4 e3 e5 e7 e9 e8 ea eb ed ec ee ef f1 f3 f2 f4 f6 f5 fa f9 fb fc 2020 b0 a2 a3 a7 2022 \
    b6 df ae a9 2122 b4 a8 2260 c6 d8 221e b1 2264 2265 a5 b5 2202 2211 220f 3c0 222b aa ba 3a9 e6 f8 bf a1 ac 221a 192 \
    2248 2206 ab bb 2026 a0 c0 c3 d5 152 153 2013 2014 201c 201d 2018 2019 f7 25ca ff 178 2044 20ac 2039 203a fb01 fb02 \
    2021 b7 201a 201e 2030 c2 ca c1 cb c8 cd ce cf cc d3 d4 f8ff d2 da db d9 131 2c6 2dc af 2d8 2d9 2da b8 2dd 2db 2c7
    """

    struct Glyph { let code: UInt8; let name: String; let widths: [Double] }

    /// By character.
    static let glyphs: [UInt32: Glyph] = {
        var out: [UInt32: Glyph] = [:]
        for row in data.split(separator: ";") {
            let f = row.split(separator: " ")
            out[UInt32(f[1])!] = Glyph(code: UInt8(f[0])!, name: String(f[2]), widths: f[3...].map { Double($0)! })
        }
        return out
    }()

    static func covers(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { glyphs[$0.value] != nil } }

    /// Advance in ems; 0 for text the font doesn't have.
    static func width(_ s: String, in font: String) -> Double {
        let column = ["Helvetica": 0, "Helvetica-Oblique": 0, "Helvetica-Bold": 1, "Helvetica-BoldOblique": 1,
                      "Times-Roman": 2, "Times-Bold": 3, "Times-Italic": 4, "Times-BoldItalic": 5][font]
        var w = 0.0
        for c in s.unicodeScalars {
            guard let g = glyphs[c.value] else { return 0 }
            w += column.map { g.widths[$0] } ?? 600
        }
        return w / 1000
    }

    /// The standard font closest to a style.
    static func name(family: FontFamilyKind, bold: Bool, italic: Bool) -> String {
        switch family {
        case .sans: ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Helvetica-BoldOblique"][(bold ? 1 : 0) + (italic ? 2 : 0)]
        case .serif: ["Times-Roman", "Times-Bold", "Times-Italic", "Times-BoldItalic"][(bold ? 1 : 0) + (italic ? 2 : 0)]
        case .mono: ["Courier", "Courier-Bold", "Courier-Oblique", "Courier-BoldOblique"][(bold ? 1 : 0) + (italic ? 2 : 0)]
        }
    }

    typealias Table = [String?]
    private static func table(_ high: String) -> Table {
        (0..<128).map { $0 < 32 ? nil : String(Unicode.Scalar(UInt8($0))) } + high.split(separator: " ").map { String(Unicode.Scalar(UInt32($0, radix: 16)!)!) }
    }
    static let winAnsi = table(windows)
    static let macRoman = table(macintosh)
    static let standard: Table = {
        var t: Table = winAnsi.enumerated().map { $0.offset < 127 ? $0.element : nil }
        t[0x27] = "’"
        t[0x60] = "‘"
        let high: [(Int, [String])] = [
            (0xA1, ["¡", "¢", "£", "⁄", "¥", "ƒ", "§", "¤", "'", "“", "«", "‹", "›", "fi", "fl"]), (0xB1, ["–", "†", "‡", "·"]),
            (0xB6, ["¶", "•", "‚", "„", "”", "»", "…", "‰"]), (0xBF, ["¿"]), (0xC1, ["`", "´", "ˆ", "˜", "¯", "˘", "˙", "¨"]), (0xCA, ["˚", "¸"]),
            (0xCD, ["˝", "˛", "ˇ", "—"]), (0xE1, ["Æ"]), (0xE3, ["ª"]), (0xE8, ["Ł", "Ø", "Œ", "º"]), (0xF1, ["æ"]), (0xF5, ["ı"]), (0xF8, ["ł", "ø", "œ", "ß"]),
        ]
        for (at, chars) in high { for (i, c) in chars.enumerated() { t[at + i] = c } }
        return t
    }()

    // MARK: Glyph names

    private static let extra: [String: String] = [
        "fi": "fi", "fl": "fl", "ff": "ff", "ffi": "ffi", "ffl": "ffl", "f_i": "fi", "f_l": "fl", "f_f": "ff", "f_f_i": "ffi", "f_f_l": "ffl", "t_t": "tt", "t_i": "ti",
        "dotlessi": "ı", "lslash": "ł", "Lslash": "Ł", "hbar": "ħ", "Hbar": "Ħ", "eng": "ŋ", "Eng": "Ŋ", "minus": "−", "fraction": "⁄", "nbspace": "\u{a0}", "nonbreakingspace": "\u{a0}",
        "softhyphen": "\u{ad}", "sfthyphen": "\u{ad}", "rupee": "₹", "indianrupee": "₹", "partialdiff": "∂", "summation": "∑", "radical": "√", "infinity": "∞", "notequal": "≠",
        "lessequal": "≤", "greaterequal": "≥", "approxequal": "≈", "lozenge": "◊", "Delta": "∆", "Omega": "Ω", "pi": "π", "middot": "·", "periodcentered": "·", "macron": "¯",
        "hungarumlaut": "˝", "ogonek": "˛", "caron": "ˇ", "breve": "˘", "dotaccent": "˙", "ring": "˚", "circumflex": "ˆ", "tilde": "˜", "dotlessj": "ȷ", "apple": "\u{f8ff}",
    ]
    private static let accents: [UInt32: String] = [
        0x300: "grave", 0x301: "acute", 0x302: "circumflex", 0x303: "tilde", 0x304: "macron", 0x306: "breve", 0x307: "dotaccent", 0x308: "dieresis",
        0x30A: "ring", 0x30B: "hungarumlaut", 0x30C: "caron", 0x327: "cedilla", 0x328: "ogonek", 0x326: "commaaccent",
    ]
    private static let byName: [String: String] = {
        var out = extra
        // two characters share a name (hyphen, space): the last one counts, as on the web
        for (c, g) in glyphs.sorted(by: { $0.key < $1.key }) { out[g.name] = String(Unicode.Scalar(c)!) }
        for c in UInt32(0x100)..<0x250 {
            let s = String(Unicode.Scalar(c)!), d = Array(s.decomposedStringWithCanonicalMapping.unicodeScalars)
            guard d.count == 2, let accent = accents[d[1].value] else { continue }
            out[String(d[0]) + accent] = s
            if d[1].value == 0x327 || d[1].value == 0x326 { out[String(d[0]) + "commaaccent"] = s }
        }
        return out
    }()

    /// What a glyph name reads as.
    static func text(ofGlyph name: String) -> String? {
        if let known = byName[name] { return known }
        var base = name
        if let dot = name.dropFirst().firstIndex(of: ".") { base = String(name[..<dot]) }
        if let known = byName[base] { return known }
        let isHex = { (s: Substring) in s.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) } }
        if base.hasPrefix("uni"), base.count >= 7, (base.count - 3) % 4 == 0, isHex(base.dropFirst(3)) {
            let h = Array(base.dropFirst(3))
            return String(decoding: stride(from: 0, to: h.count, by: 4).map { UInt16(String(h[$0..<$0 + 4]), radix: 16)! }, as: UTF16.self)
        }
        if base.hasPrefix("u"), (5...7).contains(base.count), isHex(base.dropFirst()), let v = UInt32(base.dropFirst(), radix: 16) {
            return Unicode.Scalar(v).map { String($0) }
        }
        return nil
    }
}
