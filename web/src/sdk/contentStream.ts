/**
 * A PDF content stream split into operators, each with its place in the bytes, so that one operator can be replaced
 * while everything else stays exactly as it was.
 */
export type Operand =
  | { t: 'num'; v: number }
  | { t: 'name'; v: string }
  | { t: 'str'; v: Uint8Array }
  | { t: 'arr'; v: Operand[] }
  | { t: 'dict'; v: Map<string, Operand>; start: number; end: number; /** where each entry (key and value) is */ at: Map<string, [number, number]> }
  | { t: 'other'; v: string };

export interface Op {
  op: string;
  args: Operand[];
  /** from the first operand to the end of the operator */
  start: number;
  end: number;
}

const isWhite = (c: number) => c === 32 || c === 10 || c === 13 || c === 9 || c === 12 || c === 0;
const isDelim = (c: number) => c === 0x28 || c === 0x29 || c === 0x3c || c === 0x3e || c === 0x5b || c === 0x5d || c === 0x7b || c === 0x7d || c === 0x2f || c === 0x25;
const hexVal = (c: number) => (c >= 48 && c <= 57 ? c - 48 : c >= 65 && c <= 70 ? c - 55 : c >= 97 && c <= 102 ? c - 87 : -1);

export function parseContent(b: Uint8Array): Op[] {
  let p = 0;
  const skip = () => {
    for (;;) {
      while (p < b.length && isWhite(b[p])) p++;
      if (b[p] !== 0x25) return;
      while (p < b.length && b[p] !== 10 && b[p] !== 13) p++;
    }
  };
  const word = () => {
    const s = p;
    while (p < b.length && !isWhite(b[p]) && !isDelim(b[p])) p++;
    let out = '';
    for (let i = s; i < p; i++) out += String.fromCharCode(b[i]);
    return out;
  };
  const literal = (): Uint8Array => {
    const out: number[] = [];
    let depth = 1;
    p++;
    while (p < b.length) {
      let c = b[p++];
      if (c === 0x28) depth++;
      else if (c === 0x29) { if (--depth === 0) break; } else if (c === 0x5c) {
        c = b[p++];
        if (c >= 48 && c <= 55) {
          let v = c - 48;
          for (let i = 0; i < 2 && b[p] >= 48 && b[p] <= 55; i++) v = v * 8 + b[p++] - 48;
          out.push(v & 255);
          continue;
        }
        if (c === 13) { if (b[p] === 10) p++; continue; }
        if (c === 10) continue;
        c = c === 0x6e ? 10 : c === 0x72 ? 13 : c === 0x74 ? 9 : c === 0x62 ? 8 : c === 0x66 ? 12 : c;
      } else if (c === 13) { if (b[p] === 10) p++; c = 10; }
      out.push(c);
    }
    return new Uint8Array(out);
  };
  const hex = (): Uint8Array => {
    const out: number[] = [];
    let hi = -1;
    p++;
    while (p < b.length && b[p] !== 0x3e) {
      const v = hexVal(b[p++]);
      if (v < 0) continue;
      if (hi < 0) hi = v;
      else { out.push(hi * 16 + v); hi = -1; }
    }
    p++;
    if (hi >= 0) out.push(hi * 16);
    return new Uint8Array(out);
  };
  /** an operand, or an operator as a string, or null at a stray closing bracket */
  const next = (): Operand | string | null => {
    const c = b[p];
    if (c === 0x28) return { t: 'str', v: literal() };
    if (c === 0x2f) {
      p++;
      return { t: 'name', v: word().replace(/#([0-9a-fA-F]{2})/g, (_, h) => String.fromCharCode(parseInt(h, 16))) };
    }
    if (c === 0x5b) {
      p++;
      const v: Operand[] = [];
      for (;;) {
        skip();
        if (p >= b.length) break;
        if (b[p] === 0x5d) { p++; break; }
        const n = next();
        if (n && typeof n === 'object') v.push(n);
      }
      return { t: 'arr', v };
    }
    if (c === 0x3c) {
      if (b[p + 1] !== 0x3c) return { t: 'str', v: hex() };
      const start = p;
      p += 2;
      const v = new Map<string, Operand>(), at = new Map<string, [number, number]>();
      for (;;) {
        skip();
        if (p >= b.length) break;
        if (b[p] === 0x3e) { p += 2; break; }
        const s = p, k = next();
        if (!k || typeof k === 'string' || k.t !== 'name') continue;
        skip();
        if (b[p] === 0x3e) continue;
        const val = next();
        if (val && typeof val === 'object') { v.set(k.v, val); at.set(k.v, [s, p]); }
      }
      return { t: 'dict', v, start, end: p, at };
    }
    if (isDelim(c)) { p++; return null; }
    const w = word();
    if (/^[+-]*\.?\d/.test(w)) return { t: 'num', v: parseFloat(w.replace(/^[+-]*(?=[+-])/, '')) || 0 };
    if (w === 'true' || w === 'false' || w === 'null') return { t: 'other', v: w };
    return w;
  };

  const ops: Op[] = [];
  let args: Operand[] = [], start = -1;
  for (;;) {
    skip();
    if (p >= b.length) break;
    const s = p;
    const n = next();
    if (n === null) continue;
    if (start < 0) start = s;
    if (typeof n !== 'string') { args.push(n); continue; }
    if (n === 'BI') {
      // inline image: skip its data, up to an EI that stands alone and is followed by something that reads as content
      while (p < b.length && !(b[p] === 0x49 && b[p + 1] === 0x44 && isWhite(b[p - 1]) && (isWhite(b[p + 2]) || p + 2 >= b.length))) p++;
      p += 3;
      for (; p < b.length; p++) {
        if (b[p] !== 0x45 || b[p + 1] !== 0x49 || !isWhite(b[p - 1]) || (p + 2 < b.length && !isWhite(b[p + 2]))) continue;
        if (b.subarray(p + 2, p + 12).every((x) => isWhite(x) || (x >= 32 && x < 127))) break;
      }
      p += 2;
    }
    ops.push({ op: n, args, start, end: p });
    args = [];
    start = -1;
  }
  return ops;
}

/** The bytes with the given ranges replaced, set apart from their neighbours by spaces. Ranges must not overlap. */
export function splice(b: Uint8Array, edits: { start: number; end: number; text: string }[]): Uint8Array {
  const parts: Uint8Array[] = [];
  let at = 0;
  for (const e of [...edits].sort((x, y) => x.start - y.start)) {
    parts.push(b.subarray(at, e.start), Uint8Array.from(` ${e.text} `, (c) => c.charCodeAt(0)));
    at = e.end;
  }
  parts.push(b.subarray(at));
  const out = new Uint8Array(parts.reduce((n, x) => n + x.length, 0));
  let o = 0;
  for (const x of parts) { out.set(x, o); o += x.length; }
  return out;
}
