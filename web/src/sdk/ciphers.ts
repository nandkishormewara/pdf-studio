/** MD5, RC4 and AES-CBC for the PDF standard security handler (WebCrypto has no MD5 or RC4, and always pads AES). */

export function md5(input: Uint8Array): Uint8Array {
  const n = input.length;
  const padded = new Uint8Array(((n + 8) >> 6 << 6) + 64);
  padded.set(input);
  padded[n] = 0x80;
  const view = new DataView(padded.buffer);
  view.setUint32(padded.length - 8, (n << 3) >>> 0, true);
  view.setUint32(padded.length - 4, Math.floor(n / 0x20000000), true);
  const state = [0x67452301, 0xefcdab89 | 0, 0x98badcfe | 0, 0x10325476];
  const w = new Int32Array(16);
  for (let at = 0; at < padded.length; at += 64) {
    for (let i = 0; i < 16; i++) w[i] = view.getInt32(at + i * 4, true);
    let [a, b, c, d] = state;
    for (let i = 0; i < 64; i++) {
      let f: number;
      let g: number;
      if (i < 16) { f = (b & c) | (~b & d); g = i; }
      else if (i < 32) { f = (d & b) | (~d & c); g = (5 * i + 1) & 15; }
      else if (i < 48) { f = b ^ c ^ d; g = (3 * i + 5) & 15; }
      else { f = c ^ (b | ~d); g = (7 * i) & 15; }
      const x = (a + f + MD5_K[i] + w[g]) | 0;
      const s = MD5_S[(i >> 4) * 4 + (i & 3)];
      a = d; d = c; c = b;
      b = (b + ((x << s) | (x >>> (32 - s)))) | 0;
    }
    state[0] = (state[0] + a) | 0; state[1] = (state[1] + b) | 0; state[2] = (state[2] + c) | 0; state[3] = (state[3] + d) | 0;
  }
  const out = new Uint8Array(16);
  const o = new DataView(out.buffer);
  state.forEach((v, i) => o.setInt32(i * 4, v, true));
  return out;
}
const MD5_S = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21];
const MD5_K = Array.from({ length: 64 }, (_, i) => Math.floor(Math.abs(Math.sin(i + 1)) * 4294967296) | 0);

export function rc4(key: Uint8Array, data: Uint8Array): Uint8Array {
  const s = new Uint8Array(256);
  for (let i = 0; i < 256; i++) s[i] = i;
  for (let i = 0, j = 0; i < 256; i++) {
    j = (j + s[i] + key[i % key.length]) & 255;
    const t = s[i]; s[i] = s[j]; s[j] = t;
  }
  const out = new Uint8Array(data.length);
  for (let k = 0, i = 0, j = 0; k < data.length; k++) {
    i = (i + 1) & 255;
    j = (j + s[i]) & 255;
    const t = s[i]; s[i] = s[j]; s[j] = t;
    out[k] = data[k] ^ s[(s[i] + s[j]) & 255];
  }
  return out;
}

// ---- AES (FIPS 197), 128- and 256-bit keys

const SBOX = new Uint8Array(256);
const INV = new Uint8Array(256);
/** Encryption and decryption tables for one column; the other three are byte rotations of these. */
const TE = new Uint32Array(256);
const TD = new Uint32Array(256);
const xtime = (x: number) => ((x << 1) ^ (x & 0x80 ? 0x11b : 0)) & 255;
const mul = (a: number, b: number) => {
  let r = 0;
  for (; b; b >>= 1, a = xtime(a)) if (b & 1) r ^= a;
  return r;
};
(() => {
  let p = 1;
  let q = 1;
  do {
    p = p ^ xtime(p); // p × 3
    q ^= q << 1; q ^= q << 2; q ^= q << 4; q &= 255; if (q & 0x80) q ^= 0x09; // q ÷ 3
    SBOX[p] = (q ^ ((q << 1) | (q >> 7)) ^ ((q << 2) | (q >> 6)) ^ ((q << 3) | (q >> 5)) ^ ((q << 4) | (q >> 4)) ^ 0x63) & 255;
  } while (p !== 1);
  SBOX[0] = 0x63;
  for (let i = 0; i < 256; i++) INV[SBOX[i]] = i;
  for (let i = 0; i < 256; i++) {
    const s = SBOX[i];
    TE[i] = ((mul(s, 2) << 24) | (s << 16) | (s << 8) | mul(s, 3)) >>> 0;
    const v = INV[i];
    TD[i] = ((mul(v, 14) << 24) | (mul(v, 9) << 16) | (mul(v, 13) << 8) | mul(v, 11)) >>> 0;
  }
})();
const ror = (x: number, n: number) => (x >>> n) | (x << (32 - n));

function expandKey(key: Uint8Array): Uint32Array {
  const nk = key.length / 4;
  const rounds = nk + 6;
  const w = new Uint32Array(4 * (rounds + 1));
  const sub = (x: number) => (SBOX[x >>> 24] << 24) | (SBOX[(x >>> 16) & 255] << 16) | (SBOX[(x >>> 8) & 255] << 8) | SBOX[x & 255];
  for (let i = 0; i < nk; i++) w[i] = (key[4 * i] << 24) | (key[4 * i + 1] << 16) | (key[4 * i + 2] << 8) | key[4 * i + 3];
  let rcon = 1;
  for (let i = nk; i < w.length; i++) {
    let t = w[i - 1];
    if (i % nk === 0) { t = sub(ror(t, 24)) ^ (rcon << 24); rcon = xtime(rcon); } else if (nk > 6 && i % nk === 4) t = sub(t);
    w[i] = w[i - nk] ^ t;
  }
  return w;
}

function encryptBlock(w: Uint32Array, s: Uint32Array) {
  const last = w.length - 4;
  let a = s[0] ^ w[0], b = s[1] ^ w[1], c = s[2] ^ w[2], d = s[3] ^ w[3];
  for (let r = 4; r < last; r += 4) {
    const e = TE[a >>> 24] ^ ror(TE[(b >>> 16) & 255], 8) ^ ror(TE[(c >>> 8) & 255], 16) ^ ror(TE[d & 255], 24) ^ w[r];
    const f = TE[b >>> 24] ^ ror(TE[(c >>> 16) & 255], 8) ^ ror(TE[(d >>> 8) & 255], 16) ^ ror(TE[a & 255], 24) ^ w[r + 1];
    const g = TE[c >>> 24] ^ ror(TE[(d >>> 16) & 255], 8) ^ ror(TE[(a >>> 8) & 255], 16) ^ ror(TE[b & 255], 24) ^ w[r + 2];
    d = TE[d >>> 24] ^ ror(TE[(a >>> 16) & 255], 8) ^ ror(TE[(b >>> 8) & 255], 16) ^ ror(TE[c & 255], 24) ^ w[r + 3];
    a = e; b = f; c = g;
  }
  const f = (p: number, q: number, r: number, t: number, k: number) =>
    ((SBOX[p >>> 24] << 24) | (SBOX[(q >>> 16) & 255] << 16) | (SBOX[(r >>> 8) & 255] << 8) | SBOX[t & 255]) ^ k;
  s[0] = f(a, b, c, d, w[last]); s[1] = f(b, c, d, a, w[last + 1]); s[2] = f(c, d, a, b, w[last + 2]); s[3] = f(d, a, b, c, w[last + 3]);
}

/** Round keys for the equivalent inverse cipher. */
function invertKey(w: Uint32Array): Uint32Array {
  const out = new Uint32Array(w.length);
  for (let i = 0; i < w.length; i += 4) {
    for (let j = 0; j < 4; j++) {
      const x = w[w.length - 4 - i + j];
      out[i + j] = i === 0 || i === w.length - 4 ? x
        : TD[SBOX[x >>> 24]] ^ ror(TD[SBOX[(x >>> 16) & 255]], 8) ^ ror(TD[SBOX[(x >>> 8) & 255]], 16) ^ ror(TD[SBOX[x & 255]], 24);
    }
  }
  return out;
}

function decryptBlock(w: Uint32Array, s: Uint32Array) {
  const last = w.length - 4;
  let a = s[0] ^ w[0], b = s[1] ^ w[1], c = s[2] ^ w[2], d = s[3] ^ w[3];
  for (let r = 4; r < last; r += 4) {
    const e = TD[a >>> 24] ^ ror(TD[(d >>> 16) & 255], 8) ^ ror(TD[(c >>> 8) & 255], 16) ^ ror(TD[b & 255], 24) ^ w[r];
    const f = TD[b >>> 24] ^ ror(TD[(a >>> 16) & 255], 8) ^ ror(TD[(d >>> 8) & 255], 16) ^ ror(TD[c & 255], 24) ^ w[r + 1];
    const g = TD[c >>> 24] ^ ror(TD[(b >>> 16) & 255], 8) ^ ror(TD[(a >>> 8) & 255], 16) ^ ror(TD[d & 255], 24) ^ w[r + 2];
    d = TD[d >>> 24] ^ ror(TD[(c >>> 16) & 255], 8) ^ ror(TD[(b >>> 8) & 255], 16) ^ ror(TD[a & 255], 24) ^ w[r + 3];
    a = e; b = f; c = g;
  }
  const f = (p: number, q: number, r: number, t: number, k: number) =>
    ((INV[p >>> 24] << 24) | (INV[(q >>> 16) & 255] << 16) | (INV[(r >>> 8) & 255] << 8) | INV[t & 255]) ^ k;
  s[0] = f(a, d, c, b, w[last]); s[1] = f(b, a, d, c, w[last + 1]); s[2] = f(c, b, a, d, w[last + 2]); s[3] = f(d, c, b, a, w[last + 3]);
}

const view = (b: Uint8Array) => new DataView(b.buffer, b.byteOffset, b.byteLength);

/** AES-CBC over whole blocks, without padding. */
export function aesCbcEncryptRaw(key: Uint8Array, iv: Uint8Array, data: Uint8Array): Uint8Array {
  const w = expandKey(key);
  const s = new Uint32Array(4);
  const out = new Uint8Array(data.length & ~15);
  const src = view(data), dst = view(out), v = view(iv);
  for (let j = 0; j < 4; j++) s[j] = v.getUint32(j * 4);
  for (let i = 0; i < out.length; i += 16) {
    for (let j = 0; j < 4; j++) s[j] ^= src.getUint32(i + j * 4);
    encryptBlock(w, s);
    for (let j = 0; j < 4; j++) dst.setUint32(i + j * 4, s[j]);
  }
  return out;
}

export function aesCbcDecryptRaw(key: Uint8Array, iv: Uint8Array, data: Uint8Array): Uint8Array {
  const w = invertKey(expandKey(key));
  const s = new Uint32Array(4), prev = new Uint32Array(4), next = new Uint32Array(4);
  const out = new Uint8Array(data.length & ~15);
  const src = view(data), dst = view(out), v = view(iv);
  for (let j = 0; j < 4; j++) prev[j] = v.getUint32(j * 4);
  for (let i = 0; i < out.length; i += 16) {
    for (let j = 0; j < 4; j++) s[j] = next[j] = src.getUint32(i + j * 4);
    decryptBlock(w, s);
    for (let j = 0; j < 4; j++) dst.setUint32(i + j * 4, s[j] ^ prev[j]);
    prev.set(next);
  }
  return out;
}

/** As PDF stores AES data: a random 16-byte vector, then the padded ciphertext. */
export function aesEncrypt(key: Uint8Array, data: Uint8Array): Uint8Array {
  const iv = crypto.getRandomValues(new Uint8Array(16));
  const pad = 16 - (data.length % 16);
  const padded = new Uint8Array(data.length + pad).fill(pad);
  padded.set(data);
  const body = aesCbcEncryptRaw(key, iv, padded);
  const out = new Uint8Array(16 + body.length);
  out.set(iv);
  out.set(body, 16);
  return out;
}

/** The reverse. Data that isn't validly padded is returned with whatever it decrypts to, as other readers do. */
export function aesDecrypt(key: Uint8Array, data: Uint8Array): Uint8Array {
  if (data.length < 32) return new Uint8Array();
  const out = aesCbcDecryptRaw(key, data.subarray(0, 16), data.subarray(16));
  const pad = out[out.length - 1];
  return pad >= 1 && pad <= 16 ? out.subarray(0, out.length - pad) : out;
}
