import { PDFDict, PDFDocument, PDFName, StandardFonts } from 'pdf-lib';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { TextEditSession } from '../../../web/src/sdk/editText';
import type { TextLook } from '../../../web/src/sdk/editText';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';
import { readingOrderOf, visual } from '../../../web/src/sdk/textDirection';
import { EmbeddedFonts, bidiLevels, bidiRuns, getTextShaper, glyphHex, loadShapingFonts, placeGlyphs, setTextShaper, visualLatin } from '../../../web/src/sdk/unicodeText';

const web = join(dirname(fileURLToPath(import.meta.url)), '../../../web');
const req = createRequire(join(web, 'noop.js'));
const fontFiles = (pkg: string, name: string) => {
  const dir = dirname(req.resolve(`@expo-google-fonts/${pkg}/package.json`));
  return { regular: join(dir, `400Regular/${name}_400Regular.ttf`), bold: join(dir, `700Bold/${name}_700Bold.ttf`), name };
};
const n = PDFName.of;

beforeAll(() => setTextShaper(harfBuzzShaper({
  devanagari: fontFiles('noto-sans-devanagari', 'NotoSansDevanagari'), arabic: fontFiles('noto-sans-arabic', 'NotoSansArabic'), hebrew: fontFiles('noto-sans-hebrew', 'NotoSansHebrew'),
}, async (path) => new Uint8Array(readFileSync(path)))));
afterAll(() => setTextShaper(undefined));

/** Lines that end at `right`, 18 apart, each run of letters in an operator of its own, as a browser prints them. */
async function page(text: string[], right = 360, width = Infinity) {
  const doc = await PDFDocument.create(), p = doc.addPage([400, 300]);
  const helv = await doc.embedFont(StandardFonts.Helvetica), fonts = new EmbeddedFonts(doc.context), used: Record<string, unknown> = { F1: helv.ref };
  const loaded = await loadShapingFonts(await getTextShaper(), text);
  const runsOf = (line: string, y: number) => {
    const runs: { width: number; draw: (x: number) => string }[] = [];
    for (const r of bidiRuns([line], loaded!.defaultScript)) {
      if (r.latin) {
        const s = visualLatin(r), width = Array.from(s).reduce((w, c) => w + helv.widthOfTextAtSize(c, 12), 0);
        runs.push({ width, draw: (x) => `BT /F1 12 Tf ${x.toFixed(3)} ${y} Td ${helv.encodeText(s)} Tj ET` });
        continue;
      }
      const font = loaded!.fonts.get(r.script as never)!.regular, placed = placeGlyphs(font, r.text, 12, r.rtl, r.script as never)!, { name, ref, codes } = fonts.use(font, placed.glyphs);
      used[name] = ref;
      runs.push({ width: placed.width, draw: (x) => placed.glyphs.map((g, k) => `BT /${name} 12 Tf ${(x + g.x).toFixed(3)} ${(y + g.dy).toFixed(3)} Td ${glyphHex([codes[k]])} Tj ET`).join('\n') });
    }
    return runs;
  };
  const lines: string[] = [];
  for (const t of text) for (const [i, w] of t.split(' ').entries()) {
    const longer = `${lines[lines.length - 1]} ${w}`;
    if (i && runsOf(longer, 0).reduce((x, r) => x + r.width, 0) <= width) lines[lines.length - 1] = longer; else lines.push(w);
  }
  let out = '';
  lines.forEach((line, i) => {
    const runs = runsOf(line, 250 - i * 18);
    let x = right - runs.reduce((w, r) => w + r.width, 0);
    for (const r of runs) { out += `${r.draw(x)}\n`; x += r.width; }
  });
  fonts.finish();
  p.node.set(n('Resources'), doc.context.obj({ Font: used } as never) as unknown as PDFDict);
  p.node.set(n('Contents'), doc.context.register(doc.context.stream(Uint8Array.from(out, (c) => c.charCodeAt(0)))));
  return doc.save();
}

async function edit(bytes: Uint8Array, change: (s: string) => string, look?: TextLook, id = 0) {
  const s = await TextEditSession.open(bytes), was = s.blocks(0)[id];
  const r = await s.replaceBlock(0, id, was.text, change(was.text), look), now = await TextEditSession.open(r.bytes);
  return { ...r, was, blocks: now.blocks(0), lines: now.lines(0) };
}
const right = (l: { quad: [number, number][] }) => Math.max(...l.quad.map((q) => q[0]));

const ARABIC = 'هذا نص عربي طويل يوضح كيف تنتقل الكلمات من سطر إلى السطر التالي عندما نضيف كلمات جديدة إلى الفقرة، ثم نقرأ بقية النص بهدوء.';
const HEBREW = 'זהו טקסט בעברית שמראה איך המילים עוברות משורה לשורה כאשר מוסיפים מילים חדשות (כמו כאן) לפסקה הזאת בעמוד.';

describe('right-to-left text', () => {
  it('reads what a page shows in the order people type it', async () => {
    const lines = ['السعر 1,250.50 ريال (خصم 15%) من PDF Studio في 2026.', 'שלום 42% (כן) Hello, world!', 'العدد: ٣٤٥'];
    const s = await TextEditSession.open(await page(lines));
    expect(s.lines(0).map((l) => [l.text, l.rtl, l.locked])).toEqual(lines.map((l) => [l, true, undefined]));
  });

  it.each([['Arabic', ARABIC], ['Hebrew', HEBREW]])('wraps an %s paragraph from its right edge', async (_, text) => {
    const words = text.split(' '), more = [...words.slice(0, 6), ...words.slice(1, 5), ...words.slice(6)].join(' ');
    const { was, blocks, lines } = await edit(await page([text], 360, 250), () => more);
    expect(was).toMatchObject({ text, rtl: true });
    expect(blocks.map((b) => b.text)).toEqual([more]);
    expect(lines.length).toBeGreaterThan(was.lines.length);
    for (const l of lines) expect(right(l)).toBeCloseTo(360, 0);
    expect(Math.min(...lines.map((l) => l.quad[0][0]))).toBeGreaterThan(105);
  });

  it('changes a number and Latin words inside, and leaves the right edge alone', async () => {
    const src = await page(['السعر 1,250.50 ريال (خصم 15%) من PDF Studio في 2026.']);
    const { blocks, lines } = await edit(src, (t) => t.replace('1,250.50', '980').replace('PDF', 'the PDF').replace('2026', '2027'));
    expect(blocks[0].text).toBe('السعر 980 ريال (خصم 15%) من the PDF Studio في 2027.');
    expect(right(lines[0])).toBeCloseTo(360, 1);
  });

  it('edits one line of a paragraph', async () => {
    const src = await page([HEBREW], 360, 250), s = await TextEditSession.open(src), all = s.lines(0).map((l) => l.text), i = all.findIndex((t) => t.includes('('));
    const r = await s.replace(0, i, all[i], all[i].replace('כמו', 'גם'));
    expect((await TextEditSession.open(r.bytes)).lines(0).map((x) => x.text)).toEqual(all.with(i, all[i].replace('כמו', 'גם')));
    await expect((await TextEditSession.open(src)).replace(0, i, all[i], 'מילה '.repeat(60).trim())).rejects.toMatchObject({ code: 'too-long' });
  });

  it('adds Arabic and Hebrew words to a left-to-right line', async () => {
    const s = await TextEditSession.open(await page(['The word for book is short.'], 200)), l = s.lines(0)[0];
    const r = await s.replace(0, l.id, l.text, 'The word for book is مكتبة كبيرة or ספר, short.');
    const [now] = (await TextEditSession.open(r.bytes)).lines(0);
    expect(now.text).toBe('The word for book is مكتبة كبيرة or ספר, short.');
    expect(now.rtl).toBeUndefined();
  });

  it('changes size and colour, and can be edited again', async () => {
    const first = await edit(await page([ARABIC], 360, 250), (t) => t, { size: 10, color: '#aa0000' });
    expect(first.blocks[0]).toMatchObject({ text: ARABIC, color: '#aa0000', rtl: true });
    expect(first.blocks[0].size).toBeCloseTo(10, 3);
    const second = await edit(first.bytes, (t) => t.replace('طويل ', ''));
    expect(second.blocks[0].text).toBe(ARABIC.replace('طويل ', ''));
  });

  it('keeps a number that wraps to a line of its own in the paragraph', async () => {
    const { blocks } = await edit(await page(['السعر الجديد في هذه السنة الدراسية القادمة هو', 'مبلغ 980']), (t) => t.replace('مبلغ ', ''));
    expect(blocks[0]).toMatchObject({ text: 'السعر الجديد في هذه السنة الدراسية القادمة هو 980', rtl: true });
  });

  it('finds an order that shows what the page shows, or none', () => {
    const words = ['كتاب', 'سلام', 'שלום', 'PDF', 'Studio', '2026', '1,250.50', '15%', '،', '.', '-', 'هنا', 'a', ':', '٣٤٥'];
    let seed = 7, none = 0, all = 0;
    const next = (k: number) => { seed = Math.imul(seed, 48271) & 0x7fffffff; return (seed >> 8) % k; };
    const seen = (t: string, base?: 0 | 1) => { const c = Array.from(t), b = bidiLevels(c.map((x) => x.codePointAt(0)!), base); return visual(b.levels, b.base).map((i) => c[i]); };
    for (let k = 0; k < 3000; k++) {
      const text = Array.from({ length: 2 + next(6) }, () => words[next(words.length)]).join(' ');
      if (!/[\u0590-\u06ff]/.test(text)) continue;
      const shown = seen(text), found = readingOrderOf(shown.map((t, i) => ({ text: t, pos: i, end: i + 1 })));
      all++;
      if (!found) { none++; continue; }
      expect(seen(found.units.map((u) => u.text).join(''), found.rtl ? 1 : 0)).toEqual(shown);
    }
    expect(none / all).toBeLessThan(0.01);
  });
});
