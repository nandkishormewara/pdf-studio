import { PDFDocument } from 'pdf-lib';
import type { PDFField } from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { applyFormValues, markNeedAppearances, redrawField } from './forms';
import { drawFieldTexts, needsShaping, undrawn } from './fieldText';
import { writeDefaultLayerState } from './layers';
import type { LayerState } from './layers';
import { reviseAnnotations, writeAnnotations } from './pdfAnnots';
import { appendRevision, signatureState } from './revision';
import { encryptPdf } from './encryption';
import type { PdfSecurity } from './encryption';
import { stampWatermark } from './watermark';
import type { ResolvedWatermark } from './watermark';
import type { Annotation, FormValues } from './types';

const FORMAT = 'pdf-studio-annotations';
const VERSION = 2;

export interface ExportOptions {
  /** 'editable' writes real PDF annotations; 'flatten' burns them into the page. */
  annotations: 'editable' | 'flatten';
  /** Form values changed by the user (unchanged fields keep their original appearance). */
  formValues?: FormValues;
  flattenForms?: boolean;
  /** Layer visibility to save as the file's default (printing and other readers then show the same layers). */
  layers?: LayerState;
  /** Per-user watermark drawn into every page (printing, flattened copies). */
  watermark?: ResolvedWatermark | null;
  /**
   * From a password-protected document (`LoadedDoc.security`): the copy gets the same passwords and permissions.
   * Without it a protected document would be written unprotected.
   */
  security?: PdfSecurity | null;
  /** False when `annotations` are just the ones the file already had: saving them again needs no permission. */
  annotationsChanged?: boolean;
  /**
   * The file as opened (`LoadedDoc.original` and `LoadedDoc.imported`), for a signed document: when the signatures allow
   * the changes, they are added after the signed bytes and the signatures stay valid.
   */
  signed?: { original: Uint8Array; imported: Annotation[] };
}

export interface ExportResult {
  bytes: Uint8Array;
  warnings: string[];
  /** the document was signed, and its signatures are still valid in `bytes` */
  signaturesKept: boolean;
}

export async function exportPdf(
  original: Uint8Array,
  viewports: PageViewport[],
  annotations: Annotation[],
  opts: ExportOptions = { annotations: 'editable' },
): Promise<ExportResult> {
  const formChanges = Object.keys(opts.formValues ?? {}).length > 0;
  if (opts.signed && opts.annotations === 'editable' && !opts.flattenForms && !opts.layers && !opts.watermark && !opts.security) {
    const { signed, allows } = await signatureState(opts.signed.original);
    const marks = JSON.stringify(annotations) !== JSON.stringify(opts.signed.imported);
    if (signed && (allows.annotate || !marks) && (allows.fillForms || !formChanges)) {
      const { imported } = opts.signed;
      const warnings: string[] = [];
      try {
        const bytes = await appendRevision(opts.signed.original, async (doc) => {
          if (formChanges) await fillForms(doc, opts, warnings);
          if (marks) await reviseAnnotations(doc, viewports, imported, annotations);
        });
        return { bytes, warnings, signaturesKept: true };
      } catch (e) {
        console.warn('PDF Studio: changes could not be added after the signature.', e);
      }
    }
  }
  const doc = await PDFDocument.load(original, { ignoreEncryption: true });
  if (doc.isEncrypted)
    throw new Error('This PDF uses a kind of protection that PDF Studio can\'t save; use Print instead.');
  const warnings: string[] = [];

  if (opts.security) {
    const { can } = opts.security;
    if ((opts.annotationsChanged !== false && annotations.length && !can.annotate) || (formChanges && !can.fillForms) || (opts.flattenForms && !can.modify))
      throw new Error('The owner of this PDF doesn\'t allow these changes. The owner password is needed to save them.');
  }
  if (formChanges || opts.flattenForms) await fillForms(doc, opts, warnings);

  await writeAnnotations(doc, viewports, annotations, { mode: opts.annotations });
  if (opts.layers) writeDefaultLayerState(doc, opts.layers);
  if (opts.watermark) await stampWatermark(doc, viewports, opts.watermark);
  const bytes = await doc.save({ updateFieldAppearances: false });
  return { bytes: opts.security ? await encryptPdf(bytes, opts.security) : bytes, warnings, signaturesKept: false };
}

async function fillForms(doc: PDFDocument, opts: ExportOptions, warnings: string[]) {
  const failed = applyFormValues(doc, opts.formValues ?? {});
  if (failed.length) warnings.push(`Couldn't set ${failed.length} form field(s): ${failed.slice(0, 5).join(', ')}`);
  // Regenerate appearances field by field: what the built-in font can't draw (e.g. Hindi) is drawn with embedded fonts.
  const form = doc.getForm();
  const font = form.getDefaultFont();
  const shaped: PDFField[] = opts.flattenForms ? undrawn(form) : [];
  const undrawable: string[] = [];
  for (const field of form.getFields()) {
    if (!form.fieldIsDirty(field.ref) || shaped.includes(field)) continue;
    if (needsShaping(field)) { shaped.push(field); continue; }
    try {
      redrawField(form, field, font);
    } catch {
      undrawable.push(field.getName());
    }
  }
  undrawable.push(...await drawFieldTexts(doc, shaped));
  if (undrawable.length) {
    markNeedAppearances(doc);
    warnings.push(`Field(s) ${undrawable.join(', ')} contain characters that couldn't be drawn; PDF viewers will render them instead.`);
  }
  if (opts.flattenForms) {
    if (!undrawable.length) form.flatten();
    else warnings.push('Forms were not flattened because some values could not be drawn.');
  }
}

export function annotationsToJson(fileName: string, annotations: Annotation[]): string {
  return JSON.stringify({ format: FORMAT, version: VERSION, file: fileName, annotations }, null, 2);
}

export function annotationsFromJson(json: string): Annotation[] {
  const data = JSON.parse(json);
  if (data?.format !== FORMAT || !Array.isArray(data.annotations))
    throw new Error('This file is not a PDF Studio annotations export.');
  return data.annotations as Annotation[];
}

export function download(data: Uint8Array | string, name: string, type: string) {
  const blob = new Blob([data as BlobPart], { type });
  const url = URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.download = name;
  link.click();
  setTimeout(() => URL.revokeObjectURL(url), 10_000);
}
