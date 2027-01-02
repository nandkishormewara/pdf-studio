/**
 * The editor inside another app's page (the React package's PdfEditor). Without these options App is the whole page:
 * it then uses the address bar, the browser's storage and the page's language and theme.
 */
import type { FieldProblem } from './sdk/formRules';
import type { Annotation, FormValues } from './sdk/types';

/** What can be turned off. Everything is on, except `language` and `theme`, which the app around the editor decides. */
export const EDITOR_FEATURES = [
  'open', 'save', 'print', 'annotate', 'signature', 'measure', 'redact', 'editText', 'buildForms', 'pages', 'compare', 'extract', 'language', 'theme',
] as const;
export type EditorFeature = (typeof EDITOR_FEATURES)[number];

export interface EditorFile { bytes: Uint8Array; name: string }

/** What the app around the editor can ask for. */
export interface EditorApi {
  open(bytes: Uint8Array, name: string): Promise<void>;
  pdf(opts?: { flatten?: boolean; flattenForms?: boolean }): Promise<EditorFile>;
  save(): Promise<void>;
  exportXfdf(): Promise<string>;
  importXfdf(xfdf: string): void;
  formValues(): Promise<FormValues>;
  formProblems(): Promise<FieldProblem[]>;
  fill(values: FormValues): void;
  goToPage(index: number): void;
  readonly pageCount: number;
  readonly page: number;
  readonly dirty: boolean;
  readonly annotations: Annotation[];
}

export interface EmbedOptions {
  /** Loads the document to show; called again when this function changes. Undefined: nothing to open yet. */
  load?: (signal: AbortSignal, progress: (fraction: number) => void) => Promise<EditorFile & { xfdf?: string; formValues?: FormValues }>;
  readOnly: boolean;
  author?: string;
  theme: 'light' | 'dark';
  /** a PDF Studio server; without one its tools are not shown */
  serverUrl: string;
  features: Record<EditorFeature, boolean>;
  apiRef: { current: EditorApi | null };
  onSave?: (file: EditorFile) => void | Promise<void>;
  onLoad?: () => void;
  onError?: (message: string) => void;
  onDirtyChange?: (dirty: boolean) => void;
}

export interface Store {
  get(key: string): string | null;
  set(key: string, value: string): void;
  remove(key: string): void;
}

/** Settings and unsaved work, kept in this browser. */
export const browserStore: Store = {
  get: (k) => { try { return localStorage.getItem(k); } catch { return null; } },
  remove: (k) => { try { localStorage.removeItem(k); } catch { /* storage unavailable */ } },
  set: (k, v) => { try { localStorage.setItem(k, v); } catch { /* storage full or unavailable */ } },
};

/** Settings for as long as the editor is on the page: documents of another app are not kept in the browser. */
export function memoryStore(): Store {
  const m = new Map<string, string>();
  return { get: (k) => m.get(k) ?? null, set: (k, v) => { m.set(k, v); }, remove: (k) => { m.delete(k); } };
}
