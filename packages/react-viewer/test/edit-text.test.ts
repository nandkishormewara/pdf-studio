import { PDFArray, PDFDict, PDFDocument, PDFName, PDFRawStream, StandardFonts, decodePDFRawStream } from 'pdf-lib';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterAll, describe, expect, it } from 'vitest';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';
import { setTextShaper } from '../../../web/src/sdk/unicodeText';
import { parseContent } from '../../../web/src/sdk/contentStream';
import { EditTextError, TextEditSession } from '../../../web/src/sdk/editText';
import { parseToUnicode } from '../../../web/src/sdk/pdfFonts';

const n = PDFName.of;
const latin = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0));

/** A one-page PDF with this content. F1 is Helvetica, F2 Times bold; `more` can add to the page and its resources. */
async function pdf(content: string, more?: (doc: PDFDocument, resources: PDFDict) => void | Promise<void>) {
  const doc = await PDFDocument.create();
  const page = doc.addPage([400, 300]);
  const [f1, f2] = [await doc.embedFont(StandardFonts.Helvetica), await doc.embedFont(StandardFonts.TimesRomanBold)];
  const res = doc.context.obj({ Font: { F1: f1.ref, F2: f2.ref } }) as PDFDict;
  page.node.set(n('Resources'), res);
  page.node.set(n('Contents'), doc.context.register(doc.context.stream(latin(content))));
  await more?.(doc, res);
  return doc.save({ useObjectStreams: false });
}

interface Item { str: string; x: number; y: number; w: number; font: string }
async function read(bytes: Uint8Array, page = 1): Promise<Item[]> {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const task = pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 });
  const content = await (await (await task.promise).getPage(page)).getTextContent({ disableNormalization: true });
  await task.destroy();
  return (content.items as { str: string; transform: number[]; width: number; fontName: string }[]).filter((i) => i.str.trim())
    .map((i) => ({ str: i.str, x: i.transform[4], y: i.transform[5], w: i.width, font: i.fontName }));
}
const words = async (b: Uint8Array, page?: number) => (await read(b, page)).map((i) => i.str).join('|').replace(/\s+/g, ' ');

async function edit(bytes: Uint8Array, was: string, now: string, page = 0) {
  const s = await TextEditSession.open(bytes);
  const line = s.lines(page).find((l) => l.text === was);
  if (!line) throw new Error(`no line "${was}" in ${JSON.stringify(s.lines(page).map((l) => l.text))}`);
  return s.replace(page, line.id, was, now);
}
const linesOf = async (b: Uint8Array) => (await TextEditSession.open(b)).lines(0);

describe('reading content streams', () => {
  it('reads strings, names, arrays, dictionaries and inline images', () => {
    const ops = parseContent(latin('% note\n/F#31 12 Tf (a\\(b\\)\\101\\\nc) Tj <4 1 4> Tj [(x) -.5 (y)]TJ /P <</ActualText (q) /MCID 3>>BDC BI /W 1 ID \x00EI\xff EI Q'));
    expect(ops.map((o) => o.op)).toEqual(['Tf', 'Tj', 'Tj', 'TJ', 'BDC', 'BI', 'Q']);
    expect(ops[0].args).toEqual([{ t: 'name', v: 'F1' }, { t: 'num', v: 12 }]);
    expect(ops[1].args).toEqual([{ t: 'str', v: latin('a(b)Ac') }]);
    expect(ops[2].args).toEqual([{ t: 'str', v: latin('A@') }]);
    expect(ops[3].args[0]).toMatchObject({ v: [{ v: latin('x') }, { v: -0.5 }, { v: latin('y') }] });
  });
  it('reads ToUnicode maps', () => {
    const map = parseToUnicode(latin('1 beginbfchar <01> <00660069> endbfchar 2 beginbfrange <02> <04> <0041> <05> <06> [<0078> <D83DDE00>] endbfrange'));
    expect([...map]).toEqual([[1, 'fi'], [2, 'A'], [3, 'B'], [4, 'C'], [5, 'x'], [6, '😀']]);
  });
});

describe('finding lines', () => {
  it('joins pieces of a line and keeps columns apart', async () => {
    const lines = await linesOf(await pdf(`BT /F1 12 Tf 50 200 Td (Total ) Tj /F2 12 Tf (due) Tj ET
      BT /F1 12 Tf 200 200 Td (Paid) Tj ET BT /F1 12 Tf 50 180 Td [(He) 20 (llo) -400 (you)] TJ ET`));
    expect(lines.map((l) => l.text)).toEqual(['Total due', 'Paid', 'Hello you']);
    expect(lines[0]).toMatchObject({ bold: false, family: 'sans', size: 12 });
  });
  it('leaves out invisible text and locks right-to-left text', async () => {
    const arabic = await pdf('BT 3 Tr /F1 12 Tf 50 200 Td (scan) Tj ET BT 0 Tr /A 12 Tf 50 100 Td <41> Tj ET', (doc, res) => {
      const font = doc.context.obj({ Type: 'Font', Subtype: 'Type1', BaseFont: 'Helvetica', ToUnicode: doc.context.register(doc.context.stream('1 beginbfchar <41> <0627> endbfchar')) });
      (res.lookup(n('Font')) as PDFDict).set(n('A'), font);
    });
    expect((await linesOf(arabic)).map((l) => [l.text, l.locked])).toEqual([['ا', 'right-to-left']]);
    await expect(edit(arabic, 'ا', 'x')).rejects.toMatchObject({ code: 'not-editable' });
  });
});

describe('changing a line', () => {
  it('moves the rest of the line and nothing else', async () => {
    const src = await pdf(`BT /F1 12 Tf 14 TL 50 200 Td (Rent 17,000 per month) Tj T* (Next line) Tj ET BT /F1 12 Tf 300 200 Td (Yes) Tj ET`);
    const [, next, yes] = await read(src);
    const { bytes, narrowed, substitute } = await edit(src, 'Rent 17,000 per month', 'Rent 9 per month');
    expect([narrowed, substitute]).toEqual([1, undefined]);
    const after = await read(bytes);
    expect(after.map((i) => i.str).join('')).toBe('Rent 9 per monthNext lineYes');
    for (const old of [next, yes]) expect(after.find((i) => i.str === old.str)).toEqual({ ...old, font: expect.any(String) });
  });
  it.each([["(Next) '", 'quote'], ['3 1 (Next) "', 'double quote']])('keeps the line move and spacing of %s (%s)', async (op) => {
    const src = await pdf(`BT /F1 12 Tf 14 TL 50 200 Td (First) Tj ${op} T* (Last one) Tj ET`);
    const before = await read(src), after = await read((await edit(src, 'Next', 'Nest')).bytes);
    expect(after.map((i) => [i.x, i.y])).toEqual(before.map((i) => [i.x, i.y]));
    expect(after.map((i) => i.str)).toEqual(before.map((i) => i.str.replace('Next', 'Nest')));
    expect(after[2].w).toBeCloseTo(before[2].w, 3);
  });
  it('keeps the styles around the change', async () => {
    const { bytes } = await edit(await pdf('BT /F1 12 Tf 50 200 Td (runs for ) Tj /F2 12 Tf (twelve) Tj /F1 12 Tf ( months) Tj ET'), 'runs for twelve months', 'runs for twenty months');
    const [a, b, c] = await read(bytes);
    expect([a.str.trim(), b.str.trim(), c.str.trim()]).toEqual(['runs for', 'twenty', 'months']);
    expect(a.font).toBe(c.font);
    expect(b.font).not.toBe(a.font);
  });
  it('removes a line', async () => {
    expect(await words((await edit(await pdf('BT /F1 12 Tf 50 200 Td (Gone) Tj 0 -20 Td (Stays) Tj ET'), 'Gone', '')).bytes)).toBe('Stays');
  });
  it('changes text drawn twice for a bold look in both places', async () => {
    const { bytes } = await edit(await pdf('BT /F1 12 Tf 50 200 Td (Total) Tj ET BT /F1 12 Tf 50.3 200 Td (Total) Tj ET'), 'Total', 'Tonal');
    const raw = (await contents(bytes)).join('');
    expect(raw).not.toContain('74616c'); // "tal"
    expect(raw.match(/<6e>/g)).toHaveLength(2);
  });
  it('edits turned text', async () => {
    const src = await pdf('BT /F1 12 Tf 0 1 -1 0 100 50 Tm (Side note) Tj ET');
    const [before] = await read(src), after = await read((await edit(src, 'Side note', 'Side notes')).bytes);
    expect(after.map((i) => i.str).join('')).toBe('Side notes');
    expect([after[0].x, after[0].y]).toEqual([before.x, before.y]);
  });
  it('narrows a line that would leave the page, and refuses one that is far too long', async () => {
    const src = await pdf('BT /F1 12 Tf 40 200 Td (This line nearly fills the whole width of the small page here) Tj ET');
    const { bytes, narrowed } = await edit(src, 'This line nearly fills the whole width of the small page here', 'This line nearly fills the whole width of this very small page here');
    expect(narrowed).toBeLessThan(1);
    const items = await read(bytes);
    expect(Math.max(...items.map((i) => i.x + i.w))).toBeLessThan(361);
    await expect(edit(src, 'This line nearly fills the whole width of the small page here', 'long '.repeat(40))).rejects.toMatchObject({ code: 'too-long' });
  });
  it('stays clear of the text next to it', async () => {
    const src = await pdf('BT /F1 12 Tf 40 200 Td (Amount) Tj 60 0 Td (Paid) Tj ET');
    const { bytes, narrowed } = await edit(src, 'Amount', 'Amounts x');
    expect(narrowed).toBeLessThan(1);
    const right = async (b: Uint8Array) => Math.max(...(await read(b)).map((i) => i.x + i.w));
    expect(await right(bytes)).toBeCloseTo(await right(src), 2);
  });
});

describe('fonts', () => {
  afterAll(() => setTextShaper(undefined));
  /** A subset font: only the characters the document draws are certain to be in it. */
  const subset = (content: string) => pdf(content, (doc, res) => {
    const d = doc.context.obj({ Type: 'Font', Subtype: 'Type1', BaseFont: 'ABCDEF+Helvetica', Encoding: 'WinAnsiEncoding' });
    (res.lookup(n('Font')) as PDFDict).set(n('S'), d);
  });
  it('writes a word with a missing letter in a standard font as a whole', async () => {
    const { bytes, substitute } = await edit(await subset('BT /S 12 Tf 50 200 Td (pay the rent now) Tj ET'), 'pay the rent now', 'pay the rental now');
    expect(substitute).toBe('Helvetica');
    const items = (await read(bytes)).map((i) => i.str.trim());
    expect(items).toContain('rental');
  });
  it('writes curly quotes and dashes in the standard font', async () => {
    const { bytes, substitute } = await edit(await subset('BT /S 12 Tf 50 200 Td (pay the rent now) Tj ET'), 'pay the rent now', 'pay “the” rent – now');
    expect(substitute).toBe('Helvetica');
    expect((await linesOf(bytes))[0].text).toBe('pay “the” rent – now');
  });
  it('edits text with a negative font size', async () => {
    const src = await pdf('q 1 0 0 -1 0 300 cm BT /F1 -12 Tf -1 0 0 1 150 250 Tm (Flipped) Tj ET Q');
    const [line] = await linesOf(src);
    expect(line.quad[0][0]).toBeCloseTo(150, 3);
    expect(line.quad[1][0]).toBeGreaterThan(180);
    expect(line.quad[3][1]).toBeGreaterThan(line.quad[0][1]);
    const { bytes, narrowed } = await edit(src, 'Flipped', 'Flip');
    expect(narrowed).toBe(1);
    const [after] = await linesOf(bytes);
    expect(after.text).toBe('Flip');
    expect(after.quad[0][0]).toBeCloseTo(150, 3);
  });
  it('uses the own font when the letters are there', async () => {
    expect((await edit(await subset('BT /S 12 Tf 50 200 Td (pay the rent now) Tj ET'), 'pay the rent now', 'pay ten now')).substitute).toBeUndefined();
  });
  it('adds Hindi in Noto Sans, and refuses it without a shaper', async () => {
    const src = await pdf('BT /F1 12 Tf 50 200 Td (Name) Tj ET');
    setTextShaper(undefined);
    await expect(edit(src, 'Name', 'Name नमस्ते')).rejects.toMatchObject({ code: 'no-font' });
    const req = createRequire(join(dirname(fileURLToPath(import.meta.url)), '../../../web/noop.js'));
    const files = (pkg: string, name: string) => {
      const dir = dirname(req.resolve(`@expo-google-fonts/${pkg}/package.json`));
      return { regular: join(dir, `400Regular/${name}_400Regular.ttf`), bold: join(dir, `700Bold/${name}_700Bold.ttf`), name };
    };
    setTextShaper(harfBuzzShaper({
      devanagari: files('noto-sans-devanagari', 'NotoSansDevanagari'), arabic: files('noto-sans-arabic', 'NotoSansArabic'), hebrew: files('noto-sans-hebrew', 'NotoSansHebrew'),
    }, async (path) => new Uint8Array(readFileSync(path))));
    const { bytes, substitute } = await edit(src, 'Name', 'Name नमस्ते');
    expect(substitute).toBe('NotoSansDevanagari-Regular');
    expect((await linesOf(bytes)).map((l) => [l.text, l.locked])).toEqual([['Name नमस्ते', undefined]]);
    expect((await contents(bytes)).join('')).toMatch(/ActualText <FEFF0928092E0938094D09240947>/i);
    // text before or after the word leaves its letters together, and the word can still be read
    const marks = async (b: Uint8Array) => {
      const items = (await TextEditSession.open(b) as unknown as { read(p: number): { lines: { items: { g: { pos: number; show: { font: { name: string } } } | null }[] }[] } }).read(0).lines[0].items;
      const at = items.flatMap((i) => (i.g?.show.font.name.includes('Devanagari') ? [i.g.pos] : []));
      return at.map((x) => x - at[0]);
    };
    for (const now of ['Name नमस्ते x', 'Names नमस्ते', 'Names नमस्ते, x']) {
      const next = (await edit(bytes, 'Name नमस्ते', now)).bytes;
      expect((await linesOf(next)).map((l) => [l.text, l.locked])).toEqual([[now, undefined]]);
      const was = await marks(bytes), is = await marks(next);
      expect(is).toHaveLength(was.length + (now.includes(',') ? 1 : 0)); // the comma is part of the Hindi word
      was.forEach((x, i) => expect(is[i]).toBeCloseTo(x, 2));
    }
    // and it can be changed again, without the old label staying behind
    const again = (await edit(bytes, 'Name नमस्ते', 'Name')).bytes;
    expect((await linesOf(again)).map((l) => l.text.trim())).toEqual(['Name']);
    expect((await contents(again)).join('')).not.toContain('ActualText');
  });
  it('reads a labelled word drawn as a form of its own, as the phone apps write it, and edits around and through it', async () => {
    // glyph 2 has no name in the font; the label says what both read as
    const src = await pdf('BT /F1 12 Tf 50 200 Td (Name ) Tj ET q /Span <</ActualText <FEFF0915093F>>> BDC q 1 0 0 1 86 200 cm /W Do Q EMC Q', (doc, res) => {
      const font = doc.context.obj({ Type: 'Font', Subtype: 'Type1', BaseFont: 'ABCDEF+Deva', FirstChar: 1, Widths: [500, 500], Encoding: { Type: 'Encoding', Differences: [1, 'g1', 'g2'] },
        ToUnicode: doc.context.register(doc.context.stream('1 beginbfchar <01> <0915> endbfchar')) });
      const form = doc.context.stream(latin('BT /D 12 Tf <0102> Tj ET'), { Type: 'XObject', Subtype: 'Form', BBox: [0, -5, 50, 20], Resources: { Font: { D: font } } });
      res.set(n('XObject'), doc.context.obj({ W: doc.context.register(form) }));
    });
    expect((await linesOf(src)).map((l) => [l.text, l.locked])).toEqual([['Name कि', undefined]]);
    const moved = (await edit(src, 'Name कि', 'Names कि')).bytes;
    expect((await linesOf(moved)).map((l) => [l.text, l.locked])).toEqual([['Names कि', undefined]]);
    const gone = (await edit(moved, 'Names कि', 'Names')).bytes;
    expect((await linesOf(gone)).map((l) => l.text)).toEqual(['Names']);
    expect((await contents(gone)).join('')).not.toContain('ActualText');
  });
  it('takes the outer of two labels, and a label over a look-alike of a Chinese character', async () => {
    const font = (map: string): [string, (doc: PDFDocument) => Record<string, unknown>] => ['D', (doc) => ({ Subtype: 'Type1', BaseFont: 'ABCDEF+Own', FirstChar: 1, Widths: [500, 500],
      Encoding: { Type: 'Encoding', Differences: [1, 'g1', 'g2'] }, ToUnicode: doc.context.register(doc.context.stream(map)) })];
    const make = (map: string, content: string) => pdf(content, (doc, res) => {
      const [name, entries] = font(map);
      (res.lookup(n('Font')) as PDFDict).set(n(name), doc.context.register(doc.context.obj({ Type: 'Font', ...entries(doc) } as never)));
    });
    // தி, with a label of the program's own around the second glyph
    const nested = await make('2 beginbfchar <01> <0BA4> <02> <0BBF> endbfchar',
      '/Span <</ActualText <FEFF0BA40BBF0BA4>>> BDC BT /D 12 Tf 50 200 Td <01> Tj /Span <</ActualText <FEFF0BBF0BA4>>> BDC <02> Tj EMC ET EMC');
    expect((await linesOf(nested)).map((l) => [l.text, l.locked])).toEqual([['தித', undefined]]);
    const radical = await make('2 beginbfchar <01> <2F47> <02> <672C> endbfchar', '/Span <</ActualText <FEFF65E5672C>>> BDC BT /D 12 Tf 50 200 Td <0102> Tj ET EMC');
    expect((await linesOf(radical)).map((l) => [l.text, l.locked])).toEqual([['日本', undefined]]);
  });
  it('says which characters no font can write', async () => {
    const e = await edit(await pdf('BT /F1 12 Tf 50 200 Td (Hello) Tj ET'), 'Hello', 'Hello 日本').catch((x) => x);
    expect(e).toBeInstanceOf(EditTextError);
    expect(e).toMatchObject({ code: 'no-font', chars: expect.stringContaining('日') });
  });
});

/** Every content stream and form in the file, decoded. */
async function contents(bytes: Uint8Array): Promise<string[]> {
  const doc = await PDFDocument.load(bytes);
  return doc.context.enumerateIndirectObjects().flatMap(([, o]) => (o instanceof PDFRawStream ? [Buffer.from(decodePDFRawStream(o).decode()).toString('latin1')] : []));
}

describe('the file', () => {
  it('leaves nothing of the old text behind', async () => {
    const { bytes } = await edit(await pdf('BT /F1 12 Tf 50 200 Td (Salary 70000) Tj ET'), 'Salary 70000', 'Salary 1');
    expect((await contents(bytes)).join('\n')).not.toMatch(/70000|<37><30>/);
  });
  it('drops an /ActualText that would still read as the old text', async () => {
    const { bytes } = await edit(await pdf('/Span <</ActualText (old word) /MCID 0>> BDC BT /F1 12 Tf 50 200 Td (old word) Tj ET EMC'), 'old word', 'new word');
    const all = (await contents(bytes)).join('\n');
    expect(all).not.toContain('ActualText');
    expect(all).toContain('/MCID 0');
  });
  it('changes only this page when pages share their content', async () => {
    const src = await pdf('BT /F1 12 Tf 50 200 Td (Shared) Tj ET', (doc) => {
      const a = doc.getPage(0).node, b = doc.addPage([400, 300]).node;
      b.set(n('Contents'), a.get(n('Contents'))!);
      b.set(n('Resources'), a.get(n('Resources'))!);
    });
    const { bytes } = await edit(src, 'Shared', 'Changed');
    expect([await words(bytes, 1), await words(bytes, 2)]).toEqual(['Changed', 'Shared']);
  });
  it('edits text inside a form that is drawn twice, in one place only', async () => {
    const src = await pdf('q 1 0 0 1 0 100 cm /Fm Do Q /Fm Do', (doc, res) => {
      const form = doc.context.stream(latin('BT /F1 12 Tf 50 50 Td (Stamp) Tj ET'), { Type: 'XObject', Subtype: 'Form', BBox: [0, 0, 400, 300] });
      res.set(n('XObject'), doc.context.obj({ Fm: doc.context.register(form) }));
    });
    const { bytes } = await edit(src, 'Stamp', 'Stand');
    expect((await read(bytes)).map((i) => [i.str, i.y])).toEqual([['Stand', 150], ['Stamp', 50]]);
  });
  it('reads content split over several streams', async () => {
    const src = await pdf('BT /F1 12 Tf 50 200 Td', (doc) => {
      const node = doc.getPage(0).node, first = node.get(n('Contents'))!;
      const list = PDFArray.withContext(doc.context);
      list.push(first);
      list.push(doc.context.register(doc.context.stream(latin('(Two parts) Tj ET'))));
      node.set(n('Contents'), list);
    });
    expect(await words((await edit(src, 'Two parts', 'Two carts')).bytes)).toBe('Two carts');
  });
  it('refuses to change a line that is no longer what was shown', async () => {
    const s = await TextEditSession.open(await pdf('BT /F1 12 Tf 50 200 Td (One) Tj ET'));
    await expect(s.replace(0, 0, 'Two', 'x')).rejects.toMatchObject({ code: 'changed' });
  });
});
