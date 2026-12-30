import { PDFArray, PDFDict, PDFDocument, PDFName, PDFStream, StandardFonts } from 'pdf-lib';
import { existsSync, readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { TextEditSession } from '../../../web/src/sdk/editText';
import type { TextLook } from '../../../web/src/sdk/editText';
import { streamBytes } from '../../../web/src/sdk/pdfFonts';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';
import { levelsOf, readingOrderOf, visual } from '../../../web/src/sdk/textDirection';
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
  const runsOf = (line: string, y: number, base: 0 | 1) => {
    const runs: { width: number; draw: (x: number) => string }[] = [];
    for (const r of bidiRuns([line], loaded!.defaultScript, base)) {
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
  // a line goes the way its paragraph goes
  const lines: string[] = [], bases: (0 | 1)[] = [];
  for (const t of text) for (const [i, w] of t.split(' ').entries()) {
    const base = bidiLevels(Array.from(t).map((c) => c.codePointAt(0)!)).base;
    const longer = `${lines[lines.length - 1]} ${w}`;
    if (i && runsOf(longer, 0, base).reduce((x, r) => x + r.width, 0) <= width) lines[lines.length - 1] = longer; else { lines.push(w); bases.push(base); }
  }
  let out = '';
  lines.forEach((line, i) => {
    const runs = runsOf(line, 250 - i * 18, bases[i]);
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

const NUMBERS = ['חדשות PDF $50 לפסקה', 'חדשות PDF ₪50 לפסקה', 'חדשות PDF 50% לפסקה', 'השם הוא PDF 15%', 'الاسم هو PDF 15%', 'خبر PDF 15% جديد', '(ראו שם 12, PDF)', 'חדשות $50 לפסקה'];

describe('right-to-left text', () => {
  it('puts brackets with the words they belong to', async () => {
    for (const [text, from, to] of [
      ['افتح الملف في برنامج Adobe Reader (PDF) على جهازك.', 'جهازك', 'الهاتف'],
      ['افتح الملف في برنامج Adobe Reader على جهازك.', 'Reader', 'Reader (PDF)'],
      ['פתחו את הקובץ (PDF Studio) במחשב (או בטלפון) שלכם.', 'שלכם', 'שלנו'],
      ['הקובץ נפתח היום בבית world!', 'היום', 'עכשיו'],
    ]) {
      const { was, blocks } = await edit(await page([text]), (t) => t.replace(from, to));
      expect(was.text).toBe(text);
      expect(blocks.map((b) => b.text)).toEqual([text.replace(from, to)]);
    }
  });

  it('reads numbers next to Latin words and signs', () => {
    for (const text of NUMBERS) {
      const c = Array.from(text), seen = visual(bidiLevels(c.map((x) => x.codePointAt(0)!), 1).levels, 1).map((i) => c[i]);
      expect(readingOrderOf(seen.map((t, i) => ({ text: t, pos: i, end: i + 1 })))?.units.map((u) => u.text).join('')).toBe(text);
    }
  });

  it('keeps words whole after several edits', async () => {
    let s = await TextEditSession.open(await page([ARABIC], 360, 250)), text = ARABIC;
    for (const [from, to] of [['الكلمات من ', 'الكلمات من 2026 '], ['جديدة', 'جديدة سلام'], ['بقية النص', 'بقية 2026'], ['يوضح', 'والسلام']]) {
      const now = text.replace(from, to), r = await s.replaceBlock(0, 0, text, now);
      s = await TextEditSession.open(r.bytes);
      expect(s.blocks(0).map((b) => b.text)).toEqual([now]);
      text = now;
    }
  });

  it('keeps a percentage together at the start of a line', async () => {
    const text = 'يحصل كل من يسجل في الدورة قبل نهاية الشهر على خصم قدره حوالي 15% من السعر الكامل للدورة.';
    for (let width = 200; width < 330; width += 10) {
      const { was, blocks } = await edit(await page([text], 360, width), (t) => t.replace('الكامل', 'الأصلي'));
      expect(was.text).toBe(text);
      expect(blocks.map((b) => b.text)).toEqual([text.replace('الكامل', 'الأصلي')]);
    }
  });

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
      const units = found.units.map((u) => u.text), base = found.rtl ? 1 : 0;
      expect(visual(levelsOf(units, base, found.open, found.after), base).map((i) => units[i])).toEqual(shown);
    }
    expect(none / all).toBeLessThan(0.01);
  });
});

/**
 * mobile/shared/edit-rtl.json: what the web engine reads and writes in right-to-left pages, for the iOS and Android suites.
 * `orders`: the characters of a line from left to right, and the same in reading order. `content` is the page content after an
 * edit; it is left out when a word was drawn with another font, because each platform has its own, and `text` is then what counts.
 * After an intended change: UPDATE_FIXTURES=1 npx vitest run test/edit-rtl.test.ts
 */
describe('the shared right-to-left cases', () => {
  const file = join(web, '../mobile/shared/edit-rtl.json');
  const round = (v: number) => Math.round(v * 1000) / 1000;
  const URDU = 'یہ اردو کی ایک سطر ہے جس میں الفاظ ہیں';
  const MIXED = 'السعر 1,250.50 ريال (خصم 15%) من PDF Studio في 2026.';
  type Edit = [was: string, now: string, look?: TextLook];
  const CASES: { name: string; text: string[]; right?: number; width?: number; block?: number; edits: Edit[]; lines?: Edit[] }[] = [
    { name: 'Arabic paragraph', text: [ARABIC], width: 250, edits: [['طويل ', ''], ['طويل', 'قصير جدا'], ['كيف تنتقل الكلمات ', ''], ['', '', { size: 10 }], ['', '', { color: '#aa0000' }], [ARABIC, '']], lines: [['نص ', '']] },
    { name: 'Hebrew paragraph', text: [HEBREW], width: 250, edits: [['בעברית ', ''], ['(כמו כאן) ', ''], ['כאן', 'שם'], ['איך', 'איך כל'], ['', '', { size: 14 }]], lines: [['טקסט ', '']] },
    { name: 'numbers and Latin words', text: [MIXED], edits: [['1,250.50', '980'], ['PDF ', ''], ['2026', '2027'], ['15%', '15% + 5%'], ['ريال', 'درهم'], ['(خصم 15%) ', '']] },
    { name: 'Latin at the start and end', text: ['שלום 42% (כן) Hello, world!', 'العدد: ٣٤٥'], edits: [['Hello', 'Goodbye'], ['42', '7']] },
    { name: 'brackets around Latin words', text: ['افتح الملف في برنامج Adobe Reader (PDF) على جهازك.'], edits: [['جهازك', 'الهاتف'], ['برنامج ', ''], ['Adobe ', ''], ['(PDF) ', '']] },
    { name: 'Urdu', text: [URDU], edits: [['ایک ', ''], ['ایک', 'دو']] },
    { name: 'Arabic in a left-to-right line', text: ['The word for book is كتاب and it is short.'], edits: [['short', 'very short'], ['كتاب ', ''], ['كتاب', 'مكتبة كبيرة']] },
    { name: 'added to a left-to-right line', text: ['The word for book is short.'], right: 200, edits: [['is short', 'is مكتبة كبيرة or ספר, short']] },
    { name: 'a number on a line of its own', text: ['السعر الجديد في هذه السنة الدراسية القادمة هو', 'مبلغ 980'], edits: [['مبلغ ', '']] },
  ];
  const contentOf = async (bytes: Uint8Array) => {
    const doc = await PDFDocument.load(bytes, { updateMetadata: false }), c = doc.getPage(0).node.lookup(n('Contents'));
    const parts = c instanceof PDFArray ? c.asArray().map((r) => doc.context.lookup(r)) : [c];
    return parts.map((s) => Buffer.from(streamBytes(s as PDFStream)).toString('latin1')).join('\n');
  };

  it('are what the web engine does', async () => {
    // a new PDF has other font names and dates each time, so the ones in the file are used again
    const update = !!process.env.UPDATE_FIXTURES || !existsSync(file), old = update ? null : JSON.parse(readFileSync(file, 'utf8'));
    const cases = [];
    for (const [i, c] of CASES.entries()) {
      const pdf = old ? new Uint8Array(Buffer.from(old.cases[i].pdf, 'base64')) : await page(c.text, c.right, c.width), first = await TextEditSession.open(pdf), done: object[] = [];
      const describe = (l: { text: string; rtl?: boolean; quad: [number, number][]; size: number }) => ({ text: l.text, rtl: !!l.rtl, quad: l.quad.flat().map(round), size: round(l.size) });
      const run = async (kind: 'block' | 'line', [from, to, look]: Edit) => {
        const s = await TextEditSession.open(pdf), all = kind === 'block' ? s.blocks(0) : s.lines(0), it = all.find((b) => b.text.includes(from))!;
        const now = it.text.replace(from, to);
        const r = kind === 'block' ? await s.replaceBlock(0, it.id, it.text, now, look) : await s.replace(0, it.id, it.text, now);
        const after = await TextEditSession.open(r.bytes);
        done.push({ kind, id: it.id, now, look: look ?? {}, narrowed: r.narrowed, text: after.blocks(0).map((b) => b.text), rtl: after.blocks(0).map((b) => !!b.rtl), lines: after.lines(0).length, ...(r.substitute ? {} : { content: await contentOf(r.bytes) }) });
      };
      for (const e of c.edits) await run('block', e);
      for (const e of c.lines ?? []) await run('line', e);
      cases.push({ name: c.name, pdf: Buffer.from(pdf).toString('base64'), lines: first.lines(0).map(describe), blocks: first.blocks(0).map((b) => ({ ...describe(b), lines: b.lines })), edits: done });
    }
    const words = ['كتاب', 'سلام', 'שלום', 'PDF', 'Studio', '2026', '1,250.50', '15%', '،', '.', '-', '(هنا)', 'a', ':', '٣٤٥', '[x]'];
    let seed = 11;
    const next = (k: number) => { seed = Math.imul(seed, 48271) & 0x7fffffff; return (seed >> 8) % k; };
    const orders = [];
    while (orders.length < 250 + NUMBERS.length) {
      const typed: string = NUMBERS[orders.length] ?? Array.from({ length: 2 + next(6) }, () => words[next(words.length)]).join(' ');
      if (!/[\u0590-\u06ff]/.test(typed)) continue;
      const c = Array.from(typed), b = bidiLevels(c.map((x) => x.codePointAt(0)!)), shown = visual(b.levels, b.base).map((i) => c[i]);
      const found = readingOrderOf(shown.map((t, i) => ({ text: t, pos: i, end: i + 1 })));
      orders.push({ shown: shown.join(''), read: found ? found.units.map((u) => u.text).join('') : null, rtl: found ? !!found.rtl : null });
    }
    const json = JSON.stringify({ about: 'Written by packages/react-viewer/test/edit-rtl.test.ts', cases, orders }, null, 1) + '\n';
    if (old) expect(JSON.parse(json)).toEqual(old); else writeFileSync(file, json);
  });
});
