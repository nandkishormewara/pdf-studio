import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';

// in a file of its own: the first font of a session is the one for which HarfBuzz's memory grows
it('loads the Hebrew font when it is the first one', async () => {
  const req = createRequire(join(dirname(fileURLToPath(import.meta.url)), '../../../web/noop.js'));
  const dir = dirname(req.resolve('@expo-google-fonts/noto-sans-hebrew/package.json'));
  const file = (w: string) => join(dir, `${w}/NotoSansHebrew_${w}.ttf`);
  const shaper = await harfBuzzShaper({ hebrew: { regular: file('400Regular'), bold: file('700Bold'), name: 'NotoSansHebrew' } }, async (p) => new Uint8Array(readFileSync(p)))();
  const { regular } = (await shaper.fonts('hebrew'))!;
  expect(regular.bbox[2]).toBeGreaterThan(regular.bbox[0]);
});
