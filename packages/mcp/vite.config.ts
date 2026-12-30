/// <reference types="vitest/config" />
import { chmodSync } from 'node:fs';
import { resolve } from 'node:path';
import { defineConfig } from 'vite';
import type { Plugin } from 'vite';

/**
 * The web app's PDF code, for Node.js: PDF.js comes from src/pdfjs.ts (its build for Node.js), and a file of a package
 * (`import url from 'package/file?url'`) becomes where that file is installed.
 */
function forNode(): Plugin {
  return {
    name: 'pdf-studio-for-node',
    enforce: 'pre',
    resolveId(id) {
      if (id === 'pdfjs-dist') return resolve(import.meta.dirname, 'src/pdfjs.ts');
      if (/^[@\w].*\?url$/.test(id)) return `\0file:${id.slice(0, -4)}`;
    },
    load(id) {
      if (id.startsWith('\0file:')) return `export default import.meta.resolve(${JSON.stringify(id.slice(6).replace('pdfjs-dist/build/', 'pdfjs-dist/legacy/build/'))});`;
    },
    closeBundle() { chmodSync(resolve(import.meta.dirname, 'dist/cli.js'), 0o755); },
  };
}

export default defineConfig({
  plugins: [forNode()],
  build: {
    ssr: resolve(import.meta.dirname, 'src/cli.ts'),
    target: 'node22',
    rollupOptions: {
      // everything from npm is installed with the package
      external: (id) => !id.startsWith('.') && !id.startsWith('/') && !id.startsWith('\0') && !/^[A-Za-z]:/.test(id) && id !== 'pdfjs-dist' && !id.endsWith('?url'),
      output: { entryFileNames: 'cli.js', banner: '#!/usr/bin/env node' },
    },
  },
  test: { include: ['test/**/*.test.ts'], testTimeout: 30_000 },
});
