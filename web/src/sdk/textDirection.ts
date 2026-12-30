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

/** The level of each piece of a text: the lowest of its characters. */
export function levelsOf(pieces: string[], base: 0 | 1): number[] {
  const { levels } = bidiLevels(Array.from(pieces.join('')).map((c) => c.codePointAt(0)!), base);
  let i = 0;
  return pieces.map((p) => { const n = Array.from(p).length, own = levels.slice(i, i + n); i += n; return own.length ? Math.min(...own) : base; });
}

/**
 * The units of a line in reading order. `seen` goes from left to right. Null when there is no order that, written
 * again, gives what is seen: then it is better not to touch the line. `given`: the direction of the line, if it is known.
 */
export function readingOrderOf(seen: Mark[], given?: 0 | 1): { units: Unit[]; rtl: boolean } | null {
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
  for (const base of (given === undefined ? [likely, 1 - likely] : [given]) as (0 | 1)[]) {
    // how a sign or a number next to a word was meant depends on what comes before it, so the likely ways are tried
    for (let way = 0; way < 16; way++) {
      const order = guess(units.map((u) => u.text), base, { joins: !(way & 1), signs: !(way & 2), points: !(way & 4), arabic: !(way & 8) });
      const texts = order.map((i) => units[i].text), levels = levelsOf(texts, base);
      const again = visual(levels, base).map((i) => order[i]);
      if (!again.every((u, i) => units[u].text === units[i].text)) continue;
      nameBrackets(texts, levels);
      return { units: order.map((i, k) => ({ text: texts[k], of: units[i].of })), rtl: base === 1 };
    }
  }
  return null;
}

/** Brackets in right-to-left text are named by what is seen in some files, by what is meant in others, and an edited line can have both. */
function nameBrackets(texts: string[], levels: number[]) {
  const at = texts.map((s, i) => (levels[i] % 2 && mirrored(s) !== s ? i : -1)).filter((i) => i >= 0);
  const opens = (s: string) => /[([{<«]/.test(s);
  const balanced = (names: string[]) => {
    const open: string[] = [];
    return names.every((s) => (opens(s) ? open.push(s) > 0 : open.pop() === mirrored(s))) && !open.length;
  };
  const names = at.map((i) => texts[i]), other = names.map(mirrored);
  if (balanced(names)) return;
  let set = other;
  if (!balanced(other)) {
    const open: string[] = [];
    set = names.map((s) => {
      const o = opens(s) ? s : mirrored(s);
      if (open[open.length - 1] === o) { open.pop(); return mirrored(o); }
      open.push(o);
      return o;
    });
    if (open.length) return; // one of a pair, as in "1)": nothing to go by
  }
  at.forEach((i, k) => { texts[i] = set[k]; });
}

/** Pieces in the order they are seen from left to right. */
export function visual(levels: number[], base: 0 | 1): number[] {
  const order = reorder(levels, base);
  return base ? order.reverse() : order;
}

/** A reading order for what is seen: right-to-left runs turned round, with words and numbers inside them left alone. */
function guess(seen: string[], base: 0 | 1, how: { joins: boolean; signs: boolean; points: boolean; arabic: boolean }): number[] {
  const kind = seen.map((s): 'R' | 'L' | 'N' | '' => {
    for (const c of s) {
      const t = bidiType(c.codePointAt(0)!);
      if (t === 'R' || t === 'AL') return 'R';
      if (t === 'L') return 'L';
      if (t === 'EN' || t === 'AN') return 'N';
    }
    return '';
  });
  const sep = (i: number) => /^[.,:/٫٬،\u00a0+\-−]$/.test(seen[i]), sign = (i: number) => /^[%٪$€£₪°#]$/.test(seen[i]);
  // runs that go from left to right inside right-to-left text
  const ltr = seen.map((_, i) => kind[i] === 'L' || kind[i] === 'N');
  for (let i = 1; i < seen.length - 1; i++) if (!kind[i] && how.points && sep(i) && kind[i - 1] === 'N' && kind[i + 1] === 'N') ltr[i] = true;
  // a number after an Arabic word keeps to itself: its sign stands on the other side
  const afterArabic = (i: number) => {
    for (let j = i + 1; j < seen.length; j++) if (kind[j] === 'R' || kind[j] === 'L') return bidiType(seen[j].codePointAt(0)!) === 'AL';
    return false;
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
    if (between && kind[i - 1] === 'L' && (kind[end] === 'L' || (how.joins && kind[end] === 'N'))) for (let j = i; j < end; j++) ltr[j] = true;
    i = end;
  }
  if (base) {
    const order = seen.map((_, i) => i).reverse();
    return turn(order, (i) => ltr[i]);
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
    for (let k = first; k <= last; k++) inside[k] = true;
    i = last + 1;
  }
  return turn(turn(seen.map((_, i) => i), (i) => inside[i]), (i) => inside[i] && ltr[i]);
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
