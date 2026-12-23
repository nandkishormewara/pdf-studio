/**
 * mobile/shared/edit-text.json: PDFs, the lines the web engine finds in them and the page content it writes for some edits.
 * The iOS and Android suites run the same file, so the three engines can't drift apart.
 *
 * After an intended change of the engine: UPDATE_FIXTURES=1 npx vitest run test/edit-text-fixtures.test.ts
 * To compare the engines on your own files: EDIT_TEXT_CORPUS=/folder/with/pdfs, which writes edit-text-corpus.json there.
 */
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFStream, StandardFonts } from 'pdf-lib';
import { existsSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { deflateSync } from 'node:zlib';
import { expect, it } from 'vitest';
import { TextEditSession } from '../../../web/src/sdk/editText';
import type { EditTextError } from '../../../web/src/sdk/editText';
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

it('the shared fixtures are what the web engine does', async () => {
  const cases = [];
  for (const s of SOURCES) { const pdf = await build(s); cases.push({ pdf: Buffer.from(pdf).toString('base64'), ...await record(s.name, pdf, 0, s.edits) }); }
  const json = JSON.stringify({ about: 'Written by packages/react-viewer/test/edit-text-fixtures.test.ts', cases }, null, 1) + '\n';
  if (process.env.UPDATE_FIXTURES || !existsSync(file)) writeFileSync(file, json);
  expect(JSON.parse(readFileSync(file, 'utf8'))).toEqual(JSON.parse(json));
});

it.runIf(process.env.EDIT_TEXT_CORPUS)('records the files of a folder', async () => {
  const dir = process.env.EDIT_TEXT_CORPUS!, cases = [];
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
    }
  }
  writeFileSync(join(dir, 'edit-text-corpus.json'), JSON.stringify({ cases }));
}, 300_000);
