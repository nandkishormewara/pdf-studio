// Build steps for the editor entry (vite.config.ts and vite.demo.config.ts).
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import type { Plugin } from 'vite';

const ROOT = '.pdf-studio';

/** Puts the web app's rules under `.pdf-studio`, so that they don't reach the page around the editor. */
export function scopeSelector(selector: string): string[] {
  const s = selector.trim();
  if (s === 'html' || s === '#root') return []; // the app around the editor decides these
  if (s === ':root' || s === 'body') return [ROOT];
  if (s === '*') return [ROOT, `${ROOT} *`];
  if (s.startsWith(':root[') || s.startsWith("[dir='")) return [ROOT + s.replace(/^:root/, '')];
  return [`${ROOT} ${s}`];
}

interface Rule { selectors: string[]; parent?: { type: string; name?: string }; remove(): void; source?: { input: { file?: string } } }
export const scopeCss = {
  postcssPlugin: 'pdf-studio-scope',
  Once(root: { walkRules(fn: (r: Rule) => void): void; source?: { input: { file?: string } } }) {
    if (!/web\/src\/(index|App)\.css$/.test(root.source?.input.file?.replaceAll('\\', '/').split('?')[0] ?? '')) return;
    root.walkRules((rule) => {
      // rules inside another rule are already scoped by it
      if (rule.parent?.type === 'rule' || rule.parent?.name?.endsWith('keyframes')) return;
      const out = rule.selectors.flatMap(scopeSelector);
      if (out.length) rule.selectors = out; else rule.remove();
    });
  },
};

const MARK = '__PDF_STUDIO_FILE__';
/**
 * `import url from 'package/file?url'` is a Vite feature. In the library it becomes
 * `new URL('package/file', import.meta.url)`, which other bundlers understand too.
 */
export function packageFiles(): Plugin {
  return {
    name: 'pdf-studio-package-files',
    enforce: 'pre',
    apply: 'build',
    resolveId(id) {
      if (/^[@\w].*\?url$/.test(id)) return `\0file:${id.slice(0, -4)}`;
    },
    load(id) {
      if (id.startsWith('\0file:')) return `export default ${MARK}(${JSON.stringify(id.slice(6))});`;
    },
    generateBundle(_, bundle) {
      for (const f of Object.values(bundle)) {
        if (f.type === 'chunk') f.code = f.code.replace(new RegExp(`${MARK}\\((["'\`])(.+?)\\1\\)`, 'g'), (_m, _q, file) => `new URL(${JSON.stringify(file)}, import.meta.url).href`);
        // Next.js: the components run in the browser
        if (f.type === 'chunk' && f.isEntry) f.code = `'use client';\n${f.code}`;
      }
    },
  };
}

/** The editor adds its styles itself (editor/styles.ts), so the import in App.tsx is left out. */
export function noStyleImport(): Plugin {
  return {
    name: 'pdf-studio-no-style-import',
    enforce: 'pre',
    resolveId(id, from) {
      if (id === './App.css' && from?.replaceAll('\\', '/').endsWith('web/src/App.tsx')) return '\0no-style';
    },
    load(id) { if (id === '\0no-style') return ''; },
  };
}

/**
 * HarfBuzz is part of the library, without its branch for Node.js: that imports Node's `module`, which Next.js and webpack
 * refuse in a browser bundle. Its wasm still comes from the installed package.
 */
export function harfBuzz(): Plugin {
  return {
    name: 'pdf-studio-harfbuzz',
    enforce: 'pre',
    apply: 'build',
    transform(code, id) {
      if (!/harfbuzzjs\/dist\/harfbuzz\.js$/.test(id.replaceAll('\\', '/'))) return;
      const wasm = 'new URL("harfbuzz.wasm",import.meta.url).href';
      const out = code
        .replace(/var ENVIRONMENT_IS_NODE=[^;]+;/, '')
        .replaceAll('ENVIRONMENT_IS_NODE', 'false')
        .replace(wasm, `${MARK}("harfbuzzjs/dist/harfbuzz.wasm")`);
      if (!code.includes(wasm) || !/var ENVIRONMENT_IS_NODE=/.test(code)) throw new Error('harfbuzz.js has changed: check build-plugins.ts');
      return { code: out, map: null };
    },
    generateBundle() {
      const licence = readFileSync(resolve(import.meta.dirname, 'node_modules/harfbuzzjs/LICENSE'), 'utf8');
      this.emitFile({ type: 'asset', fileName: 'THIRD-PARTY-NOTICES.txt', source: `This package contains HarfBuzz (harfbuzzjs), under this licence:\n\n${licence}` });
    },
  };
}
