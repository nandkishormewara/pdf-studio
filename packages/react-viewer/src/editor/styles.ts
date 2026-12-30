// The web app's own stylesheets. The build puts every rule under `.pdf-studio` (scopeCss.ts), so that they don't reach
// the page around the editor.
import base from '../../../../web/src/index.css?inline';
import app from '../../../../web/src/App.css?inline';

let injected = false;

/** Adds the editor's stylesheet once per page, so host apps don't need a CSS import. */
export function injectEditorStyles() {
  if (injected || typeof document === 'undefined') return;
  injected = true;
  const el = document.createElement('style');
  el.dataset.pdfStudioEditor = '';
  el.textContent = `${base}\n${app}\n.pdf-studio { height: 100%; min-height: 320px; position: relative; overflow: hidden; contain: inline-size; text-align: start; }`;
  document.head.appendChild(el);
}
