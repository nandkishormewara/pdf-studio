# @pdf-studio/react-viewer

PDF components for React, built on [PDF Studio](https://github.com/nandkishormewara/pdf-studio) (PDF.js + pdf-lib).
MIT licensed, no licence key.

- **`PdfEditor`**: the whole PDF Studio editor. Change the text of a PDF, fill in and build forms, sign, comment, measure,
  add, move and delete pages, compare two files. The menus are available in 23 languages.
- **`PdfWebViewer`**: a smaller viewer and annotator with a WebViewer-style API, for apps that come from
  `@pdftron/webviewer`. It reads and writes XFDF that Acrobat and Apryse understand.

**[Live demo of the editor](https://nandkishormewara.github.io/pdf-studio/)**

## Install

```bash
npm install @pdf-studio/react-viewer
```

React 19 (`react`, `react-dom`) is a peer dependency. Everything else is installed with it.

**Vite:** add this to `vite.config.ts`, so that the PDF.js worker and the fonts are found in development:

```ts
optimizeDeps: { exclude: ['@pdf-studio/react-viewer'], include: ['pdf-lib', 'pdfjs-dist'] },
```

**Next.js:** load the component in the browser only:

```tsx
'use client';
import dynamic from 'next/dynamic';

// Contract.tsx is your component that uses PdfEditor
const Contract = dynamic(() => import('./Contract'), { ssr: false });
```

**Webpack 5** needs no settings. If your bundler doesn't understand `new URL('…', import.meta.url)`, serve
`pdfjs-dist/build/pdf.worker.min.mjs` yourself and call `setPdfWorkerSrc(url)` once before the first component mounts.

## PdfEditor

```tsx
import { PdfEditor } from '@pdf-studio/react-viewer/editor';

export function Contract({ id }: { id: string }) {
  return (
    <div style={{ height: '100vh' }}>
      <PdfEditor
        document={`/api/contracts/${id}.pdf`}
        author="Asha"
        onSave={async (pdf, name) => {
          const res = await fetch(`/api/contracts/${id}.pdf`, { method: 'PUT', body: pdf });
          if (!res.ok) throw new Error(`${name} could not be saved.`);
        }}
      />
    </div>
  );
}
```

The editor fills its container, so give that a height. No CSS import is needed, and its styles don't reach the rest of your
page. Documents stay in the browser: the editor sends nothing anywhere unless you set `serverUrl`, and keeps no copy in the
browser's storage.

| Prop | What it does |
|---|---|
| `document` | The PDF or image to open: a URL, `File`, `Blob`, `ArrayBuffer` or `Uint8Array`. It opens again when this value changes, so keep a file in state. |
| `documentName` | File name to show. Default: from the URL. |
| `headers` | Request headers when `document` is a URL, for example `Authorization`. |
| `onSave(pdf, name)` | Shows a **Save** button (also Ctrl or ⌘ S). Receives the edited PDF as a `Blob`. If the promise fails, its message is shown and the changes stay unsaved. |
| `onDirtyChange(dirty)` | There are unsaved changes, or no longer. |
| `onLoad()`, `onError(message)` | The document is on the screen. Something went wrong. |
| `readOnly` | Look only: no tools, and forms can't be filled in. |
| `xfdf`, `formValues` | Marks and answers saved earlier. They are added when the document opens. |
| `author` | Who makes the marks. Without it, the toolbar has a box for the name. |
| `language` | `en`, `ar`, `bn`, `de`, `es`, `fr`, `gu`, `hi`, `id`, `it`, `ja`, `ko`, `mr`, `ms`, `pt`, `ru`, `ta`, `te`, `tr`, `ur`, `vi`, `zh-Hans` or `zh-Hant`. Default `en`. |
| `theme` | `light` (default), `dark`, or `auto` to follow the device. |
| `features` | Turn parts off: `{ open: false, pages: false }`. |
| `serverUrl` | Address of a [PDF Studio server](https://github.com/nandkishormewara/pdf-studio/blob/main/docs/server-and-deployment.md), for text recognition, redaction and digital signatures. Without it these are not shown. |
| `className`, `style` | For the outer element. |

**Features** that can be turned off: `open`, `save` (the download menu), `print`, `annotate`, `signature`, `measure`,
`redact`, `editText`, `buildForms`, `pages`, `compare` and `extract`. `language` and `theme` are off. Set them to `true` to
let people switch them in the editor.

**Handle**, through `ref`:

```tsx
const editor = useRef<PdfEditorHandle>(null);

await editor.current.open(file);                        // another document
const pdf = await editor.current.getPdf();              // Blob; { flatten: true } draws marks and fields into the page
const values = await editor.current.getFormValues();    // { Name: 'Asha', Agree: true }
editor.current.setFormValues({ Name: 'Ravi' });
const open = await editor.current.getFormProblems();    // [{ name: 'Date', page: 1, problem: 'date' }]; [] when the form is complete
const xfdf = await editor.current.exportXfdf();         // only the marks and answers
editor.current.importXfdf(xfdf);
editor.current.goToPage(3);                             // pages count from 1
editor.current.save();                                  // the same as the Save button
editor.current.isDirty; editor.current.page; editor.current.pageCount;
```

Call these after `onLoad`.

**Good to know**

- `readOnly` and `features` change what people see. They don't protect a file: whoever can load it can keep it.
- Sharing and live collaboration are part of the PDF Studio web app, not of this component.
- The editor needs about 90 kB of its own code (compressed), plus PDF.js and pdf-lib. It is a separate entry, so apps that
  only use `PdfWebViewer` don't load it. Languages and fonts are loaded when they are needed.

## PdfWebViewer

```tsx
import { PdfWebViewer, type PdfWebViewerHandle } from '@pdf-studio/react-viewer';

export function Review({ url, savedXfdf }: { url: string; savedXfdf?: string }) {
  return (
    <div style={{ height: '100vh' }}>
      <PdfWebViewer
        documentUrl={url}
        mode="edit"                      // or "view" for read-only
        initialXfdf={savedXfdf}          // optional: annotations saved earlier
        onReady={(handle: PdfWebViewerHandle) => {
          // handle.exportXfdf(), handle.importAnnotations(xfdf), handle.exportAnnotatedPdf(), handle.loadDocument(url)
        }}
      />
    </div>
  );
}
```

- **Edit mode tools:** select, highlight, underline, strikeout, squiggly, free text, sticky note, rectangle,
  ellipse, line, arrow, polyline, polygon, cloud, pen and eraser, with colour, width, undo and redo.
- **Documents:** PDFs and images (png, jpg, webp, gif) by URL, with `customHeaders` for authenticated URLs.
- **Exchange:** `exportXfdf()` writes XFDF that Apryse WebViewer reads; `importAnnotations(xfdf)` applies
  `<add>/<modify>/<delete>`; `exportAnnotatedPdf()` returns the PDF with annotations drawn in.
- **Coming from `@pdftron/webviewer`?** The props and handle follow a typical WebViewer wrapper. See the
  [call mapping](https://github.com/nandkishormewara/pdf-studio/blob/main/docs/migrating-from-pdftron.md#web-webviewer--pdftronwebviewer).

## Upgrading from 1.x

Code written for 1.x keeps working: `PdfWebViewer`, its props and its handle are the same. What changed:

- `PdfEditor` is new, in `@pdf-studio/react-viewer/editor`.
- The PDF.js worker is found by webpack 5 and Next.js too. If you call `setPdfWorkerSrc(url)`, you can keep it or remove it.
- The package installs three font packages (Noto Sans for Hindi, Arabic and Hebrew text). Only the editor uses them.

## Develop

From a clone of the repository:

```bash
npm install
npm test          # Vitest: the editor, XFDF through the handle, and the shared web SDK
npm run build     # tsc (declarations) + Vite library build → dist/
npm run dev       # demo page: editor, edit, view, side by side, image stream, error overlay
```

| File | What it does |
|---|---|
| `src/editor/PdfEditor.tsx` | The editor: `web/src/App.tsx` with its `embed` options (`web/src/embed.ts`) |
| `build-plugins.ts` | Build steps for the editor: styles only under `.pdf-studio`, links to worker, fonts and wasm |
| `src/PdfWebViewer.tsx` | The component: loading (progress, 20 s stall hint, retry), `initialXfdf`, handle, toolbar, zoom |
| `src/handle.ts` | `PdfWebViewerHandle` on top of a `ViewerInstance` (what the tests drive) |
| `src/xfdfCompat.ts` | SDK `toXfdf`/`fromXfdf` plus Apryse squiggly/polyline/polygon/cloud, free-text attributes, replies |
| `src/loader.ts` | `fetch` with headers and progress, magic-byte sniffing, image → one-page PDF |
| `src/PageLayer.tsx` | One page: canvas, text layer, annotation SVG and the edit tools (incl. eraser) |
| `src/shapes.tsx` | SDK `AnnotationShape` plus squiggly and cloud rendering |
| `src/store.ts` | Annotation list with undo/redo |
