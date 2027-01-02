import { resolveDestination } from './outline';
import { PDFBool, PDFCheckBox, PDFDocument, PDFDropdown, PDFName, PDFOptionList, PDFRadioGroup, PDFSignature, PDFTextField } from 'pdf-lib';
import type { PDFField, PDFFont, PDFForm } from 'pdf-lib';
import type { PDFDocumentProxy, PDFPageProxy, PageViewport } from 'pdfjs-dist';
import { readRules } from './formRules';
import { normRect } from './geometry';
import type { FormValues, FormWidget, PageLink } from './types';

export interface PageInteractive {
  widgets: (FormWidget & { initial: string | boolean | string[] })[];
  links: PageLink[];
}

/** Names of signature fields that already hold a signature (/V present). */
export async function signedFieldNames(bytes: Uint8Array): Promise<string[]> {
  try {
    const doc = await PDFDocument.load(bytes, { ignoreEncryption: true, updateMetadata: false });
    return doc.getForm().getFields()
      .filter((f) => f instanceof PDFSignature && f.acroField.dict.has(PDFName.of('V')))
      .map((f) => f.getName());
  } catch {
    return [];
  }
}

/** Checkbox values may arrive as booleans or as XFDF/FDF strings ("On"/"Off"/"Yes"). */
export const isChecked = (v: unknown) => v === true || (typeof v === 'string' && v !== '' && v !== 'Off' && v !== 'false');

const css = (c: ArrayLike<number> | null | undefined) => (c?.length === 3 ? `rgb(${c[0]} ${c[1]} ${c[2]})` : undefined);

/**
 * Whether PDF.js can draw the page without the fields that are shown as controls (AnnotationMode.ENABLE_FORMS), so that
 * their values aren't on screen twice. It then also draws buttons and signature fields that are hidden, and leaves out
 * fields without a name, which get no control: such a page is drawn as usual.
 */
export const canLeaveOutFields = (annotations: Awaited<ReturnType<PDFPageProxy['getAnnotations']>>) => annotations.every((a) => {
  if (a.subtype !== 'Widget') return true;
  const drawn = a.pushButton || a.fieldType === 'Sig';
  return drawn ? !a.hidden && !((a.annotationFlags ?? 0) & 32 /* NoView */) : a.hidden || !!a.fieldName;
});

/** Reads form widgets and links of one page through pdf.js. */
export async function readPageInteractive(pdf: PDFDocumentProxy, page: PDFPageProxy, pageIndex: number, vp: PageViewport): Promise<PageInteractive> {
  const items = await page.getAnnotations({ intent: 'display' });
  const widgets: PageInteractive['widgets'] = [];
  const links: PageLink[] = [];
  const toRect = (r: number[]) => {
    const [x1, y1] = vp.convertToViewportPoint(r[0], r[1]);
    const [x2, y2] = vp.convertToViewportPoint(r[2], r[3]);
    return normRect({ x: x1, y: y1 }, { x: x2, y: y2 });
  };

  for (const it of items) {
    if (it.subtype === 'Link') {
      const link: PageLink = { page: pageIndex, rect: toRect(it.rect) };
      if (it.url) link.url = it.url;
      else if (it.dest) {
        const target = await resolveDestination(pdf, it.dest);
        if (target) { link.destPage = target.page; link.destY = target.y; }
      }
      if (link.url || link.destPage !== undefined) links.push(link);
      continue;
    }
    if (it.subtype !== 'Widget' || !it.fieldName || it.hidden) continue;
    const base = {
      id: it.id, page: pageIndex, name: it.fieldName as string, rect: toRect(it.rect),
      readOnly: !!it.readOnly, required: !!it.required, fontSize: it.defaultAppearanceData?.fontSize || undefined,
      align: (['left', 'center', 'right'] as const)[it.textAlignment ?? 0],
      label: it.alternativeText || undefined, border: !!it.borderColor && it.borderStyle?.width !== 0,
      colors: {
        text: css(it.defaultAppearanceData?.fontColor), border: it.borderStyle?.width === 0 ? undefined : css(it.borderColor),
        fill: it.backgroundColor?.every((c: number) => c > 250) ? undefined : css(it.backgroundColor),
      },
    };
    switch (it.fieldType) {
      case 'Tx': {
        const scripts = (key: string) => ((it.actions instanceof Map ? it.actions.get(key) : it.actions?.[key]) ?? []) as string[];
        // PDF.js lists both scripts of a date as "Format"
        const both = !scripts('Keystroke').length && scripts('Format').length === 2 && scripts('Format').every((s) => s.startsWith('AFDate_'));
        const script = (key: string) => (both && key === 'Format' ? scripts(key)[0] : scripts(key).join('\n'));
        const { rules, unknown } = readRules({ K: script('Keystroke'), F: script('Format'), V: script('Validate'), C: script('Calculate') });
        widgets.push({
          ...base, type: 'text', multiline: !!it.multiLine, maxLen: it.maxLen || undefined, comb: !!it.comb,
          password: !!it.password, initial: typeof it.fieldValue === 'string' ? it.fieldValue : '',
          ...(rules ? { rules } : {}), ...(unknown ? { ownScript: true } : {}),
        });
        break;
      }
      case 'Btn':
        if (it.checkBox) widgets.push({ ...base, type: 'checkbox', exportValue: it.exportValue, initial: it.fieldValue === it.exportValue });
        else if (it.radioButton) widgets.push({ ...base, type: 'radio', exportValue: it.buttonValue, initial: it.fieldValue ?? '' });
        break;
      case 'Ch': {
        const options = (it.options ?? []).map((o: { exportValue: string; displayValue: string }) => ({ value: o.exportValue, label: o.displayValue }));
        const v = it.fieldValue;
        widgets.push({
          ...base, type: it.combo ? 'select' : 'listbox', options, multiSelect: !!it.multiSelect,
          initial: it.multiSelect ? (Array.isArray(v) ? v : v ? [v] : []) : Array.isArray(v) ? v[0] ?? '' : v ?? '',
        });
        break;
      }
      case 'Sig':
        widgets.push({ ...base, type: 'signature', initial: '' });
        break;
    }
  }
  return { widgets: shareRules(widgets), links };
}

/** Every field of the document. Pages without one are not looked at. */
export async function readForm(pdf: PDFDocumentProxy, viewports: PageViewport[]): Promise<PageInteractive['widgets']> {
  const objects = (await pdf.getFieldObjects() ?? new Map()) as Map<string, { page?: number }[]>;
  const pages = new Set([...objects.values()].flat().flatMap((o) => (typeof o.page === 'number' && o.page >= 0 ? [o.page] : [])));
  const out: PageInteractive['widgets'] = [];
  for (const i of [...pages].sort((a, b) => a - b)) out.push(...(await readPageInteractive(pdf, await pdf.getPage(i + 1), i, viewports[i])).widgets);
  return shareRules(out);
}

/** Some files keep the rules of a field on just one of its boxes. They hold for all of them. */
function shareRules(widgets: PageInteractive['widgets']): PageInteractive['widgets'] {
  const named = new Map(widgets.flatMap((w) => (w.rules || w.ownScript ? [[w.name, w] as const] : [])));
  return widgets.map((w) => {
    const from = w.type === 'text' && !w.rules && !w.ownScript ? named.get(w.name) : undefined;
    return from ? { ...w, ...(from.rules ? { rules: from.rules } : {}), ...(from.ownScript ? { ownScript: true } : {}) } : w;
  });
}

/** All field values (edited value if present, otherwise the document's). */
export async function collectFormData(pdf: PDFDocumentProxy, viewports: PageViewport[], edited: FormValues): Promise<FormValues> {
  const out: FormValues = {};
  for (let i = 0; i < pdf.numPages; i++) {
    const page = await pdf.getPage(i + 1);
    const { widgets } = await readPageInteractive(pdf, page, i, viewports[i]);
    for (const w of widgets) {
      if (w.type === 'signature') continue;
      if (w.type === 'radio') {
        if (!(w.name in out) || (w.initial && !out[w.name])) out[w.name] = w.initial;
      } else out[w.name] = w.initial;
    }
  }
  return { ...out, ...edited };
}

/** `values` without those under one of `names` that the document has no field for. Other unknown names are kept, so that saving reports them. */
export async function valuesInDocument(pdf: PDFDocumentProxy, values: FormValues, names: ReadonlySet<string>): Promise<FormValues> {
  if (!Object.keys(values).some((name) => names.has(name))) return values;
  const fields = await pdf.getFieldObjects();
  return Object.fromEntries(Object.entries(values).filter(([name]) => !names.has(name) || fields?.has(name)));
}

/**
 * Draws a field's value again. pdf-lib also replaces the field's font and turns "fit the text to the box" into the size
 * that fits now; both stay as they were, so the next entry is drawn right as well, here and in other readers.
 */
export function redrawField(form: PDFForm, field: PDFField, font: PDFFont) {
  const DA = PDFName.of('DA');
  const inherits = !field.acroField.dict.has(DA) && field.acroField.getInheritableAttribute(DA) === undefined && form.acroForm.dict.has(DA);
  const dicts = [...new Set([field.acroField.dict, ...field.acroField.getWidgets().map((w) => w.dict)])];
  const was = dicts.map((d) => d.get(DA));
  field.defaultUpdateAppearances(font);
  form.markFieldAsClean(field.ref);
  dicts.forEach((d, i) => {
    const before = was[i];
    if (before) d.set(DA, before);
    else if (i > 0 || inherits) d.delete(DA);
  });
}

/** Writes edited values into the AcroForm. Returns field names that could not be set. */
export function applyFormValues(doc: PDFDocument, values: FormValues): string[] {
  const failed: string[] = [];
  const form = doc.getForm();
  for (const [name, value] of Object.entries(values)) {
    try {
      const field = form.getFieldMaybe(name);
      if (!field) throw new Error('missing');
      if (field instanceof PDFTextField) field.setText(String(value ?? ''));
      else if (field instanceof PDFCheckBox) {
        if (isChecked(value)) field.check();
        else field.uncheck();
      }
      else if (field instanceof PDFRadioGroup || field instanceof PDFDropdown) {
        if (value) field.select(String(value));
        else field.clear();
      }
      else if (field instanceof PDFOptionList) {
        const list = Array.isArray(value) ? value : value ? [String(value)] : [];
        if (list.length) field.select(list);
        else field.clear();
      }
    } catch {
      failed.push(name);
    }
  }
  return failed;
}

export function markNeedAppearances(doc: PDFDocument) {
  doc.getForm().acroForm.dict.set(PDFName.of('NeedAppearances'), PDFBool.True);
}
