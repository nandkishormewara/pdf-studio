/**
 * How the lines of a page make paragraphs, and how the words of a paragraph go into lines. Geometry only: nothing here
 * knows about PDF. The iOS and Android SDKs have the same rules.
 */

export type Align = 'left' | 'right' | 'center' | 'justify';

export interface FlowLine {
  /** along the text direction */
  start: number;
  end: number;
  /** height on the page, growing upwards */
  y: number;
  height: number;
  text: string;
  /** width of the first word */
  first: number;
  /** lines with different keys (direction, stream, weight) never belong together */
  key: string;
}

export interface Shape {
  align: Align;
  /** where the first line starts, and the others */
  first: number;
  left: number;
  right: number;
  /** distance between lines */
  spacing: number;
}

const BULLET = /^(?:[•‣◦▪●○■□◆➢✓*–—-]|\(?(?:\d{1,3}|[A-Za-z]|[ivxIVX]{1,5})[.)])\s/;
const LEADER = /\.{4}|…{2}|(?:\. ){4}/;
const CJK = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\u3000-\u303f\uff00-\uffef]/u;
const CLOSER = /[、。，．・：；？！」』）】〕〉》ー\p{M}]/u, OPENER = /[「『（【〔〈《]/;

/** Lines that follow each other as one paragraph, as indexes, and how far their column reaches. Every line is in exactly one. */
export function groupLines(lines: FlowLine[]): { ids: number[]; right: number }[] {
  const next = new Array<number>(lines.length).fill(-1), prev = new Array<number>(lines.length).fill(-1);
  lines.forEach((p, i) => {
    let best = -1;
    lines.forEach((q, j) => {
      const d = p.y - q.y;
      if (i === j || q.key.split('|')[0] !== p.key.split('|')[0] || d < p.height * 0.5 || d > p.height * 3) return;
      if (Math.min(p.end, q.end) - Math.max(p.start, q.start) <= 0) return;
      if (best < 0 || lines[best].y < q.y) best = j;
    });
    if (best >= 0 && (prev[best] < 0 || lines[prev[best]].y > p.y)) {
      if (prev[best] >= 0) next[prev[best]] = -1;
      next[i] = best;
      prev[best] = i;
    }
  });
  const out: { ids: number[]; right: number }[] = [];
  lines.forEach((_, i) => {
    if (prev[i] >= 0) return;
    const run: number[] = [];
    for (let j = i; j >= 0; j = next[j]) run.push(j);
    const reach = (k: number) => Math.max(...run.filter((j) => Math.abs(lines[j].height - lines[k].height) < lines[k].height * 0.15).map((j) => lines[j].end));
    let cur: number[] = [run[0]];
    const done = () => out.push({ ids: cur, right: reach(cur[0]) });
    for (let k = 1; k < run.length; k++) {
      if (follows(cur.map((j) => lines[j]), lines[run[k]], reach(run[k]))) cur.push(run[k]);
      else { done(); cur = [run[k]]; }
    }
    done();
  });
  return out.sort((a, b) => a.ids[0] - b.ids[0]);
}

/** Does `q` go on with the paragraph `block`, in a column that reaches to `right`? */
function follows(block: FlowLine[], q: FlowLine, right: number): boolean {
  const p = block[block.length - 1], h = q.height, d = p.y - q.y, near = (a: number, b: number) => Math.abs(a - b) < h * 0.2;
  if (p.key !== q.key || Math.abs(p.height - h) > h * 0.08 || d > h * 2) return false;
  if (block.length > 1 && Math.abs(block[block.length - 2].y - p.y - d) > h * 0.12) return false;
  if (BULLET.test(q.text) || LEADER.test(p.text) || LEADER.test(q.text)) return false;
  // a column of numbers or names is not a paragraph
  const words = CJK.test(p.text) ? p.text.length / 2 : p.text.split(/\s+/).length;
  if (words < 3 || p.end - p.start < h * 6) return false;
  const rest = block.slice(1);
  const flush = rest.length ? near(p.start, q.start) : Math.abs(p.start - q.start) < h * 4;
  const mid = (l: FlowLine) => (l.start + l.end) / 2;
  const centered = block.every((l) => near(mid(l), mid(q))), ragged = block.every((l) => near(l.end, q.end));
  if (!flush && !centered && !ragged) return false;
  // the first word of the next line would have fitted here: the line was ended on purpose
  const left = Math.min(...block.map((l) => l.start), q.start);
  const free = near(p.start, q.start) || !(centered || ragged) ? right - p.end : right - left - (p.end - p.start);
  return free < q.first + (needsSpace(p.text, q.text) ? h * 0.22 : 0) + h * 0.05;
}

export function shapeOf(lines: FlowLine[], right: number): Shape {
  const h = lines[0].height, near = (a: number, b: number) => Math.abs(a - b) < h * 0.2;
  const all = (v: (l: FlowLine) => number, of = lines) => of.every((l) => near(v(l), v(of[0])));
  const rest = lines.slice(1), start = (l: FlowLine) => l.start, end = (l: FlowLine) => l.end;
  const edge = Math.max(right, ...lines.map(end));
  let align: Align = 'left';
  if (lines.length > 1 && !(all(start) || (rest.length > 1 && all(start, rest)))) {
    if (all((l) => (l.start + l.end) / 2)) align = 'center';
    else if (all(end)) align = 'right';
  } else if (lines.length > 2 && all(end, lines.slice(0, -1)) && near(lines[0].end, edge)) align = 'justify';
  const left = Math.min(...(rest.length && align !== 'center' && align !== 'right' ? rest : lines).map(start));
  return {
    align, first: align === 'center' || align === 'right' ? left : lines[0].start, left, right: align === 'center' || align === 'right' ? Math.max(...lines.map(end)) : edge,
    spacing: lines.length > 1 ? (lines[0].y - lines[lines.length - 1].y) / (lines.length - 1) : h * 1.2,
  };
}

/** Is there a space between two lines that are read as one? */
export function needsSpace(a: string, b: string): boolean {
  const p = Array.from(a).pop() ?? '', q = Array.from(b)[0] ?? '';
  return !(CJK.test(p) && CJK.test(q)) && !/\p{L}[-\u00ad]$/u.test(a);
}

/** May a line end between these two characters, although there is no space? */
export function breaksBetween(before: string, ch: string): boolean {
  const p = Array.from(before).pop() ?? '';
  if (CLOSER.test(ch) || OPENER.test(p)) return false;
  return CJK.test(p) || CJK.test(ch) || (/\p{L}-$/u.test(before) && /\p{L}/u.test(ch));
}

export interface Token {
  text: string;
  /** follows the one before without a space */
  glue: boolean;
  /** starts a new line because the text has a line break here */
  brk: boolean;
  /** part of the same word as the one before: no line ends between them */
  tied?: boolean;
  /** direction of the space before it (UAX #9), in lines with right-to-left text */
  space?: number;
}

export function tokens(text: string): Token[] {
  const out: Token[] = [];
  let cur: Token | null = null, brk = false;
  for (const ch of text) {
    if (/[\s\u00a0]/.test(ch)) { if (ch === '\n' && out.length) brk = true; cur = null; continue; }
    if (!cur || breaksBetween(cur.text, ch)) out.push(cur = { text: ch, glue: !!cur, brk }); else cur.text += ch;
    brk = false;
  }
  return out;
}

/** For each new word the old word it is, or -1: the longest common sequence, so that several small edits stay small. */
export function matchWords(old: { text: string }[], now: { text: string }[]): number[] {
  const out = new Array<number>(now.length).fill(-1);
  let a = 0, b = old.length, c = now.length;
  while (a < b && a < c && old[a].text === now[a].text) { out[a] = a; a++; }
  while (b > a && c > a && old[b - 1].text === now[c - 1].text) out[--c] = --b;
  const n = b - a, m = c - a;
  if (!n || !m || n * m > 4e6) return out;
  const t = new Uint16Array((n + 1) * (m + 1)), w = m + 1;
  for (let i = n - 1; i >= 0; i--) for (let j = m - 1; j >= 0; j--)
    t[i * w + j] = old[a + i].text === now[a + j].text ? t[(i + 1) * w + j + 1] + 1 : Math.max(t[(i + 1) * w + j], t[i * w + j + 1]);
  for (let i = 0, j = 0; i < n && j < m;) {
    if (old[a + i].text === now[a + j].text) out[a + j++] = a + i++;
    else if (t[(i + 1) * w + j] >= t[i * w + j + 1]) i++; else j++;
  }
  return out;
}

export interface FlowWord {
  width: number;
  /** space before it when it isn't the first of its line */
  gap: number;
  glue: boolean;
  brk: boolean;
  tied?: boolean;
}

export interface PlacedLine { from: number; to: number; /** start of each word */ x: number[]; /** the old line it still is */ was?: number }

/**
 * Puts words into lines. `keep(i)` gives the end of a line that starts at word `i` and stays as it was, if there is one.
 */
export function wrapWords(words: FlowWord[], shape: Shape, keep: (i: number) => { to: number; x: number[]; was?: number } | null): PlacedLine[] {
  const out: PlacedLine[] = [];
  const aligned = shape.align === 'center' || shape.align === 'right';
  for (let i = 0; i < words.length;) {
    const same = keep(i);
    if (same) { out.push({ from: i, ...same }); i = same.to; continue; }
    const start = aligned || out.length ? shape.left : shape.first, room = shape.right - start;
    let to = i + 1, width = words[i].width;
    while (to < words.length && !words[to].brk && width + words[to].gap + words[to].width <= room + 0.01) { width += words[to].gap + words[to].width; to++; }
    // a word in several pieces goes to the next line as a whole, unless it is alone on this one
    let whole = to;
    while (whole > i && words[whole]?.tied) whole--;
    if (whole > i) for (; to > whole; to--) width -= words[to - 1].gap + words[to - 1].width;
    let x = shape.align === 'center' ? (shape.left + shape.right - width) / 2 : shape.align === 'right' ? shape.right - width : start;
    const spaces = words.slice(i + 1, to).filter((w) => !w.glue).length;
    const extra = shape.align === 'justify' && to < words.length && !words[to].brk && spaces ? (room - width) / spaces : 0;
    const at: number[] = [];
    for (let k = i; k < to; k++) {
      if (k > i) x += words[k].gap + (words[k].glue ? 0 : extra);
      at.push(x);
      x += words[k].width;
    }
    out.push({ from: i, to, x: at });
    i = to;
  }
  return out;
}
