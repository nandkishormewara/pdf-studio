/**
 * Password-protected PDFs (standard security handler, revisions 2 to 6: RC4 and AES).
 *
 * pdf-lib can't read or write them, so a protected file is turned into a plain one in memory when it opens, and a saved
 * copy is encrypted again with the file's own key: the same passwords open it and the same permissions apply.
 */
import {
  PDFArray, PDFBool, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNumber, PDFObjectStreamParser, PDFParser, PDFRawStream, PDFRef,
  PDFString, PDFWriter, PDFXRefStreamParser,
} from 'pdf-lib';
import type { PDFContext, PDFObject } from 'pdf-lib';
import { aesCbcDecryptRaw, aesCbcEncryptRaw, aesDecrypt, aesEncrypt, md5, rc4 } from './ciphers';

type Method = 'none' | 'rc4' | 'aes128' | 'aes256';

/** What the file's owner allows. Everything, when it was opened with the owner password. */
export interface PdfPermissions {
  /** change page content */
  modify: boolean;
  /** add and change annotations */
  annotate: boolean;
  fillForms: boolean;
  /** insert, rotate, delete and move pages */
  assemble: boolean;
  copy: boolean;
  print: boolean;
}

export interface PdfSecurity {
  isOwner: boolean;
  can: PdfPermissions;
  /** @internal the file's key and encryption dictionary, to protect saved copies the same way */
  readonly state: SecurityState;
}

interface SecurityState {
  key: Uint8Array;
  id: Uint8Array;
  strings: Method;
  streams: Method;
  encryptMetadata: boolean;
  V: number; R: number; P: number; length: number;
  O: Uint8Array; U: Uint8Array; OE?: Uint8Array; UE?: Uint8Array; Perms?: Uint8Array;
}

export class WrongPasswordError extends Error {
  constructor() { super('Incorrect password.'); }
}

const n = PDFName.of;
const PAD = Uint8Array.from([
  0x28, 0xbf, 0x4e, 0x5e, 0x4e, 0x75, 0x8a, 0x41, 0x64, 0x00, 0x4e, 0x56, 0xff, 0xfa, 0x01, 0x08,
  0x2e, 0x2e, 0x00, 0xb6, 0xd0, 0x68, 0x3e, 0x80, 0x2f, 0x0c, 0xa9, 0xfe, 0x64, 0x53, 0x69, 0x7a]);

const concat = (...parts: Uint8Array[]) => {
  const out = new Uint8Array(parts.reduce((s, p) => s + p.length, 0));
  let at = 0;
  for (const p of parts) { out.set(p, at); at += p.length; }
  return out;
};
const equal = (a: Uint8Array, b: Uint8Array, len: number) => {
  for (let i = 0; i < len; i++) if (a[i] !== b[i]) return false;
  return true;
};
const int32le = (v: number) => Uint8Array.from([v & 255, (v >> 8) & 255, (v >> 16) & 255, (v >> 24) & 255]);
const sha = async (bits: 256 | 384 | 512, data: Uint8Array) => new Uint8Array(await crypto.subtle.digest(`SHA-${bits}`, data as BufferSource));

// ---- keys

const padPassword = (pw: string) => {
  const latin = Uint8Array.from(Array.from(pw, (c) => c.charCodeAt(0) & 255)).subarray(0, 32);
  return concat(latin, PAD).subarray(0, 32);
};

/** Algorithm 2: the file key from a (padded) user password, revisions 2 to 4. */
function keyFromUser(s: Omit<SecurityState, 'key'>, padded: Uint8Array): Uint8Array {
  let h = md5(concat(padded, s.O.subarray(0, 32), int32le(s.P), s.id, s.R >= 4 && !s.encryptMetadata ? int32le(-1) : new Uint8Array()));
  if (s.R >= 3) for (let i = 0; i < 50; i++) h = md5(h.subarray(0, s.length));
  return h.slice(0, s.length);
}
const xorKey = (key: Uint8Array, i: number) => key.map((b) => b ^ i);

function userKeyMatches(s: Omit<SecurityState, 'key'>, key: Uint8Array): boolean {
  if (s.R === 2) return equal(rc4(key, PAD), s.U, 32);
  let h = rc4(key, md5(concat(PAD, s.id)));
  for (let i = 1; i < 20; i++) h = rc4(xorKey(key, i), h);
  return equal(h, s.U, 16);
}

function legacyKey(s: Omit<SecurityState, 'key'>, password: string): { key: Uint8Array; isOwner: boolean } | null {
  // as the owner password: it unlocks the user password stored in /O
  let h = md5(padPassword(password));
  if (s.R >= 3) for (let i = 0; i < 50; i++) h = md5(h.subarray(0, s.length));
  const ownerKey = h.slice(0, s.length);
  let user: Uint8Array = s.O.slice(0, 32);
  if (s.R === 2) user = rc4(ownerKey, user);
  else for (let i = 19; i >= 0; i--) user = rc4(xorKey(ownerKey, i), user);
  const viaOwner = keyFromUser(s, user);
  if (userKeyMatches(s, viaOwner)) return { key: viaOwner, isOwner: true };
  const key = keyFromUser(s, padPassword(password));
  return userKeyMatches(s, key) ? { key, isOwner: false } : null;
}

/** Algorithm 2.B (revision 6); revision 5 is a single SHA-256. */
async function hash2B(R: number, password: Uint8Array, salt: Uint8Array, udata: Uint8Array): Promise<Uint8Array> {
  let k = await sha(256, concat(password, salt, udata));
  if (R < 6) return k;
  for (let i = 0; ; i++) {
    const one = concat(password, k, udata);
    const k1 = new Uint8Array(one.length * 64);
    for (let j = 0; j < 64; j++) k1.set(one, j * one.length);
    const e = aesCbcEncryptRaw(k.subarray(0, 16), k.subarray(16, 32), k1);
    let mod = 0;
    for (let j = 0; j < 16; j++) mod += e[j];
    k = await sha(([256, 384, 512] as const)[mod % 3], e);
    if (i >= 63 && e[e.length - 1] <= i - 31) break;
  }
  return k.slice(0, 32);
}

async function modernKey(s: Omit<SecurityState, 'key'>, password: string): Promise<{ key: Uint8Array; isOwner: boolean } | null> {
  const pw = new TextEncoder().encode(password.normalize('NFKC')).slice(0, 127);
  const zero = new Uint8Array(16);
  const u = s.U.subarray(0, 48);
  if (s.OE && equal(await hash2B(s.R, pw, s.O.subarray(32, 40), u), s.O, 32)) {
    return { key: aesCbcDecryptRaw(await hash2B(s.R, pw, s.O.subarray(40, 48), u), zero, s.OE.subarray(0, 32)), isOwner: true };
  }
  const none = new Uint8Array();
  if (s.UE && equal(await hash2B(s.R, pw, s.U.subarray(32, 40), none), s.U, 32)) {
    return { key: aesCbcDecryptRaw(await hash2B(s.R, pw, s.U.subarray(40, 48), none), zero, s.UE.subarray(0, 32)), isOwner: false };
  }
  return null;
}

// ---- objects

const bytesOf = (o: PDFObject | undefined) => (o instanceof PDFString || o instanceof PDFHexString ? o.asBytes() : new Uint8Array());
const numOf = (d: PDFDict, key: string, fallback: number) => {
  const v = d.lookup(n(key));
  return v instanceof PDFNumber ? v.asNumber() : fallback;
};
const hex = (b: Uint8Array) => PDFHexString.of(Array.from(b, (x) => x.toString(16).padStart(2, '0')).join(''));
const literal = (b: Uint8Array) => {
  let s = '';
  for (const c of b) {
    if (c === 0x28 || c === 0x29 || c === 0x5c) s += '\\' + String.fromCharCode(c);
    else if (c === 0x0d) s += '\\r'; // a bare CR would be read back as LF
    else s += String.fromCharCode(c);
  }
  return PDFString.of(s);
};

class ObjectCipher {
  private readonly s: SecurityState;
  private readonly encrypting: boolean;
  constructor(s: SecurityState, encrypting: boolean) {
    this.s = s;
    this.encrypting = encrypting;
  }

  private run(method: Method, ref: PDFRef, data: Uint8Array): Uint8Array {
    if (method === 'none') return data;
    if (method === 'aes256') return this.encrypting ? aesEncrypt(this.s.key, data) : aesDecrypt(this.s.key, data);
    const { objectNumber: o, generationNumber: g } = ref;
    const salt = Uint8Array.from([o & 255, (o >> 8) & 255, (o >> 16) & 255, g & 255, (g >> 8) & 255]);
    const aes = method === 'aes128';
    const key = md5(concat(this.s.key, salt, aes ? Uint8Array.from([0x73, 0x41, 0x6c, 0x54]) : new Uint8Array()))
      .slice(0, Math.min(16, this.s.key.length + 5));
    if (!aes) return rc4(key, data);
    return this.encrypting ? aesEncrypt(key, data) : aesDecrypt(key, data);
  }

  private value(ref: PDFRef, o: PDFObject): PDFObject {
    if (o instanceof PDFString || o instanceof PDFHexString) {
      const out = this.run(this.s.strings, ref, o.asBytes());
      return this.encrypting || o instanceof PDFHexString ? hex(out) : literal(out);
    }
    if (o instanceof PDFDict) this.dict(ref, o);
    else if (o instanceof PDFArray) for (let i = 0; i < o.size(); i++) o.set(i, this.value(ref, o.get(i)));
    return o;
  }

  private dict(ref: PDFRef, d: PDFDict) {
    const signature = d.has(n('ByteRange')); // a signature's /Contents is never encrypted
    for (const [k, v] of d.entries()) {
      if (signature && k === n('Contents')) continue;
      const next = this.value(ref, v);
      if (next !== v) d.set(k, next);
    }
  }

  /** The object with its strings and stream data encrypted or decrypted. */
  object(ref: PDFRef, o: PDFObject): PDFObject {
    if (!(o instanceof PDFRawStream)) return this.value(ref, o);
    this.dict(ref, o.dict);
    if (o.dict.get(n('Type')) === n('Metadata') && !this.s.encryptMetadata) return o;
    const filter = o.dict.lookup(n('Filter'));
    const first = filter instanceof PDFArray ? filter.lookup(0) : filter;
    if (first === n('Crypt')) return o; // an identity filter: this stream was left in the clear
    return PDFRawStream.of(o.dict, this.run(this.s.streams, ref, o.contents as Uint8Array));
  }
}

// ---- reading

/** pdf-lib's parser, with compressed objects set aside until the key is known. */
interface ParserInternals {
  context: PDFContext;
  parseDocument(): Promise<PDFContext>;
  parseIndirectObject(): Promise<PDFRef>;
  parseIndirectObjectHeader(): PDFRef;
  parseObject(): PDFObject;
  skipWhitespaceAndComments(): void;
  matchKeyword(k: number[]): boolean;
}
const ENDOBJ = Array.from('endobj', (c) => c.charCodeAt(0));

export interface DecryptedPdf { bytes: Uint8Array; security: PdfSecurity }

/**
 * A plain copy of a protected PDF, and what is needed to protect it again. Null when the file isn't encrypted.
 * @throws WrongPasswordError, or an Error for encryption other than the PDF standard's password security.
 */
export async function decryptPdf(data: Uint8Array, password = ''): Promise<DecryptedPdf | null> {
  const parser = PDFParser.forBytesWithOptions(data, 1000) as unknown as ParserInternals;
  const context = parser.context;
  const packed: { ref: PDFRef; stream: PDFRawStream; at: number }[] = [];
  const definedAt = new Map<PDFRef, number>();
  let count = 0;
  let encrypt: PDFObject | undefined;
  let ids: PDFObject | undefined;
  const noteTrailer = () => {
    encrypt = context.trailerInfo.Encrypt ?? encrypt;
    ids = context.trailerInfo.ID ?? ids;
  };
  parser.parseIndirectObject = async () => {
    noteTrailer();
    const ref = parser.parseIndirectObjectHeader();
    parser.skipWhitespaceAndComments();
    const object = parser.parseObject();
    parser.skipWhitespaceAndComments();
    parser.matchKeyword(ENDOBJ);
    const type = object instanceof PDFRawStream ? object.dict.lookup(n('Type')) : undefined;
    const at = count++;
    if (type === n('ObjStm')) packed.push({ ref, stream: object as PDFRawStream, at });
    else if (type === n('XRef')) PDFXRefStreamParser.forStream(object as PDFRawStream).parseIntoContext();
    else {
      context.assign(ref, object);
      definedAt.set(ref, at);
    }
    return ref;
  };
  await parser.parseDocument();
  noteTrailer();
  if (!encrypt) return null;
  const dict = context.lookup(encrypt);
  if (!(dict instanceof PDFDict)) throw new Error('The encryption of this PDF is damaged.');

  const security = await unlock(dict, ids, password, context);
  const cipher = new ObjectCipher(security.state, false);
  if (encrypt instanceof PDFRef) context.delete(encrypt);
  context.trailerInfo.Encrypt = undefined;
  context.trailerInfo.ID = ids;
  for (const [ref, object] of context.enumerateIndirectObjects()) context.assign(ref, cipher.object(ref, object));
  // Now the compressed objects (their strings aren't encrypted separately). Later parts of the file win.
  const assign = context.assign;
  for (const { ref, stream, at } of packed) {
    context.assign = (r: PDFRef, o: PDFObject) => {
      if ((definedAt.get(r) ?? -1) > at) return;
      definedAt.set(r, at);
      assign.call(context, r, o);
    };
    try {
      await PDFObjectStreamParser.forStream(cipher.object(ref, stream) as PDFRawStream).parseIntoContext();
    } finally {
      context.assign = assign;
    }
  }
  return { bytes: await PDFWriter.forContext(context, 1000).serializeToBuffer(), security };
}

/** Checks a password against a protected file without decrypting it all, e.g. to ask for the owner password later. */
async function unlock(dict: PDFDict, ids: PDFObject | undefined, password: string, context: PDFContext): Promise<PdfSecurity> {
  const V = numOf(dict, 'V', 0);
  const R = numOf(dict, 'R', 0);
  if (dict.lookup(n('Filter')) !== n('Standard') || ![1, 2, 4, 5].includes(V) || R < 2 || R > 6)
    throw new Error('This PDF uses a kind of protection that is not supported.');
  const method = (which: string): Method => {
    if (V < 4) return 'rc4';
    const name = dict.lookup(n(which));
    if (!name || name === n('Identity')) return 'none';
    const cf = dict.lookup(n('CF'));
    const filter = cf instanceof PDFDict && name instanceof PDFName ? cf.lookup(name) : undefined;
    const cfm = filter instanceof PDFDict ? filter.lookup(n('CFM')) : undefined;
    if (cfm === n('V2')) return 'rc4';
    if (cfm === n('AESV2')) return 'aes128';
    if (cfm === n('AESV3')) return 'aes256';
    return 'none';
  };
  const idArray = ids && context.lookup(ids);
  const meta = dict.lookup(n('EncryptMetadata'));
  const opt = (k: string) => (dict.has(n(k)) ? bytesOf(dict.lookup(n(k))) : undefined);
  const base: Omit<SecurityState, 'key'> = {
    V, R, P: numOf(dict, 'P', 0) | 0,
    length: V === 1 ? 5 : V === 4 ? 16 : V === 5 ? 32 : Math.min(16, Math.max(5, numOf(dict, 'Length', 40) >> 3)),
    O: bytesOf(dict.lookup(n('O'))), U: bytesOf(dict.lookup(n('U'))), OE: opt('OE'), UE: opt('UE'), Perms: opt('Perms'),
    id: idArray instanceof PDFArray && idArray.size() ? bytesOf(idArray.lookup(0)) : new Uint8Array(),
    strings: method('StrF'), streams: method('StmF'),
    encryptMetadata: !(meta instanceof PDFBool && !meta.asBoolean()),
  };
  const found = V === 5 ? await modernKey(base, password) : legacyKey(base, password);
  if (!found) throw new WrongPasswordError();
  const bit = (b: number) => found.isOwner || (base.P & (1 << (b - 1))) !== 0;
  const modify = bit(4), annotate = bit(6);
  return {
    isOwner: found.isOwner,
    can: {
      modify, annotate: annotate || modify, fillForms: annotate || modify || (R >= 3 && bit(9)),
      assemble: modify || (R >= 3 && bit(11)), copy: bit(5), print: bit(3),
    },
    state: { ...base, key: found.key },
  };
}

/** Everything allowed, if `password` is the owner password of the protected file `data`; otherwise null. */
export async function unlockAsOwner(data: Uint8Array, password: string): Promise<PdfSecurity | null> {
  try {
    const res = await decryptPdf(data, password);
    return res?.security.isOwner ? res.security : null;
  } catch (e) {
    if (e instanceof WrongPasswordError) return null;
    throw e;
  }
}

// ---- writing

/** Protects a plain PDF with the passwords, permissions and encryption of the file `security` came from. */
export async function encryptPdf(plain: Uint8Array, security: PdfSecurity): Promise<Uint8Array> {
  const s = security.state;
  const doc = await PDFDocument.load(plain, { updateMetadata: false });
  const { context } = doc;
  const cipher = new ObjectCipher(s, true);
  for (const [ref, object] of context.enumerateIndirectObjects()) context.assign(ref, cipher.object(ref, object));

  const d = context.obj({ Filter: 'Standard', V: s.V, R: s.R, P: s.P, Length: s.length * 8 }) as PDFDict;
  for (const k of ['O', 'U', 'OE', 'UE', 'Perms'] as const) if (s[k]?.length) d.set(n(k), hex(s[k]));
  if (s.V >= 4) {
    const cf = context.obj({}) as PDFDict;
    const filterFor = (m: Method, name: string) => {
      if (m === 'none') return n('Identity');
      cf.set(n(name), context.obj({
        Type: 'CryptFilter', AuthEvent: 'DocOpen', CFM: { rc4: 'V2', aes128: 'AESV2', aes256: 'AESV3' }[m], Length: s.length,
      }));
      return n(name);
    };
    d.set(n('StmF'), filterFor(s.streams, 'StdCF'));
    d.set(n('StrF'), filterFor(s.strings, s.strings === s.streams ? 'StdCF' : 'StrCF'));
    d.set(n('CF'), cf);
    if (!s.encryptMetadata) d.set(n('EncryptMetadata'), PDFBool.False);
  }
  context.trailerInfo.Encrypt = context.register(d);
  // The key depends on the first half of the ID, so it stays; the second half names this version of the file.
  context.trailerInfo.ID = context.obj([hex(s.id), hex(crypto.getRandomValues(new Uint8Array(16)))]);
  return PDFWriter.forContext(context, 1000).serializeToBuffer();
}
