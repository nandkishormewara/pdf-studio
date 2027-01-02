// Opening a PDF for a tool and saving its result.
import { exportPdf } from '../../../web/src/sdk/export';
import type { ExportOptions } from '../../../web/src/sdk/export';
import { WrongPasswordError } from '../../../web/src/sdk/encryption';
import type { PdfPermissions } from '../../../web/src/sdk/encryption';
import { parsePageRange } from '../../../web/src/sdk/extract';
import { readPageInteractive } from '../../../web/src/sdk/forms';
import { loadPdf } from '../../../web/src/sdk/pdf';
import type { LoadedDoc } from '../../../web/src/sdk/pdf';
import type { Annotation, FormWidget } from '../../../web/src/sdk/types';
import { getDocument } from './pdfjs';
import { UserError } from './files';
import type { Files } from './files';

export interface Doc extends LoadedDoc { path: string; password?: string }

export async function openPdf(files: Files, path: string, password?: string): Promise<Doc> {
  const file = await files.read(path);
  let asked: 'missing' | 'wrong' | undefined;
  try {
    const doc = await loadPdf(file.bytes, file.name, (retry) => {
      if (retry || password === undefined) { asked = retry ? 'wrong' : 'missing'; return null; }
      return password;
    });
    return { ...doc, path: file.path, password };
  } catch (e) {
    if (asked === 'missing') throw new UserError(`${file.name} is protected with a password. Ask the user for it and pass it as "password".`);
    if (asked === 'wrong' || e instanceof WrongPasswordError) throw new UserError(`That password does not open ${file.name}.`);
    throw new UserError(`${file.name} can't be read as a PDF: ${e instanceof Error ? e.message : e}`);
  }
}

/** Opens the PDF, runs `work` and frees its memory. */
export async function withPdf<T>(files: Files, path: string, password: string | undefined, work: (doc: Doc) => Promise<T>): Promise<T> {
  const doc = await openPdf(files, path, password);
  try { return await work(doc); } finally { await doc.pdf.loadingTask.destroy(); }
}

const DOING: Record<keyof PdfPermissions, string> = {
  modify: 'changing its content', annotate: 'adding comments', fillForms: 'filling in its form', assemble: 'arranging its pages',
  copy: 'copying its text', print: 'printing it',
};
export function mustAllow(doc: Doc, what: keyof PdfPermissions) {
  if (doc.security && !doc.security.can[what]) throw new UserError(`The owner of ${doc.name} doesn't allow ${DOING[what]}. The owner password is needed.`);
}

/** 0-based pages from "1-3, 5"; all pages when left out. */
export function pagesOf(doc: Doc, range?: string): number[] {
  const count = doc.pdf.numPages;
  if (range === undefined) return Array.from({ length: count }, (_, i) => i);
  const pages = parsePageRange(range, count);
  if (!pages) throw new UserError(`"${range}" is not a range of pages in ${doc.name}, which has ${count} page(s). Example: "1-3, 5".`);
  return pages;
}
export function pageOf(doc: Doc, page: number): number {
  if (page > doc.pdf.numPages) throw new UserError(`${doc.name} has ${doc.pdf.numPages} page(s), so there is no page ${page}.`);
  return page - 1;
}

export interface Field {
  name: string; type: FormWidget['type']; page: number; value: string | boolean | string[]; label?: string;
  options?: { value: string; label: string }[]; required?: boolean; readOnly?: boolean; multiline?: boolean; maxLen?: number; multiSelect?: boolean; password?: boolean;
  rules?: FormWidget['rules'];
}

/** The form's fields, one entry each: the buttons of a radio group are its options. */
export async function readFields(doc: Pick<Doc, 'pdf' | 'viewports'>): Promise<Field[]> {
  const fields = new Map<string, Field>();
  for (let i = 0; i < doc.pdf.numPages; i++) {
    const { widgets } = await readPageInteractive(doc.pdf, await doc.pdf.getPage(i + 1), i, doc.viewports[i]);
    for (const w of widgets) {
      const had = fields.get(w.name);
      if (w.type === 'radio' && had) {
        if (w.exportValue && !had.options!.some((o) => o.value === w.exportValue)) had.options!.push({ value: w.exportValue, label: w.exportValue });
        if (w.initial) had.value = w.initial;
        continue;
      }
      if (had) continue;
      fields.set(w.name, {
        name: w.name, type: w.type, page: i, value: w.initial, label: w.label, required: w.required, readOnly: w.readOnly,
        multiline: w.multiline, maxLen: w.maxLen, multiSelect: w.multiSelect, password: w.password, rules: w.rules,
        options: w.type === 'radio' ? (w.exportValue ? [{ value: w.exportValue, label: w.exportValue }] : []) : w.options,
      });
    }
  }
  return [...fields.values()];
}

/** The PDF with its changes, protected and (where possible) still signed as before. */
export async function finish(doc: Doc, change: { bytes?: Uint8Array; annotations?: Annotation[] } & Pick<ExportOptions, 'formValues' | 'flattenForms'>): Promise<{ bytes: Uint8Array; notes: string[] }> {
  const annotations = change.annotations ?? doc.imported;
  let viewports = doc.viewports;
  if (change.bytes) {
    const task = getDocument({ data: change.bytes.slice() });
    const pdf = await task.promise;
    viewports = await Promise.all(Array.from({ length: pdf.numPages }, async (_, i) => (await pdf.getPage(i + 1)).getViewport({ scale: 1 })));
    await task.destroy();
  }
  const out = await exportPdf(change.bytes ?? doc.bytes, viewports, annotations, {
    annotations: 'editable', formValues: change.formValues, flattenForms: change.flattenForms, security: doc.security,
    annotationsChanged: change.annotations !== undefined,
    signed: change.bytes ? undefined : { original: doc.original, imported: doc.imported },
  });
  const notes = [...out.warnings];
  if (doc.signature.signed) notes.push(out.signaturesKept
    ? 'The digital signature in the file is still valid.'
    : 'Tell the user: the original is digitally signed, and this changed copy no longer has a valid signature. The original is unchanged.');
  return { bytes: out.bytes, notes };
}
