// What the web app's PDF code expects from a browser. Imported before everything else.
import { readFile } from 'node:fs/promises';
import { createCanvas } from '@napi-rs/canvas';
import { DOMParser } from 'linkedom';
import devanagari from '@expo-google-fonts/noto-sans-devanagari/400Regular/NotoSansDevanagari_400Regular.ttf?url';
import devanagariBold from '@expo-google-fonts/noto-sans-devanagari/700Bold/NotoSansDevanagari_700Bold.ttf?url';
import arabic from '@expo-google-fonts/noto-sans-arabic/400Regular/NotoSansArabic_400Regular.ttf?url';
import arabicBold from '@expo-google-fonts/noto-sans-arabic/700Bold/NotoSansArabic_700Bold.ttf?url';
import hebrew from '@expo-google-fonts/noto-sans-hebrew/400Regular/NotoSansHebrew_400Regular.ttf?url';
import hebrewBold from '@expo-google-fonts/noto-sans-hebrew/700Bold/NotoSansHebrew_700Bold.ttf?url';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';
import { setTextShaper } from '../../../web/src/sdk/unicodeText';

// stdout carries the protocol: anything a library prints goes to stderr
console.log = console.info = console.debug = console.error;

// text no embedded font covers (Chinese, emoji) is drawn as a picture, and rich text in comments is XHTML
Object.assign(globalThis, {
  document: { createElement: (name: string) => { if (name === 'canvas') return createCanvas(1, 1); throw new Error(`No <${name}> here.`); } },
  DOMParser,
});

setTextShaper(harfBuzzShaper({
  devanagari: { regular: devanagari, bold: devanagariBold, name: 'NotoSansDevanagari' },
  arabic: { regular: arabic, bold: arabicBold, name: 'NotoSansArabic' },
  hebrew: { regular: hebrew, bold: hebrewBold, name: 'NotoSansHebrew' },
}, async (url) => new Uint8Array(await readFile(new URL(url)))));
