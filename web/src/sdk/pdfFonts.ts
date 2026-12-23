/**
 * What a font in a PDF says about its character codes: what each reads as, how wide it is, and which code writes a
 * given character. Used to edit existing text; drawing is pdf.js's job.
 */
import { decodePDFRawStream, PDFArray, PDFDict, PDFName, PDFNumber, PDFRawStream, PDFStream, StandardFontEmbedder, StandardFonts } from 'pdf-lib';
import type { PDFContext } from 'pdf-lib';

export type Family = 'sans' | 'serif' | 'mono';

export interface FontInfo {
  dict: PDFDict;
  /** without the subset tag */
  name: string;
  bytesPerCode: 1 | 2;
  bold: boolean;
  italic: boolean;
  family: Family;
  /** why text in this font can't be edited, if so */
  unsupported?: string;
  /** the file doesn't say what the codes mean; they are taken for plain letters */
  guessed?: boolean;
  /** what a code reads as; null when the file doesn't say */
  text(code: number): string | null;
  /** advance in ems */
  width(code: number): number;
  /** codes that write `ch`, the best first. The font may still lack the glyph: see `complete`. */
  codes(ch: string): number[];
  /** every code of the encoding can be drawn; otherwise only codes the document already uses are certain */
  complete: boolean;
}

const n = PDFName.of;

export function streamBytes(s: PDFStream): Uint8Array {
  return s instanceof PDFRawStream ? decodePDFRawStream(s).decode() : s.getContents();
}

// ---- glyph names

const ACCENTS: Record<string, string> = {
  '\u0300': 'grave', '\u0301': 'acute', '\u0302': 'circumflex', '\u0303': 'tilde', '\u0304': 'macron', '\u0306': 'breve', '\u0307': 'dotaccent',
  '\u0308': 'dieresis', '\u030a': 'ring', '\u030b': 'hungarumlaut', '\u030c': 'caron', '\u0327': 'cedilla', '\u0328': 'ogonek', '\u0326': 'commaaccent',
};
const EXTRA: Record<string, string> = {
  fi: 'fi', fl: 'fl', ff: 'ff', ffi: 'ffi', ffl: 'ffl', f_i: 'fi', f_l: 'fl', f_f: 'ff', f_f_i: 'ffi', f_f_l: 'ffl', t_t: 'tt', t_i: 'ti',
  dotlessi: 'ı', lslash: 'ł', Lslash: 'Ł', hbar: 'ħ', Hbar: 'Ħ', eng: 'ŋ', Eng: 'Ŋ', minus: '−', fraction: '⁄', nbspace: '\u00a0', nonbreakingspace: '\u00a0',
  softhyphen: '\u00ad', sfthyphen: '\u00ad', rupee: '₹', indianrupee: '₹', partialdiff: '∂', summation: '∑', radical: '√', infinity: '∞', notequal: '≠',
  lessequal: '≤', greaterequal: '≥', approxequal: '≈', lozenge: '◊', Delta: '∆', Omega: 'Ω', pi: 'π', middot: '·', periodcentered: '·', macron: '¯',
  hungarumlaut: '˝', ogonek: '˛', caron: 'ˇ', breve: '˘', dotaccent: '˙', ring: '˚', circumflex: 'ˆ', tilde: '˜', dotlessj: 'ȷ', apple: '\uf8ff',
};

let helvetica: StandardFontEmbedder | undefined;
const standard = () => (helvetica ??= StandardFontEmbedder.for(StandardFonts.Helvetica as never));

/** Every character is one that the standard text fonts have (Western European, with curly quotes, dashes and the like). */
export function isStandardText(s: string): boolean {
  const { supportedCodePoints } = standard().encoding;
  return Array.from(s).every((c) => supportedCodePoints.includes(c.codePointAt(0)!));
}

let glyphNames: Map<string, string> | undefined;
function glyphText(name: string): string | null {
  if (!glyphNames) {
    glyphNames = new Map(Object.entries(EXTRA));
    const enc = standard().encoding;
    for (const cp of enc.supportedCodePoints) glyphNames.set(enc.encodeUnicodeCodePoint(cp).name, String.fromCodePoint(cp));
    for (let cp = 0x100; cp < 0x250; cp++) {
      const d = String.fromCharCode(cp).normalize('NFD');
      if (d.length !== 2 || !ACCENTS[d[1]]) continue;
      glyphNames.set(d[0] + ACCENTS[d[1]], String.fromCharCode(cp));
      if (d[1] === '\u0327' || d[1] === '\u0326') glyphNames.set(`${d[0]}commaaccent`, String.fromCharCode(cp));
    }
  }
  const base = name.replace(/(.)\..*$/, '$1');
  const known = glyphNames.get(name) ?? glyphNames.get(base);
  if (known) return known;
  const uni = /^uni((?:[0-9A-F]{4})+)$/.exec(base);
  if (uni) return String.fromCharCode(...uni[1].match(/.{4}/g)!.map((h) => parseInt(h, 16)));
  const u = /^u([0-9A-F]{4,6})$/.exec(base);
  return u && parseInt(u[1], 16) <= 0x10ffff ? String.fromCodePoint(parseInt(u[1], 16)) : null;
}

const decoded = (label: string): (string | null)[] => {
  const d = new TextDecoder(label);
  return Array.from({ length: 256 }, (_, i) => (i < 32 ? null : d.decode(new Uint8Array([i]))));
};
let tables: { win: (string | null)[]; mac: (string | null)[]; std: (string | null)[] } | undefined;
function encodings() {
  if (tables) return tables;
  const win = decoded('windows-1252'), mac = decoded('macintosh');
  const std: (string | null)[] = win.map((c, i) => (i < 127 ? c : null));
  std[0x27] = '’';
  std[0x60] = '‘';
  const high: [number, string][] = [
    [0xa1, '¡¢£⁄¥ƒ§¤\'“«‹›ﬁﬂ'], [0xb1, '–†‡·'], [0xb6, '¶•‚„”»…‰'], [0xbf, '¿'], [0xc1, '`´ˆ˜¯˘˙¨'], [0xca, '˚¸'], [0xcd, '˝˛ˇ—'],
    [0xe1, 'Æ'], [0xe3, 'ª'], [0xe8, 'ŁØŒº'], [0xf1, 'æ'], [0xf5, 'ı'], [0xf8, 'łøœß'],
  ];
  for (const [at, chars] of high) Array.from(chars).forEach((c, i) => { std[at + i] = c === 'ﬁ' ? 'fi' : c === 'ﬂ' ? 'fl' : c; });
  tables = { win, mac, std };
  return tables;
}

// ---- CMaps

const latin1 = (b: Uint8Array) => { let s = ''; for (const c of b) s += String.fromCharCode(c); return s; };
const utf16 = (h: string) => {
  const s = h.replace(/\s/g, '');
  let out = '';
  for (let i = 0; i + 3 < s.length; i += 4) out += String.fromCharCode(parseInt(s.slice(i, i + 4), 16));
  return s.length === 2 ? String.fromCharCode(parseInt(s, 16)) : out;
};

/** Code to text, from a ToUnicode CMap. */
export function parseToUnicode(b: Uint8Array): Map<number, string> {
  const src = latin1(b), map = new Map<number, string>();
  for (const m of src.matchAll(/beginbfchar([\s\S]*?)endbfchar/g))
    for (const e of m[1].matchAll(/<([^>]*)>\s*<([^>]*)>/g)) map.set(parseInt(e[1].replace(/\s/g, ''), 16), utf16(e[2]));
  for (const m of src.matchAll(/beginbfrange([\s\S]*?)endbfrange/g)) {
    for (const e of m[1].matchAll(/<([^>]*)>\s*<([^>]*)>\s*(?:<([^>]*)>|\[([^\]]*)\])/g)) {
      const from = parseInt(e[1].replace(/\s/g, ''), 16), to = Math.min(parseInt(e[2].replace(/\s/g, ''), 16), from + 0xffff);
      if (e[4] !== undefined) [...e[4].matchAll(/<([^>]*)>/g)].forEach((x, i) => { if (from + i <= to) map.set(from + i, utf16(x[1])); });
      else {
        const first = utf16(e[3]);
        if (!first) continue;
        const last = first.charCodeAt(first.length - 1);
        for (let c = from; c <= to; c++) map.set(c, first.slice(0, -1) + String.fromCharCode(last + c - from));
      }
    }
  }
  return map;
}

// ---- fonts

const num = (d: PDFDict | undefined, key: string) => {
  const v = d?.lookup(n(key));
  return v instanceof PDFNumber ? v.asNumber() : undefined;
};
const nameOf = (d: PDFDict, key: string) => {
  const v = d.lookup(n(key));
  return v instanceof PDFName ? v.decodeText() : undefined;
};

/** The standard font (one of the 14 every reader has) closest to a style. */
export function standardFontFor(f: { bold: boolean; italic: boolean; family: Family }): StandardFonts {
  const k = (f.bold ? 'B' : '') + (f.italic ? 'I' : '');
  if (f.family === 'serif') return ({ '': StandardFonts.TimesRoman, B: StandardFonts.TimesRomanBold, I: StandardFonts.TimesRomanItalic, BI: StandardFonts.TimesRomanBoldItalic } as Record<string, StandardFonts>)[k];
  if (f.family === 'mono') return ({ '': StandardFonts.Courier, B: StandardFonts.CourierBold, I: StandardFonts.CourierOblique, BI: StandardFonts.CourierBoldOblique } as Record<string, StandardFonts>)[k];
  return ({ '': StandardFonts.Helvetica, B: StandardFonts.HelveticaBold, I: StandardFonts.HelveticaOblique, BI: StandardFonts.HelveticaBoldOblique } as Record<string, StandardFonts>)[k];
}

export function readFont(ctx: PDFContext, dict: PDFDict): FontInfo {
  const subtype = nameOf(dict, 'Subtype');
  const base = nameOf(dict, 'BaseFont') ?? '';
  const name = base.replace(/^[A-Z]{6}\+/, '');
  const kids = dict.lookup(n('DescendantFonts'));
  const cid = subtype === 'Type0' && kids instanceof PDFArray ? (kids.lookup(0) as PDFDict) : undefined;
  const desc = (cid ?? dict).lookup(n('FontDescriptor'));
  const fd = desc instanceof PDFDict ? desc : undefined;
  const flags = num(fd, 'Flags') ?? 0;
  const family: Family = /cour|mono|consol|menlo|typewriter/i.test(name) || flags & 1 ? 'mono'
    : /arial|helv|sans|verdana|tahoma|calibri|roboto|segoe|inter|open/i.test(name) ? 'sans'
      : /times|serif|roman|georgia|garamond|cambria|palat|book|minion|cmr|cmb|cmti|lmroman/i.test(name) || flags & 2 ? 'serif' : 'sans';
  const info: Pick<FontInfo, 'dict' | 'name' | 'bold' | 'italic' | 'family'> = {
    dict, name, family,
    // Apple's system font has its weight at the end of the name (24E0000 is 590)
    bold: /bold|black|heavy|semibold|demi|cmbx|_wght(?:2[4-9a-f]|[3-9a-f][0-9a-f])[0-9a-f]0000/i.test(name) || (num(fd, 'StemV') ?? 0) >= 140 || !!(flags & 0x40000),
    italic: /ital|obli|cmti/i.test(name) || !!(flags & 0x40),
  };
  const tu = dict.lookup(n('ToUnicode'));
  let toUnicode = new Map<number, string>();
  try { if (tu instanceof PDFStream) toUnicode = parseToUnicode(streamBytes(tu)); } catch { /* unreadable: as if there was none */ }
  const reverse = (texts: Iterable<[number, string]>) => {
    const r = new Map<string, number[]>();
    for (const [code, s] of texts) { const l = r.get(s); if (l) l.push(code); else r.set(s, [code]); }
    return (ch: string) => r.get(ch) ?? [];
  };

  if (cid) {
    const enc = nameOf(dict, 'Encoding');
    const widths = new Map<number, number>();
    const w = cid.lookup(n('W'));
    if (w instanceof PDFArray) {
      for (let i = 0; i < w.size();) {
        const first = (w.lookup(i) as PDFNumber).asNumber(), second = w.lookup(i + 1);
        if (second instanceof PDFArray) {
          for (let j = 0; j < second.size(); j++) widths.set(first + j, (second.lookup(j) as PDFNumber).asNumber() / 1000);
          i += 2;
        } else {
          const to = Math.min((second as PDFNumber).asNumber(), first + 0xffff), v = (w.lookup(i + 2) as PDFNumber).asNumber() / 1000;
          for (let c = first; c <= to; c++) widths.set(c, v);
          i += 3;
        }
      }
    }
    const dw = (num(cid, 'DW') ?? 1000) / 1000;
    return {
      ...info, bytesPerCode: 2, complete: false,
      unsupported: enc !== 'Identity-H' ? 'encoding' : !toUnicode.size ? 'no-text' : undefined,
      text: (c) => toUnicode.get(c) || null,
      width: (c) => widths.get(c) ?? dw,
      codes: reverse(toUnicode),
    };
  }

  // simple fonts: one byte per character
  const { win, mac, std } = encodings();
  const embedded = !!fd && ['FontFile', 'FontFile2', 'FontFile3'].some((k) => fd.has(n(k)));
  const encObj = dict.lookup(n('Encoding'));
  const named = encObj instanceof PDFName ? encObj.decodeText() : encObj instanceof PDFDict ? nameOf(encObj, 'BaseEncoding') : undefined;
  const symbolic = /^(symbol|zapfdingbats|wingdings|webdings)/i.test(name);
  // without /Encoding an embedded font uses its own. As in pdf.js the codes are then taken for plain letters, unless
  // it is a font of symbols; a line that reads as nonsense is not offered for editing.
  const own = !named && (symbolic || subtype === 'Type3' || (embedded && !!(flags & 4)));
  const table: (string | null)[] = symbolic || (own && subtype === 'Type3') ? new Array(256).fill(null)
    : [...(named === 'WinAnsiEncoding' ? win : named === 'MacRomanEncoding' ? mac : subtype === 'TrueType' ? (own ? mac : win) : std)];
  if (encObj instanceof PDFDict) {
    const diff = encObj.lookup(n('Differences'));
    if (diff instanceof PDFArray) {
      let c = 0;
      for (const v of diff.asArray()) {
        const x = ctx.lookup(v);
        if (x instanceof PDFNumber) c = x.asNumber();
        else if (x instanceof PDFName) table[c++ & 255] = glyphText(x.decodeText());
      }
    }
  }
  const text = (c: number) => toUnicode.get(c) || table[c] || null;
  const first = num(dict, 'FirstChar') ?? 0;
  const wa = dict.lookup(n('Widths'));
  const matrix = dict.lookup(n('FontMatrix'));
  const unit = subtype === 'Type3' && matrix instanceof PDFArray ? Math.abs((matrix.lookup(0) as PDFNumber).asNumber()) : 0.001;
  let width: (c: number) => number;
  if (wa instanceof PDFArray) {
    const missing = num(fd, 'MissingWidth') ?? 0;
    width = (c) => {
      const v = c >= first && c - first < wa.size() ? wa.lookup(c - first) : undefined;
      return (v instanceof PDFNumber ? v.asNumber() : missing) * unit;
    };
  } else {
    const std14 = StandardFontEmbedder.for(standardFontFor(info) as never);
    width = (c) => { try { return std14.widthOfTextAtSize(text(c) ?? '', 1); } catch { return 0; } };
  }
  const all: [number, string][] = [];
  for (let c = 0; c < 256; c++) { const s = text(c); if (s) all.push([c, s]); }
  return {
    ...info, bytesPerCode: 1, guessed: own && !toUnicode.size, text, width, codes: reverse(all),
    unsupported: all.length ? undefined : 'no-text',
    complete: subtype !== 'Type3' && base === name && !own,
  };
}
