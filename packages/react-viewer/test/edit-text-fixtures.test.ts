/**
 * mobile/shared/edit-text.json: PDFs, the lines the web engine finds in them and the page content it writes for some edits.
 * mobile/shared/edit-paragraph.json: the same for whole paragraphs, with changes of size, colour and font.
 * The iOS and Android suites run the same file, so the three engines can't drift apart.
 *
 * After an intended change of the engine: UPDATE_FIXTURES=1 npx vitest run test/edit-text-fixtures.test.ts
 * To compare the engines on your own files: EDIT_TEXT_CORPUS=/folder/with/pdfs, which writes edit-text-corpus.json and edit-paragraph-corpus.json there.
 */
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFStream, StandardFonts } from 'pdf-lib';
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateSync } from 'node:zlib';
import { expect, it } from 'vitest';
import { TextEditSession } from '../../../web/src/sdk/editText';
import type { EditTextError, TextLook } from '../../../web/src/sdk/editText';
import { streamBytes } from '../../../web/src/sdk/pdfFonts';

const n = PDFName.of;
const latin = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0));
const text = (b: Uint8Array) => { let s = ''; for (const c of b) s += String.fromCharCode(c); return s; };
const file = join(dirname(fileURLToPath(import.meta.url)), '../../../mobile/shared/edit-text.json');

type Setup = (doc: PDFDocument, res: PDFDict) => void;
interface Source { name: string; content: string; more?: Setup; objectStreams?: boolean; edits: [string, string][] }

const font = (name: string, entries: (doc: PDFDocument) => Record<string, unknown>): Setup => (doc, res) =>
  (res.lookup(n('Font')) as PDFDict).set(n(name), doc.context.register(doc.context.obj({ Type: 'Font', ...entries(doc) } as never)));
const stream = (doc: PDFDocument, s: string, dict = {}) => doc.context.register(doc.context.stream(latin(s), dict));
const ascii85 = (b: Uint8Array) => {
  let out = '';
  for (let i = 0; i < b.length; i += 4) {
    const k = Math.min(4, b.length - i);
    let v = 0;
    for (let j = 0; j < 4; j++) v = v * 256 + (b[i + j] ?? 0);
    if (!v && k === 4) { out += 'z'; continue; }
    const d: string[] = [];
    for (let j = 0; j < 5; j++) { d.unshift(String.fromCharCode(33 + (v % 85))); v = Math.floor(v / 85); }
    out += d.join('').slice(0, k + 1);
  }
  return `${out}~>`;
};

const LONG = 'This line nearly fills the whole width of the small page here';
const SOURCES: Source[] = [
  { name: 'pieces, columns and kerning', content: 'BT /F1 12 Tf 50 200 Td (Total ) Tj /F2 12 Tf (due) Tj ET BT /F1 12 Tf 200 200 Td (Paid) Tj ET BT /F1 12 Tf 50 180 Td [(He) 20 (llo) -400 (you)] TJ ET',
    edits: [['Total due', 'Total owed'], ['Hello you', 'Hello to you'], ['Hello you', 'Hollow you'], ['Paid', '']] },
  { name: 'line spacing operators', content: 'BT /F1 12 Tf 14 TL 50 200 Td (First) Tj (Next) \' 3 1 (Spaced out) " T* (Last one) Tj ET', edits: [['Next', 'Nest'], ['Spaced out', 'Spaced in'], ['First', 'Fourth']] },
  { name: 'spacing, scaling and rise', content: 'BT /F1 11 Tf 0.4 Tc 2 Tw 90 Tz 3 Ts 1 0 0 rg 50 200 Td (Rent 17,000 per month) Tj ET BT 0 Tc 0 Tw 100 Tz 0 Ts 0.2 0.4 0 0.1 k /F2 9.5 Tf 50 180 Td (Other) Tj ET',
    edits: [['Rent 17,000 per month', 'Rent 9 per month'], ['Rent 17,000 per month', 'Rent 17,000 each month'], ['Other', 'Others']] },
  { name: 'turned and scaled text', content: 'q 2 0 0 2 10 10 cm BT /F1 6 Tf 0 1 -1 0 50 25 Tm (Side note) Tj ET Q BT /F1 1 Tf 12 0 3 12 150 150 Tm (Slanted) Tj ET q 1 0 0 -1 0 300 cm BT /F1 -12 Tf -1 0 0 1 150 250 Tm (Flipped) Tj ET Q',
    edits: [['Side note', 'Side notes'], ['Slanted', 'Slated'], ['Flipped', 'Flip']] },
  { name: 'narrowed and too long', content: `BT /F1 12 Tf 40 200 Td (${LONG}) Tj ET BT /F1 12 Tf 40 150 Td (Amount) Tj 60 0 Td (Paid) Tj ET`,
    edits: [[LONG, 'This line nearly fills the whole width of this very small page here'], [LONG, 'long '.repeat(40)], ['Amount', 'Amounts x'], ['Amount', 'a\nb'], ['Amount', 'Amount 日本']] },
  { name: 'drawn twice for a bold look', content: 'BT /F1 12 Tf 50 200 Td (Total) Tj ET BT /F1 12 Tf 50.3 200 Td (Total) Tj ET', edits: [['Total', 'Tonal'], ['Total', 'Total 5']] },
  { name: 'subset font', content: 'BT /S 12 Tf 50 200 Td (pay the rent now) Tj ET', more: font('S', () => ({ Subtype: 'Type1', BaseFont: 'ABCDEF+Helvetica', Encoding: 'WinAnsiEncoding' })),
    edits: [['pay the rent now', 'pay the rental now'], ['pay the rent now', 'pay ten now'], ['pay the rent now', 'pay the café now'], ['pay the rent now', 'pay “the” rent – now']] },
  { name: 'Apple system font with a bold weight', content: 'BT /B 12 Tf 50 200 Td (Heading) Tj 0 -20 Td /R 12 Tf (Plain) Tj ET', more: (doc, res) => {
    font('B', () => ({ Subtype: 'TrueType', BaseFont: 'ABCDEF+.SFUI-Regular_wdth_opsz160000_GRAD_wght24E0000', FirstChar: 65, Widths: Array(58).fill(560), Encoding: 'WinAnsiEncoding' }))(doc, res);
    font('R', () => ({ Subtype: 'TrueType', BaseFont: 'ABCDEF+.SFUI-Regular_wdth_opsz160000_GRAD_wght1F40000', FirstChar: 65, Widths: Array(58).fill(540), Encoding: 'WinAnsiEncoding' }))(doc, res);
  }, edits: [['Heading', 'Heading OK'], ['Plain', 'Plain OK']] },
  { name: 'two-byte font', content: 'BT /C 10 Tf 50 200 Td <000100020003> Tj 28 0 Td [<0004> -30 <00020001>] TJ ET', objectStreams: true, more: font('C', (doc) => ({
    Subtype: 'Type0', BaseFont: 'ABCDEF+NotoSerif-BoldItalic', Encoding: 'Identity-H',
    ToUnicode: stream(doc, '1 begincodespacerange <0000> <ffff> endcodespacerange 1 beginbfchar <0001> <0066 0069> endbfchar 1 beginbfrange <0002> <0004> <0061> endbfrange'),
    DescendantFonts: [{ Type: 'Font', Subtype: 'CIDFontType2', BaseFont: 'ABCDEF+NotoSerif-BoldItalic', DW: 600, W: [1, [580, 520], 3, 4, 610], FontDescriptor: { Type: 'FontDescriptor', Flags: 6, StemV: 120 } }],
  })), edits: [['fiab cafi', 'fiab bafi'], ['fiab cafi', 'fiabb cafi'], ['fiab cafi', 'fiab fig']] },
  { name: 'own encodings', content: 'BT /D 12 Tf 50 200 Td (A\\001B\\002) Tj 0 -20 Td /M 12 Tf (caf\\216 \\322x\\323) Tj 0 -20 Td /T 1 Tf 10 0 0 10 50 140 Tm (ab) Tj ET', more: (doc, res) => {
    font('D', () => ({ Subtype: 'Type1', BaseFont: 'Times-Roman', FirstChar: 0, Widths: Array.from({ length: 91 }, (_, i) => 300 + i * 4), Encoding: { Type: 'Encoding', Differences: [1, 'eacute', 'f_f_i', 65, 'Scaron', 'uni0416'] } }))(doc, res);
    font('M', () => ({ Subtype: 'TrueType', BaseFont: 'CourierNew', Encoding: 'MacRomanEncoding' }))(doc, res);
    font('T', () => ({ Subtype: 'Type3', FontMatrix: [0.01, 0, 0, 0.01, 0, 0], FontBBox: [0, 0, 60, 60], FirstChar: 97, LastChar: 98, Widths: [60, 50], Encoding: { Type: 'Encoding', Differences: [97, 'a', 'b'] }, CharProcs: {} }))(doc, res);
  }, edits: [['ŠéЖffi', 'ŠéЖ'], ['café “x”', 'cafés “x”'], ['ab', 'ba'], ['ab', 'abc']] },
  { name: 'colours, marked content and images', content: '/Span <</ActualText (old word) /MCID 0>> BDC BT 0.5 g /F1 12 Tf 50 200 Td (old word) Tj ET EMC q BI /W 1 /H 1 /BPC 8 /CS /G ID \x00EI\xff EI Q BT 0 0 1 rg /F1 12 Tf 50 170 Td (After \\(it\\)) Tj ET 3 Tr BT /F1 12 Tf 50 100 Td (hidden) Tj ET',
    edits: [['old word', 'new word'], ['After (it)', 'After (this)']] },
  { name: 'a form drawn twice', content: 'q 1 0 0 1 0 100 cm /Fm Do Q /Fm Do', more: (doc, res) => {
    const form = stream(doc, 'q 0.5 0 0 0.5 0 0 cm BT /F1 24 Tf 100 100 Td (Stamp) Tj ET Q', { Type: 'XObject', Subtype: 'Form', BBox: [0, 0, 400, 300], Matrix: [1, 0, 0, 1, 5, 0] });
    res.set(n('XObject'), doc.context.obj({ Fm: form }));
  }, edits: [['Stamp', 'Stand']] },
  { name: 'encoded content in two streams', content: '', more: (doc) => {
    const list = PDFArray.withContext(doc.context), z = deflateSync(latin('(Two parts) Tj ET'));
    list.push(stream(doc, `${Array.from(latin('BT /F1 12 Tf 50 200 Td'), (c) => c.toString(16)).join(' ')}>`, { Filter: 'ASCIIHexDecode' }));
    list.push(stream(doc, ascii85(z), { Filter: ['ASCII85Decode', 'FlateDecode'] }));
    doc.getPage(0).node.set(n('Contents'), list);
  }, edits: [['Two parts', 'Two carts']] },
  { name: 'text that can\'t be edited', content: 'BT /A 12 Tf 50 100 Td <41> Tj ET BT /N 12 Tf 50 60 Td <00010002> Tj ET', more: (doc, res) => {
    font('A', (d) => ({ Subtype: 'Type1', BaseFont: 'Helvetica', ToUnicode: stream(d, '1 beginbfchar <41> <0627> endbfchar') }))(doc, res);
    font('N', () => ({ Subtype: 'Type0', BaseFont: 'ABCDEF+Arial', Encoding: 'Identity-H', DescendantFonts: [{ Type: 'Font', Subtype: 'CIDFontType2', BaseFont: 'ABCDEF+Arial', DW: 500 }] }))(doc, res);
  }, edits: [['ا', 'x']] },
  { name: 'a labelled word in a form', content: 'BT /F1 12 Tf 50 200 Td (Name ) Tj ET q /Span <</ActualText <FEFF0915093F>>> BDC q 1 0 0 1 86 200 cm /W Do Q EMC Q', more: (doc, res) => {
    const deva = doc.context.obj({ Type: 'Font', Subtype: 'Type1', BaseFont: 'ABCDEF+Deva', FirstChar: 1, Widths: [500, 500], Encoding: { Type: 'Encoding', Differences: [1, 'g1', 'g2'] }, ToUnicode: stream(doc, '1 beginbfchar <01> <0915> endbfchar') });
    res.set(n('XObject'), doc.context.obj({ W: stream(doc, 'BT /D 12 Tf <0102> Tj ET', { Type: 'XObject', Subtype: 'Form', BBox: [0, -5, 50, 20], Resources: { Font: { D: deva } } }) }));
  }, edits: [['Name कि', 'Names कि'], ['Name कि', 'Name'], ['Name कि', 'Name कि x']] },
];

async function build(s: Source): Promise<Uint8Array> {
  const doc = await PDFDocument.create({ updateMetadata: false });
  const page = doc.addPage([400, 300]);
  const [f1, f2] = [await doc.embedFont(StandardFonts.Helvetica), await doc.embedFont(StandardFonts.TimesRomanBold)];
  const res = doc.context.obj({ Font: { F1: f1.ref, F2: f2.ref } }) as PDFDict;
  page.node.set(n('Resources'), res);
  page.node.set(n('Contents'), stream(doc, s.content));
  s.more?.(doc, res);
  return doc.save({ useObjectStreams: !!s.objectStreams });
}

/** The decoded content of a page, and of every form it draws, by path ("Fm", "Fm/Inner"). */
async function contentOf(bytes: Uint8Array, page: number): Promise<Record<string, string>> {
  const doc = await PDFDocument.load(bytes, { updateMetadata: false }), node = doc.getPage(page).node, out: Record<string, string> = {};
  const c = node.Contents();
  out[''] = (c instanceof PDFArray ? c.asArray().map((r) => doc.context.lookup(r)) : [c]).flatMap((x) => (x instanceof PDFStream ? [text(streamBytes(x))] : [])).join('\n');
  const forms = (res: PDFDict | undefined, path: string, depth: number) => {
    const xo = res?.lookup(n('XObject'));
    if (!(xo instanceof PDFDict) || depth > 4) return;
    for (const [k, v] of xo.entries()) {
      const f = doc.context.lookup(v);
      if (!(f instanceof PDFStream) || f.dict.lookup(n('Subtype')) !== n('Form')) continue;
      out[path + k.decodeText()] = text(streamBytes(f));
      forms(f.dict.lookup(n('Resources')) as PDFDict | undefined, `${path}${k.decodeText()}/`, depth + 1);
    }
  };
  forms(node.Resources(), '', 0);
  return out;
}

const round = (x: number) => Math.round(x * 1000) / 1000;
async function record(name: string, bytes: Uint8Array, page: number, edits: [string, string][]) {
  const lines = (await TextEditSession.open(bytes)).lines(page);
  const done = [];
  for (const [was, now] of edits) {
    const s = await TextEditSession.open(bytes), line = s.lines(page).find((l) => l.text === was);
    if (!line) throw new Error(`${name}: no line "${was}" in ${JSON.stringify(lines.map((l) => l.text))}`);
    try {
      const r = await s.replace(page, line.id, was, now);
      done.push({ line: line.id, now, content: await contentOf(r.bytes, page), substitute: r.substitute ?? null, narrowed: r.narrowed });
    } catch (e) {
      if (!(e as EditTextError).code) throw e;
      done.push({ line: line.id, now, error: (e as EditTextError).code, chars: (e as EditTextError).chars });
    }
  }
  return {
    name, page, edits: done,
    lines: lines.map((l) => ({ text: l.text, quad: l.quad.flat().map(round), size: round(l.size), font: l.font, family: l.family, bold: l.bold, italic: l.italic, color: l.color, locked: l.locked ?? null })),
  };
}

// ------------------------------------------------------------ paragraphs

const paragraphFile = join(dirname(file), 'edit-paragraph.json');
const WORDS = 'The quick brown fox jumps over the lazy dog while the small cat sleeps in the warm sun and nobody in the house makes any noise at all today'.split(' ');
/** Helvetica, thousandths */
const WIDE: Record<string, number> = { ' ': 278, a: 556, b: 556, c: 500, d: 556, e: 556, f: 278, g: 556, h: 556, i: 222, j: 222, k: 500, l: 222, m: 833, n: 556, o: 556, p: 556, q: 556, r: 333, s: 500, t: 278, u: 556, v: 500, w: 722, x: 500, y: 500, z: 500, T: 611 };
const wide = (t: string) => Array.from(t).reduce((x, c) => x + WIDE[c] * 0.012, 0);

/** WORDS in lines of at most `width`, as a program that sets text would break them. */
function set(align: 'left' | 'justify' | 'center' | 'right' = 'left', { width = 220, indent = 0, one = false } = {}): string {
  const lines: string[] = [];
  for (const w of WORDS) {
    const last = lines[lines.length - 1];
    if (last !== undefined && wide(`${last} ${w}`) <= width - (lines.length === 1 ? indent : 0)) lines[lines.length - 1] = `${last} ${w}`; else lines.push(w);
  }
  const x = (l: string, i: number) => 40 + (align === 'center' ? (width - wide(l)) / 2 : align === 'right' ? width - wide(l) : i ? 0 : indent);
  if (one) return `BT /F1 12 Tf 15 TL ${x(lines[0], 0).toFixed(3)} 250 Td ${lines.map((l) => `(${l}) Tj T*`).join(' ')} ET`;
  return lines.map((l, i) => {
    const tw = align === 'justify' && i < lines.length - 1 ? (width - wide(l)) / (l.split(' ').length - 1) : 0;
    return `BT ${tw.toFixed(5)} Tw /F1 12 Tf ${x(l, i).toFixed(3)} ${250 - i * 15} Td (${l}) Tj ET`;
  }).join('\n');
}

type Change = [was: string | RegExp, now: string, look?: TextLook];
/** `block` is how the paragraph starts */
interface Paragraphs { name: string; content: string; more?: Setup; block?: string; edits: Change[] }
const older = ' who is getting older every single day of the week'.repeat(4);
const PARAGRAPHS: Paragraphs[] = [
  { name: 'aligned left', content: set(), edits: [['lazy dog', 'lazy and very sleepy old dog'], [' brown fox jumps over the lazy dog', ''], ['fox jumps', 'fox\njumps'], [/^.*$/, ''], [/today$/, 'today, and that is how it stays'], ['quick', 'slow'], ['The', 'the'], ['cat', 'café „cat“ Ж']] },
  { name: 'one operator per paragraph', content: set('left', { one: true }), edits: [['lazy dog', 'lazy and very sleepy old dog'], ['quick brown ', ''], ['warm', 'hot']] },
  { name: 'justified', content: set('justify'), edits: [['cat sleeps', 'black and white cat sleeps soundly'], ['small ', ''], ['warm', 'cool']] },
  { name: 'centred', content: set('center'), edits: [['cat sleeps', 'black and white cat sleeps soundly'], ['small ', '']] },
  { name: 'aligned right', content: set('right'), edits: [['cat sleeps', 'black and white cat sleeps soundly'], ['small ', '']] },
  { name: 'indented first line', content: set('left', { indent: 24 }), edits: [['The', 'So the'], ['quick ', '']] },
  { name: 'size, colour and font', content: set(), edits: [['', '', { size: 15 }], ['', '', { size: 9 }], ['', '', { color: '#cc0000' }], ['', '', { family: 'serif', bold: true }], ['lazy', 'very lazy', { italic: true, size: 13, color: '#0000ff' }], ['', '', { family: 'mono' }], ['', '', { size: 60 }]] },
  { name: 'mixed fonts and colours', block: 'one', content: 'BT /F1 12 Tf 40 200 Td (one two three) Tj /F2 12 Tf 1 0 0 rg ( bold) Tj /F1 12 Tf 0 g ( four five six seven) Tj 0 -15 Td (eight nine ten) Tj ET',
    edits: [['two', 'TWO'], [/two(.*)five/, 'TWO$1FIVE'], ['bold ', ''], ['', '', { color: '#00aa00' }], ['', '', { bold: false }]] },
  { name: 'text below', content: `${set()} BT /F1 12 Tf 40 160 Td (Something else is here) Tj ET`, edits: [['dog', `dog${older}`], ['dog', 'dog and cat']] },
  { name: 'a drawing below', content: `${set()} 40 150 200 20 re S`, edits: [['dog', `dog${older}`]] },
  { name: 'in a table cell', content: `${set()} 30 190 240 80 re S`, edits: [['dog', `dog${older}`], ['dog', 'old dog']] },
  { name: 'in a frame', content: `${set()} 10 10 380 280 re S`, edits: [['dog', `dog${older}`]] },
  { name: 'a line that stands alone', content: 'BT /F1 12 Tf 40 200 Td (A single line) Tj ET', edits: [['line', 'line that goes on and on until it does not fit the width of this page any more'], ['line', 'row'], ['line', 'line\nand one more'], ['', '', { size: 20 }]] },
  { name: 'headings, lists and columns', content: 'BT /F2 16 Tf 40 270 Td (A heading) Tj ET BT /F1 12 Tf 40 240 Td (1. First of the points to make) Tj 0 -15 Td (2. Second of the points to make) Tj ET BT /F1 10 Tf 40 150 Td (Left column text that is long) Tj 0 -12 Td (enough to go on here) Tj ET BT /F1 10 Tf 220 150 Td (Right column text that is long) Tj 0 -12 Td (enough to go on there) Tj ET BT /F1 12 Tf 40 80 Td (1,200.50) Tj 0 -14 Td (1,300.75) Tj 0 -14 Td (980.00) Tj ET',
    block: 'Left', edits: [['long', 'very long'], ['column ', '']] },
  { name: 'spaces of their own and TJ', block: 'Some', content: 'BT /F1 12 Tf 0.3 Tc 40 200 Td [(Some) -300 (words) -300 (that) -300 (are) -300 (kerned) -300 (and) -300 (long)] TJ 0 -15 Td [(enou) 20 (gh) -300 (for) -300 (two) -300 (lines)] TJ ET', edits: [['kerned', 'not kerned'], ['that ', ''], ['enough', 'enough space']] },
  { name: 'turned and scaled', block: 'Turned', content: 'q 2 0 0 2 10 10 cm BT /F1 6 Tf 0 1 -1 0 50 25 Tm (Turned text that runs up the) Tj 0 -8 Td (page in two lines) Tj ET Q', edits: [['that', 'which'], ['two', 'more than two or three'], ['', '', { size: 10 }]] },
  { name: 'drawn twice', block: 'Shadow', content: [0, 0.4].map((d) => `BT /F1 12 Tf ${40 + d} 200 Td (Shadow text that is drawn again) Tj 0 -15 Td (for a bold look) Tj ET`).join(' '), edits: [['drawn', 'always drawn'], ['look', 'and heavy look']] },
  { name: 'two-byte font', content: 'BT /C 10 Tf 50 200 Td <0001000200030005000200010003000500040002000300050001000200030004000500010002> Tj 0 -13 Td <00030002000500010001> Tj ET', more: font('C', (doc) => ({
    Subtype: 'Type0', BaseFont: 'ABCDEF+NotoSerif-BoldItalic', Encoding: 'Identity-H',
    ToUnicode: stream(doc, '1 begincodespacerange <0000> <ffff> endcodespacerange 2 beginbfchar <0001> <0066 0069> <0005> <0020> endbfchar 1 beginbfrange <0002> <0004> <0061> endbfrange'),
    DescendantFonts: [{ Type: 'Font', Subtype: 'CIDFontType2', BaseFont: 'ABCDEF+NotoSerif-BoldItalic', DW: 600, W: [1, [580, 520], 3, 4, 610, 5, 5, 250], FontDescriptor: { Type: 'FontDescriptor', Flags: 6, StemV: 120 } }],
  })), edits: [['cab', 'bac'], ['cab', 'cab cab cab'], ['', '', { size: 12 }]] },
  { name: 'in a form', content: 'q 1 0 0 1 0 50 cm /Fm Do Q', more: (doc, res) => {
    const form = stream(doc, 'BT /F1 12 Tf 40 150 Td (A paragraph inside a form that is) Tj 0 -15 Td (drawn by the page) Tj ET', { Type: 'XObject', Subtype: 'Form', BBox: [0, 0, 400, 300] });
    res.set(n('XObject'), doc.context.obj({ Fm: form }));
  }, edits: [['inside', 'found inside'], ['page', 'whole page']] },
  { name: 'joined words and long words', block: 'Read', content: 'BT /F1 12 Tf 40 200 Td (Read about the well-known and self-) Tj 0 -15 Td (made people of the world) Tj ET', edits: [['Read', 'Please read'], ['about', 'x'.repeat(80)], ['world', 'state-of-the-art world']] },
];

const changed = (was: string, [from, to]: Change) => (from === '' ? was : was.replace(from, to));

async function recordParagraphs(name: string, bytes: Uint8Array, page: number, start: string | undefined, edits: Change[] | ((text: string) => Change[])) {
  const blocks = (await TextEditSession.open(bytes)).blocks(page), done = [];
  const list = typeof edits === 'function' ? blocks.flatMap((b) => (b.locked ? [] : edits(b.text).map((e) => [b.id, e] as const)))
    : edits.map((e) => [blocks.find((b) => b.text.startsWith(start ?? ''))!.id, e] as const);
  for (const [id, e] of list) {
    const s = await TextEditSession.open(bytes), b = s.blocks(page)[id], now = changed(b.text, e), look = e[2] ?? {};
    if (now === b.text && !e[2]) continue;
    try {
      const r = await s.replaceBlock(page, id, b.text, now, look);
      done.push({ block: id, now, look, content: await contentOf(r.bytes, page), substitute: r.substitute ?? null, narrowed: r.narrowed });
    } catch (x) {
      if (!(x as EditTextError).code) throw x;
      done.push({ block: id, now, look, error: (x as EditTextError).code, chars: (x as EditTextError).chars });
    }
  }
  return {
    name, page, edits: done,
    blocks: blocks.map((l) => ({ text: l.text, lines: l.lines, quad: l.quad.flat().map(round), size: round(l.size), font: l.font, family: l.family, bold: l.bold, italic: l.italic, color: l.color, locked: l.locked ?? null })),
  };
}

it('the shared paragraphs are what the web engine does', async () => {
  const cases = [];
  for (const s of PARAGRAPHS) { const pdf = await build({ ...s, edits: [] }); cases.push({ pdf: Buffer.from(pdf).toString('base64'), ...await recordParagraphs(s.name, pdf, 0, s.block, s.edits) }); }
  const json = JSON.stringify({ about: 'Written by packages/react-viewer/test/edit-text-fixtures.test.ts', cases }, null, 1) + '\n';
  if (process.env.UPDATE_FIXTURES || !existsSync(paragraphFile)) writeFileSync(paragraphFile, json);
  expect(JSON.parse(readFileSync(paragraphFile, 'utf8'))).toEqual(JSON.parse(json));
});

it('the shared fixtures are what the web engine does', async () => {
  const cases = [];
  for (const s of SOURCES) { const pdf = await build(s); cases.push({ pdf: Buffer.from(pdf).toString('base64'), ...await record(s.name, pdf, 0, s.edits) }); }
  const json = JSON.stringify({ about: 'Written by packages/react-viewer/test/edit-text-fixtures.test.ts', cases }, null, 1) + '\n';
  if (process.env.UPDATE_FIXTURES || !existsSync(file)) writeFileSync(file, json);
  expect(JSON.parse(readFileSync(file, 'utf8'))).toEqual(JSON.parse(json));
});

it.runIf(process.env.EDIT_TEXT_CORPUS)('records the files of a folder', async () => {
  const dir = process.env.EDIT_TEXT_CORPUS!, cases = [], paragraphs = [];
  for (const f of readdirSync(dir).filter((x) => x.endsWith('.pdf')).sort()) {
    const bytes = new Uint8Array(readFileSync(join(dir, f)));
    const pages = Math.min(3, (await PDFDocument.load(bytes, { updateMetadata: false })).getPageCount());
    for (let p = 0; p < pages; p++) {
      const lines = (await TextEditSession.open(bytes)).lines(p).filter((l) => !l.locked);
      // a few lines of each page: a letter dropped, letters swapped, a word added
      const pick = lines.filter((_, i) => i % Math.max(1, Math.floor(lines.length / 5)) === 0).slice(0, 6);
      const edits = pick.filter((l, i) => pick.findIndex((o) => o.text === l.text) === i && lines.find((o) => o.text === l.text) === l)
        .map((l, i): [string, string] => [l.text, i % 3 === 0 ? l.text.slice(0, 2) + l.text.slice(3) : i % 3 === 1 ? l.text.replace(/(\w)(\w)/, '$2$1') : `${l.text} ok`]);
      cases.push({ file: f, ...await record(`${f} page ${p + 1}`, bytes, p, edits) });
      let left = 6;
      paragraphs.push({ file: f, ...await recordParagraphs(`${f} page ${p + 1}`, bytes, p, undefined, (t) => (t.split(' ').length < 12 || left <= 0 ? []
        : [[/^(\S+ \S+ )\S+ /, '$1'], [/ (\S+)$/, ' and $1 again'], ['', '', { size: 9 }]].filter((_, i) => i === left-- % 3) as Change[])) });
    }
  }
  writeFileSync(join(dir, 'edit-text-corpus.json'), JSON.stringify({ cases }));
  writeFileSync(join(dir, 'edit-paragraph-corpus.json'), JSON.stringify({ cases: paragraphs }));
}, 300_000);
