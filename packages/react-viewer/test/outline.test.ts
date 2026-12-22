// The outline (bookmarks) as every platform reads it: title, level, page and how far down the page.
import { PDFDocument, PDFHexString, PDFName, type PDFRef } from 'pdf-lib';
import { describe, expect, it } from 'vitest';
import { readOutline } from '../../../web/src/sdk/outline';

async function open(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  return pdfjs.getDocument({ data: bytes }).promise;
}

describe('outline', () => {
  it('lists nested entries, and marks those that lead nowhere', async () => {
    const doc = await PDFDocument.create();
    const pages = [0, 1, 2].map(() => doc.addPage([612, 792]));
    const ctx = doc.context;
    const root = ctx.nextRef(), one = ctx.nextRef(), sub = ctx.nextRef(), two = ctx.nextRef(), gone = ctx.nextRef();
    const item = (ref: PDFRef, title: string, parent: PDFRef, dest: unknown, more = {}) =>
      ctx.assign(ref, ctx.obj({ Title: PDFHexString.fromText(title), Parent: parent, Dest: dest, ...more } as never));
    item(one, 'Chapter 1', root, [pages[0].ref, 'Fit'], { Next: two, First: sub, Last: sub, Count: 1 });
    item(sub, 'भाग 1.1', one, [pages[1].ref, 'XYZ', 0, 592, null]);
    item(two, 'Chapter 2', root, [pages[2].ref, 'FitH', 692], { Prev: one, Next: gone });
    item(gone, 'Deleted', root, [ctx.nextRef(), 'Fit'], { Prev: two });
    ctx.assign(root, ctx.obj({ Type: 'Outlines', First: one, Last: gone, Count: 4 }));
    doc.catalog.set(PDFName.of('Outlines'), root);
    expect(await readOutline(await open(await doc.save()))).toEqual([
      { title: 'Chapter 1', level: 0, page: 0, y: undefined },
      { title: 'भाग 1.1', level: 1, page: 1, y: 200 },
      { title: 'Chapter 2', level: 0, page: 2, y: 100 },
      { title: 'Deleted', level: 0, page: null, y: undefined },
    ]);
  });
  it('is empty without one', async () => {
    const doc = await PDFDocument.create();
    doc.addPage();
    expect(await readOutline(await open(await doc.save()))).toEqual([]);
  });
});
