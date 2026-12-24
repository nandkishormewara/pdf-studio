import { PDFDocument } from 'pdf-lib';
import { describe, expect, it } from 'vitest';
import { rotatePages } from '../../../web/src/sdk/pages';
import type { LoadedDoc } from '../../../web/src/sdk/pdf';
import type { Annotation } from '../../../web/src/sdk/types';
import { reducer, trimHistory } from '../../../web/src/state/store';

const mark = (kind: Annotation['kind'], rect = { x: 100, y: 50, w: 40, h: 20 }, more: Partial<Annotation> = {}): Annotation => ({
  id: kind, page: 0, kind, color: '#e5484d', opacity: 1, strokeWidth: 2, rect, status: 'none', author: 'User 1', createdAt: '', modifiedAt: '', ...more,
});
const size = { width: 612, height: 792 };
async function turn(list: Annotation[], cw = true) {
  const doc = await PDFDocument.create();
  doc.addPage([size.width, size.height]);
  return (await rotatePages(await doc.save(), [0], cw, [size], list)).annotations;
}

describe('rotating a page', () => {
  it('turns shapes and redaction marks with the page (same numbers as Android and iOS)', async () => {
    for (const kind of ['rect', 'ellipse', 'redact'] as const) expect((await turn([mark(kind)]))[0].rect).toEqual({ x: 722, y: 100, w: 20, h: 40 });
  });
  it('keeps text and notes upright', async () => {
    const [text, note] = await turn([mark('freetext', { x: 100, y: 50, w: 120, h: 30 }), mark('note', { x: 300, y: 300, w: 22, h: 22 })]);
    expect(text.rect).toEqual({ x: 667, y: 145, w: 120, h: 30 });
    expect(note.rect).toEqual({ x: 470, y: 300, w: 22, h: 22 });
  });
  it('keeps a callout line on its text box', async () => {
    const callout = [{ x: 150, y: 300 }, { x: 200, y: 200 }, { x: 300, y: 120 }];
    const [a] = await turn([mark('freetext', { x: 150, y: 100, w: 270, h: 200 }, { callout, inset: [150, 0, 0, 160] })]);
    const [l, t, r, b] = a.inset!;
    const box = { x: a.rect!.x + l, y: a.rect!.y + t, w: a.rect!.w - l - r, h: a.rect!.h - t - b };
    expect([box.w, box.h]).toEqual([120, 40]);
    expect(a.callout![0]).toEqual({ x: 492, y: 150 });
    const end = a.callout![2];
    expect(end.x === box.x || end.x === box.x + box.w || end.y === box.y || end.y === box.y + box.h).toBe(true);
  });
});

describe('undo across page changes', () => {
  const base = (bytes: number) => ({ bytes: new Uint8Array(bytes) }) as unknown as LoadedDoc;
  const start = (b: LoadedDoc) => ({ annotations: [], base: b, past: [], future: [], selectedId: null, remoteVersion: 0 });

  it('brings back the document version with its annotations', () => {
    const [one, two] = [base(1), base(1)];
    let s = reducer(start(one), { type: 'commit', annotations: [mark('rect')] });
    s = reducer(s, { type: 'rebase', annotations: [], base: two });
    s = reducer(s, { type: 'commit', annotations: [mark('note')] });
    s = reducer(reducer(s, { type: 'undo' }), { type: 'undo' });
    expect(s.base).toBe(one);
    expect(s.annotations.map((a) => a.kind)).toEqual(['rect']);
    s = reducer(s, { type: 'redo' });
    expect(s.base).toBe(two);
    expect(s.annotations).toEqual([]);
  });

  it('forgets the oldest versions when they take too much memory', () => {
    const [a, b, c] = [base(60), base(60), base(60)];
    const past = [a, a, b].map((x) => ({ annotations: [], base: x }));
    expect(trimHistory(past, c, 100)).toHaveLength(1);
    expect(trimHistory(past, c, 120)).toHaveLength(3);
    expect(trimHistory(past, a, 60)).toHaveLength(3); // the open version doesn't count
  });
});
