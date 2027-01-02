import { useEffect, useMemo, useRef, useState } from 'react';
import type { CSSProperties, Ref } from 'react';
import App from '../../../../web/src/App';
import { EDITOR_FEATURES } from '../../../../web/src/embed';
import type { EditorApi, EditorFeature, EditorFile, EmbedOptions } from '../../../../web/src/embed';
import { EmbeddedI18n, LANGUAGES } from '../../../../web/src/i18n';
import '../../../../web/src/shaper';
import type { ProblemKind } from '../../../../web/src/sdk/formRules';
import type { FormValues } from '../../../../web/src/sdk/types';
import { fetchBytes, toPdfBytes } from '../loader';
import { injectEditorStyles } from './styles';

export interface FormProblem {
  name: string;
  /** Pages count from 1. */
  page: number;
  problem: ProblemKind;
}

/** Languages the editor's menus are available in, for the `language` prop. */
export const LANGUAGE_CODES: readonly string[] = LANGUAGES.map((l) => l.code);

/** A URL, or the file itself. */
export type PdfSource = string | URL | Blob | ArrayBuffer | Uint8Array;

export interface PdfEditorProps {
  /** The PDF (or image) to open: a URL, or the file itself. Opened again when it changes, so keep a file in state. */
  document?: PdfSource | null;
  /** File name shown and used for downloads. Default: from the URL. */
  documentName?: string;
  /** Headers for the request when `document` is a URL, for example Authorization. */
  headers?: Record<string, string>;
  /** Marks saved earlier with `exportXfdf()`, added when the document opens. */
  xfdf?: string;
  /** Answers for the form's fields when the document opens. */
  formValues?: FormValues;
  /** Look only: no tools, and forms can't be filled in. */
  readOnly?: boolean;
  /**
   * Shows a Save button (also Ctrl or ⌘ S) and receives the edited PDF. The button turns off once the promise is
   * done. If it fails, its message is shown and the changes stay unsaved.
   */
  onSave?: (pdf: Blob, name: string) => void | Promise<void>;
  /** Who makes the marks. Without it the toolbar has a box for the name. */
  author?: string;
  /** Language of the menus, for example `de` or `ar`; see LANGUAGE_CODES. Default `en`. */
  language?: string;
  /** Default `light`. `auto` follows the device. */
  theme?: 'light' | 'dark' | 'auto';
  /** Turn parts of the editor off, or `language` and `theme` switches on: `{ open: false, redact: false }`. */
  features?: Partial<Record<EditorFeature, boolean>>;
  /** Address of a PDF Studio server, for text recognition, redaction and digital signatures. */
  serverUrl?: string;
  className?: string;
  style?: CSSProperties;
  onLoad?: () => void;
  onError?: (message: string) => void;
  /** There are unsaved changes, or no longer. */
  onDirtyChange?: (dirty: boolean) => void;
  ref?: Ref<PdfEditorHandle>;
}

export interface PdfEditorHandle {
  open: (document: PdfSource, name?: string) => Promise<void>;
  /** The PDF with all changes. `flatten` draws marks and fields into the page, so that they can't be changed. */
  getPdf: (options?: { flatten?: boolean; flattenForms?: boolean }) => Promise<Blob>;
  /** The same as the Save button. */
  save: () => Promise<void>;
  exportXfdf: () => Promise<string>;
  /** Adds, changes and deletes marks. */
  importXfdf: (xfdf: string) => void;
  getFormValues: () => Promise<FormValues>;
  setFormValues: (values: FormValues) => void;
  /** Required fields that are empty, and entries that aren't what the form asks for. An empty list: the form is complete. */
  getFormProblems: () => Promise<FormProblem[]>;
  /** Pages count from 1. */
  goToPage: (page: number) => void;
  readonly page: number;
  readonly pageCount: number;
  readonly isDirty: boolean;
}

const toBlob = (f: EditorFile) => new Blob([f.bytes as BlobPart], { type: 'application/pdf' });
const nameFromUrl = (url: string) => {
  try { return decodeURIComponent(new URL(url, location.href).pathname.split('/').pop() ?? ''); } catch { return ''; }
};

async function read(source: PdfSource, name: string | undefined, headers?: Record<string, string>, signal?: AbortSignal, onProgress?: (f: number) => void): Promise<EditorFile> {
  const url = typeof source === 'string' || source instanceof URL ? String(source) : undefined;
  const given = name ?? (url ? nameFromUrl(url) : source instanceof File ? source.name : '');
  const bytes = url !== undefined ? await fetchBytes(url, { headers, signal, onProgress })
    : source instanceof Blob ? new Uint8Array(await source.arrayBuffer())
      // a copy: PDF.js takes the memory of what it is given
      : source instanceof Uint8Array ? source.slice() : new Uint8Array((source as ArrayBuffer).slice(0));
  const { pdf } = await toPdfBytes(bytes, { filename: given, url });
  const base = given || 'document.pdf';
  return { bytes: pdf, name: /\.pdf$/i.test(base) ? base : `${base.replace(/\.(png|jpe?g|gif|webp)$/i, '')}.pdf` };
}

function useDeviceTheme(): 'light' | 'dark' {
  const query = () => window.matchMedia('(prefers-color-scheme: dark)');
  const [dark, setDark] = useState(() => query().matches);
  useEffect(() => {
    const q = query(), on = () => setDark(q.matches);
    q.addEventListener('change', on);
    return () => q.removeEventListener('change', on);
  }, []);
  return dark ? 'dark' : 'light';
}

/** The whole PDF Studio editor as a component. It fills its container, so give that a height. */
export function PdfEditor(props: PdfEditorProps) {
  const { document: source, documentName, headers, xfdf, formValues, readOnly = false, onSave, author, language = 'en', theme = 'light', features, serverUrl = '', className, style, ref } = props;
  injectEditorStyles();
  const device = useDeviceTheme();
  const latest = useRef(props);
  latest.current = props;
  const apiRef = useRef<EditorApi | null>(null);

  // Opened again only when the document changes. The rest is read at that moment, so it may be written inline.
  const start = useRef({ headers, xfdf, formValues });
  start.current = { headers, xfdf, formValues };
  const load = useMemo<EmbedOptions['load']>(() => (source ? async (signal, progress) => {
    const s = start.current;
    return { ...await read(source, latest.current.documentName, s.headers, signal, progress), xfdf: s.xfdf, formValues: s.formValues };
  } : undefined), [source, documentName]); // eslint-disable-line react-hooks/exhaustive-deps

  const handle = useMemo<PdfEditorHandle>(() => {
    const api = () => {
      if (!apiRef.current) throw new Error('The editor is not ready yet.');
      return apiRef.current;
    };
    return {
      open: async (d, name) => { const f = await read(d, name); await api().open(f.bytes, f.name); },
      getPdf: async (o) => toBlob(await api().pdf(o)),
      save: () => api().save(),
      exportXfdf: () => api().exportXfdf(),
      importXfdf: (x) => api().importXfdf(x),
      getFormValues: () => api().formValues(),
      setFormValues: (v) => api().fill(v),
      getFormProblems: async () => (await api().formProblems()).map((p) => ({ name: p.name, page: p.page + 1, problem: p.kind })),
      goToPage: (n) => api().goToPage(n - 1),
      get page() { return (apiRef.current?.page ?? 0) + 1; },
      get pageCount() { return apiRef.current?.pageCount ?? 0; },
      get isDirty() { return apiRef.current?.dirty ?? false; },
    };
  }, []);
  useEffect(() => {
    if (!ref) return;
    if (typeof ref === 'function') {
      const cleanup = ref(handle);
      return () => { if (typeof cleanup === 'function') cleanup(); else ref(null); };
    }
    ref.current = handle;
    return () => { ref.current = null; };
  }, [ref, handle]);

  const on = Object.fromEntries(EDITOR_FEATURES.map((f) => [f, features?.[f] ?? (f !== 'language' && f !== 'theme')])) as Record<EditorFeature, boolean>;
  if (!serverUrl) on.redact = false; // the server removes what is under the marks
  const embed: EmbedOptions = {
    load, readOnly, author, serverUrl, features: on, apiRef,
    theme: theme === 'auto' ? device : theme,
    onSave: onSave && ((f) => latest.current.onSave?.(toBlob(f), f.name)),
    onLoad: () => latest.current.onLoad?.(),
    onError: (m) => latest.current.onError?.(m),
    onDirtyChange: (d) => latest.current.onDirtyChange?.(d),
  };
  const rootClass = `pdf-studio${className ? ` ${className}` : ''}`;
  return (
    <EmbeddedI18n code={language} waiting={<div className={rootClass} style={style} data-theme={embed.theme} />}>
      {(lang) => (
        <div className={rootClass} style={style} lang={lang.code} dir={lang.dir} data-theme={embed.theme}>
          <App embed={embed} />
        </div>
      )}
    </EmbeddedI18n>
  );
}
