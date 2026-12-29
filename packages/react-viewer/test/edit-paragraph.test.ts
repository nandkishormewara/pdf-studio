import { PDFDict, PDFDocument, PDFName, StandardFonts } from 'pdf-lib';
import { describe, expect, it } from 'vitest';
import { TextEditSession } from '../../../web/src/sdk/editText';
import type { TextLook } from '../../../web/src/sdk/editText';
import { groupLines, matchWords, tokens } from '../../../web/src/sdk/textFlow';

const n = PDFName.of;
const WORDS = 'The quick brown fox jumps over the lazy dog while the small cat sleeps in the warm sun and nobody in the house makes any noise at all today'.split(' ');

/** Lines of at most `width`, as a program that sets text would break them. */
async function page(opts: { width?: number; align?: 'left' | 'justify' | 'center' | 'right'; words?: string[]; more?: string; indent?: number } = {}) {
  const { width = 220, align = 'left', words = WORDS, more = '', indent = 0 } = opts;
  const doc = await PDFDocument.create();
  const p = doc.addPage([400, 300]);
  const f1 = await doc.embedFont(StandardFonts.Helvetica), f2 = await doc.embedFont(StandardFonts.TimesRomanBold);
  const w = (s: string) => Array.from(s).reduce((x, c) => x + f1.widthOfTextAtSize(c, 12), 0); // without kerning, as Tj draws it
  const lines: string[] = [];
  for (const x of words) {
    const last = lines[lines.length - 1];
    if (last !== undefined && w(`${last} ${x}`) <= width - (lines.length === 1 ? indent : 0)) lines[lines.length - 1] = `${last} ${x}`; else lines.push(x);
  }
  const content = lines.map((l, i) => {
    const spaces = l.split(' ').length - 1;
    const tw = align === 'justify' && i < lines.length - 1 ? (width - w(l)) / spaces : 0;
    const x = 40 + (align === 'center' ? (width - w(l)) / 2 : align === 'right' ? width - w(l) : i ? 0 : indent);
    return `BT ${tw.toFixed(5)} Tw /F1 12 Tf ${x.toFixed(3)} ${250 - i * 15} Td (${l}) Tj ET`;
  }).join('\n');
  p.node.set(n('Resources'), doc.context.obj({ Font: { F1: f1.ref, F2: f2.ref } }) as PDFDict);
  p.node.set(n('Contents'), doc.context.register(doc.context.stream(Uint8Array.from(`${content}\n${more}`, (c) => c.charCodeAt(0)))));
  return { bytes: await doc.save({ useObjectStreams: false }), lines };
}

interface Row { text: string; x: number; end: number; y: number; h: number }
/** The rows of text on the page, read by pdf.js. */
async function rows(bytes: Uint8Array): Promise<Row[]> {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const task = pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 });
  const content = await (await (await task.promise).getPage(1)).getTextContent({ disableNormalization: true });
  await task.destroy();
  const by = new Map<number, { str: string; x: number; w: number; h: number }[]>();
  for (const i of content.items) if ('str' in i && i.str.trim()) {
    const y = Math.round(i.transform[5] * 10) / 10, l = by.get(y) ?? [];
    l.push({ str: i.str, x: i.transform[4], w: i.width, h: i.transform[3] });
    by.set(y, l);
  }
  return [...by].sort((a, b) => b[0] - a[0]).map(([y, l]) => {
    l.sort((a, b) => a.x - b.x);
    let text = '', end = l[0].x;
    for (const i of l) { text += (text && i.x - end > 1 && !/\s$/.test(text) ? ' ' : '') + i.str; end = i.x + i.w; }
    return { text: text.trim(), x: l[0].x, end, y, h: l[0].h };
  });
}

async function edit(bytes: Uint8Array, change: (s: string) => string, look?: TextLook, id = 0) {
  const s = await TextEditSession.open(bytes), b = s.blocks(0)[id];
  const r = await s.replaceBlock(0, id, b.text, change(b.text), look);
  return { ...r, rows: await rows(r.bytes), block: b };
}
const joined = (r: Row[]) => r.map((x) => x.text).join(' ');

describe('paragraphs', () => {
  it('finds the paragraph and what stands alone', async () => {
    const { bytes, lines } = await page({ more: 'BT /F2 12 Tf 40 280 Td (A heading) Tj ET BT /F1 12 Tf 40 60 Td (1. First) Tj 0 -15 Td (2. Second) Tj ET' });
    const blocks = (await TextEditSession.open(bytes)).blocks(0);
    expect(blocks.map((b) => b.text).sort()).toEqual([WORDS.join(' '), 'A heading', '1. First', '2. Second'].sort());
    expect(blocks.find((b) => b.text === WORDS.join(' '))!.lines).toHaveLength(lines.length);
  });

  it('wraps again after text was added, from the change on', async () => {
    const { bytes, lines } = await page();
    const r = await edit(bytes, (s) => s.replace('lazy dog', 'lazy and very sleepy old dog'));
    expect(joined(r.rows)).toBe(WORDS.join(' ').replace('lazy dog', 'lazy and very sleepy old dog'));
    expect(r.rows[0].text).toBe(lines[0]);
    for (const l of r.rows) { expect(l.x).toBeCloseTo(40, 1); expect(l.end).toBeLessThanOrEqual(261); }
    r.rows.forEach((l, i) => expect(l.y).toBeCloseTo(250 - i * 15, 1));
    expect(r.narrowed).toBe(1);
    expect(r.substitute).toBeUndefined();
  });

  it('pulls words up when text was removed, and can be edited again', async () => {
    const { bytes, lines } = await page();
    const want = WORDS.join(' ').replace(' brown fox jumps over the lazy dog', '');
    const r = await edit(bytes, (s) => s.replace(' brown fox jumps over the lazy dog', ''));
    expect(joined(r.rows)).toBe(want);
    expect(r.rows.length).toBeLessThan(lines.length);
    const again = await edit(r.bytes, (s) => s.replace('quick', 'quick brown fox jumps over the lazy dog'));
    expect(again.block.text).toBe(want);
    expect(joined(again.rows)).toBe(want.replace('quick', 'quick brown fox jumps over the lazy dog'));
    expect(again.rows.length).toBe(lines.length);
  });

  it.each(['justify', 'center', 'right'] as const)('keeps the alignment: %s', async (align) => {
    const { bytes } = await page({ align });
    const r = await edit(bytes, (s) => s.replace('cat sleeps', 'black and white cat sleeps soundly'));
    expect(joined(r.rows)).toBe(WORDS.join(' ').replace('cat sleeps', 'black and white cat sleeps soundly'));
    r.rows.forEach((l, i) => {
      if (align === 'center') expect((l.x + l.end) / 2).toBeCloseTo(150, 0);
      if (align === 'right') expect(Math.abs(l.end - 260)).toBeLessThan(0.6);
      if (align === 'justify') { expect(l.x).toBeCloseTo(40, 1); if (i < r.rows.length - 1) expect(Math.abs(l.end - 260)).toBeLessThan(0.6); }
    });
  });

  it('keeps the indent of the first line', async () => {
    const { bytes } = await page({ indent: 24 });
    const r = await edit(bytes, (s) => 'So ' + s.replace('The', 'the'));
    expect(r.rows[0].x).toBeCloseTo(64, 1);
    expect(r.rows[1].x).toBeCloseTo(40, 1);
  });

  it('keeps a typed line break', async () => {
    const { bytes } = await page();
    const r = await edit(bytes, (s) => s.replace('fox jumps', 'fox\njumps'));
    expect(r.rows[0].text).toBe('The quick brown fox');
    expect(r.rows[1].text.startsWith('jumps over')).toBe(true);
  });

  it('keeps the font and colour of words between two changes', async () => {
    const { bytes } = await page({ words: ['Aa'], more: 'BT /F1 12 Tf 40 200 Td (one two three) Tj /F2 12 Tf 1 0 0 rg ( bold) Tj /F1 12 Tf 0 g ( four five six seven) Tj 0 -15 Td (eight nine ten) Tj ET' });
    const s = await TextEditSession.open(bytes), b = s.blocks(0).find((x) => x.text.startsWith('one'))!;
    expect(b.text).toBe('one two three bold four five six seven eight nine ten');
    const r = await s.replaceBlock(0, b.id, b.text, b.text.replace('two', 'TWO').replace('five', 'FIVE'));
    const after = await TextEditSession.open(r.bytes);
    const show = (after as unknown as { read(p: number): { shows: { font: { name: string }; color: string; glyphs: { text: string }[] }[] } }).read(0).shows;
    const bold = show.filter((x) => x.font.name === 'Times-Bold').map((x) => x.glyphs.map((g) => g.text).join('')).join('');
    expect(bold.trim()).toBe('bold');
    expect(joined((await rows(r.bytes)).slice(1))).toBe('one TWO three bold four FIVE six seven eight nine ten');
  });

  it('does not write over text or drawings below', async () => {
    const long = (s: string) => s.replace('dog', 'dog ' + 'who is getting older every single day of the week '.repeat(4).trim());
    for (const more of ['BT /F1 12 Tf 40 160 Td (Something else is here) Tj ET', '40 150 200 20 re S', 'q 200 0 0 20 40 150 cm BI /W 1 /H 1 /CS /G /BPC 8 ID x EI Q'])
      await expect(edit((await page({ more })).bytes, long)).rejects.toMatchObject({ code: 'no-room' });
    // a table cell with the paragraph in it
    await expect(edit((await page({ more: '30 190 240 80 re S' })).bytes, long)).rejects.toMatchObject({ code: 'no-room' });
    // a frame around everything is no obstacle
    await expect(edit((await page({ more: '10 10 380 280 re S' })).bytes, long)).resolves.toBeTruthy();
  });

  it('changes size, colour and font', async () => {
    const { bytes, lines } = await page();
    const big = await edit(bytes, (s) => s, { size: 15 });
    expect(joined(big.rows)).toBe(WORDS.join(' '));
    expect(big.rows.length).toBeGreaterThan(lines.length);
    for (const l of big.rows) { expect(l.h).toBeCloseTo(15, 3); expect(l.end).toBeLessThanOrEqual(261); }
    const red = (await TextEditSession.open((await edit(bytes, (s) => s, { color: '#cc0000' })).bytes)).blocks(0)[0];
    expect(red).toMatchObject({ color: '#cc0000', text: WORDS.join(' ') });
    const serif = await edit(bytes, (s) => s, { family: 'serif', bold: true });
    expect((await TextEditSession.open(serif.bytes)).blocks(0)[0]).toMatchObject({ family: 'serif', bold: true, text: WORDS.join(' ') });
  });

  it('gives a line that stands alone a second line when it needs one', async () => {
    const { bytes } = await page({ words: ['A', 'single', 'line'] });
    const r = await edit(bytes, (s) => `${s} that goes on and on until it does not fit the width of this page any more`);
    expect(r.rows).toHaveLength(2);
    expect(r.rows[1].y).toBeLessThan(r.rows[0].y);
  });

  it('removes a paragraph', async () => {
    expect((await edit((await page()).bytes, () => '')).rows).toEqual([]);
  });
});

describe('text flow', () => {
  it('does not take a list, a table column or an address for a paragraph', () => {
    const line = (text: string, i: number, width = text.length * 6) => ({ start: 0, end: width, y: 100 - i * 14, height: 12, text, first: text.split(' ')[0].length * 6, key: 'a|' });
    expect(groupLines(['1,200.50', '1,300.75', '980.00'].map((t, i) => line(t, i)))).toHaveLength(3);
    expect(groupLines(['A long line that fills the whole column', 'Jane Doe', '12 Long Street', 'Springfield'].map((t, i) => line(t, i)))).toHaveLength(3);
    expect(groupLines(['Introduction to it ........ 1', 'The second one it is ....... 2'].map((t, i) => line(t, i)))).toHaveLength(2);
  });
  it('splits text where a line may end', () => {
    expect(tokens('a well-known 日本、語').map((t) => (t.glue ? '+' : '') + t.text)).toEqual(['a', 'well-', '+known', '日', '+本、', '+語']);
    expect(matchWords([{ text: 'a' }, { text: 'b' }, { text: 'c' }, { text: 'd' }], [{ text: 'a' }, { text: 'x' }, { text: 'c' }, { text: 'y' }, { text: 'd' }])).toEqual([0, -1, 2, -1, 3]);
  });
});
