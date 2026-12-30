// PDF.js for Node.js: its own build for it, and where its fonts and character maps are installed.
import { getDocument as open } from 'pdfjs-dist/legacy/build/pdf.mjs';
import { fileURLToPath } from 'node:url';

export * from 'pdfjs-dist/legacy/build/pdf.mjs';

const folder = (name: string) => fileURLToPath(new URL(`./${name}/`, import.meta.resolve('pdfjs-dist/package.json')));
const files = { standardFontDataUrl: folder('standard_fonts'), cMapUrl: folder('cmaps'), wasmUrl: folder('wasm'), iccUrl: folder('iccs'), verbosity: 0 };

export const getDocument = ((src: object) => open({ ...files, ...src })) as typeof open;
