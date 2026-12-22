import { createHash, createCipheriv, webcrypto } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { PDFDict, PDFDocument, PDFHexString, PDFName, PDFString } from 'pdf-lib';
import { beforeAll, describe, expect, it } from 'vitest';
import { aesCbcDecryptRaw, aesCbcEncryptRaw, aesDecrypt, aesEncrypt, md5, rc4 } from '../../../web/src/sdk/ciphers';
import { WrongPasswordError, decryptPdf, encryptPdf, unlockAsOwner } from '../../../web/src/sdk/encryption';

beforeAll(() => { if (!globalThis.crypto?.subtle) Object.defineProperty(globalThis, 'crypto', { value: webcrypto }); });

const file = (name: string) => new Uint8Array(readFileSync(`${process.cwd()}/../../mobile/shared/encrypted/${name}.pdf`));
const KINDS = ['rc4-40', 'rc4-128', 'aes-128', 'aes-256-r5', 'aes-256'];
const hex = (b: Uint8Array) => Buffer.from(b).toString('hex');

async function contents(bytes: Uint8Array) {
  const doc = await PDFDocument.load(bytes, { updateMetadata: false });
  const annots = doc.getPage(0).node.Annots()!;
  const mark = annots.lookup(1) as PDFDict;
  const text = (d: PDFDict, k: string) => (d.lookup(PDFName.of(k)) as PDFString | PDFHexString).decodeText();
  return { title: doc.getTitle(), mark: text(mark, 'Contents'), nm: text(mark, 'NM'), field: doc.getForm().getTextField('name').getText() };
}
const WANT = { title: 'Protected sample', mark: 'शाबाश (good)', nm: 'mark-1', field: 'Asha' };

describe('ciphers', () => {
  it('match Node for many lengths', () => {
    for (const len of [0, 1, 55, 56, 63, 64, 65, 1000]) {
      const data = Uint8Array.from({ length: len }, (_, i) => (i * 7 + len) & 255);
      expect(hex(md5(data))).toBe(createHash('md5').update(data).digest('hex'));
    }
    for (const size of [16, 32]) {
      const key = Uint8Array.from({ length: size }, (_, i) => i * 11 & 255);
      const iv = Uint8Array.from({ length: 16 }, (_, i) => 200 - i);
      const data = Uint8Array.from({ length: 160 }, (_, i) => i * 3 & 255);
      const c = createCipheriv(`aes-${size * 8}-cbc`, key, iv).setAutoPadding(false);
      const want = Buffer.concat([c.update(data), c.final()]).toString('hex');
      const got = aesCbcEncryptRaw(key, iv, data);
      expect(hex(got)).toBe(want);
      expect(hex(aesCbcDecryptRaw(key, iv, got))).toBe(hex(data));
      for (const len of [0, 1, 15, 16, 17]) expect(hex(aesDecrypt(key, aesEncrypt(key, data.slice(0, len))))).toBe(hex(data.slice(0, len)));
    }
    // RFC 6229-style check: "Key" / "Plaintext"
    const t = new TextEncoder();
    expect(hex(rc4(t.encode('Key'), t.encode('Plaintext')))).toBe('bbf316e8d940af0ad3');
  });
});

describe.each(KINDS)('%s', (kind) => {
  it('opens with the user or owner password and refuses others', async () => {
    const user = (await decryptPdf(file(kind), 'user'))!;
    expect(user.security.isOwner).toBe(false);
    expect(await contents(user.bytes)).toEqual(WANT);
    const owner = (await decryptPdf(file(kind), 'owner'))!;
    expect(owner.security.isOwner).toBe(true);
    expect(await contents(owner.bytes)).toEqual(WANT);
    await expect(decryptPdf(file(kind), 'nope')).rejects.toBeInstanceOf(WrongPasswordError);
    await expect(decryptPdf(file(kind))).rejects.toBeInstanceOf(WrongPasswordError);
  });

  it('is protected again with the same passwords', async () => {
    const opened = (await decryptPdf(file(kind), 'user'))!;
    const doc = await PDFDocument.load(opened.bytes);
    doc.addPage([200, 200]);
    const saved = await encryptPdf(await doc.save(), opened.security);
    expect(Buffer.from(saved).includes('Asha')).toBe(false);
    expect(Buffer.from(saved).includes('mark-1')).toBe(false);
    for (const [pw, isOwner] of [['user', false], ['owner', true]] as const) {
      const again = (await decryptPdf(saved, pw))!;
      expect(again.security.isOwner).toBe(isOwner);
      expect(await contents(again.bytes)).toEqual(WANT);
      expect((await PDFDocument.load(again.bytes)).getPageCount()).toBe(2);
    }
    await expect(decryptPdf(saved, 'nope')).rejects.toBeInstanceOf(WrongPasswordError);
  });
});

describe('permissions', () => {
  it.each(['restricted-aes-128', 'restricted-aes-256'])('%s: read-only until the owner password', async (name) => {
    const { security } = (await decryptPdf(file(name)))!;
    expect(security.isOwner).toBe(false);
    expect(security.can).toEqual({ modify: false, annotate: false, fillForms: false, assemble: false, copy: false, print: true });
    expect(await unlockAsOwner(file(name), 'wrong')).toBeNull();
    expect((await unlockAsOwner(file(name), 'owner'))!.can.modify).toBe(true);
  });

  it('plain files are left alone', async () => {
    const doc = await PDFDocument.create();
    doc.addPage();
    expect(await decryptPdf(await doc.save())).toBeNull();
  });
});
