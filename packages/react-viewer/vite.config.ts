/// <reference types="vitest/config" />
import { resolve } from 'node:path';
import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';
import { harfBuzz, noStyleImport, packageFiles, scopeCss } from './build-plugins.ts';

// Library build. The packages below stay external: the host app installs them, and its bundler finds their worker, fonts and
// wasm through `new URL(…, import.meta.url)` (see build-plugins.ts).
const external = [/^react($|\/)/, /^react-dom($|\/)/, /^pdfjs-dist($|\/)/, /^pdf-lib($|\/)/];

export default defineConfig({
  plugins: [react(), noStyleImport(), packageFiles(), harfBuzz()],
  css: { postcss: { plugins: [scopeCss] } },
  resolve: { dedupe: ['react', 'react-dom', 'pdfjs-dist', 'pdf-lib'] },
  build: {
    lib: {
      entry: { index: resolve(import.meta.dirname, 'src/index.ts'), editor: resolve(import.meta.dirname, 'src/editor/index.ts') },
      formats: ['es'],
      fileName: (_, name) => `${name}.js`,
    },
    rollupOptions: { external: (id) => !id.endsWith('?url') && external.some((re) => re.test(id)) },
    sourcemap: true,
    emptyOutDir: false, // dist/types is written by tsc first
  },
  server: { fs: { allow: ['../..'] } },
  test: {
    environment: 'jsdom',
    include: ['test/**/*.test.{ts,tsx}'],
  },
});
