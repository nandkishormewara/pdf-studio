import { expect, it } from 'vitest';
import { parsePageRange } from '../../../web/src/sdk/extract';

it('reads page ranges from any keyboard', () => {
  for (const text of ['1-3, 7', '1–3;7', '١-٣، ٧', '۱-۳، ۷', '１－３，７', '१-३ ७', '\u200e1-3\u200e، 7']) expect(parsePageRange(text, 9), text).toEqual([0, 1, 2, 6]);
  for (const text of ['', '0', '3-1', '1-10', 'a', '1-']) expect(parsePageRange(text, 9), text).toBeNull();
});
