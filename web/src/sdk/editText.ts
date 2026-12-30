/**
 * Editing the text that is already in a PDF: a line, or a paragraph whose words then go into lines anew.
 *
 * 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
 * 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
 * 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew,
 *    in the same font when it has the characters, otherwise as whole words in a standard font of the same kind.
 * 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and
 *    leaves the text position as it was, so nothing else on the page moves. All other bytes stay the same.
 *
 * In a paragraph the unit is a word. Words that stay the same keep their glyphs, wherever they go: a glyph moves to another
 * line with the text rise, so it never leaves its operator. See textFlow.ts for what makes a paragraph and how it wraps.
 *
 * A line with right-to-left text is always edited word by word. Its places are counted from the right edge (as negative
 * numbers), so that the same rules wrap it. See textDirection.ts for the order of its letters.
 */
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFRef, PDFStream } from 'pdf-lib';
import type { PDFFont, PDFObject, PDFPage } from 'pdf-lib';
import { parseContent, splice } from './contentStream';
import type { Op, Operand } from './contentStream';
import { isStandardText, readFont, standardFontFor, streamBytes } from './pdfFonts';
import type { FontInfo } from './pdfFonts';
import { EmbeddedFonts, bidiLevels, bidiRuns, getTextShaper, glyphHex, loadShapingFonts, mirrored, placeGlyphs, textHex, visualLatin } from './unicodeText';
import type { ShapingFonts } from './unicodeText';
import { hasRtl, isRtlChar, levelsOf, readingOrderOf, reorder, visual } from './textDirection';
import type { Unit } from './textDirection';
import { breaksBetween, groupLines, matchWords, needsSpace, shapeOf, tokens, wrapWords } from './textFlow';
import type { FlowLine, FlowWord, PlacedLine, Shape, Token } from './textFlow';

type M = [number, number, number, number, number, number];
type Pt2 = [number, number];

export type EditErrorCode = 'too-long' | 'no-room' | 'no-font' | 'line-break' | 'not-editable' | 'changed';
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
export type LockReason = 'unreadable';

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
  /** it reads from right to left */
  rtl?: boolean;
}

/** A paragraph, or a line that stands alone. */
export interface EditableBlock extends Omit<EditableLine, 'id'> {
  id: number;
  /** ids of its lines, from top to bottom */
  lines: number[];
}

/** What to change about the look of the text; what is left out stays as it is. */
export interface TextLook {
  /** in user space units, like `EditableLine.size` */
  size?: number;
  /** #rrggbb */
  color?: string;
  family?: 'sans' | 'serif' | 'mono';
  bold?: boolean;
  italic?: boolean;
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
  /** the operators that set its colour */
  paint: string;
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
  /** right-to-left text: the letter that this mark, or this part of a word, goes with */
  head?: Glyph;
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
  /** with right-to-left text: its letters in reading order, made of `items` */
  units?: Unit[];
  /** see levelsOf */
  open?: boolean;
  after?: 'AL';
}

/** Where text goes: the direction of its line, and whether the letter before it is Arabic. */
/** The direction of a word, all of which goes one way, and whether the last letter before it is Arabic. */
interface Side { base: 0 | 1; after?: 'AL' }

interface Area { x0: number; y0: number; x1: number; y1: number }

interface PageData {
  shows: Show[];
  lines: Line[];
  blocks: { pub: EditableBlock; shape: Shape }[];
  /** fonts that name a bracket in right-to-left text by what is meant (true) or by what is seen */
  brackets: Map<PDFDict, boolean>;
  /** around each picture and drawing, in user space */
  drawn: Area[];
}

/** A word of a paragraph as it is on the page. */
interface OldWord { text: string; level: number; items: Item[]; line: number; start: number; end: number; /** spaces before it on its line */ sep: Item[] }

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

  /** The paragraphs of a page, and the lines that belong to none. */
  blocks(page: number): EditableBlock[] {
    return this.read(page).blocks.map((b) => b.pub);
  }

  // ------------------------------------------------------------ reading

  private read(index: number): PageData {
    let data = this.pages.get(index);
    if (!data) {
      const drawn: Area[] = [];
      const shows = this.shows(this.doc.getPage(index), drawn), lines = makeLines(shows), brackets = bracketNames(lines);
      data = { shows, lines, blocks: makeBlocks(lines), brackets, drawn };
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

  private shows(page: PDFPage, drawn: Area[]): Show[] {
    const contents = page.node.Contents();
    const parts = contents instanceof PDFArray ? contents.asArray().map((r) => this.doc.context.lookup(r)) : [contents];
    const chunks: Uint8Array[] = [];
    for (const s of parts) if (s instanceof PDFStream) chunks.push(streamBytes(s), new Uint8Array([10]));
    const bytes = new Uint8Array(chunks.reduce((n, c) => n + c.length, 0));
    let o = 0;
    for (const c of chunks) { bytes.set(c, o); o += c.length; }
    const out: Show[] = [];
    this.walk({ bytes, ops: parseContent(bytes), resources: page.node.Resources() }, [1, 0, 0, 1, 0, 0], ['#000000', '0 g'], out, 0, [], drawn);
    return out;
  }

  private walk(stream: Stream, ctm0: M, [color0, paint0]: [string, string], out: Show[], depth: number, outer: Label[], drawn: Area[]) {
    let s = { ctm: ctm0, font: null as FontInfo | null, fontName: '', size: 0, tc: 0, tw: 0, th: 1, tl: 0, rise: 0, mode: 0, color: color0, paint: paint0, space: '' };
    const stack: (typeof s)[] = [];
    let tm: M = [1, 0, 0, 1, 0, 0], tlm = tm;
    const marked: Label[] = [];
    let path: Pt2[] = [];
    const around = (pts: Pt2[]) => {
      if (pts.length) drawn.push({ x0: Math.min(...pts.map((p) => p[0])), y0: Math.min(...pts.map((p) => p[1])), x1: Math.max(...pts.map((p) => p[0])), y1: Math.max(...pts.map((p) => p[1])) });
    };
    const square = (): Pt2[] => [at(s.ctm, 0, 0), at(s.ctm, 1, 0), at(s.ctm, 0, 1), at(s.ctm, 1, 1)];
    const written = (op: Op) => latin1(stream.bytes.subarray(op.start, op.end));
    const v = (op: Op, i: number) => { const a = op.args[i]; return a?.t === 'num' ? a.v : 0; };
    const move = (x: number, y: number) => { tlm = mul([1, 0, 0, 1, x, y], tlm); tm = tlm; };
    const show = (op: Op, items: Operand[]) => {
      const font = s.font;
      if (!font) return;
      const sh: Show = {
        stream, op, font, fontName: s.fontName, size: s.size, tc: s.tc, tw: s.tw, th: s.th, rise: s.rise, glyphs: [], advance: 0,
        m: mul(tm, s.ctm), unit: 0, color: s.color, paint: s.paint, actualText: [...outer, ...marked].filter((x) => x.dict),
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
        case 'g': s.paint = written(op); s.color = hexColor(v(op, 0), v(op, 0), v(op, 0)); break;
        case 'rg': s.paint = written(op); s.color = hexColor(v(op, 0), v(op, 1), v(op, 2)); break;
        case 'k': { s.paint = written(op); const k = 1 - v(op, 3); s.color = hexColor((1 - v(op, 0)) * k, (1 - v(op, 1)) * k, (1 - v(op, 2)) * k); break; }
        case 'cs': s.paint = s.space = written(op); s.color = '#000000'; break;
        case 'sc': case 'scn': {
          s.paint = `${s.space} ${written(op)}`;
          const c = op.args.filter((a) => a.t === 'num').map((_, i) => v(op, i));
          if (c.length === 1) s.color = hexColor(c[0], c[0], c[0]);
          else if (c.length === 3) s.color = hexColor(c[0], c[1], c[2]);
          break;
        }
        case 'm': case 'l': path.push(at(s.ctm, v(op, 0), v(op, 1))); break;
        case 'c': path.push(at(s.ctm, v(op, 0), v(op, 1)), at(s.ctm, v(op, 2), v(op, 3)), at(s.ctm, v(op, 4), v(op, 5))); break;
        case 'v': case 'y': path.push(at(s.ctm, v(op, 0), v(op, 1)), at(s.ctm, v(op, 2), v(op, 3))); break;
        case 're': for (const [x, y] of [[0, 0], [1, 0], [0, 1], [1, 1]]) path.push(at(s.ctm, v(op, 0) + x * v(op, 2), v(op, 1) + y * v(op, 3))); break;
        case 'S': case 's': case 'f': case 'F': case 'f*': case 'B': case 'B*': case 'b': case 'b*': around(path); path = []; break;
        case 'n': path = []; break;
        case 'BI': case 'EI': around(square()); break;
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
          if (form instanceof PDFStream && form.dict.lookup(nm('Subtype')) === nm('Image')) around(square());
          if (!(form instanceof PDFStream) || form.dict.lookup(nm('Subtype')) !== nm('Form') || depth > 8) break;
          const own = form.dict.lookup(nm('Resources')), matrix = form.dict.lookup(nm('Matrix'));
          const bytes = streamBytes(form);
          this.walk({
            bytes, ops: parseContent(bytes), resources: own instanceof PDFDict ? own : stream.resources,
            parent: stream, via: { op, name: (name as { v: string }).v, form },
          }, matrix instanceof PDFArray ? mul(matrix.asArray().map((x) => Number(String(this.doc.context.lookup(x)))) as M, s.ctm) : s.ctm, [s.color, /(?:^|\s)(?:g|rg|k)$/.test(s.paint) ? s.paint : rgb(s.color)], out, depth + 1, [...outer, ...marked], drawn);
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
    const text = clean(now);
    if (line.units || hasRtl(text)) return this.rewrap(page, data, [line], shapeOf([flowLine(line, id)], sided(line, lineStart(line), lineEnd(line))[1]), text, {}, true);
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
    const first = startOf(items[0]), last = endOf(items[items.length - 1]);
    const m0 = from < to ? startOf(items[from]) : from > 0 ? endOf(items[from - 1]) : first;
    const oldEnd = from < to ? endOf(items[to - 1]) : m0;
    const shift = m0 + width - oldEnd;
    const newEnd = to < items.length ? last + shift : m0 + width;
    const limit = Math.max(last, this.room(this.doc.getPage(page), data, line));
    let narrow = 1;
    if (newEnd > limit + 0.01) {
      narrow = (limit - first) / (newEnd - first);
      if (narrow < NARROWEST) throw new EditTextError('too-long', 'This text is too long for the line.');
    }
    const place = (p: number) => first + (p - first) * narrow;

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
      dropLabels(show, stale, editsOf);
    }
    if (edits.size) await this.write(page, edits, fonts);
    return { bytes: await this.doc.save(), substitute: fonts.substitute, narrowed: narrow };
  }

  /**
   * Replaces the text of paragraph `id` (from `blocks(page)`), its look, or both. The words go into lines anew from the
   * change on; a line break in `now` stays one. The paragraph may grow into free space below it. Like `replace` otherwise.
   */
  async replaceBlock(page: number, id: number, was: string, now: string, look: TextLook = {}): Promise<EditResult> {
    if (this.used) throw new EditTextError('changed', 'The document has changed. Try again.');
    const data = this.read(page), block = data.blocks[id];
    if (!block || block.pub.text !== was) throw new EditTextError('changed', 'The document has changed. Try again.');
    if (block.pub.locked) throw new EditTextError('not-editable', 'This line can\'t be edited.');
    const lines = block.pub.lines.map((i) => data.lines[i]), restyled = Object.values(look).some((v) => v !== undefined);
    const text = clean(now);
    if (lines.length === 1 && !restyled && !/\n/.test(text.trim()) && !lines[0].units && !hasRtl(text)) {
      try { return await this.replace(page, block.pub.lines[0], was, text.trim() ? text.replace(/\n/g, '') : ''); } catch (e) {
        if (!(e instanceof EditTextError) || e.code !== 'too-long') throw e; // a longer text may take a second line
        this.used = false;
      }
    }
    return this.rewrap(page, data, lines, block.shape, text, look, false);
  }

  /** Puts the words of `text` in the place of `lines`; `one`: they stay on one line. */
  private async rewrap(page: number, data: PageData, lines: Line[], was: Shape, text: string, look: TextLook, one: boolean): Promise<EditResult> {
    const restyled = Object.values(look).some((v) => v !== undefined);
    const old = oldWords(lines);
    const rtl = !!lines[0].pub.rtl, mixed = hasRtl(text) || lines.some((l) => l.units), base: 0 | 1 = rtl ? 1 : 0;
    const { words: next, levels } = mixed ? byDirection(tokens(text), base) : { words: tokens(text), levels: [] };
    let strong = '';
    const sides = next.map((w, i): Side | undefined => {
      const side: Side = { base: levels[i] % 2 ? 1 : 0, after: strong && isArabic(strong) ? 'AL' : undefined };
      for (const c of w.text) if (/\p{L}/u.test(c)) strong = c;
      return mixed ? side : undefined;
    });
    // the same word is drawn another way when its direction changes
    const key = (w: { text: string }, level: number) => ({ text: mixed && level % 2 ? `${w.text}\n` : w.text });
    const kept = matchWords(old.map((w) => key(w, w.level)), next.map((w, i) => key(w, levels[i])));
    const main = lines[0], up = upOf(main), stream = old[0].items.find((i) => i.g)!.g!.show.stream;
    const ratio = look.size ? look.size / main.height : 1;
    const newFont = look.family !== undefined || look.bold !== undefined || look.italic !== undefined;
    const fonts = new Embedder(this.doc, stream);
    const as = (sh: Show): Show => ({
      ...sh, size: sh.size * ratio,
      font: newFont ? { ...sh.font, family: look.family ?? sh.font.family, bold: look.bold ?? sh.font.bold, italic: look.italic ?? sh.font.italic } : sh.font,
    });

    // the operator each new word goes into: that of the word it replaces, or of one next to it
    const glyphOf = (w: OldWord | undefined, free: boolean) => w?.items.find((i) => i.g && i.text !== '' && !(free && i.g.show.actualText.length))?.g ?? undefined;
    const anchors = next.map((_, j) => {
      if (kept[j] >= 0) return glyphOf(old[kept[j]], false)!;
      let p = j - 1, q = j + 1;
      while (p >= 0 && kept[p] < 0) p--;
      while (q < next.length && kept[q] < 0) q++;
      const from = p < 0 ? 0 : kept[p] + 1, to = q < next.length ? kept[q] : old.length;
      const near = [old[Math.min(from + (j - p - 1), to - 1)]].filter((w) => w && from < to);
      for (let d = 1; d <= old.length && near.length < 40; d++) near.push(...[old[from - d], old[to + d - 1]].filter(Boolean));
      return near.map((w) => glyphOf(w, true)).find(Boolean) ?? near.map((w) => glyphOf(w, false)).find(Boolean)!;
    });

    // measure
    const gaps = lines.flatMap((_, l) => {
      const of = old.filter((w) => w.line === l && w.sep.length);
      if (was.align === 'justify' && l < lines.length - 1) return [];
      if (!mixed) return of.map((w) => w.start - startOf(w.sep[0]));
      const seen = old.filter((w) => w.line === l).sort((x, y) => x.start - y.start);
      return seen.slice(1).map((w, i) => w.start - seen[i].end).filter((g) => g > lines[l].height * 0.05);
    }).sort((x, y) => x - y);
    const words: (FlowWord & { draws: Draw[] | null })[] = [];
    for (const [j, w] of next.entries()) {
      const o = kept[j] >= 0 ? old[kept[j]] : undefined, before = j && kept[j - 1] >= 0 ? old[kept[j - 1]] : undefined;
      const sh = as(anchors[j].show);
      let draws: Draw[] | null = null, width = o ? (o.end - o.start) * ratio : 0;
      if (!o || newFont) ({ draws, width } = await this.layOut(w.text, sh, 0, fonts, !newFont, sides[j], data.brackets));
      const natural = gaps.length ? gaps[gaps.length >> 1] * ratio : (await this.layOut(' ', sh, 0, fonts, !newFont)).width || main.height * 0.25 * ratio;
      const together = o && before && kept[j] === kept[j - 1] + 1 && o.line === before.line && !newFont && !mixed && !(was.align === 'justify' && o.line < lines.length - 1);
      words.push({ draws, width, glue: w.glue, brk: w.brk, tied: w.tied, gap: together ? (o.start - before.end) * ratio : w.glue ? 0 : natural });
    }

    // the lines before the change stay, and so do those after it once a line starts where one started
    const shape = { ...was, spacing: was.spacing * ratio };
    const limit = lines.length === 1 ? Math.max(shape.right, this.room(this.doc.getPage(page), data, main)) : shape.right;
    shape.right = one ? Infinity : limit;
    const firstOf = lines.map((_, l) => old.findIndex((w) => w.line === l));
    const keep = (i: number) => {
      const l = kept[i] >= 0 ? firstOf.indexOf(kept[i]) : -1;
      if (l < 0 || restyled && (ratio !== 1 || newFont)) return null;
      const end = firstOf[l + 1] ?? old.length, to = i + end - kept[i];
      for (let j = i; j < to; j++) if (kept[j] !== kept[i] + j - i || (j > i && next[j].brk)) return null;
      const goesOn = to === next.length ? end === old.length : next[to].brk || (end < old.length && kept[to] === end);
      return goesOn ? { to, x: old.slice(kept[i], end).map((w) => (rtl ? -w.end : w.start)), was: l } : null;
    };
    const h = main.height * ratio, y0 = main.base * up;
    const area = (l: PlacedLine, n: number, s: number) => {
      let start = l.x[0], end = l.x[l.x.length - 1] + words[l.to - 1].width * s;
      if (mixed) {
        start = Math.min(...l.x); end = Math.max(...l.x.map((x, k) => x + words[l.from + k].width * s));
        if (rtl) [start, end] = [-end, -start];
      }
      return userArea(main, start, end, (y0 - n * shape.spacing) * up, h);
    };
    const taken = lines.map((l) => userArea(main, lineStart(l), lineEnd(l), l.base, l.height));
    const whole = union(taken), box = this.doc.getPage(page).getCropBox();
    const texts = data.lines.filter((l) => !lines.includes(l)).map((l) => userArea(l, lineStart(l), lineEnd(l), l.base, l.height)).filter((o) => !taken.some((t) => overlap(t, o)));
    // a frame or ground around the paragraph holds its new lines too; a rule or marking on it is no obstacle
    const drawings = data.drawn.map((o) => ({ o, on: taken.some((t) => overlap(t, o)), around: inside(whole, o) }));
    const fits = (placed: PlacedLine[], s: number) => placed.every((l, n) => {
      const a = area(l, n, s);
      if (taken.some((t) => inside(a, t))) return true;
      if (a.x0 < box.x - 0.5 || a.y0 < box.y + 6 || a.x1 > box.x + box.width + 0.5 || a.y1 > box.y + box.height + 0.5) return false;
      return !texts.some((o) => overlap(a, o)) && !drawings.some(({ o, on, around }) => overlap(a, o) && (around ? !inside(a, o) : !on));
    });
    let narrow = 1, placed: PlacedLine[] = [];
    if (words.length) for (; ; narrow = Math.round((narrow - 0.02) * 100) / 100) {
      if (narrow < NARROWEST) throw one ? new EditTextError('too-long', 'This text is too long for the line.') : new EditTextError('no-room', 'There is no room for this much text here.');
      const s = narrow;
      placed = wrapWords(words.map((w) => ({ ...w, width: w.width * s, gap: w.gap * s })), shape, s === 1 ? keep : () => null);
      const wide = placed.some((l) => l.to - l.from === 1 && words[l.from].width * s > shape.right - shape.left + 0.5 && !(s === 1 && keep(l.from)));
      if (one ? placed[0].x.every((x, k) => x + words[k].width * s <= limit + 0.01) : !wide && fits(placed, s)) break;
    }
    if (mixed) for (const l of placed) if (l.was === undefined) inSight(l, next, levels, words.slice(l.from, l.to).map((w) => w.width * narrow), base);
    this.used = true;

    // what each operator draws now, in reading order
    const draws = new Map<Show, (Draw & { squeeze: boolean })[]>();
    const changed = new Set<Show>();
    const home = new Set<Glyph>();
    for (const l of lines) for (const i of l.items) if (i.g) home.add(i.g);
    // spaces drawn on their own belong to no line; they would stay behind when the words move
    if (mixed) for (const sh of data.shows) {
      if (sh.stream !== stream || !sh.glyphs.every((g) => isSpace(g.text))) continue;
      const on = (g: Glyph) => lines.some((l) => Math.abs(g.base - l.base) < l.height * 0.1 && g.pos > lineStart(l) - l.height && g.end < lineEnd(l) + l.height);
      if (Math.abs(sh.m[0] / sh.unit - main.dir[0]) < 0.01 && Math.abs(sh.m[1] / sh.unit - main.dir[1]) < 0.01 && sh.glyphs.every(on)) for (const g of sh.glyphs) home.add(g);
    }
    const shows = new Set<Show>();
    for (const g of home) for (const x of [g, ...g.twins]) shows.add(x.show);
    const put = (sh: Show, pos: number, base: number, d: Draw) => {
      const across = sh.m[3] * main.dir[0] - sh.m[2] * main.dir[1], rise = (base - sh.glyphs[0].base) / across;
      const lean = rise * (sh.m[2] * main.dir[0] + sh.m[3] * main.dir[1]);
      const origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit;
      const l = draws.get(sh) ?? [];
      draws.set(sh, l);
      const r = Math.abs(rise) < 1e-6 ? 0 : rise;
      l.push({ ...d, x: (pos - lean - origin) / sh.unit, rise: d.rise + r, size: ratio === 1 ? undefined : sh.size * ratio, color: look.color, squeeze: true });
    };
    const putGlyph = (g: Glyph, pos: number, base: number, span?: Draw['span']) => {
      for (const t of [g, ...g.twins]) {
        const w = t.show.th ? t.w / t.show.th : 0, spacing = w - t.show.font.width(t.code) * t.show.size;
        put(t.show, pos + (t.pos - g.pos) * ratio, base + (t.base - g.base) * ratio, { x: 0, hex: hex(t.raw), advance: w + (ratio - 1) * (w - spacing), font: null, rise: 0, span });
      }
    };
    const gone = (w: OldWord) => { for (const i of w.items) if (i.g) for (const t of [i.g, ...i.g.twins]) changed.add(t.show); };
    if (mixed) placed.forEach((l, n) => {
      const y = (y0 - n * shape.spacing) * up;
      if (l.was !== undefined) { for (const i of lines[l.was].items) if (i.g) putGlyph(i.g, i.g.pos, y); return; }
      // from left to right, as the file has it
      const seen = l.x.map((x, k) => ({ j: l.from + k, x: rtl ? -x - words[l.from + k].width * narrow : x })).sort((p, q) => p.x - q.x);
      seen.forEach(({ j, x }, k) => {
        const w = words[j], o = kept[j] >= 0 ? old[kept[j]] : undefined, before = k ? seen[k - 1] : null;
        if (before) {
          const p = words[before.j], end = before.x + p.width * narrow, sh = (p.draws ? anchors[before.j] : old[kept[before.j]].items.filter((i) => i.g && !i.g.head).pop()!.g!).show, code = newFont ? null : this.codeFor(sh.font, ' ');
          if (code !== null && x - end > main.height * ratio * 0.05) put(sh, end, y, { x: 0, hex: codeHex(sh.font, code), advance: sh.font.width(code) * sh.size * ratio + sh.tc + (sh.font.bytesPerCode === 1 && code === 32 ? sh.tw : 0), font: null, rise: 0 });
        }
        if (!w.draws) {
          // its label goes with it, because the one around the operator may go
          const span = o!.items.some((i) => i.g?.labelled) ? { text: o!.text } : undefined;
          for (const i of o!.items) if (i.g) putGlyph(i.g, x + (i.g.pos - o!.start) * ratio * narrow, y, span);
          return;
        }
        const g = anchors[j];
        for (const t of [g, ...g.twins.filter((t) => t.show.stream === stream && t.show.font === g.show.font && t.show.size === g.show.size)]) {
          changed.add(t.show);
          for (const d of w.draws) put(t.show, x + d.x * narrow + (t === g ? 0 : t.pos - g.pos), y + (t === g ? 0 : t.base - g.base), d);
        }
        if (o) gone(o);
      });
    });
    else placed.forEach((l, n) => {
      const base = (y0 - n * shape.spacing) * up;
      for (let j = l.from; j < l.to; j++) {
        const x = l.x[j - l.from], o = kept[j] >= 0 ? old[kept[j]] : undefined, w = words[j];
        // the space before it: the one that was there, or a new one
        const p = j ? words[j - 1] : null, end = p && j > l.from ? l.x[j - 1 - l.from] + p.width * narrow : 0;
        const same = o && j && kept[j - 1] === kept[j] - 1 && !newFont ? o.sep.filter((i) => i.g) : [];
        if (same.length && j > l.from) {
          const s0 = startOf(o!.sep[0]), k = (x - end) / Math.max(1e-6, o!.start - s0);
          for (const i of same) putGlyph(i.g!, end + (startOf(i) - s0) * k, base);
        } else if (j > l.from && !next[j].glue) {
          const q = p!.draws ? undefined : old[kept[j - 1]].items.filter((i) => i.g).pop()?.g;
          const sh = (q ?? anchors[j - 1]).show, code = newFont ? null : this.codeFor(sh.font, ' ');
          if (code !== null) put(sh, end, base, { x: 0, hex: codeHex(sh.font, code), advance: sh.font.width(code) * sh.size * ratio + sh.tc + (sh.font.bytesPerCode === 1 && code === 32 ? sh.tw : 0), font: null, rise: 0 });
        }
        if (!w.draws) { for (const i of o!.items) if (i.g) putGlyph(i.g, x + (i.g.pos - o!.start) * ratio * narrow, base); continue; }
        const g = anchors[j];
        for (const t of [g, ...g.twins.filter((t) => t.show.stream === stream && t.show.font === g.show.font && t.show.size === g.show.size)]) {
          changed.add(t.show);
          for (const d of w.draws) put(t.show, x + d.x * narrow + (t === g ? 0 : t.pos - g.pos), base + (t === g ? 0 : t.base - g.base), d);
        }
        if (o) gone(o);
      }
    });
    const stays = new Set(kept);
    old.forEach((w, i) => { if (!stays.has(i)) gone(w); });

    const edits = new Map<Stream, { start: number; end: number; text: string }[]>();
    const editsOf = (s: Stream) => { let l = edits.get(s); if (!l) edits.set(s, l = []); return l; };
    const stale = new Set<Operand>();
    const mine = new Set<Glyph>();
    for (const g of home) for (const x of [g, ...g.twins]) mine.add(x);
    for (const sh of shows) {
      const l = draws.get(sh) ?? [], origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit;
      // glyphs of the operator that are not part of the paragraph stay; spaces at the end of a line go
      const rest = sh.glyphs.filter((g) => !mine.has(g) && !isSpace(g.text)).map((g) => ({ x: (g.pos - origin) / sh.unit, hex: hex(g.raw), advance: g.w / sh.th, font: null, rise: 0, squeeze: false }));
      const own = sh.glyphs.filter((g) => mine.has(g));
      const still = !restyled && narrow === 1 && !changed.has(sh) && l.length === own.length && own.every((g, i) => l[i].rise === 0 && Math.abs(l[i].x - (g.pos - origin) / sh.unit) < 1e-4);
      if (still) continue;
      const before = rest.filter((d) => (d.x - (own[0].pos - origin) / sh.unit) * Math.sign(sh.unit) < 0);
      editsOf(sh.stream).push({ start: sh.op.start, end: sh.op.end, text: emit(sh, [...before, ...l, ...rest.filter((d) => !before.includes(d))], narrow) });
      if (changed.has(sh)) dropLabels(sh, stale, editsOf);
    }
    if (edits.size) await this.write(page, edits, fonts);
    return { bytes: await this.doc.save(), substitute: fonts.substitute, narrowed: narrow };
  }

  /** How far along its direction a line may reach: up to the text next to it, or a right margin like the left one. */
  private room(page: PDFPage, data: PageData, line: Line): number {
    const box = page.getCropBox();
    const corners: Pt2[] = [[box.x, box.y], [box.x + box.width, box.y], [box.x, box.y + box.height], [box.x + box.width, box.y + box.height]];
    const side = corners.map((c) => c[0] * line.dir[0] + c[1] * line.dir[1]);
    // for a line that goes to the left everything is counted the other way
    const [lo, hi] = sided(line, Math.min(...side), Math.max(...side));
    const start = (l: Line) => sided(line, lineStart(l), lineEnd(l))[0], end = (l: Line) => sided(line, lineStart(l), lineEnd(l))[1];
    const same = data.lines.filter((l) => Math.abs(l.dir[0] - line.dir[0]) < 0.01 && Math.abs(l.dir[1] - line.dir[1]) < 0.01);
    const margin = Math.max(0, Math.min(...same.map(start)) - lo);
    let limit = Math.max(hi - margin, ...same.map(end).filter((e) => e <= hi));
    for (const l of same)
      if (l !== line && start(l) >= end(line) - 0.01 && l.base < line.base + line.height * 0.9 && l.base + l.height * 0.9 > line.base) limit = Math.min(limit, start(l) - line.height * 0.5);
    return limit;
  }

  /** Lays out new text from position 0 along the line, in user space. */
  private async layOut(text: string, sh: Show, space: number, fonts: Embedder, own = true, side?: Side, brackets?: Map<PDFDict, boolean>): Promise<{ draws: Draw[]; width: number }> {
    const draws: Draw[] = [];
    let x = 0;
    const k = sh.th * sh.unit;
    const blank = own && text.includes(' ') ? this.codeFor(sh.font, ' ') : null;
    const addSpace = () => {
      const natural = blank === null ? 0.25 * sh.size : sh.font.width(blank) * sh.size + sh.tc + (sh.font.bytesPerCode === 1 && blank === 32 ? sh.tw : 0);
      if (blank !== null) draws.push({ x, hex: codeHex(sh.font, blank), advance: natural, font: null, rise: 0 });
      x += space > 0 ? space + sh.tc * k : natural * k;
    };
    // word by word: a word with a character the font lacks is written in the other font as a whole
    for (const word of text.split(/( )/)) {
      if (word === ' ') { addSpace(); continue; }
      if (!word) continue;
      const complex = COMPLEX.test(word) || (!!side && Array.from(word).some(isArabic));
      const codes = (side && !complex ? inOrder(word, side) : Array.from(word)).map((ch) => {
        if (!own) return { ch, code: null };
        // in right-to-left text the glyph for a bracket can have the name of its counterpart
        const meant = side?.base && mirrored(ch) !== ch ? brackets?.get(sh.font.dict) : false;
        return { ch, code: meant === undefined ? null : this.codeFor(sh.font, meant ? mirrored(ch) : ch) };
      });
      if (own && !complex && codes.every((c) => c.code !== null)) {
        for (const { code } of codes) {
          const adv = sh.font.width(code!) * sh.size + sh.tc;
          draws.push({ x, hex: codeHex(sh.font, code!), advance: adv, font: null, rise: 0 });
          x += adv * k;
        }
        continue;
      }
      for (const d of await fonts.write(word, sh, side)) {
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
      while (names.has(`PSX${i}`) || (taken instanceof PDFDict && taken.has(nm(`PSX${i}`)))) i++;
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
    // in right-to-left text the first glyph is often a mark above or below the line
    const head = hasRtl(label) ? glyphs.find((g) => Math.abs(g.end - g.pos) > 1e-6) ?? first : first;
    for (const g of glyphs) { g.text = g === head ? label : ''; g.labelled = true; if (g !== head && hasRtl(label)) g.head = head; }
  }
}

/** Marks and dots of right-to-left letters are glyphs of their own, drawn anywhere around the letter: they go where it goes. */
function attachMarks(shows: Show[]) {
  const loose = (g: Glyph) => !g.labelled && Math.abs(g.end - g.pos) < 1e-6 && /^\p{M}*$/u.test(g.text ?? '');
  const letters = shows.flatMap((s) => s.glyphs.filter((g) => g.text && hasRtl(g.text) && !loose(g) && !g.head));
  if (!letters.length) return;
  for (const show of shows) {
    const size = Math.abs(show.size) * Math.hypot(show.m[2], show.m[3]), dir = [show.m[0] / show.unit, show.m[1] / show.unit];
    for (const g of show.glyphs) {
      if (!loose(g)) continue;
      const far = (o: Glyph) => Math.max(o.pos - g.pos, g.pos - o.end, 0);
      for (const o of letters)
        if (Math.abs(o.base - g.base) < size && far(o) < size && (!g.head || far(o) <= far(g.head))
          && Math.abs(o.show.m[0] / o.show.unit - dir[0]) < 0.01 && Math.abs(o.show.m[1] / o.show.unit - dir[1]) < 0.01) g.head = o;
      if (g.head) g.text ??= ''; // many files give the dots no name
    }
  }
}

/** The glyphs of a line, with the marks of each letter next to it; with right-to-left text sorted from left to right. */
function inPlace(glyphs: Glyph[], marks: Map<Glyph, Glyph[]>): Glyph[] {
  if (!glyphs.some((g) => g.text && hasRtl(g.text))) return glyphs;
  const groups = glyphs.map((g) => { const l = [g, ...(marks.get(g) ?? [])]; return { l, x: Math.min(...l.filter((o) => o === g || o.labelled).map((o) => o.pos)) }; });
  return groups.sort((a, b) => a.x - b.x).flatMap(({ l }) => l);
}

function makeLines(shows: Show[]): Line[] {
  applyLabels(shows);
  attachMarks(shows);
  const marks = new Map<Glyph, Glyph[]>();
  // a word that reads as one can be wider than its first glyph
  const endOfPiece = (p: Piece) => { const g = p.glyphs[p.glyphs.length - 1]; return Math.max(g.end, ...(g.labelled ? marks.get(g) ?? [] : []).map((o) => o.end)); };
  interface Piece { glyphs: Glyph[]; dir: Pt2; base: number; height: number; order: number }
  const pieces: Piece[] = [];
  const heightOf = (s: Show) => Math.abs(s.size) * Math.hypot(s.m[2], s.m[3]);
  const grid = new Map<string, Glyph[]>();
  for (const s of shows) {
    const dir: Pt2 = [s.m[0] / s.unit, s.m[1] / s.unit], height = heightOf(s);
    let cur: Piece | null = null;
    const last = pieces[pieces.length - 1];
    for (const g of s.glyphs) {
      if (g.head) { const l = marks.get(g.head); if (l) l.push(g); else marks.set(g.head, [g]); continue; }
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
      if (prev && joins(prev, { dir, base: g.base, height }, g.pos - endOfPiece(prev))) { cur = prev; cur.glyphs.push(g); } else {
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
    if (prev && joins(prev, p, p.glyphs[0].pos - endOfPiece(prev))) { prev.glyphs.push(...p.glyphs); prev.order = Math.min(prev.order, p.order); } else if (prev && surrounds(prev, p, endOfPiece)) {
      for (const g of p.glyphs) { const k = prev.glyphs.findIndex((o) => o.pos > g.pos + prev.height * 0.05); prev.glyphs.splice(k < 0 ? prev.glyphs.length : k, 0, g); }
      prev.order = Math.min(prev.order, p.order);
    } else joined.push(p);
  }
  const lines = joined.sort((p, q) => p.order - q.order).map((p, id) => finishLine(inPlace(p.glyphs, marks), p.dir, p.base, p.height, id));
  // the direction of a number, or of a line with as many Latin letters as others, shows in the lines around it: they end at the same edge
  for (const l of lines) if (!l.pub.locked && !l.pub.rtl && (l.units || !/\p{L}/u.test(l.pub.text)) && lines.some((o) => (o.pub.rtl || (o.units && l.units)) && (below(l, o) || (l.units && below(o, l))))) {
    const reading = readingOrderOf(l.items.map((i) => ({ text: i.text, pos: startOf(i), end: endOf(i) })), 1);
    if (reading) { l.units = reading.units; l.open = reading.open; l.after = reading.after; l.pub.rtl = true; l.pub.text = reading.units.map((u) => u.text).join(''); }
  }
  return lines;
}

/** How the fonts name brackets in right-to-left text. */
function bracketNames(lines: Line[]): PageData['brackets'] {
  const found: PageData['brackets'] = new Map();
  for (const l of lines) if (l.units) {
    const levels = levelsOf(l.units.map((u) => u.text), l.pub.rtl ? 1 : 0, l.open, l.after);
    l.units.forEach((u, i) => {
      const { g, text } = l.items[u.of[0]];
      if (levels[i] % 2 && u.of.length === 1 && mirrored(u.text) !== u.text && g && !g.labelled && !found.has(g.show.font.dict)) found.set(g.show.font.dict, text === u.text);
    });
  }
  return found;
}

/** Is `l` the next line of a paragraph that `o` is in, by its right edge? */
function below(l: Line, o: Line): boolean {
  const d = (o.base - l.base) * upOf(o), h = l.height;
  return Math.abs(l.dir[0] - o.dir[0]) < 0.01 && Math.abs(l.dir[1] - o.dir[1]) < 0.01 && Math.abs(o.height - h) < h * 0.08
    && d > h * 0.5 && d < h * 2 && Math.abs(lineEnd(l) - lineEnd(o)) < h * 0.2 && Math.abs(lineStart(l) - lineStart(o)) > h * 0.2;
}

/** Does `q` stand in a gap between the glyphs of `p`? A word that moved can leave its letters in operators of other words. */
function surrounds<P extends { glyphs: Glyph[]; dir: Pt2; base: number; height: number }>(p: P, q: P, endOf: (p: P) => number): boolean {
  const h = Math.min(p.height, q.height), rtl = (o: P) => o.glyphs.some((g) => g.text && hasRtl(g.text));
  if (Math.abs(p.dir[0] - q.dir[0]) > 0.01 || Math.abs(p.dir[1] - q.dir[1]) > 0.01 || Math.abs(p.base - q.base) > h * 0.1 || Math.max(p.height, q.height) > h * 1.6 || !(rtl(p) || rtl(q))) return false;
  const start = q.glyphs[0].pos, end = Math.max(...q.glyphs.map((g) => g.end)), slack = p.height * 0.3;
  return p.glyphs[0].pos < start && endOf(p) > end - slack && p.glyphs.every((g) => Math.min(g.end, end) - Math.max(g.pos, start) < slack);
}

function joins(p: { glyphs: Glyph[]; dir: Pt2; base: number; height: number }, q: { dir: Pt2; base: number; height: number }, gap: number): boolean {
  const h = Math.min(p.height, q.height);
  return Math.abs(p.dir[0] - q.dir[0]) < 0.01 && Math.abs(p.dir[1] - q.dir[1]) < 0.01 && Math.abs(p.base - q.base) < h * 0.1
    && Math.max(p.height, q.height) < h * 1.6 && gap < h * 1.2
    // the tail of an Arabic letter reaches under the next word
    && (gap > -h * 0.5 || (gap > -h && p.glyphs.some((g) => hasRtl(g.text ?? ''))));
}

function finishLine(glyphs: Glyph[], dir: Pt2, base: number, height: number, id: number): Line {
  while (isSpace(glyphs[glyphs.length - 1].text)) glyphs.pop();
  while (isSpace(glyphs[0].text)) glyphs.shift();
  const items: Item[] = [];
  glyphs.forEach((g, i) => {
    let k = i - 1;
    while (k > 0 && glyphs[k].head) k--;
    // a word can be wider than its first glyph
    const p = glyphs[k], end = p?.labelled && k < i - 1 ? Math.max(...glyphs.slice(k, i).map((o) => o.end)) : p?.end;
    if (p && !g.head && g.pos - end! > height * 0.15 && !isSpace(p.text) && !isSpace(g.text) && g.text !== '') items.push({ g: null, text: ' ', pos: end!, end: g.pos });
    items.push({ g, text: g.text ?? '\ufffd' });
  });
  let text = items.map((i) => i.text).join('');
  const reading = hasRtl(text) ? readingOrderOf(items.map((i) => ({ text: i.text, pos: startOf(i), end: endOf(i) }))) : undefined;
  if (reading) text = reading.units.map((u) => u.text).join('');
  const first = glyphs[0], font = first.show.font;
  const [start, end] = reading ? [Math.min(...glyphs.map((g) => g.pos)), Math.max(...glyphs.map((g) => g.end))] : [first.pos, glyphs[glyphs.length - 1].end];
  const point = (along: number, up: number): Pt2 => [along * dir[0] - (base + up) * dir[1], along * dir[1] + (base + up) * dir[0]];
  // text drawn upside down (a flipped page) has its upper side the other way
  const flip = first.show.m[0] * first.show.m[3] - first.show.m[1] * first.show.m[2] < 0 ? -1 : 1;
  const chars = Array.from(text);
  // eslint-disable-next-line no-control-regex -- such codes come from broken ToUnicode maps
  const strange = glyphs.filter((g) => g.text === null || /[\ufffd\u0000-\u0008]/.test(g.text)).length;
  const locked: LockReason | undefined = reading === null || glyphs.some((g) => g.show.font.unsupported && !g.labelled) || strange > glyphs.length * 0.3 || (strange > 0 && COMPLEX.test(text))
      || (glyphs.some((g) => g.show.font.guessed && !g.labelled) && chars.filter((c) => /[\p{L}\p{N}\s]/u.test(c)).length < chars.length * 0.7) ? 'unreadable' : undefined;
  return {
    items, dir, base, height, units: reading?.units, open: reading?.open, after: reading?.after,
    pub: {
      id, text, size: height, font: font.name, family: font.family, bold: font.bold, italic: font.italic, color: first.show.color, locked, ...(reading?.rtl ? { rtl: true } : {}),
      quad: [point(start, -0.22 * height * flip), point(end, -0.22 * height * flip), point(end, 0.85 * height * flip), point(start, 0.85 * height * flip)],
    },
  };
}

const inside = (a: Area, b: Area) => a.x0 >= b.x0 - 0.5 && a.y0 >= b.y0 - 0.5 && a.x1 <= b.x1 + 0.5 && a.y1 <= b.y1 + 0.5;
const overlap = (a: Area, b: Area) => a.x0 < b.x1 - 0.2 && b.x0 < a.x1 - 0.2 && a.y0 < b.y1 && b.y0 < a.y1;
const union = (l: Area[]): Area => ({ x0: Math.min(...l.map((a) => a.x0)), y0: Math.min(...l.map((a) => a.y0)), x1: Math.max(...l.map((a) => a.x1)), y1: Math.max(...l.map((a) => a.y1)) });

/** What a line covers in user space. */
function userArea(l: Line, start: number, end: number, base: number, height: number): Area {
  const up = upOf(l), pts = [start, end].flatMap((x) => [base - 0.2 * height * up, base + 0.75 * height * up].map((y): Pt2 => [x * l.dir[0] - y * l.dir[1], x * l.dir[1] + y * l.dir[0]]));
  return union(pts.map(([x, y]) => ({ x0: x, y0: y, x1: x, y1: y })));
}

function oldWords(lines: Line[]): OldWord[] {
  const out: OldWord[] = [];
  lines.forEach((l, line) => {
    let cur: OldWord | null = null, sep: Item[] = [];
    if (l.units) {
      const levels = levelsOf(l.units.map((u) => u.text), l.pub.rtl ? 1 : 0, l.open, l.after);
      for (const [k, u] of l.units.entries()) {
        const of = u.of.map((i) => l.items[i]), level = levels[k];
        if (isSpace(u.text)) { cur = null; sep.push(...of); continue; }
        const text = u.text.replace(/\u00ad/g, '-');
        if (!cur || cur.level !== level || breaksBetween(cur.text, Array.from(text)[0])) { out.push(cur = { text: '', level, items: [], line, start: Infinity, end: -Infinity, sep }); sep = []; }
        cur.text += text;
        cur.items.push(...of);
        cur.start = Math.min(cur.start, ...of.map(startOf));
        cur.end = Math.max(cur.end, ...of.map(endOf));
      }
      // glyphs are written from left to right, as they were
      const at = new Map(l.items.map((i, k) => [i, k]));
      for (const w of out) if (w.line === line) w.items.sort((p, q) => at.get(p)! - at.get(q)!);
      return;
    }
    for (const i of l.items) {
      if (isSpace(i.text)) { cur = null; sep.push(i); continue; }
      const text = i.text.replace(/\u00ad/g, '-');
      if (cur && !(text && breaksBetween(cur.text, Array.from(text)[0]))) { cur.text += text; cur.items.push(i); cur.end = Math.max(cur.end, endOf(i)); continue; }
      out.push(cur = { text, level: 0, items: [i], line, start: startOf(i), end: endOf(i), sep });
      sep = [];
    }
  });
  return out;
}

const startOf = (i: Item) => (i.g ? i.g.pos : i.pos), endOf = (i: Item) => (i.g ? i.g.end : i.end);
/** The ends of a line. With right-to-left text the outer glyph can be a mark, and a word wider than its first glyph. */
const lineStart = (l: Line) => (l.units ? Math.min(...l.items.map(startOf)) : startOf(l.items[0]));
const lineEnd = (l: Line) => (l.units ? Math.max(...l.items.map(endOf)) : endOf(l.items[l.items.length - 1]));
/** Two places along a line, counted in the direction it is read. */
const sided = (l: Line, a: number, b: number): [number, number] => (l.pub.rtl ? [-b, -a] : [a, b]);
/** -1 for text on a flipped page, whose lines go the other way. */
const upOf = (l: Line) => { const m = l.items.find((i) => i.g)!.g!.show.m; return m[0] * m[3] - m[1] * m[2] < 0 ? -1 : 1; };

function flowLine(l: Line, id: number): FlowLine {
  const glyphs = l.items.flatMap((i) => (i.g && !isSpace(i.text) ? [i.g] : []));
  const n = l.items.findIndex((i) => isSpace(i.text)), last = l.items[n > 0 ? n - 1 : l.items.length - 1];
  const bold = glyphs.every((g) => g.show.font.bold), [start, end] = sided(l, lineStart(l), lineEnd(l));
  // the first word can be in several pieces
  const pieces = l.units && !l.pub.locked ? oldWords([l]) : [], rest = pieces.findIndex((p, i) => i > 0 && (p.sep.length > 0 || p.level === pieces[i - 1].level));
  const word = pieces.slice(0, rest < 0 ? undefined : rest);
  return {
    start, end, y: l.base * upOf(l), height: l.height, text: l.pub.text, first: word.length ? Math.max(...word.map((w) => w.end)) - Math.min(...word.map((w) => w.start)) : endOf(last) - lineStart(l),
    key: `${Math.round(l.dir[0] * 100)},${Math.round(l.dir[1] * 100)},${upOf(l)}${l.pub.rtl ? 'r' : ''}|${l.pub.locked || glyphs.some((g) => g.show.stream !== glyphs[0].show.stream) ? `alone${id}` : `${bold}`}`,
  };
}

function makeBlocks(lines: Line[]): PageData['blocks'] {
  const flow = lines.map(flowLine);
  const stream = (l: Line) => l.items.find((i) => i.g)!.g!.show.stream;
  const groups = groupLines(flow).flatMap(({ ids, right }) => (ids.every((i) => stream(lines[i]) === stream(lines[ids[0]])) ? [{ ids, right }] : ids.map((i) => ({ ids: [i], right }))));
  return groups.sort((a, b) => a.ids[0] - b.ids[0]).map(({ ids, right }, id) => {
    const own = ids.map((i) => lines[i]), first = own[0], last = own[own.length - 1], up = upOf(first);
    const text = own.reduce((s, l) => { const t = l.pub.text.replace(/\u00ad/g, '-'); return s + (s && needsSpace(s, t) ? ' ' : '') + t; }, '');
    const a = Math.min(...own.map(lineStart)), b = Math.max(...own.map(lineEnd));
    const point = (along: number, base: number): Pt2 => [along * first.dir[0] - base * first.dir[1], along * first.dir[1] + base * first.dir[0]];
    const low = last.base - 0.22 * last.height * up, high = first.base + 0.85 * first.height * up;
    return {
      pub: { ...first.pub, id, lines: ids, text: ids.length > 1 ? text : first.pub.text, quad: [point(a, low), point(b, low), point(b, high), point(a, high)] },
      shape: shapeOf(ids.map((i) => flow[i]), ids.length > 1 ? right : sided(first, a, b)[1]),
    };
  });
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
  /** font size and colour, when they are not the operator's own */
  size?: number;
  color?: string;
  /** shaped text it is part of, written as /ActualText so that other readers copy it exactly */
  span?: { text: string };
}

/** Letters that join, and change with their neighbours. */
const isArabic = (c: string) => isRtlChar(c) && !/\p{Script=Hebrew}/u.test(c);

/** The characters of a word from left to right. */
function inOrder(word: string, side: Side): string[] {
  const chars = Array.from(word), { levels } = bidiLevels(chars.map((c) => c.codePointAt(0)!), side.base, side.after);
  return visual(levels, side.base).map((i) => (levels[i] % 2 ? mirrored(chars[i]) : chars[i]));
}

/** Puts the words of a line where they are seen: words that go from left to right stand that way round inside right-to-left text. */
function inSight(l: PlacedLine, words: Token[], levels: number[], widths: number[], base: 0 | 1) {
  // words and the spaces between them; a space keeps two numbers apart
  const all: { word: number; level: number; width: number }[] = [];
  l.x.forEach((x, i) => {
    const j = l.from + i, gap = i ? x - l.x[i - 1] - widths[i - 1] : 0;
    if (i && !words[j].glue) all.push({ word: -1, level: words[j].space ?? base, width: gap });
    all.push({ word: i, level: levels[j], width: widths[i] });
  });
  let x = l.x[0];
  for (const i of reorder(all.map((a) => a.level), base)) { if (all[i].word >= 0) l.x[all[i].word] = x; x += all[i].width; }
}

/** Cuts words where the direction changes, as in "world!" at the end of a right-to-left sentence: each piece has a place of its own. */
function byDirection(list: Token[], base: 0 | 1): { words: Token[]; levels: number[] } {
  const words: Token[] = [], levels: number[] = [];
  const parts: string[][] = [[]];
  list.forEach((w, i) => { if (w.brk) parts.push([]); parts[parts.length - 1].push(...(i && !w.glue ? [' '] : []), ...w.text); });
  const all = parts.flatMap((t) => bidiLevels(t.map((c) => c.codePointAt(0)!), base).levels);
  let p = 0;
  list.forEach((w, i) => {
    const space = i && !w.glue ? all[p++] : undefined;
    let cur: Token | null = null;
    for (const c of w.text) {
      const level = all[p++];
      if (cur && levels[levels.length - 1] === level) { cur.text += c; continue; }
      words.push(cur = cur ? { text: c, glue: true, brk: false, tied: true } : { ...w, text: c, space });
      levels.push(level);
    }
  });
  return { words, levels };
}

const latin1 = (b: Uint8Array) => Array.from(b, (c) => String.fromCharCode(c)).join('');
const rgb = (hexColor: string) => [1, 3, 5].map((i) => f(parseInt(hexColor.slice(i, i + 2), 16) / 255)).join(' ') + ' rg';

/** What was typed, as it can be drawn. */
function clean(now: string): string {
  // eslint-disable-next-line no-control-regex -- control characters can't be drawn
  const text = now.normalize('NFC').replace(/\t/g, ' ').replace(/\r\n?|[\u2028\u2029]/g, '\n').replace(/[\u0000-\u0009\u000b-\u001f\u007f]/g, '');
  // marks that steer the direction have no glyph, and a PDF keeps none
  return hasRtl(text) ? text.replace(/[\u061c\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, '') : text;
}

/** Takes out what an /ActualText around the operator says, which is no longer true. */
function dropLabels(show: Show, stale: Set<Operand>, editsOf: (s: Stream) => { start: number; end: number; text: string }[]) {
  for (const { stream, dict } of show.actualText) {
    if (!dict || stale.has(dict)) continue;
    stale.add(dict);
    const [start, end] = dict.at.get('ActualText')!;
    editsOf(stream).push({ start, end, text: '' });
  }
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
  return emit(sh, all, narrow);
}

/** An operator that draws `all`, each at its `x` in text space, and ends where `sh` ended. */
function emit(sh: Show, all: (Draw & { squeeze: boolean })[], narrow: number): string {
  let out = '', arr = '', font: string | null = null, rise = 0, th = sh.th, x = 0, span: Draw['span'], size = sh.size, color: string | undefined;
  const flush = () => { if (arr) out += `[${arr}] TJ `; arr = ''; };
  const gap = (to: number) => {
    const n = -((to - x) * 1000) / (size * th);
    if (Math.abs(n) > 0.05) { arr += `${f(n)} `; x -= (Number(f(n)) / 1000) * size * th; }
  };
  const state = (nextFont: string | null, nextRise: number, nextTh: number, nextSize: number, nextColor?: string) => {
    if (nextFont !== font || nextSize !== size) { flush(); out += `/${nextFont ?? escapeName(sh.fontName)} ${f(nextSize)} Tf `; font = nextFont; size = nextSize; }
    if (nextColor !== color) { flush(); out += `${nextColor ? rgb(nextColor) : sh.paint} `; color = nextColor; }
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
    state(d.font, d.rise, d.squeeze ? sh.th * narrow : sh.th, d.size ?? sh.size, d.color);
    gap(d.x);
    arr += d.hex;
    x += d.advance * th;
  }
  label(undefined);
  state(null, 0, sh.th, sh.size);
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
  async write(word: string, sh: Show, side?: Side): Promise<(Draw & { last?: number })[]> {
    const out: (Draw & { last?: number })[] = [];
    const shaper = await getTextShaper();
    const loaded: ShapingFonts | null = await loadShapingFonts(shaper, [word]);
    let pen = 0;
    const std = standardFontFor(sh.font);
    // the standard fonts also have curly quotes, dashes and the like
    const plain = !COMPLEX.test(word) && isStandardText(word) && !(side && inOrder(word, side).join('') !== word);
    for (const run of plain ? [{ text: word, latin: true as const }] : bidiRuns([word], loaded?.defaultScript, side?.base, side?.after)) {
      if (run.latin) {
        let e = this.standard.get(std);
        if (!e) {
          const font = await this.doc.embedFont(std);
          this.standard.set(std, e = { font, name: this.add(font.ref) });
        }
        if (run.text.trim()) this.used.add(std);
        for (const ch of 'rtl' in run ? visualLatin(run) : run.text) {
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
