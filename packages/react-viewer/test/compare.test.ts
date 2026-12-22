import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';
import { compareText } from '../../../web/src/sdk/compare';
import type { ComparePage } from '../../../web/src/sdk/compare';

// Same cases as the iOS and Android tests: all three must find the same changes.
const { cases } = JSON.parse(readFileSync(resolve(dirname(fileURLToPath(import.meta.url)), '../../../mobile/shared/compare/cases.json'), 'utf8')) as {
  cases: { name: string; ignoreCase: boolean; before: ComparePage[]; after: ComparePage[]; expected: string[][]; noText: { before: number[]; after: number[] } }[];
};

const page = (lines: string[]): ComparePage => ({
  width: 612, height: 792,
  lines: lines.map((text, i) => {
    let x = 72;
    const words = text.split(' ').map((w) => { const box = { x, y: 150 + i * 14, w: w.length * 6, h: 12 }; x += (w.length + 1) * 6; return { text: w, box }; });
    return { box: { x: 72, y: 150 + i * 14, w: x - 78, h: 12 }, words };
  }),
});

describe('compare', () => {
  for (const c of cases)
    it(`matches the shared case "${c.name}"`, () => {
      const r = compareText(c.before, c.after, { ignoreCase: c.ignoreCase });
      expect(r.changes.map((x) => [x.kind, x.before.text, x.after.text])).toEqual(c.expected);
      expect(r.noText).toEqual(c.noText);
    });

  it('marks one box per line and says where a missing word would be', () => {
    const r = compareText([page(['one two', 'three four'])], [page(['one', 'four'])]);
    expect(r.changes).toEqual([{
      kind: 'removed',
      before: { text: 'two three', words: 2, boxes: [{ page: 0, box: { x: 96, y: 150, w: 18, h: 12 } }, { page: 0, box: { x: 72, y: 164, w: 30, h: 12 } }], at: { page: 0, y: 150 } },
      after: { text: '', words: 0, boxes: [], at: { page: 0, y: 150 } },
    }]);
    expect([r.added, r.removed]).toEqual([0, 2]);
  });

  it('gives back the whole text of both documents, for random edits', () => {
    let seed = 7;
    const rnd = (n: number) => (seed = (seed * 48271) % 2147483647) % n;
    for (let round = 0; round < 300; round++) {
      const a = Array.from({ length: rnd(40) }, () => 'abcdefgh'[rnd(8)]);
      const b = a.flatMap((w) => (rnd(6) === 0 ? [] : rnd(6) === 0 ? [w, 'xyz'[rnd(3)]] : [w]));
      const { changes } = compareText([page([a.join(' ')])].filter(() => a.length), [page([b.join(' ')])].filter(() => b.length));
      // without the marked words, both documents must be the same
      const unmarked = (list: string[], side: 'before' | 'after') => {
        const marked = new Set(changes.flatMap((c) => c[side].boxes.flatMap(({ box }) => Array.from({ length: (box.w + 6) / 12 }, (_, k) => (box.x - 72) / 12 + k))));
        expect(marked.size).toBe(changes.reduce((n, c) => n + c[side].words, 0));
        return list.filter((_, k) => !marked.has(k));
      };
      expect(unmarked(a, 'before')).toEqual(unmarked(b, 'after'));
    }
  });

  it('compares two long documents quickly', () => {
    const text = Array.from({ length: 6000 }, (_, i) => `clause ${i} says that the parties agree on item ${i * 7}`);
    const edited = text.flatMap((l, i) => (i % 500 === 250 ? [l.replace('agree', 'disagree')] : i % 1000 === 3 ? [] : [l]));
    const t0 = performance.now();
    const r = compareText([page(text)], [page(edited)]);
    expect(performance.now() - t0).toBeLessThan(5000);
    expect(r.changes).toHaveLength(18);
  });
});
