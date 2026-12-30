/**
 * Lines with right-to-left text (Arabic, Urdu, Hebrew). A PDF has the glyphs from left to right as they are seen; people
 * read and type them in another order. The iOS and Android SDKs have the same rules.
 */
import { bidiLevels, bidiType, mirrored } from './unicodeText';

export const isRtlChar = (c: string) => { const t = bidiType(c.codePointAt(0)!); return t === 'R' || t === 'AL'; };
export const hasRtl = (s: string) => Array.from(s).some(isRtlChar);

/** Something drawn: its place along the line and what it reads as. */
export interface Mark { text: string; pos: number; end: number }

/** One letter with its marks, or what stands for several letters: indexes into the marks it was made of. */
export interface Unit { text: string; of: number[] }

/** Letters as they are typed: joined forms and ligatures are taken apart. */
function plain(text: string): string {
  const t = text.replace(/[\ufb1d-\ufdff\ufe70-\ufefc]/g, (c) => c.normalize('NFKC').replace(/ (?=\p{M})/u, ''));
  // the ligature of lam and alef, named in the order it is seen
  return /^[\u0622\u0623\u0625\u0627]\u0644$/.test(t) ? t[1] + t[0] : t;
}

/** Puts units (or words) with these levels in the order they are seen, or the other way round: UAX #9, rule L2. */
export function reorder(levels: number[], base: 0 | 1): number[] {
  const order = levels.map((_, i) => i);
  for (let k = Math.max(base, ...levels); k > base; k--) {
    for (let i = 0; i < order.length; i++) {
      if (levels[order[i]] < k) continue;
      let end = i;
      while (end < order.length && levels[order[end]] >= k) end++;
      order.splice(i, end - i, ...order.slice(i, end).reverse());
      i = end - 1;
    }
  }
  return order;
}

/**
 * The level of each piece of a text: the lowest of its characters. `open`: the words at the end, which go the other way,
 * go on in the next line, so that a comma after them belongs to them. `after`: the line before it ends with Arabic.
 */
export function levelsOf(pieces: string[], base: 0 | 1, open = false, after?: 'AL'): number[] {
  const { levels } = bidiLevels(Array.from(pieces.join('') + (open ? (base ? 'a' : '\u05d0') : '')).map((c) => c.codePointAt(0)!), base, after);
  let i = 0;
  return pieces.map((p) => { const n = Array.from(p).length, own = levels.slice(i, i + n); i += n; return own.length ? Math.min(...own) : base; });
}

/** A line in reading order; `open` and `after` as in levelsOf. */
export interface Reading { units: Unit[]; rtl: boolean; open: boolean; after?: 'AL' }

/**
 * The units of a line in reading order. `seen` goes from left to right. Null when there is no order that, written
 * again, gives what is seen: then it is better not to touch the line. `given`: the direction of the line, if it is known.
 */
export function readingOrderOf(seen: Mark[], given?: 0 | 1): Reading | null {
  // a mark belongs to the letter it stands on; what reads as nothing, to what is drawn next to it
  const units: (Unit & { pos: number; end: number })[] = [];
  const own: number[] = [];
  seen.forEach((m, i) => { if (m.text && !/^\p{M}+$/u.test(m.text)) { own[i] = units.length; units.push({ text: plain(m.text), of: [i], pos: m.pos, end: m.end }); } });
  if (!units.length) return null;
  seen.forEach((m, i) => {
    if (own[i] !== undefined) return;
    let best = 0;
    if (m.text) {
      const far = (u: Mark) => Math.max(u.pos - m.pos, m.pos - u.end, 0);
      units.forEach((u, k) => { if (!/^\s+$/.test(u.text) && (/^\s+$/.test(units[best].text) || far(u) <= far(units[best]))) best = k; });
      units[best].text += m.text;
    } else {
      let j = i, k = i;
      while (j >= 0 && own[j] === undefined) j--;
      while (k < seen.length && own[k] === undefined) k++;
      // the dots of a letter may be drawn before it; what has a width goes on with the letter before
      const far = (u: Mark) => Math.max(u.pos - m.pos, m.pos - u.end, 0);
      best = j < 0 || (k < seen.length && m.end - m.pos < 1e-6 && !/^\s+$/.test(seen[k].text) && far(seen[k]) <= far(seen[j])) ? own[k] : own[j];
    }
    units[best].of.push(i);
  });
  for (const u of units) { u.of.sort((a, b) => a - b); u.text = u.text.normalize('NFC'); }

  const letters = units.flatMap((u) => Array.from(u.text)).filter((c) => /\p{L}/u.test(c)), right = letters.filter(isRtlChar).length;
  // a sentence ends at the edge it is read towards; without that, most letters decide
  const stop = (u: Unit | undefined) => !!u && /^[.!?:؟،,;]$/.test(u.text), [a, b] = [stop(units[0]), stop(units[units.length - 1])];
  const likely: 0 | 1 = a !== b ? (a ? 1 : 0) : right * 2 > letters.length ? 1 : 0;
  let first: Reading | null = null;
  const arabic = letters.some((c) => bidiType(c.codePointAt(0)!) === 'AL');
  for (const base of (given === undefined ? [likely, 1 - likely] : [given]) as (0 | 1)[]) {
    const ends = endsOpen(units.map((u) => u.text), base);
    // how a sign or a number next to a word was meant depends on what comes before it, so the likely ways are tried
    for (let way = 0; way < 128; way++) {
      const open = (way & 32) > 0 !== ends, after = way & 64 ? 'AL' as const : undefined;
      if (after && !arabic) break;
      const { order, names } = guess(units.map((u) => u.text), base, { joins: !(way & 1), signs: !(way & 2), points: !(way & 4), arabic: !(way & 8), pairs: !(way & 16), open, after });
      const texts = order.map((i) => names[i]), levels = levelsOf(texts, base, open, after);
      const again = visual(levels, base).map((i) => order[i]);
      if (!again.every((u, i) => names[u] === names[i])) continue;
      const found = { units: order.map((i, k) => ({ text: texts[k], of: units[i].of })), rtl: base === 1, open, after };
      // brackets that don't fit together, or a line that starts with "%15": there may be a better way
      if (balanced(texts.filter((s) => mirrored(s) !== s)) && !(base && arabic && /^[^\p{L}\d]*[%٪]\d/u.test(texts.join('')))) return found;
      first ??= found;
    }
  }
  return first;
}

/** Does the line end with a phrase that goes the other way, and a sign that stands at its last word, not at the edge? */
function endsOpen(seen: string[], base: 0 | 1): boolean {
  const s = base ? seen : [...seen].reverse(), other = (c: string) => (base ? /\p{L}/u.test(c) && !hasRtl(c) : hasRtl(c));
  let i = 0;
  while (i < s.length && other(s[i])) i++;
  let j = i;
  while (j < s.length && /^[.,:;!?،؛؟]$/.test(s[j])) j++;
  return i > 0 && j > i && j < s.length && s[j].trim() === '';
}

const opens = (s: string) => /[([{<«]/.test(s);
/** Does every bracket have its counterpart? */
function balanced(names: string[]): boolean {
  const open: string[] = [];
  return names.every((s) => (opens(s) ? open.push(s) > 0 : open.pop() === mirrored(s))) && !open.length;
}

/** Pieces in the order they are seen from left to right. */
export function visual(levels: number[], base: 0 | 1): number[] {
  const order = reorder(levels, base);
  return base ? order.reverse() : order;
}

/** A reading order for what is seen: right-to-left runs turned round, with words and numbers inside them left alone. */
function guess(seen: string[], base: 0 | 1, how: { joins: boolean; signs: boolean; points: boolean; arabic: boolean; pairs: boolean; open: boolean; after?: 'AL' }): { order: number[]; names: string[] } {
  const kind = seen.map((s): 'R' | 'L' | 'N' | '' => {
    for (const c of s) {
      const t = bidiType(c.codePointAt(0)!);
      if (t === 'R' || t === 'AL') return 'R';
      if (t === 'L') return 'L';
      if (t === 'EN' || t === 'AN') return 'N';
    }
    return '';
  });
  // Brackets go the other way when what is in them does, and the word before them (UAX #9, N0): "Reader (PDF)". Only their
  // place tells which one opens, as some files name what is seen and others what is meant.
  const names = [...seen];
  // A bracket has what is in it on one side only: 1 when that is on the right, as for "(" in a left-to-right line, -1 on the left
  const full = (i: number) => i >= 0 && i < seen.length && kind[i] !== '';
  const side = seen.map((s, i) => (mirrored(s) === s || kind[i] ? 0 : Number(full(i + 1)) - Number(full(i - 1))));
  if (how.pairs) {
    const other = base ? 'L' : 'R', way = seen.map((_, i) => (base ? i : seen.length - 1 - i)), open: { at: number; go: boolean }[] = [];
    let last = '';
    for (const i of way) {
      const top = open[open.length - 1], m = mirrored(seen[i]);
      if (!kind[i] && m !== seen[i]) {
        const starts = side[i] * (base ? 1 : -1);
        if (top && starts <= 0 && (starts < 0 || seen[top.at] === m || seen[top.at] === seen[i])) {
          open.pop();
          const [a, b] = [Math.min(top.at, i), Math.max(top.at, i)], within = kind.slice(a + 1, b).filter(Boolean);
          if (within.length) {
            const go = top.go && !within.includes(base ? 'R' : 'L');
            kind[a] = kind[b] = go ? other : base ? 'R' : 'L';
            const [x, y] = kind[a] === 'R' ? [b, a] : [a, b], o = opens(seen[a]) ? seen[a] : mirrored(seen[a]);
            names[x] = o;
            names[y] = mirrored(o);
            last = kind[i];
          }
        } else if (starts >= 0) open.push({ at: i, go: last === other });
      } else if (kind[i] === 'L' || kind[i] === 'R') last = kind[i];
    }
  }
  const sep = (i: number) => /^[.,:/٫٬،\u00a0+\-−]$/.test(seen[i]), sign = (i: number) => /^[%٪$€£₪°#]$/.test(seen[i]);
  // runs that go from left to right inside right-to-left text
  const ltr = seen.map((_, i) => kind[i] === 'L' || kind[i] === 'N');
  for (let i = 1; i < seen.length - 1; i++) if (!kind[i] && how.points && sep(i) && kind[i - 1] === 'N' && kind[i + 1] === 'N') ltr[i] = true;
  // a number after an Arabic word keeps to itself: its sign stands on the other side; not one after Latin words, as in "PDF 15%"
  const afterArabic = (i: number) => {
    let k = i - 1;
    while (k >= 0 && (sign(k) || kind[k] === 'N' || sep(k) || seen[k].trim() === '')) k--;
    if (base && k >= 0 && kind[k] === 'L') return false;
    for (let j = i + 1; j < seen.length; j++) if (kind[j] === 'R' || kind[j] === 'L') return bidiType(seen[j].codePointAt(0)!) === 'AL';
    return !!how.after;
  };
  for (let i = 0; i < seen.length; i++) if (kind[i] === 'N' && how.signs && !(how.arabic && afterArabic(i))) {
    for (let j = i - 1; j >= 0 && sign(j); j--) ltr[j] = true;
    for (let j = i + 1; j < seen.length && sign(j); j++) ltr[j] = true;
  }
  // what stands between two words that go from left to right goes with them
  for (let i = 0; i < seen.length;) {
    if (ltr[i]) { i++; continue; }
    let end = i;
    while (end < seen.length && !ltr[end]) end++;
    const between = !kind.slice(i, end).some(Boolean) && i > 0 && end < seen.length;
    // the number can have a sign before it ("PDF $50"); a comma next to the number was typed after it ("12, PDF")
    let next = end;
    while (next < seen.length - 1 && ltr[next] && !kind[next]) next++;
    const apart = base && end - i > 1 && seen[i].trim() === '' && /^[.,:;،؛]$/.test(seen[end - 1]);
    if (between && kind[i - 1] === 'L' && (kind[end] === 'L' || (how.joins && !apart && kind[next] === 'N'))) for (let j = i; j < end; j++) ltr[j] = true;
    i = end;
  }
  // the line ends in the middle of a phrase that goes the other way: signs after its last word are part of it
  const loose = (i: number) => i >= 0 && i < seen.length && !kind[i] && seen[i].trim() !== '';
  if (base && how.open && ltr[0]) {
    let end = 0;
    while (ltr[end]) end++;
    while (loose(end)) ltr[end++] = true;
  }
  // in right-to-left text the bracket that opens is on the right of what it has in it
  const named = (rtl: (i: number) => boolean) => side.forEach((d, i) => {
    if (!d) return;
    const o = opens(seen[i]) ? seen[i] : mirrored(seen[i]);
    names[i] = d > 0 !== rtl(i) ? o : mirrored(o);
  });
  if (base) {
    const order = seen.map((_, i) => i).reverse();
    named((i) => !ltr[i]);
    return { order: turn(order, (i) => ltr[i]), names };
  }
  // left-to-right line: from the first to the last right-to-left letter of a run without Latin words in it
  const inside = seen.map(() => false);
  for (let i = 0; i < seen.length;) {
    if (kind[i] !== 'R') { i++; continue; }
    let last = i, j = i;
    while (j < seen.length && kind[j] !== 'L') { if (kind[j] === 'R' ) last = j; j++; }
    let first = i;
    // a number at the left end was typed after the words
    for (let k = i - 1; k >= 0 && kind[k] !== 'L' && kind[k] !== 'R'; k--) if (kind[k] === 'N') first = k;
    if (how.open && last === seen.length - 1) while (loose(first - 1)) first--;
    for (let k = first; k <= last; k++) inside[k] = true;
    i = last + 1;
  }
  named((i) => inside[i] && !ltr[i]);
  return { order: turn(turn(seen.map((_, i) => i), (i) => inside[i]), (i) => inside[i] && ltr[i]), names };
}

/** Reverses every run of entries for which `is` holds. */
function turn(order: number[], is: (i: number) => boolean): number[] {
  const out: number[] = [];
  for (let i = 0; i < order.length;) {
    let end = i + 1;
    if (is(order[i])) { while (end < order.length && is(order[end])) end++; out.push(...order.slice(i, end).reverse()); } else out.push(order[i]);
    i = end;
  }
  return out;
}
