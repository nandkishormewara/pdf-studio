import { webcrypto } from 'node:crypto';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { PDFDict, PDFDocument, PDFName } from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { beforeAll, describe, expect, it } from 'vitest';
import { exportPdf } from '../../../web/src/sdk/export';
import { extractAnnotations, rawToAnnotations } from '../../../web/src/sdk/pdfAnnots';
import { appendRevision, signatureState } from '../../../web/src/sdk/revision';
import type { Annotation } from '../../../web/src/sdk/types';

beforeAll(() => { if (!globalThis.crypto?.subtle) Object.defineProperty(globalThis, 'crypto', { value: webcrypto }); });

const file = (name: string) => new Uint8Array(readFileSync(`${process.cwd()}/../../mobile/shared/signed/${name}.pdf`));
/** set PDFSTUDIO_KEEP to a folder to check the files with other tools (server/tests/check_signed.py) */
const keep = (name: string, bytes: Uint8Array) => {
  const dir = process.env.PDFSTUDIO_KEEP;
  if (dir) { mkdirSync(dir, { recursive: true }); writeFileSync(`${dir}/${name}.pdf`, bytes); }
};
const viewports = [{
  convertToPdfPoint: (x: number, y: number) => [x, 792 - y], convertToViewportPoint: (x: number, y: number) => [x, 792 - y],
}] as unknown as PageViewport[];
const box: Annotation = {
  id: 'box-1', page: 0, kind: 'rect', color: '#e5484d', opacity: 1, strokeWidth: 2, rect: { x: 100, y: 300, w: 80, h: 40 },
  comment: 'Checked', status: 'none', author: 'User 1', createdAt: '2026-12-01T10:00:00.000Z', modifiedAt: '2026-12-01T10:00:00.000Z',
};
async function open(name: string) {
  const original = file(name);
  const { bytes, raw } = await extractAnnotations(original.slice());
  return { original, bytes, imported: rawToAnnotations(raw, viewports) };
}
const startsWith = (a: Uint8Array, b: Uint8Array) => Buffer.from(a.subarray(0, b.length)).equals(Buffer.from(b));
async function read(bytes: Uint8Array) {
  const doc = await PDFDocument.load(bytes, { updateMetadata: false });
  const marks = rawToAnnotations((await extractAnnotations(bytes.slice())).raw, viewports);
  const kinds = doc.getPage(0).node.Annots()!.asArray().map((r) => String((doc.context.lookup(r) as PDFDict).get(PDFName.of('Subtype'))));
  return { marks, kinds, field: doc.getForm().getTextField('name').getText() };
}

describe.each(['signed', 'signed-streams'])('saving after a signature: %s', (name) => {
  it('adds marks and form values after the signed bytes', async () => {
    const { original, bytes, imported } = await open(name);
    expect(imported.map((a) => a.id)).toEqual(['mark-1']);
    const out = await exportPdf(bytes, viewports, [...imported, box], { annotations: 'editable', formValues: { name: 'Ravi' }, signed: { original, imported } });
    keep(`${name}-marks`, out.bytes);
    expect(out.signaturesKept).toBe(true);
    expect(startsWith(out.bytes, original)).toBe(true);
    expect((await signatureState(out.bytes)).signed).toBe(true);
    const got = await read(out.bytes);
    expect(got.marks.map((a) => a.id)).toEqual(['mark-1', 'box-1']);
    expect(got.field).toBe('Ravi');
    expect(got.kinds).toEqual(['/Link', '/Highlight', '/Widget', '/Widget', '/Square']);
  });

  it('changes and removes marks, and can be saved again', async () => {
    const first = await open(name);
    const recoloured = [{ ...first.imported[0], color: '#5ab0ff', modifiedAt: '2026-12-02T10:00:00.000Z' }, box];
    const one = (await exportPdf(first.bytes, viewports, recoloured, { annotations: 'editable', signed: first })).bytes;
    keep(`${name}-changed`, one);
    expect((await read(one)).marks.map((a) => [a.id, a.color])).toEqual([['mark-1', '#5ab0ff'], ['box-1', '#e5484d']]);
    const again = await extractAnnotations(one.slice());
    const imported = rawToAnnotations(again.raw, viewports);
    const two = await exportPdf(again.bytes, viewports, imported.slice(1), { annotations: 'editable', signed: { original: one, imported } });
    keep(`${name}-removed`, two.bytes);
    expect(two.signaturesKept).toBe(true);
    expect(startsWith(two.bytes, one)).toBe(true);
    expect((await read(two.bytes)).marks.map((a) => a.id)).toEqual(['box-1']);
  });

  it('is returned as it was when nothing changed', async () => {
    const { original, bytes, imported } = await open(name);
    const out = await exportPdf(bytes, viewports, imported, { annotations: 'editable', signed: { original, imported } });
    expect(out.bytes).toBe(original);
  });
});

describe('limits', () => {
  it('a certified document says what it allows', async () => {
    expect(await signatureState(file('certified'))).toEqual({ signed: true, allows: { annotate: false, fillForms: true } });
    expect(await signatureState(file('locked'))).toEqual({ signed: true, allows: { annotate: false, fillForms: false } });
    const { original, bytes, imported } = await open('certified');
    const form = await exportPdf(bytes, viewports, imported, { annotations: 'editable', formValues: { name: 'Ravi' }, signed: { original, imported } });
    keep('certified-form', form.bytes);
    expect(form.signaturesKept).toBe(true);
    const marks = await exportPdf(bytes, viewports, [...imported, box], { annotations: 'editable', signed: { original, imported } });
    expect(marks.signaturesKept).toBe(false);
  });

  it('a rewritten or unsigned file has no signature to keep', async () => {
    const { original, bytes, imported } = await open('signed');
    expect((await signatureState(bytes)).signed).toBe(false);
    const flat = await exportPdf(bytes, viewports, imported, { annotations: 'flatten', signed: { original, imported } });
    expect(flat.signaturesKept).toBe(false);
    expect((await signatureState(flat.bytes)).signed).toBe(false);
  });

  it('refuses a file whose cross-reference table is missing', async () => {
    const bad = new Uint8Array(Buffer.from(Buffer.from(file('signed')).toString('latin1').replace(/startxref\s+\d+\s+%%EOF\s*$/, 'startxref\n12\n%%EOF\n'), 'latin1'));
    await expect(appendRevision(bad, () => {})).rejects.toThrow('damaged');
  });
});
