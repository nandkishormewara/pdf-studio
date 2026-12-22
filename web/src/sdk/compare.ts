/**
 * Compares the text of two documents word by word, in reading order.
 *
 * 1. Each document becomes one list of words. Chinese and Japanese, which have no spaces, are taken character by
 *    character. A word hyphenated at a line end is joined again, so text that only wraps differently is the same.
 * 2. Headers, footers and page numbers that repeat are left out when both documents have the same ones: they would
 *    show up in the middle of the text wherever a page break moved. A header whose wording, date or version differs
 *    stays in, so that change is still found.
 * 3. The lists are matched on words that occur once in both (the longest run in the same order), then again between
 *    those, and with a longest-common-subsequence table where no such words are left.
 * 4. One or two equal words between two changes, one of two words or more and one of three or more, are taken into them,
 *    so a rewritten sentence is one change.
 *
 * Pure text and geometry, no pdf.js. iOS (`TextCompare.swift`) and Android (`TextCompare.kt`) implement the same steps;
 * `mobile/shared/compare/cases.json` keeps them in step.
 */
import type { Rect } from './types';

export interface CompareWord {
  text: string;
  box: Rect;
}
/** One page's lines in reading order (`PageText` from extract.ts fits). */
export interface ComparePage {
  width: number;
  height: number;
  lines: { box: Rect; words: CompareWord[] }[];
}

export interface CompareSide {
  /** the words, joined; empty when this document has nothing here */
  text: string;
  words: number;
  /** what to mark: one box per line, in page units */
  boxes: { page: number; box: Rect }[];
  /** where to scroll to, also when there is nothing to mark */
  at: { page: number; y: number };
}
export interface TextChange {
  kind: 'added' | 'removed' | 'changed';
  before: CompareSide;
  after: CompareSide;
}
export interface TextComparison {
  changes: TextChange[];
  added: number;
  removed: number;
  /** pages (0-based) with no text at all, for example scans: nothing on them was compared */
  noText: { before: number[]; after: number[] };
}
export interface CompareOptions {
  ignoreCase?: boolean;
}

interface Token {
  key: string;
  text: string;
  boxes: { page: number; line: number; box: Rect }[];
  /** no space before it: it continues the character before */
  glued: boolean;
  /** a word joined over a line end: the key if its hyphen belongs to the word */
  hyphenKey?: string;
}

/** lines in this share of the page at the top and bottom can be headers and footers */
const MARGIN = 0.12;
/** biggest table (words × words) worked out in full */
const MAX_TABLE = 4_000_000;

const LIGATURES: Record<string, string> = { 'ﬀ': 'ff', 'ﬁ': 'fi', 'ﬂ': 'fl', 'ﬃ': 'ffi', 'ﬄ': 'ffl', 'ﬅ': 'st', 'ﬆ': 'st' };

/** What two words are compared by: ligatures, curly quotes and invisible characters make no difference. */
function keyOf(text: string, ignoreCase: boolean): string {
  const k = text.normalize('NFC')
    .replace(/[\uFB00-\uFB06]/g, (c) => LIGATURES[c])
    .replace(/[\u2018\u2019]/g, "'")
    .replace(/[\u201C\u201D]/g, '"')
    .replace(/[\u00AD\u200B\uFEFF]/g, '');
  return ignoreCase ? k.toLowerCase() : k;
}

const isCjk = (c: number) => (c >= 0x3000 && c <= 0x30ff) || (c >= 0x3400 && c <= 0x4dbf) || (c >= 0x4e00 && c <= 0x9fff)
  || (c >= 0xf900 && c <= 0xfaff) || (c >= 0xff00 && c <= 0xff60) || (c >= 0x20000 && c <= 0x3ffff);

/** The word, cut so that every Chinese or Japanese character stands alone; boxes are shared out by character count. */
function pieces(w: CompareWord): CompareWord[] {
  const chars = [...w.text];
  if (!chars.some((c) => isCjk(c.codePointAt(0)!))) return [w];
  const n = chars.length;
  const tall = w.box.h > w.box.w && n > 1;
  const out: CompareWord[] = [];
  let i = 0;
  while (i < n) {
    let j = i + 1;
    if (!isCjk(chars[i].codePointAt(0)!)) while (j < n && !isCjk(chars[j].codePointAt(0)!)) j++;
    const from = i / n, size = (j - i) / n;
    const { x, y, w: bw, h } = w.box;
    out.push({ text: chars.slice(i, j).join(''), box: tall ? { x, y: y + h * from, w: bw, h: h * size } : { x: x + bw * from, y, w: bw * size, h } });
    i = j;
  }
  return out;
}

interface MarginLine { page: number; line: number; parts: string[] }

/**
 * The document's repeated header and footer lines, as text → where they are. Numbers that count up with the pages, and
 * the page count, become "#". A line whose numbers change in any other way is not a header.
 */
function runningLines(pages: ComparePage[], ignoreCase: boolean): Map<string, MarginLine[]> {
  const groups = new Map<string, MarginLine[]>();
  pages.forEach((p, page) => p.lines.forEach((l, line) => {
    const cy = l.box.y + l.box.h / 2;
    if (cy > p.height * MARGIN && cy < p.height * (1 - MARGIN)) return;
    const text = l.words.map((w) => keyOf(w.text, ignoreCase)).join(' ');
    const parts = text.split(/([0-9]+)/); // odd places are numbers
    const shape = parts.map((s, i) => (i % 2 ? '#' : s)).join('');
    groups.set(shape, [...(groups.get(shape) ?? []), { page, line, parts }]);
  }));
  const out = new Map<string, MarginLine[]>();
  for (const lines of groups.values()) {
    if (new Set(lines.map((l) => l.page)).size < 2) continue;
    const first = lines[0];
    let steady = true;
    const text = first.parts.map((s, i) => {
      if (i % 2 === 0) return s;
      const all = lines.map((l) => l.parts[i]);
      if (all.every((v) => v === s)) return s === String(pages.length) ? '#' : s;
      if (all.every((v, k) => v.length < 10 && Number(v) - lines[k].page === Number(s) - first.page)) return '#';
      steady = false;
      return s;
    }).join('');
    if (steady) out.set(text, lines);
  }
  return out;
}

function tokens(pages: ComparePage[], skip: Set<string>, ignoreCase: boolean): Token[] {
  const out: Token[] = [];
  pages.forEach((p, page) => p.lines.forEach((l, line) => {
    if (skip.has(`${page}:${line}`)) return;
    l.words.forEach((w, wi) => pieces(w).forEach((piece, pi) => {
      const key = keyOf(piece.text, ignoreCase);
      if (!key) return;
      const at = { page, line, box: piece.box };
      const last = out[out.length - 1];
      // "agree-" at a line end and "ment" at the start of the next
      if (wi === 0 && pi === 0 && last && /\p{L}[-\u2010]$/u.test(last.text) && /^\p{Ll}/u.test(piece.text)) {
        const stem = last.key.slice(0, -1);
        last.hyphenKey = `${stem}-${key}`;
        last.key = stem + key;
        last.text = last.text.slice(0, -1) + piece.text;
        last.boxes.push(at);
        return;
      }
      out.push({ key, text: piece.text, boxes: [at], glued: pi > 0 });
    }));
  }));
  return out;
}

/** Gives joined words their hyphen back when the other document has the word with it ("well-known"). */
function settleHyphens(list: Token[], other: Token[]) {
  const known = new Set(other.filter((t) => !t.hyphenKey).map((t) => t.key));
  for (const t of list) if (t.hyphenKey && !known.has(t.key) && known.has(t.hyphenKey)) t.key = t.hyphenKey;
}

/** a[a0..a1) was replaced by b[b0..b1) */
interface Hunk { a0: number; a1: number; b0: number; b1: number }

/** Positions of keys that occur once in both ranges, in the longest order-keeping run. */
function anchors(a: string[], b: string[], a0: number, a1: number, b0: number, b1: number): [number, number][] {
  const inA = new Map<string, number>(), inB = new Map<string, number>(); // position, or -1 when repeated
  for (let i = a0; i < a1; i++) inA.set(a[i], inA.has(a[i]) ? -1 : i);
  for (let j = b0; j < b1; j++) inB.set(b[j], inB.has(b[j]) ? -1 : j);
  const pairs: [number, number][] = [];
  for (let i = a0; i < a1; i++) {
    const j = inB.get(a[i]);
    if (inA.get(a[i]) === i && j !== undefined && j >= 0) pairs.push([i, j]);
  }
  // longest increasing run of j
  const tails: number[] = [];
  const back = new Array<number>(pairs.length).fill(-1);
  pairs.forEach(([, j], k) => {
    let lo = 0, hi = tails.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (pairs[tails[mid]][1] < j) lo = mid + 1;
      else hi = mid;
    }
    if (lo > 0) back[k] = tails[lo - 1];
    tails[lo] = k;
  });
  const run: [number, number][] = [];
  for (let k = tails.length ? tails[tails.length - 1] : -1; k >= 0; k = back[k]) run.push(pairs[k]);
  return run.reverse();
}

function diff(a: string[], b: string[]): Hunk[] {
  const out: Hunk[] = [];
  const todo: Hunk[] = [{ a0: 0, a1: a.length, b0: 0, b1: b.length }];
  while (todo.length) {
    let { a0, a1, b0, b1 } = todo.pop()!;
    while (a0 < a1 && b0 < b1 && a[a0] === b[b0]) { a0++; b0++; }
    while (a0 < a1 && b0 < b1 && a[a1 - 1] === b[b1 - 1]) { a1--; b1--; }
    if (a0 === a1 && b0 === b1) continue;
    if (a0 === a1 || b0 === b1) { out.push({ a0, a1, b0, b1 }); continue; }
    const run = anchors(a, b, a0, a1, b0, b1);
    if (run.length) {
      // pushed last to first, so hunks come out in order
      let ea = a1, eb = b1;
      for (let k = run.length - 1; k >= 0; k--) {
        todo.push({ a0: run[k][0] + 1, a1: ea, b0: run[k][1] + 1, b1: eb });
        [ea, eb] = run[k];
      }
      todo.push({ a0, a1: ea, b0, b1: eb });
      continue;
    }
    const n = a1 - a0, m = b1 - b0;
    if (n * m > MAX_TABLE) { out.push({ a0, a1, b0, b1 }); continue; }
    const w = m + 1;
    const lcs = new Int32Array((n + 1) * w);
    for (let i = n - 1; i >= 0; i--)
      for (let j = m - 1; j >= 0; j--)
        lcs[i * w + j] = a[a0 + i] === b[b0 + j] ? lcs[(i + 1) * w + j + 1] + 1 : Math.max(lcs[(i + 1) * w + j], lcs[i * w + j + 1]);
    let i = 0, j = 0;
    while (i < n || j < m) {
      if (i < n && j < m && a[a0 + i] === b[b0 + j]) { i++; j++; continue; }
      const si = i, sj = j;
      while ((i < n || j < m) && !(i < n && j < m && a[a0 + i] === b[b0 + j])) {
        if (j === m || (i < n && lcs[(i + 1) * w + j] >= lcs[i * w + j + 1])) i++;
        else j++;
      }
      out.push({ a0: a0 + si, a1: a0 + i, b0: b0 + sj, b1: b0 + j });
    }
  }
  return out;
}

/** Joins changes that touch, and larger ones with only a word or two between them. */
function join(hunks: Hunk[]): Hunk[] {
  const size = (h: Hunk) => Math.max(h.a1 - h.a0, h.b1 - h.b0);
  const out: Hunk[] = [];
  for (const h of hunks) {
    const last = out[out.length - 1];
    const gap = last ? h.a0 - last.a1 : 0;
    if (last && (gap === 0 || (gap <= 2 && Math.min(size(last), size(h)) >= 2 && Math.max(size(last), size(h)) >= 3))) { last.a1 = h.a1; last.b1 = h.b1; }
    else out.push({ ...h });
  }
  return out;
}

function side(list: Token[], from: number, to: number): CompareSide {
  const words = list.slice(from, to);
  const boxes: { page: number; line: number; box: Rect }[] = [];
  for (const t of words)
    for (const b of t.boxes) {
      const last = boxes[boxes.length - 1];
      if (last && last.page === b.page && last.line === b.line) {
        const x = Math.min(last.box.x, b.box.x), y = Math.min(last.box.y, b.box.y);
        last.box = { x, y, w: Math.max(last.box.x + last.box.w, b.box.x + b.box.w) - x, h: Math.max(last.box.y + last.box.h, b.box.y + b.box.h) - y };
      } else boxes.push({ ...b });
    }
  const before = list[from - 1]?.boxes;
  const near = boxes[0] ?? (before ? before[before.length - 1] : list[to]?.boxes[0]);
  return {
    text: words.map((t, i) => (i && !t.glued ? ' ' : '') + t.text).join(''),
    words: words.length,
    boxes: boxes.map(({ page, box }) => ({ page, box })),
    at: near ? { page: near.page, y: near.box.y } : { page: 0, y: 0 },
  };
}

export function compareText(before: ComparePage[], after: ComparePage[], { ignoreCase = false }: CompareOptions = {}): TextComparison {
  const runBefore = runningLines(before, ignoreCase), runAfter = runningLines(after, ignoreCase);
  const skip = (own: Map<string, MarginLine[]>, other: Map<string, MarginLine[]>) =>
    new Set([...own].filter(([text]) => other.has(text)).flatMap(([, lines]) => lines.map((l) => `${l.page}:${l.line}`)));
  const a = tokens(before, skip(runBefore, runAfter), ignoreCase), b = tokens(after, skip(runAfter, runBefore), ignoreCase);
  settleHyphens(a, b);
  settleHyphens(b, a);
  const changes = join(diff(a.map((t) => t.key), b.map((t) => t.key))).map((h): TextChange => ({
    kind: h.a0 === h.a1 ? 'added' : h.b0 === h.b1 ? 'removed' : 'changed',
    before: side(a, h.a0, h.a1),
    after: side(b, h.b0, h.b1),
  }));
  const empty = (pages: ComparePage[]) => pages.flatMap((p, i) => (p.lines.some((l) => l.words.length) ? [] : [i]));
  return {
    changes,
    added: changes.reduce((n, c) => n + c.after.words, 0),
    removed: changes.reduce((n, c) => n + c.before.words, 0),
    noText: { before: empty(before), after: empty(after) },
  };
}
