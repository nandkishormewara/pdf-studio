/**
 * Editing the text that is already in a PDF, one line at a time.
 *
 * 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
 * 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
 * 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew,
 *    in the same font when it has the characters, otherwise as whole words in a standard font of the same kind.
 * 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and
 *    leaves the text position as it was, so nothing else on the page moves. All other bytes stay the same.
 */
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFRef, PDFStream } from 'pdf-lib';
import type { PDFFont, PDFObject, PDFPage } from 'pdf-lib';
import { parseContent, splice } from './contentStream';
import type { Op, Operand } from './contentStream';
import { isStandardText, readFont, standardFontFor, streamBytes } from './pdfFonts';
import type { FontInfo } from './pdfFonts';
import { EmbeddedFonts, bidiRuns, bidiType, getTextShaper, glyphHex, loadShapingFonts, placeGlyphs, textHex } from './unicodeText';
import type { ShapingFonts } from './unicodeText';

type M = [number, number, number, number, number, number];
type Pt2 = [number, number];

export type EditErrorCode = 'too-long' | 'no-font' | 'line-break' | 'not-editable' | 'changed';
export class EditTextError extends Error {
  code: EditErrorCode;
  /** the characters no font can write, for 'no-font' */
  chars: string;
  constructor(code: EditErrorCode, message: string, chars = '') {
    super(message);
    this.code = code;
    this.chars = chars;
  }
}

/** Why a line can be seen but not edited. */
export type LockReason = 'right-to-left' | 'unreadable';

export interface EditableLine {
  id: number;
  text: string;
  /** corners in PDF user space: start of the baseline side, end, end of the upper side, start */
  quad: [Pt2, Pt2, Pt2, Pt2];
  /** height of the text in user space units */
  size: number;
  font: string;
  family: 'sans' | 'serif' | 'mono';
  bold: boolean;
  italic: boolean;
  /** #rrggbb of the first character */
  color: string;
  locked?: LockReason;
}

export interface EditResult {
  bytes: Uint8Array;
  /** the font used for characters the line's own font lacks */
  substitute?: string;
  /** less than 1 when the line was narrowed to stay on the page or clear of the text next to it */
  narrowed: number;
}

const mul = (a: M, b: M): M => [
  a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
  a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5],
];
const at = (m: M, x: number, y: number): Pt2 => [m[0] * x + m[2] * y + m[4], m[1] * x + m[3] * y + m[5]];
const nm = PDFName.of;
const f = (x: number) => { const s = (Math.round(x * 1e4) / 1e4).toString(); return /e/.test(s) ? '0' : s; };
const hex = (v: Uint8Array) => '<' + Array.from(v, (b) => b.toString(16).padStart(2, '0')).join('') + '>';

/** Text narrower than this share of its natural width is no longer accepted. */
const NARROWEST = 0.8;

interface Stream {
  bytes: Uint8Array;
  ops: Op[];
  resources: PDFDict | undefined;
  /** how the page gets here: each form's name and the operator that draws it */
  parent?: Stream;
  via?: { op: Op; name: string; form: PDFStream };
}

/** A text-showing operator. */
interface Show {
  stream: Stream;
  op: Op;
  font: FontInfo;
  fontName: string;
  size: number;
  tc: number;
  tw: number;
  /** horizontal scaling, 1 = 100% */
  th: number;
  rise: number;
  glyphs: Glyph[];
  /** total advance in text space */
  advance: number;
  /** text space to user space at the start of the operator */
  m: M;
  /** user space length of one unit of advance; negative with a negative font size, which writes the other way */
  unit: number;
  color: string;
  /** marked content around it that says with /ActualText how it reads */
  actualText: Label[];
}

/** Marked content; `dict` is there when it has an /ActualText. */
interface Label { stream: Stream; dict?: Extract<Operand, { t: 'dict' }> }

interface Glyph {
  show: Show;
  code: number;
  raw: Uint8Array;
  text: string | null;
  /** `text` comes from an /ActualText instead of the font */
  labelled?: boolean;
  /** advance from the start of the operator, and of the glyph itself, in text space */
  x: number;
  w: number;
  /** along and across the text direction in user space */
  pos: number;
  end: number;
  base: number;
  /** the same glyph drawn again on (nearly) the same place, as some programs do for bold or shadowed text */
  twins: Glyph[];
}

/** One unit of a line: a glyph, or a space that is only a gap. */
type Item = { g: Glyph; text: string } | { g: null; text: ' '; pos: number; end: number };

interface Line {
  items: Item[];
  dir: Pt2;
  base: number;
  height: number;
  pub: EditableLine;
}

interface PageData {
  shows: Show[];
  lines: Line[];
}

const isSpace = (s: string | null) => s !== null && /^[\s\u00a0]+$/.test(s);

export class TextEditSession {
  private doc: PDFDocument;
  private pages = new Map<number, PageData>();
  private fonts = new Map<PDFDict, FontInfo>();
  /** the codes of each font that the pages read so far draw */
  private seen = new Map<PDFDict, Set<number>>();
  private used = false;

  private constructor(doc: PDFDocument) { this.doc = doc; }

  static async open(bytes: Uint8Array): Promise<TextEditSession> {
    return new TextEditSession(await PDFDocument.load(bytes, { updateMetadata: false }));
  }

  /** The lines of text on a page (0-based) that can be seen, in the order the file draws them. */
  lines(page: number): EditableLine[] {
    return this.read(page).lines.map((l) => l.pub);
  }

  // ------------------------------------------------------------ reading

  private read(index: number): PageData {
    let data = this.pages.get(index);
    if (!data) {
      const shows = this.shows(this.doc.getPage(index));
      data = { shows, lines: makeLines(shows) };
      this.pages.set(index, data);
    }
    return data;
  }

  private fontOf(res: PDFDict | undefined, name: string): FontInfo | null {
    const fonts = res?.lookup(nm('Font'));
    const dict = fonts instanceof PDFDict ? fonts.lookup(nm(name)) : undefined;
    if (!(dict instanceof PDFDict)) return null;
    let info = this.fonts.get(dict);
    if (!info) this.fonts.set(dict, info = readFont(this.doc.context, dict));
    return info;
  }

  private shows(page: PDFPage): Show[] {
    const contents = page.node.Contents();
    const parts = contents instanceof PDFArray ? contents.asArray().map((r) => this.doc.context.lookup(r)) : [contents];
    const chunks: Uint8Array[] = [];
    for (const s of parts) if (s instanceof PDFStream) chunks.push(streamBytes(s), new Uint8Array([10]));
    const bytes = new Uint8Array(chunks.reduce((n, c) => n + c.length, 0));
    let o = 0;
    for (const c of chunks) { bytes.set(c, o); o += c.length; }
    const out: Show[] = [];
    this.walk({ bytes, ops: parseContent(bytes), resources: page.node.Resources() }, [1, 0, 0, 1, 0, 0], '#000000', out, 0, []);
    return out;
  }

  private walk(stream: Stream, ctm0: M, color0: string, out: Show[], depth: number, outer: Label[]) {
    let s = { ctm: ctm0, font: null as FontInfo | null, fontName: '', size: 0, tc: 0, tw: 0, th: 1, tl: 0, rise: 0, mode: 0, color: color0 };
    const stack: (typeof s)[] = [];
    let tm: M = [1, 0, 0, 1, 0, 0], tlm = tm;
    const marked: Label[] = [];
    const v = (op: Op, i: number) => { const a = op.args[i]; return a?.t === 'num' ? a.v : 0; };
    const move = (x: number, y: number) => { tlm = mul([1, 0, 0, 1, x, y], tlm); tm = tlm; };
    const show = (op: Op, items: Operand[]) => {
      const font = s.font;
      if (!font) return;
      const sh: Show = {
        stream, op, font, fontName: s.fontName, size: s.size, tc: s.tc, tw: s.tw, th: s.th, rise: s.rise, glyphs: [], advance: 0,
        m: mul(tm, s.ctm), unit: 0, color: s.color, actualText: [...outer, ...marked].filter((x) => x.dict),
      };
      sh.unit = Math.hypot(sh.m[0], sh.m[1]) * (s.size < 0 ? -1 : 1);
      const dir: Pt2 = [sh.m[0] / (sh.unit || 1), sh.m[1] / (sh.unit || 1)];
      const p0 = at(sh.m, 0, s.rise);
      const along0 = p0[0] * dir[0] + p0[1] * dir[1], base = p0[1] * dir[0] - p0[0] * dir[1];
      let x = 0;
      let used = this.seen.get(font.dict);
      if (!used) this.seen.set(font.dict, used = new Set());
      for (const it of items) {
        if (it.t === 'num') x -= (it.v / 1000) * s.size * s.th;
        if (it.t !== 'str') continue;
        for (let i = 0; i + font.bytesPerCode <= it.v.length; i += font.bytesPerCode) {
          const code = font.bytesPerCode === 2 ? it.v[i] * 256 + it.v[i + 1] : it.v[i];
          used.add(code);
          const w = (font.width(code) * s.size + s.tc + (font.bytesPerCode === 1 && code === 32 ? s.tw : 0)) * s.th;
          sh.glyphs.push({
            show: sh, code, raw: it.v.slice(i, i + font.bytesPerCode), text: font.text(code), x, w,
            pos: along0 + x * sh.unit, end: along0 + (x + w - s.tc * s.th) * sh.unit, base, twins: [],
          });
          x += w;
        }
      }
      sh.advance = x;
      tm = mul([1, 0, 0, 1, x, 0], tm);
      // invisible text (behind a scan) and clipping text are not what the reader sees
      if (sh.glyphs.length && sh.unit && s.size && s.th > 0 && s.mode !== 3 && s.mode < 7) out.push(sh);
    };
    const hexColor = (r: number, g: number, b: number) => '#' + [r, g, b].map((c) => Math.round(Math.min(1, Math.max(0, c)) * 255).toString(16).padStart(2, '0')).join('');
    for (const op of stream.ops) {
      switch (op.op) {
        case 'q': stack.push({ ...s }); break;
        case 'Q': s = stack.pop() ?? s; break;
        case 'cm': s.ctm = mul([0, 1, 2, 3, 4, 5].map((i) => v(op, i)) as M, s.ctm); break;
        case 'BT': tm = tlm = [1, 0, 0, 1, 0, 0]; break;
        case 'Tf': {
          const name = op.args[0];
          if (name?.t === 'name') { s.fontName = name.v; s.font = this.fontOf(stream.resources, name.v); }
          s.size = v(op, 1);
          break;
        }
        case 'gs': {
          const name = op.args[0], states = stream.resources?.lookup(nm('ExtGState'));
          const gs = name?.t === 'name' && states instanceof PDFDict ? states.lookup(nm(name.v)) : undefined;
          // a font set through a graphics state has no resource name to come back to: leave such text alone
          if (gs instanceof PDFDict && gs.has(nm('Font'))) s.font = null;
          break;
        }
        case 'Tc': s.tc = v(op, 0); break;
        case 'Tw': s.tw = v(op, 0); break;
        case 'Tz': s.th = v(op, 0) / 100; break;
        case 'TL': s.tl = v(op, 0); break;
        case 'Ts': s.rise = v(op, 0); break;
        case 'Tr': s.mode = v(op, 0); break;
        case 'Td': move(v(op, 0), v(op, 1)); break;
        case 'TD': s.tl = -v(op, 1); move(v(op, 0), v(op, 1)); break;
        case 'T*': move(0, -s.tl); break;
        case 'Tm': tm = tlm = [0, 1, 2, 3, 4, 5].map((i) => v(op, i)) as M; break;
        case 'Tj': show(op, op.args); break;
        case 'TJ': if (op.args[0]?.t === 'arr') show(op, op.args[0].v); break;
        case "'": move(0, -s.tl); show(op, op.args); break;
        case '"': s.tw = v(op, 0); s.tc = v(op, 1); move(0, -s.tl); show(op, op.args.slice(2)); break;
        case 'g': s.color = hexColor(v(op, 0), v(op, 0), v(op, 0)); break;
        case 'rg': s.color = hexColor(v(op, 0), v(op, 1), v(op, 2)); break;
        case 'k': { const k = 1 - v(op, 3); s.color = hexColor((1 - v(op, 0)) * k, (1 - v(op, 1)) * k, (1 - v(op, 2)) * k); break; }
        case 'cs': s.color = '#000000'; break;
        case 'sc': case 'scn': {
          const c = op.args.filter((a) => a.t === 'num').map((_, i) => v(op, i));
          if (c.length === 1) s.color = hexColor(c[0], c[0], c[0]);
          else if (c.length === 3) s.color = hexColor(c[0], c[1], c[2]);
          break;
        }
        case 'BMC': marked.push({ stream }); break;
        case 'BDC': {
          const d = op.args[1];
          marked.push(d?.t === 'dict' && d.v.has('ActualText') ? { stream, dict: d } : { stream });
          break;
        }
        case 'EMC': marked.pop(); break;
        case 'Do': {
          const name = op.args[0], xo = stream.resources?.lookup(nm('XObject'));
          const form = name?.t === 'name' && xo instanceof PDFDict ? xo.lookup(nm(name.v)) : undefined;
          if (!(form instanceof PDFStream) || form.dict.lookup(nm('Subtype')) !== nm('Form') || depth > 8) break;
          const own = form.dict.lookup(nm('Resources')), matrix = form.dict.lookup(nm('Matrix'));
          const bytes = streamBytes(form);
          this.walk({
            bytes, ops: parseContent(bytes), resources: own instanceof PDFDict ? own : stream.resources,
            parent: stream, via: { op, name: (name as { v: string }).v, form },
          }, matrix instanceof PDFArray ? mul(matrix.asArray().map((x) => Number(String(this.doc.context.lookup(x)))) as M, s.ctm) : s.ctm, s.color, out, depth + 1, [...outer, ...marked]);
          break;
        }
      }
    }
  }

  // ------------------------------------------------------------ editing

  /** A code of `font` that writes `ch` and is certain to have a glyph. */
  private codeFor(font: FontInfo, ch: string): number | null {
    const codes = font.codes(ch);
    if (!codes.length) return null;
    const known = () => codes.find((c) => this.seen.get(font.dict)?.has(c));
    let c = known();
    if (c === undefined && font.complete) c = codes.find((x) => font.width(x) > 0);
    // a subset font has only the characters the document uses: look for this one on the other pages
    for (let i = 0; c === undefined && i < Math.min(this.doc.getPageCount(), 300); i++) {
      if (this.pages.has(i)) continue;
      this.read(i);
      c = known();
    }
    return c ?? null;
  }

  /**
   * Replaces the text of line `id` (from `lines(page)`) and returns the new file. `was` guards against editing another
   * line than the one that was shown. An empty text removes the line. The session can't be used afterwards.
   */
  async replace(page: number, id: number, was: string, now: string): Promise<EditResult> {
    if (this.used) throw new EditTextError('changed', 'The document has changed. Try again.');
    const data = this.read(page), line = data.lines[id];
    if (!line || line.pub.text !== was) throw new EditTextError('changed', 'The document has changed. Try again.');
    if (line.pub.locked) throw new EditTextError('not-editable', 'This line can\'t be edited.');
    if (/[\r\n\u2028\u2029]/.test(now)) throw new EditTextError('line-break', 'A line can\'t contain a line break.');
    // eslint-disable-next-line no-control-regex -- control characters can't be drawn
    const text = now.normalize('NFC').replace(/\t/g, ' ').replace(/[\u0000-\u001f\u007f]/g, '');
    const rtl = Array.from(text).find((c) => { const t = bidiType(c.codePointAt(0)!); return t === 'R' || t === 'AL'; });
    if (rtl) throw new EditTextError('no-font', 'Right-to-left text can\'t be added to a line.', rtl);
    this.used = true;

    const items = line.items;
    let from = 0, to = items.length, a = 0, b = text.length;
    // a glyph that reads as nothing (a mark drawn apart from its letter) belongs to the glyph before it
    while (from < to && text.startsWith(items[from].text, a) && a + items[from].text.length <= b) a += items[from++].text.length;
    while (to > from && b - items[to - 1].text.length >= a && text.slice(0, b).endsWith(items[to - 1].text)) b -= items[--to].text.length;
    while (to < items.length && items[to].text === '') to++;

    // where the new characters go: into the operator of the first glyph they replace, or of the one before
    const anchorOf = () => {
      // not into a labelled word that stays: its label would no longer be true
      const free = (i: Item) => i.g && !i.g.show.actualText.length;
      const before = items.slice(0, from).reverse(), after = items.slice(from);
      const hit = items.slice(from, to).find((i) => i.g && !isSpace(i.text)) ?? before.find(free) ?? after.find(free) ?? before.find((i) => i.g) ?? after.find((i) => i.g);
      return hit!.g!;
    };
    let anchor = anchorOf();
    const inFont = (s: string) => Array.from(s).every((ch) => ch === ' ' || this.codeFor(anchor.show.font, ch) !== null);
    const complex = (s: string) => COMPLEX.test(s);
    if (!inFont(text.slice(a, b)) || complex(text.slice(a, b)) || complex(items.slice(from, to).map((i) => i.text).join(''))) {
      // another font, or letters that join: replace whole words, so that no word is written in two fonts
      while (from > 0 && !isSpace(items[from - 1].text)) a -= items[--from].text.length;
      while (to < items.length && !isSpace(items[to].text)) b += items[to++].text.length;
      anchor = anchorOf();
    }
    const middle = text.slice(a, b);

    // measure
    const sh = anchor.show;
    const spaces: number[] = [];
    items.forEach((it, i) => {
      const p = items[i - 1], q = items[i + 1];
      if (isSpace(it.text) && p?.g && q?.g && !isSpace(p.text) && !isSpace(q.text)) spaces.push(q.g.pos - p.g.end);
    });
    const space = spaces.length ? spaces.reduce((x, y) => x + y, 0) / spaces.length : 0;
    const fonts = new Embedder(this.doc, sh.stream);
    const { draws, width } = await this.layOut(middle, sh, space, fonts);
    const startOf = (i: Item) => (i.g ? i.g.pos : i.pos), endOf = (i: Item) => (i.g ? i.g.end : i.end);
    const lineStart = startOf(items[0]), lineEnd = endOf(items[items.length - 1]);
    const m0 = from < to ? startOf(items[from]) : from > 0 ? endOf(items[from - 1]) : lineStart;
    const oldEnd = from < to ? endOf(items[to - 1]) : m0;
    const shift = m0 + width - oldEnd;
    const newEnd = to < items.length ? lineEnd + shift : m0 + width;
    const limit = Math.max(lineEnd, this.room(this.doc.getPage(page), data, line));
    let narrow = 1;
    if (newEnd > limit + 0.01) {
      narrow = (limit - lineStart) / (newEnd - lineStart);
      if (narrow < NARROWEST) throw new EditTextError('too-long', 'This text is too long for the line.');
    }
    const place = (p: number) => lineStart + (p - lineStart) * narrow;

    // the new place of every glyph of the line; null: removed
    const target = new Map<Glyph, number | null>();
    items.forEach((it, i) => {
      if (!it.g) return;
      const to_ = i < from ? place(it.g.pos) : i < to ? null : place(it.g.pos + shift);
      target.set(it.g, to_);
      for (const t of it.g.twins) target.set(t, to_ === null ? null : to_ + (t.pos - it.g.pos));
    });
    const added = new Map<Show, { draws: Draw[]; from: number }[]>();
    if (draws.length) {
      const into = [anchor, ...anchor.twins.filter((t) => t.show.stream === sh.stream && t.show.font === sh.font && t.show.size === sh.size)];
      for (const g of into) {
        const l = added.get(g.show) ?? [];
        l.push({ draws, from: place(m0) + (g === anchor ? 0 : g.pos - anchor.pos) });
        added.set(g.show, l);
      }
    }

    // rewrite the operators
    const edits = new Map<Stream, { start: number; end: number; text: string }[]>();
    const editsOf = (s: Stream) => { let l = edits.get(s); if (!l) edits.set(s, l = []); return l; };
    const stale = new Set<Operand>();
    for (const show of new Set([...target.keys()].map((g) => g.show))) {
      const moved = show.glyphs.some((g) => { const t = target.get(g); return t !== undefined && (t === null || Math.abs(t - g.pos) > 1e-6); });
      if (!moved && narrow === 1 && !added.has(show)) continue;
      editsOf(show.stream).push({ start: show.op.start, end: show.op.end, text: writeShow(show, target, added.get(show) ?? [], narrow) });
      if (!added.has(show) && !show.glyphs.some((g) => target.get(g) === null)) continue; // moved, but reads the same
      for (const { stream, dict } of show.actualText) {
        if (!dict || stale.has(dict)) continue;
        stale.add(dict);
        const [start, end] = dict.at.get('ActualText')!;
        editsOf(stream).push({ start, end, text: '' });
      }
    }
    if (edits.size) await this.write(page, edits, fonts);
    return { bytes: await this.doc.save(), substitute: fonts.substitute, narrowed: narrow };
  }

  /** How far along its direction a line may reach: up to the text next to it, or a right margin like the left one. */
  private room(page: PDFPage, data: PageData, line: Line): number {
    const box = page.getCropBox();
    const corners: Pt2[] = [[box.x, box.y], [box.x + box.width, box.y], [box.x, box.y + box.height], [box.x + box.width, box.y + box.height]];
    const side = corners.map((c) => c[0] * line.dir[0] + c[1] * line.dir[1]);
    const lo = Math.min(...side), hi = Math.max(...side);
    const start = (l: Line) => { const i = l.items[0]; return i.g ? i.g.pos : i.pos; };
    const end = (l: Line) => { const i = l.items[l.items.length - 1]; return i.g ? i.g.end : i.end; };
    const same = data.lines.filter((l) => Math.abs(l.dir[0] - line.dir[0]) < 0.01 && Math.abs(l.dir[1] - line.dir[1]) < 0.01);
    const margin = Math.max(0, Math.min(...same.map(start)) - lo);
    let limit = Math.max(hi - margin, ...same.map(end).filter((e) => e <= hi));
    for (const l of same)
      if (l !== line && start(l) >= end(line) - 0.01 && l.base < line.base + line.height * 0.9 && l.base + l.height * 0.9 > line.base) limit = Math.min(limit, start(l) - line.height * 0.5);
    return limit;
  }

  /** Lays out new text from position 0 along the line, in user space. */
  private async layOut(text: string, sh: Show, space: number, fonts: Embedder): Promise<{ draws: Draw[]; width: number }> {
    const draws: Draw[] = [];
    let x = 0;
    const own = Array.from(text).map((ch) => ({ ch, code: this.codeFor(sh.font, ch) }));
    const k = sh.th * sh.unit;
    const blank = own.find((c) => c.ch === ' ')?.code ?? null;
    const addSpace = () => {
      const natural = blank === null ? 0.25 * sh.size : sh.font.width(blank) * sh.size + sh.tc + (sh.font.bytesPerCode === 1 && blank === 32 ? sh.tw : 0);
      if (blank !== null) draws.push({ x, hex: codeHex(sh.font, blank), advance: natural, font: null, rise: 0 });
      x += space > 0 ? space + sh.tc * k : natural * k;
    };
    // word by word: a word with a character the font lacks is written in the other font as a whole
    for (const word of text.split(/( )/)) {
      if (word === ' ') { addSpace(); continue; }
      if (!word) continue;
      const codes = Array.from(word).map((ch) => ({ ch, code: this.codeFor(sh.font, ch) }));
      const complex = COMPLEX.test(word);
      if (!complex && codes.every((c) => c.code !== null)) {
        for (const { code } of codes) {
          const adv = sh.font.width(code!) * sh.size + sh.tc;
          draws.push({ x, hex: codeHex(sh.font, code!), advance: adv, font: null, rise: 0 });
          x += adv * k;
        }
        continue;
      }
      for (const d of await fonts.write(word, sh)) {
        draws.push({ ...d, x: x + d.x * k });
        if (d.last !== undefined) x += d.last * k;
      }
    }
    if (draws.length && !/\s$/.test(text)) x -= sh.tc * k; // spacing after the last character is not part of the line
    return { draws, width: x };
  }

  private async write(page: number, edits: Map<Stream, { start: number; end: number; text: string }[]>, fonts: Embedder) {
    const ctx = this.doc.context;
    await fonts.finish();
    // deepest forms first: a changed form is written as a copy, which its parent then draws instead of the original
    const depth = (s: Stream): number => (s.parent ? 1 + depth(s.parent) : 0);
    const renames = new Map<Stream, Map<string, PDFRef>>();
    const old: PDFRef[] = [];
    for (;;) {
      const stream = [...edits.keys()].sort((x, y) => depth(y) - depth(x))[0];
      if (!stream) break;
      const bytes = splice(stream.bytes, edits.get(stream)!);
      edits.delete(stream);
      const extra = { Font: stream === fonts.stream ? fonts.resources : new Map<string, PDFObject>(), XObject: renames.get(stream) ?? new Map<string, PDFObject>() };
      const resources = extendResources(this.doc, stream.resources, extra);
      if (!stream.parent) {
        const node = this.doc.getPage(page).node;
        const was = node.get(nm('Contents')), list = node.Contents();
        if (was instanceof PDFRef) old.push(was);
        if (list instanceof PDFArray) for (const x of list.asArray()) if (x instanceof PDFRef) old.push(x);
        node.set(nm('Contents'), ctx.register(ctx.flateStream(bytes)));
        if (resources) node.set(nm('Resources'), resources);
        continue;
      }
      const { form, op } = stream.via!;
      const formRef = ctx.getObjectRef(form);
      if (formRef) old.push(formRef);
      const copy = ctx.flateStream(bytes);
      for (const [key, value] of form.dict.entries()) if (!['/Filter', '/DecodeParms', '/Length'].includes(key.toString())) copy.dict.set(key, value);
      if (resources) copy.dict.set(nm('Resources'), resources);
      const names = renames.get(stream.parent) ?? new Map<string, PDFRef>();
      renames.set(stream.parent, names);
      const taken = stream.parent.resources?.lookup(nm('XObject'));
      let i = names.size;
      while (taken instanceof PDFDict && taken.has(nm(`PSX${i}`))) i++;
      names.set(`PSX${i}`, ctx.register(copy));
      const l = edits.get(stream.parent) ?? [];
      l.push({ start: op.start, end: op.end, text: `/PSX${i} Do` });
      edits.set(stream.parent, l);
    }
    // the text as it was must not stay behind in the file, unless another page still draws it
    const inUse = reachable(this.doc);
    for (const ref of old) if (!inUse.has(ref)) ctx.delete(ref);
  }
}

/** Every object the document can reach. */
function reachable(doc: PDFDocument): Set<PDFRef> {
  const seen = new Set<PDFRef>();
  const { Root, Info, Encrypt } = doc.context.trailerInfo;
  const todo: (PDFObject | undefined)[] = [Root, Info, Encrypt];
  while (todo.length) {
    let o = todo.pop();
    if (o instanceof PDFRef) {
      if (seen.has(o)) continue;
      seen.add(o);
      o = doc.context.lookup(o);
    }
    if (o instanceof PDFStream) o = o.dict;
    if (o instanceof PDFDict) todo.push(...o.values());
    else if (o instanceof PDFArray) todo.push(...o.asArray());
  }
  return seen;
}

/** The resources with entries added, as a copy: the original may be shared with other pages. */
function extendResources(doc: PDFDocument, res: PDFDict | undefined, extra: Record<string, Map<string, PDFObject>>): PDFDict | null {
  if (Object.values(extra).every((m) => !m.size)) return null;
  const out = doc.context.obj({}) as PDFDict;
  for (const [k, v] of res?.entries() ?? []) out.set(k, v);
  for (const [kind, add] of Object.entries(extra)) {
    if (!add.size) continue;
    const old = res?.lookup(nm(kind)), d = doc.context.obj({}) as PDFDict;
    if (old instanceof PDFDict) for (const [k, v] of old.entries()) d.set(k, v);
    for (const [name, v] of add) d.set(nm(name), v);
    out.set(nm(kind), d);
  }
  return out;
}

// ---------------------------------------------------------------- lines

const COMPLEX = /[\p{M}\p{Script=Devanagari}]/u;
/** Look-alikes of Chinese characters that some programs name instead of the character itself. */
const RADICAL = /[\u2e80-\u2fdf]/;

/** The text of an /ActualText. */
function labelText(o: Operand | undefined): string {
  if (o?.t !== 'str') return '';
  if (o.v[0] === 0xfe && o.v[1] === 0xff) return new TextDecoder('utf-16be').decode(o.v.subarray(2));
  return Array.from(o.v, (c) => String.fromCharCode(c)).join('');
}

/**
 * Shaped text has glyphs that stand for no character of their own (a mark drawn apart from its letter, letters that joined),
 * which the font may leave unnamed. An /ActualText around them says how they read. When the named glyphs already add up
 * to it, the others read as nothing. Otherwise the glyphs are taken as one unit, which its first glyph stands for.
 */
function applyLabels(shows: Show[]) {
  const within = new Map<Operand, { text: string; glyphs: Glyph[] }>();
  for (const show of shows) for (const { dict } of show.actualText) {
    if (!dict) continue;
    let e = within.get(dict);
    if (!e) within.set(dict, e = { text: '', glyphs: [] });
    for (const g of show.glyphs) { e.glyphs.push(g); e.text += g.text ?? ''; }
  }
  for (const [dict, { text, glyphs }] of within) {
    const label = dict.t === 'dict' ? labelText(dict.v.get('ActualText')) : '';
    const unnamed = glyphs.some((g) => g.text === null);
    // a label inside a label that was used already says nothing new
    if (!label || glyphs.some((g) => g.labelled) || !(unnamed || (text !== label && (COMPLEX.test(label) || RADICAL.test(text))))) continue;
    if (text === label) { for (const g of glyphs) g.text ??= ''; continue; }
    // one word at a time: a label that spans lines or words can't be told apart
    const [first] = glyphs, height = Math.abs(first.show.size) * Math.hypot(first.show.m[2], first.show.m[3]);
    if (/\s/.test(label) || glyphs.some((g) => Math.abs(g.base - first.base) > height * 0.6)) continue;
    glyphs.forEach((g, i) => { g.text = i ? '' : label; g.labelled = true; });
  }
}

function makeLines(shows: Show[]): Line[] {
  applyLabels(shows);
  interface Piece { glyphs: Glyph[]; dir: Pt2; base: number; height: number; order: number }
  const pieces: Piece[] = [];
  const heightOf = (s: Show) => Math.abs(s.size) * Math.hypot(s.m[2], s.m[3]);
  const grid = new Map<string, Glyph[]>();
  for (const s of shows) {
    const dir: Pt2 = [s.m[0] / s.unit, s.m[1] / s.unit], height = heightOf(s);
    let cur: Piece | null = null;
    const last = pieces[pieces.length - 1];
    for (const g of s.glyphs) {
      // drawn again on the same spot?
      if (!isSpace(g.text)) {
        const cell = (dx: number, dy: number) => `${Math.round(g.pos / 2) + dx},${Math.round(g.base / 2) + dy},${g.code}`;
        let twin: Glyph | undefined;
        for (let dx = -1; dx <= 1 && !twin; dx++)
          for (let dy = -1; dy <= 1 && !twin; dy++)
            twin = grid.get(cell(dx, dy))?.find((o) => o.show !== s && o.show.font === s.font && Math.abs(o.pos - g.pos) < height * 0.1 && Math.abs(o.base - g.base) < height * 0.1);
        if (twin) { twin.twins.push(g); continue; }
        const l = grid.get(cell(0, 0));
        if (l) l.push(g); else grid.set(cell(0, 0), [g]);
      }
      const prev: Piece | null = cur ?? last ?? null;
      if (prev && joins(prev, { dir, base: g.base, height }, g.pos)) { cur = prev; cur.glyphs.push(g); } else {
        cur = { glyphs: [g], dir, base: g.base, height, order: pieces.length };
        pieces.push(cur);
      }
    }
  }
  // pieces drawn out of order: join what follows on the same baseline
  const byRow = pieces.filter((p) => p.glyphs.some((g) => !isSpace(g.text)))
    .sort((p, q) => Math.round(p.dir[0] * 100) - Math.round(q.dir[0] * 100) || Math.round(p.dir[1] * 100) - Math.round(q.dir[1] * 100) || p.base - q.base);
  for (let i = 0, to: number; i < byRow.length; i = to) {
    for (to = i + 1; to < byRow.length && Math.abs(byRow[to].dir[0] - byRow[i].dir[0]) < 0.01 && Math.abs(byRow[to].base - byRow[to - 1].base) < 0.5;) to++;
    byRow.splice(i, to - i, ...byRow.slice(i, to).sort((p, q) => p.glyphs[0].pos - q.glyphs[0].pos));
  }
  const joined: Piece[] = [];
  for (const p of byRow) {
    const prev = joined[joined.length - 1];
    if (prev && joins(prev, p, p.glyphs[0].pos)) { prev.glyphs.push(...p.glyphs); prev.order = Math.min(prev.order, p.order); } else joined.push(p);
  }
  return joined.sort((p, q) => p.order - q.order).map((p, id) => finishLine(p.glyphs, p.dir, p.base, p.height, id));
}

function joins(p: { glyphs: Glyph[]; dir: Pt2; base: number; height: number }, q: { dir: Pt2; base: number; height: number }, pos: number): boolean {
  const h = Math.min(p.height, q.height), gap = pos - p.glyphs[p.glyphs.length - 1].end;
  return Math.abs(p.dir[0] - q.dir[0]) < 0.01 && Math.abs(p.dir[1] - q.dir[1]) < 0.01 && Math.abs(p.base - q.base) < h * 0.1
    && Math.max(p.height, q.height) < h * 1.6 && gap > -h * 0.5 && gap < h * 1.2;
}

function finishLine(glyphs: Glyph[], dir: Pt2, base: number, height: number, id: number): Line {
  while (isSpace(glyphs[glyphs.length - 1].text)) glyphs.pop();
  while (isSpace(glyphs[0].text)) glyphs.shift();
  const items: Item[] = [];
  glyphs.forEach((g, i) => {
    const p = glyphs[i - 1];
    if (p && g.pos - p.end > height * 0.15 && !isSpace(p.text) && !isSpace(g.text) && g.text !== '') items.push({ g: null, text: ' ', pos: p.end, end: g.pos });
    items.push({ g, text: g.text ?? '\ufffd' });
  });
  const text = items.map((i) => i.text).join('');
  const first = glyphs[0], last = glyphs[glyphs.length - 1], font = first.show.font;
  const point = (along: number, up: number): Pt2 => [along * dir[0] - (base + up) * dir[1], along * dir[1] + (base + up) * dir[0]];
  // text drawn upside down (a flipped page) has its upper side the other way
  const flip = first.show.m[0] * first.show.m[3] - first.show.m[1] * first.show.m[2] < 0 ? -1 : 1;
  const chars = Array.from(text);
  // eslint-disable-next-line no-control-regex -- such codes come from broken ToUnicode maps
  const strange = glyphs.filter((g) => g.text === null || /[\ufffd\u0000-\u0008]/.test(g.text)).length;
  const locked: LockReason | undefined = chars.some((c) => { const t = bidiType(c.codePointAt(0)!); return t === 'R' || t === 'AL'; }) ? 'right-to-left'
    : glyphs.some((g) => g.show.font.unsupported && !g.labelled) || strange > glyphs.length * 0.3 || (strange > 0 && COMPLEX.test(text))
      || (glyphs.some((g) => g.show.font.guessed && !g.labelled) && chars.filter((c) => /[\p{L}\p{N}\s]/u.test(c)).length < chars.length * 0.7) ? 'unreadable' : undefined;
  return {
    items, dir, base, height,
    pub: {
      id, text, size: height, font: font.name, family: font.family, bold: font.bold, italic: font.italic, color: first.show.color, locked,
      quad: [point(first.pos, -0.22 * height * flip), point(last.end, -0.22 * height * flip), point(last.end, 0.85 * height * flip), point(first.pos, 0.85 * height * flip)],
    },
  };
}

// ---------------------------------------------------------------- writing

interface Draw {
  /** where it starts: user space along the line (from the start of the new text) */
  x: number;
  hex: string;
  /** natural advance in text space before horizontal scaling */
  advance: number;
  /** resource name, or null for the operator's own font */
  font: string | null;
  rise: number;
  /** shaped text it is part of, written as /ActualText so that other readers copy it exactly */
  span?: { text: string };
}

const codeHex = (font: FontInfo, code: number) => '<' + code.toString(16).padStart(font.bytesPerCode * 2, '0') + '>';

/** The operator with its glyphs at their new places. It ends where the original ended. */
function writeShow(sh: Show, target: Map<Glyph, number | null>, added: { draws: Draw[]; from: number }[], narrow: number): string {
  const origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit;
  const local = (pos: number) => (pos - origin) / sh.unit;
  const all: (Draw & { squeeze: boolean })[] = [];
  for (const g of sh.glyphs) {
    const t = target.get(g);
    if (t === null) continue;
    all.push({ x: local(t ?? g.pos), hex: hex(g.raw), advance: g.w / sh.th, font: null, rise: 0, squeeze: t !== undefined });
  }
  for (const { draws, from } of added) for (const d of draws) all.push({ ...d, x: local(from + d.x * narrow), squeeze: true });
  all.sort((p, q) => (p.x - q.x) * Math.sign(sh.unit));

  let out = '', arr = '', font: string | null = null, rise = 0, th = sh.th, x = 0, span: Draw['span'];
  const flush = () => { if (arr) out += `[${arr}] TJ `; arr = ''; };
  const gap = (to: number) => {
    const n = -((to - x) * 1000) / (sh.size * th);
    if (Math.abs(n) > 0.05) { arr += `${f(n)} `; x -= (Number(f(n)) / 1000) * sh.size * th; }
  };
  const state = (nextFont: string | null, nextRise: number, nextTh: number) => {
    if (nextFont !== font) { flush(); out += `/${nextFont ?? escapeName(sh.fontName)} ${f(sh.size)} Tf `; font = nextFont; }
    if (nextRise !== rise) { flush(); out += `${f(sh.rise + nextRise)} Ts `; rise = nextRise; }
    if (nextTh !== th) { flush(); out += `${f(nextTh * 100)} Tz `; th = nextTh; }
  };
  const label = (next: Draw['span']) => {
    if (next === span) return;
    flush();
    if (span) out += 'EMC ';
    if (next) out += `/Span <</ActualText ${textHex(next.text)}>> BDC `;
    span = next;
  };
  for (const d of all) {
    label(d.span);
    state(d.font, d.rise, d.squeeze ? sh.th * narrow : sh.th);
    gap(d.x);
    arr += d.hex;
    x += d.advance * th;
  }
  label(undefined);
  state(null, 0, sh.th);
  gap(sh.advance);
  flush();
  const num = (i: number) => { const v = sh.op.args[i]; return v?.t === 'num' ? f(v.v) : '0'; };
  const before = sh.op.op === "'" ? 'T* ' : sh.op.op === '"' ? `${num(0)} Tw ${num(1)} Tc T* ` : '';
  return before + (out.trim() || '[] TJ');
}

const escapeName = (s: string) => Array.from(s, (c) => (/[A-Za-z0-9_.+\-*]/.test(c) ? c : '#' + c.charCodeAt(0).toString(16).padStart(2, '0'))).join('');

/** Fonts added for characters the line's own font lacks. */
class Embedder {
  readonly resources = new Map<string, PDFObject>();
  readonly stream: Stream;
  private used = new Set<string>();
  private doc: PDFDocument;
  private shaped: EmbeddedFonts;
  private standard = new Map<string, { font: PDFFont; name: string }>();

  constructor(doc: PDFDocument, stream: Stream) {
    this.doc = doc;
    this.stream = stream;
    this.shaped = new EmbeddedFonts(doc.context);
  }

  private add(ref: PDFRef): string {
    for (const [name, r] of this.resources) if (r === ref) return name;
    const taken = this.stream.resources?.lookup(nm('Font'));
    let i = 0;
    while (this.resources.has(`PSE${i}`) || (taken instanceof PDFDict && taken.has(nm(`PSE${i}`)))) i++;
    this.resources.set(`PSE${i}`, ref);
    return `PSE${i}`;
  }

  /** A word in a standard font, or a font for its script. `x` and `last` (the word's advance, on the last entry) are in text space. */
  async write(word: string, sh: Show): Promise<(Draw & { last?: number })[]> {
    const out: (Draw & { last?: number })[] = [];
    const shaper = await getTextShaper();
    const loaded: ShapingFonts | null = await loadShapingFonts(shaper, [word]);
    let pen = 0;
    const std = standardFontFor(sh.font);
    // the standard fonts also have curly quotes, dashes and the like
    const plain = !COMPLEX.test(word) && isStandardText(word);
    for (const run of plain ? [{ text: word, latin: true as const }] : bidiRuns([word], loaded?.defaultScript)) {
      if (run.latin) {
        let e = this.standard.get(std);
        if (!e) {
          const font = await this.doc.embedFont(std);
          this.standard.set(std, e = { font, name: this.add(font.ref) });
        }
        if (run.text.trim()) this.used.add(std);
        for (const ch of run.text) {
          const advance = e.font.widthOfTextAtSize(ch, Math.abs(sh.size)) * Math.sign(sh.size) + sh.tc;
          out.push({ x: pen, hex: e.font.encodeText(ch).toString(), advance, font: e.name, rise: 0 });
          pen += advance;
        }
        continue;
      }
      const fonts = run.script === 'other' || run.script === 'common' || run.script === 'latin' ? undefined : loaded?.fonts.get(run.script);
      const font = fonts && (sh.font.bold ? fonts.bold : fonts.regular);
      const placed = font && placeGlyphs(font, run.text, sh.size, run.rtl, run.script as never);
      if (!font || !placed) {
        const missing = [...new Set(Array.from(run.text).filter((c) => this.missing(c)))].join('');
        throw new EditTextError('no-font', `No font available for: ${missing || run.text}`, missing || run.text);
      }
      const { ref, codes } = this.shaped.use(font, placed.glyphs);
      const name = this.add(ref);
      this.used.add(font.name);
      const span = { text: run.text };
      placed.glyphs.forEach((g, i) => out.push({
        span, x: pen + g.x, hex: glyphHex([codes[i]]), advance: (font.advance(g.gid) / font.upem) * sh.size + sh.tc, font: name, rise: g.dy,
      }));
      pen += placed.width;
    }
    if (out.length) out[out.length - 1].last = pen;
    return out;
  }

  /** Names of the added fonts; a space alone doesn't count. */
  get substitute(): string | undefined { return [...this.used].join(', ') || undefined; }

  private missing(c: string) { return !isStandardText(c); }

  async finish() {
    this.shaped.finish();
  }
}
