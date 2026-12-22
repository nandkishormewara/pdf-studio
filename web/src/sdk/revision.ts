/**
 * Saving a signed PDF. A signature covers the bytes of the file as it was signed, so writing the file again breaks it.
 * Here the original bytes stay as they are and only the objects that changed are appended (an incremental update, PDF
 * 32000 §7.5.6): the signature still checks out, and readers show what was added after it.
 */
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, PDFRef, PDFStream } from 'pdf-lib';
import type { PDFObject } from 'pdf-lib';

const latin1 = (b: Uint8Array) => {
  let s = '';
  for (let i = 0; i < b.length; i += 0x8000) s += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return s;
};
const ascii = (s: string) => Uint8Array.from(s, (c) => c.charCodeAt(0) & 255);

export interface SignatureState {
  /** the file has a signature that covers its bytes as they are now (a rewritten file has none) */
  signed: boolean;
  /** changes that leave the signatures valid */
  allows: { annotate: boolean; fillForms: boolean };
}

/** What the signatures in a file allow. Certified documents can forbid marks, or any change. */
export async function signatureState(bytes: Uint8Array): Promise<SignatureState> {
  const none: SignatureState = { signed: false, allows: { annotate: true, fillForms: true } };
  if (!coversItself(bytes)) return none;
  let level = 3; // no certification: marks, form filling and more signatures are fine
  try {
    const doc = await PDFDocument.load(bytes, { ignoreEncryption: true, updateMetadata: false });
    const perms = doc.catalog.lookupMaybe(PDFName.of('Perms'), PDFDict);
    const sig = perms?.lookupMaybe(PDFName.of('DocMDP'), PDFDict);
    if (sig) {
      level = 2; // the default of a certification
      const refs = sig.lookupMaybe(PDFName.of('Reference'), PDFArray);
      for (let i = 0; i < (refs?.size() ?? 0); i++) {
        const p = refs!.lookupMaybe(i, PDFDict)?.lookupMaybe(PDFName.of('TransformParams'), PDFDict)?.lookupMaybe(PDFName.of('P'), PDFNumber);
        if (p) level = p.asNumber();
      }
    }
  } catch {
    return none;
  }
  return { signed: true, allows: { annotate: level >= 3, fillForms: level >= 2 } };
}

/** A /ByteRange whose gap is exactly a signature's hex string. After a rewrite the offsets no longer fit. */
function coversItself(bytes: Uint8Array): boolean {
  for (const m of latin1(bytes).matchAll(/\/ByteRange\s*\[\s*0\s+(\d+)\s+(\d+)\s+(\d+)\s*\]/g)) {
    const [gap, next, rest] = [+m[1], +m[2], +m[3]];
    if (next + rest <= bytes.length && bytes[gap] === 0x3c && bytes[next - 1] === 0x3e) return true;
  }
  return false;
}

/** An object as written, to see whether it changed. A stream's data is compared by identity: it is only ever replaced. */
type Snapshot = { text: string; data?: unknown };
function snapshot(o: PDFObject): Snapshot {
  if (o instanceof PDFRawStream) return { text: o.dict.toString(), data: o.contents };
  if (o instanceof PDFStream) return { text: o.dict.toString(), data: o };
  return { text: o.toString() };
}

/**
 * Runs `change` on the document and returns the original bytes followed by the objects it added or changed.
 * Throws for a file whose structure can't be continued (a broken cross-reference table that readers repair).
 */
export async function appendRevision(original: Uint8Array, change: (doc: PDFDocument) => Promise<void> | void): Promise<Uint8Array> {
  const doc = await PDFDocument.load(original, { updateMetadata: false });
  const ctx = doc.context;
  const text = latin1(original);

  // offsets count from the "%PDF-" header, which some files have a few bytes in
  const header = Math.max(0, text.slice(0, 1024).indexOf('%PDF-'));
  const startxref = [...text.slice(-2048).matchAll(/startxref\s+(\d+)/g)].pop();
  const previous = startxref ? +startxref[1] : -1;
  const at = previous < 0 ? '' : text.slice(header + previous, header + previous + 64).trimStart();
  const table = at.startsWith('xref');
  if (!table && !/^\d+\s+\d+\s+obj/.test(at)) throw new Error('This PDF\'s structure is damaged, so changes can\'t be added after its signature.');

  // pdf-lib doesn't count object and cross-reference streams, whose numbers must not be used again
  let size = ctx.largestObjectNumber + 1;
  for (const m of text.matchAll(/(?:^|[^\d])(\d{1,8})\s+\d{1,5}\s+obj\b/g)) size = Math.max(size, +m[1] + 1);
  for (const m of text.matchAll(/\/Size\s+(\d{1,8})\b/g)) size = Math.max(size, +m[1]);
  ctx.largestObjectNumber = size - 1;

  const before = new Map(ctx.enumerateIndirectObjects().map(([ref, o]) => [ref, snapshot(o)]));
  await change(doc);
  await doc.flush();
  const changed = ctx.enumerateIndirectObjects().filter(([ref, o]) => {
    const was = before.get(ref);
    const now = snapshot(o);
    return !was || was.text !== now.text || was.data !== now.data;
  });
  if (!changed.length) return original;

  const parts: Uint8Array[] = [original];
  let length = original.length;
  const push = (b: Uint8Array) => { parts.push(b); length += b.length; };
  if (original[original.length - 1] !== 0x0a) push(ascii('\n'));
  const entries: { n: number; g: number; at: number }[] = [];
  for (const [ref, o] of changed.sort((a, b) => a[0].objectNumber - b[0].objectNumber)) {
    entries.push({ n: ref.objectNumber, g: ref.generationNumber, at: length - header });
    push(ascii(`${ref.objectNumber} ${ref.generationNumber} obj\n`));
    const body = new Uint8Array(o.sizeInBytes());
    o.copyBytesInto(body, 0);
    push(body);
    push(ascii('\nendobj\n'));
  }

  const { Root, Info, ID } = ctx.trailerInfo;
  const first = ID instanceof PDFArray ? ID.get(0).toString() : null;
  const second = Array.from(crypto.getRandomValues(new Uint8Array(16)), (b) => b.toString(16).padStart(2, '0')).join('');
  const trailer = (count: number) => `/Size ${count} /Root ${Root} ${Info ? `/Info ${Info} ` : ''}${first ? `/ID [${first} <${second}>] ` : ''}/Prev ${previous}`;
  const start = length - header;
  if (table) {
    const groups = runs(entries).map((g) =>
      `${g[0].n} ${g.length}\n` + g.map((e) => `${String(e.at).padStart(10, '0')} ${String(e.g).padStart(5, '0')} n \n`).join(''));
    push(ascii(`xref\n${groups.join('')}trailer\n<< ${trailer(ctx.largestObjectNumber + 1)} >>\n`));
  } else {
    // a file with cross-reference streams continues with one
    const own = PDFRef.of(ctx.largestObjectNumber + 1);
    entries.push({ n: own.objectNumber, g: 0, at: start });
    const data = new Uint8Array(entries.length * 7);
    entries.forEach((e, i) => data.set([1, e.at >>> 24, e.at >>> 16 & 255, e.at >>> 8 & 255, e.at & 255, e.g >> 8, e.g & 255], i * 7));
    const index = runs(entries).map((g) => `${g[0].n} ${g.length}`).join(' ');
    push(ascii(`${own.objectNumber} 0 obj\n<< /Type /XRef /W [1 4 2] /Index [${index}] ${trailer(own.objectNumber + 1)} /Length ${data.length} >>\nstream\n`));
    push(data);
    push(ascii('\nendstream\nendobj\n'));
  }
  push(ascii(`startxref\n${start}\n%%EOF\n`));

  const out = new Uint8Array(length);
  let to = 0;
  for (const p of parts) { out.set(p, to); to += p.length; }
  return out;
}

/** Entries with consecutive object numbers, which share one cross-reference section. */
function runs<T extends { n: number }>(entries: T[]): T[][] {
  const out: T[][] = [];
  for (const e of entries) {
    const last = out[out.length - 1];
    if (last && last[last.length - 1].n + 1 === e.n) last.push(e);
    else out.push([e]);
  }
  return out;
}
