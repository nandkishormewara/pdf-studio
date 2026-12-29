// Draws what is filled in when Helvetica can't: Hindi, Arabic, Hebrew, and by picture any other script.
// The text is written the way annotations write it (see drawLines), so it can be searched and copied, and the form can
// be flattened.
import {
  PDFContentStream, PDFDict, PDFDocument, PDFDropdown, PDFField, PDFForm, PDFName, PDFOptionList, PDFRawStream, PDFRef, PDFStream, PDFTextField,
  StandardFonts, TextAlignment, decodePDFRawStream,
} from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { redrawField } from './forms';
import { drawLines, type Built, type Env } from './pdfAnnots';
import { isLatin } from './textImage';
import { EmbeddedFonts, bidiLevels, getTextShaper, loadShapingFonts } from './unicodeText';

const n = PDFName.of;
const num = (x: number) => (Math.round(x * 1000) / 1000).toString();

/** The lines a field shows, and which of them are chosen in a list. */
function shown(field: PDFField): { lines: string[]; chosen?: Set<number> } | null {
  if (field instanceof PDFTextField) return { lines: (field.getText() ?? '').split(/\r\n?|\n/) };
  if (field instanceof PDFDropdown || field instanceof PDFOptionList) {
    const values = field.acroField.getValues().map((v) => v.decodeText());
    const options = field.acroField.getOptions().map((o) => ({ value: o.value.decodeText(), label: (o.display ?? o.value).decodeText() }));
    if (field instanceof PDFOptionList)
      return { lines: options.map((o) => o.label), chosen: new Set(options.flatMap((o, i) => (values.includes(o.value) ? [i] : []))) };
    return { lines: values.slice(0, 1).map((v) => options.find((o) => o.value === v)?.label ?? v) };
  }
  return null;
}

/** The field shows text that the built-in font can't draw. */
export const needsShaping = (field: PDFField) => !!shown(field)?.lines.some((l) => !isLatin(l));

/** Draws the values of `fields` into their boxes. Returns the names of those that couldn't be drawn. */
export async function drawFieldTexts(doc: PDFDocument, fields: PDFField[]): Promise<string[]> {
  if (!fields.length) return [];
  const form = doc.getForm();
  const helv = await doc.embedFont(StandardFonts.Helvetica);
  const shaping = await loadShapingFonts(await getTextShaper(), fields.flatMap((f) => shown(f)?.lines ?? []));
  const fonts = new EmbeddedFonts(doc.context);
  const env = { doc, helv, helvBold: helv, helvItalic: helv, helvBoldItalic: helv, shaping, fonts, pictures: new Map() };
  const failed: string[] = [];
  for (const field of fields) {
    try {
      await drawField(env, form, field);
    } catch (e) {
      console.warn(`PDF Studio: the value of ${field.getName()} could not be drawn.`, e);
      failed.push(field.getName());
    }
  }
  fonts.finish();
  return failed;
}

async function drawField(env: Omit<Env, 'vp'>, form: PDFForm, field: PDFField) {
  const { lines, chosen } = shown(field)!;
  // pdf-lib draws the empty box: its background and border
  const { dict } = field.acroField;
  const kept = ['V', 'I', 'Opt', 'RV'].map((k) => [n(k), dict.get(n(k))] as const);
  try {
    for (const [k] of kept) dict.delete(k);
    if (field instanceof PDFOptionList) dict.set(n('Opt'), env.doc.context.obj([]));
    redrawField(form, field, env.helv);
  } finally {
    for (const [k, v] of kept) { if (v) dict.set(k, v); else dict.delete(k); }
  }
  const style = /([\d.]+)\s+Tf/.exec(appearance(form, field) ?? '');
  for (const widget of field.acroField.getWidgets()) {
    const size = Number(/([\d.]+)\s+Tf/.exec(widget.getDefaultAppearance() ?? '')?.[1] ?? style?.[1] ?? 0);
    const color = textColor(widget.getDefaultAppearance() ?? appearance(form, field) ?? '');
    const { width, height } = widget.getRectangle();
    const turn = (((widget.getAppearanceCharacteristics()?.getRotation() ?? 0) % 360) + 360) % 360;
    const [w, h] = turn % 180 ? [height, width] : [width, height];
    const border = widget.getBorderStyle()?.getWidth() ?? 1;
    const content = await layOut(env, field, lines, chosen, { w, h, pad: border + 1.5, size, color });

    const look = widget.getAppearances()?.normal;
    const stream = look instanceof PDFStream ? look : look instanceof PDFRef ? env.doc.context.lookup(look, PDFStream) : undefined;
    if (!stream) throw new Error('no appearance');
    const box = stream instanceof PDFContentStream ? stream.getContentsString() : latin1(decodePDFRawStream(stream as PDFRawStream).decode());
    const matrix = { 0: '1 0 0 1 0 0', 90: `0 1 -1 0 ${num(width)} 0`, 180: `-1 0 0 -1 ${num(width)} ${num(height)}`, 270: `0 -1 1 0 0 ${num(height)}` }[turn] ?? '1 0 0 1 0 0';
    const inside = `${num(border)} ${num(border)} ${num(Math.max(0, w - 2 * border))} ${num(Math.max(0, h - 2 * border))} re W n`;
    const made = env.doc.context.flateStream(`q\n${box}\nQ\n/Tx BMC\nq ${matrix} cm ${inside}\n${content.content.join('\n')}\nQ\nEMC`, {
      Type: 'XObject', Subtype: 'Form', BBox: [0, 0, width, height],
      Resources: { Font: content.resources.Font, XObject: content.resources.XObject } as never,
    });
    widget.setNormalAppearance(env.doc.context.register(made));
    if (look instanceof PDFRef) env.doc.context.delete(look);
  }
}

interface Space { w: number; h: number; pad: number; size: number; color: string }

async function layOut(env: Omit<Env, 'vp'>, field: PDFField, lines: string[], chosen: Set<number> | undefined, space: Space): Promise<Built> {
  const { w, h, pad, color } = space;
  // the box's own coordinates, from its top left corner
  const vp = { convertToPdfPoint: (x: number, y: number) => [x, h - y] } as unknown as PageViewport;
  const built = (): Built => ({ content: [], points: [], resources: { ExtGState: {}, Font: {}, XObject: {} } });
  const room = Math.max(1, w - 2 * pad);
  const multiline = field instanceof PDFTextField && field.isMultiline();

  // widths grow with the size, so each piece of text is measured once
  const trial: Env = { ...env, vp, pictures: new Map() };
  const widths = new Map<string, number>();
  const width = async (text: string) => {
    let x = widths.get(text);
    if (x === undefined) widths.set(text, x = text ? (await drawLines(trial, built(), [[{ text, color }]], { x: 0, y: 0 }, 10)).w / 10 : 0);
    return x;
  };
  const wrap = async (size: number) => {
    const out: string[] = [];
    for (const line of lines) {
      let current = '';
      for (const word of line.split(/(?<=\s)/)) {
        if (current && await width((current + word).trimEnd()) * size > room) { out.push(current.trimEnd()); current = ''; }
        current += word;
      }
      out.push(current.trimEnd());
    }
    return out;
  };

  let { size } = space;
  let rows = multiline ? lines : field instanceof PDFTextField ? [lines.join(' ')] : lines;
  if (multiline) {
    const fits = async (s: number) => (rows = await wrap(s)).length * s * 1.15 <= h - 2 * pad;
    if (size) await fits(size);
    else for (size = 12; !(await fits(size)) && size > 4;) size -= 1;
  } else if (!size) {
    size = field instanceof PDFOptionList ? 12 : Math.max(4, (h - 2) / 1.3);
    const widest = Math.max(...await Promise.all(rows.map(width)), 0.01);
    size = Math.max(4, Math.min(size, room / widest));
  }
  for (const p of trial.pictures.values()) env.doc.context.delete((await p).ref);

  const explicit = field.acroField.getInheritableAttribute(n('Q')) !== undefined;
  const align = field instanceof PDFTextField ? field.getAlignment() : TextAlignment.Left;
  const list = field instanceof PDFOptionList;
  const top = multiline || list ? pad : (h - size * 1.15) / 2;
  const out = built();
  for (const [i, text] of rows.entries()) {
    const y = top + i * size * 1.15;
    if (y > h) break;
    if (chosen?.has(i)) out.content.push(`0.6 0.757 0.855 rg ${num(pad - 1)} ${num(h - y - size * 1.15)} ${num(w - 2 * pad + 2)} ${num(size * 1.15)} re f`);
    if (!text) continue;
    const spare = room - await width(text) * size;
    // a right-to-left line starts at the right, unless the form says otherwise
    const rtl = !explicit && bidiLevels(Array.from(text, (c) => c.codePointAt(0)!)).base === 1;
    const x = pad + Math.max(0, align === TextAlignment.Center ? spare / 2 : align === TextAlignment.Right || rtl ? spare : 0);
    await drawLines({ ...env, vp }, out, [[{ text, color }]], { x, y }, size);
  }
  return out;
}

function appearance(form: PDFForm, field: PDFField): string | undefined {
  const da = field.acroField.getInheritableAttribute(n('DA')) ?? form.acroForm.dict.get(n('DA'));
  const text = da instanceof PDFRef ? form.doc.context.lookup(da) : da;
  return (text as { decodeText?: () => string } | undefined)?.decodeText?.();
}

/** The colour a /DA sets, as #rrggbb. */
function textColor(da: string): string {
  const m = /((?:[\d.]+\s+){1,4})(rg|g|k)\b/.exec(da);
  const v = m ? m[1].trim().split(/\s+/).map(Number) : [0];
  const rgb = m?.[2] === 'k' && v.length === 4 ? v.slice(0, 3).map((c) => (1 - c) * (1 - v[3])) : v.length === 3 ? v : [v[0], v[0], v[0]];
  return '#' + rgb.map((c) => Math.round(Math.min(1, Math.max(0, c)) * 255).toString(16).padStart(2, '0')).join('');
}

const latin1 = (b: Uint8Array) => Array.from(b, (c) => String.fromCharCode(c)).join('');

/** Fields with a value but no drawing of it: older copies left that to the reader. */
export function undrawn(form: PDFForm): PDFField[] {
  return form.getFields().filter((f) => needsShaping(f) && (form.acroForm.dict.get(n('NeedAppearances'))?.toString() === 'true'
    || f.acroField.getWidgets().some((w) => !(w.dict.lookup(n('AP')) instanceof PDFDict))));
}
