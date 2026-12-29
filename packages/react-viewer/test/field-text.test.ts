/** Form fields filled in with text Helvetica can't write. */
import { readFileSync, writeFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { PDFDocument, PDFName, PDFString, StandardFonts, degrees } from 'pdf-lib';
import * as pdfjs from 'pdfjs-dist/legacy/build/pdf.mjs';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';
import { exportPdf } from '../../../web/src/sdk/export';
import { harfBuzzShaper } from '../../../web/src/sdk/hbShaper';
import { setTextShaper } from '../../../web/src/sdk/unicodeText';

const web = join(dirname(fileURLToPath(import.meta.url)), '../../../web');
const req = createRequire(join(web, 'noop.js'));
const fontFiles = (pkg: string, name: string) => {
  const dir = dirname(req.resolve(`@expo-google-fonts/${pkg}/package.json`));
  return { regular: join(dir, `400Regular/${name}_400Regular.ttf`), bold: join(dir, `700Bold/${name}_700Bold.ttf`), name };
};
const FONTS = {
  devanagari: fontFiles('noto-sans-devanagari', 'NotoSansDevanagari'),
  arabic: fontFiles('noto-sans-arabic', 'NotoSansArabic'),
  hebrew: fontFiles('noto-sans-hebrew', 'NotoSansHebrew'),
};

const VALUES = {
  name: 'आशा राव 2026', city: 'مدينة الكويت', notes: 'पहली पंक्ति बहुत लंबी है और अगली पंक्ति पर जाती है\nمرحبا بكم', turned: 'कक्षा', country: 'भारत', plain: 'Asha',
};

async function form() {
  const doc = await PDFDocument.create();
  const page = doc.addPage([400, 400]);
  const f = doc.getForm();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const at = (y: number, height = 24, width = 200) => ({ x: 30, y, width, height, font });
  f.createTextField('name').addToPage(page, at(350));
  f.createTextField('city').addToPage(page, at(310));
  const notes = f.createTextField('notes');
  notes.enableMultiline();
  notes.addToPage(page, at(230, 70));
  // the text fits itself to the box
  for (const d of [notes.acroField.dict, notes.acroField.getWidgets()[0].dict]) d.set(PDFName.of('DA'), PDFString.of('/Helvetica 0 Tf 0 0 1 rg'));
  f.createTextField('turned').addToPage(page, { ...at(200, 24, 120), x: 330, rotate: degrees(90) });
  const country = f.createDropdown('country');
  country.addOptions(['India', 'भारत']);
  country.addToPage(page, at(190));
  const list = f.createOptionList('list');
  list.acroField.dict.set(PDFName.of('Opt'), doc.context.obj([]));
  list.addToPage(page, at(120, 50));
  f.createTextField('plain').addToPage(page, at(80));
  return doc.save({ updateFieldAppearances: false });
}

async function text(bytes: Uint8Array) {
  const page = await (await pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise).getPage(1);
  return (await page.getTextContent()).items.map((i) => ('str' in i ? i.str + (i.hasEOL ? '\n' : '') : '')).join('');
}

describe('non-Latin form values', () => {
  beforeAll(() => setTextShaper(harfBuzzShaper(FONTS, async (path) => new Uint8Array(readFileSync(path)))));
  afterAll(() => setTextShaper(undefined));

  it('are drawn in their boxes, so the form can be flattened', async () => {
    const out = await exportPdf(await form(), [], [], { annotations: 'editable', formValues: VALUES, flattenForms: true });
    if (process.env.FIELD_TEXT_OUT) writeFileSync(process.env.FIELD_TEXT_OUT, out.bytes);
    expect(out.warnings).toEqual([]);
    expect((await PDFDocument.load(out.bytes)).getForm().getFields()).toHaveLength(0);
    const seen = await text(out.bytes);
    for (const part of ['आशा राव 2026', 'مدينة الكويت', 'पहली पंक्ति', 'مرحبا بكم', 'कक्षा', 'भारत', 'Asha']) expect(seen).toContain(part);
  });

  it('keep their value, and the reader is not asked to draw them', async () => {
    const out = await exportPdf(await form(), [], [], { annotations: 'editable', formValues: VALUES });
    expect(out.warnings).toEqual([]);
    const f = (await PDFDocument.load(out.bytes)).getForm();
    expect(f.getTextField('name').getText()).toBe(VALUES.name);
    expect(f.getTextField('notes').getText()).toBe(VALUES.notes);
    expect(f.getDropdown('country').getSelected()).toEqual(['भारत']);
    expect(f.getDropdown('country').getOptions()).toEqual(['India', 'भारत']);
    expect(f.acroForm.dict.get(PDFName.of('NeedAppearances'))).toBeUndefined();
  });

  it('left to the reader by an older copy are drawn when flattening', async () => {
    const doc = await PDFDocument.load(await form());
    doc.getForm().getTextField('name').setText('आशा');
    doc.getForm().acroForm.dict.set(PDFName.of('NeedAppearances'), doc.context.obj(true));
    const out = await exportPdf(await doc.save({ updateFieldAppearances: false }), [], [], { annotations: 'editable', flattenForms: true });
    expect(await text(out.bytes)).toContain('आशा');
  });

  it('show the chosen lines of a list', async () => {
    const doc = await PDFDocument.load(await form());
    const list = doc.getForm().getOptionList('list');
    list.acroField.dict.set(PDFName.of('Opt'), doc.context.obj([]));
    list.addOptions(['सोमवार', 'मंगलवार']);
    const out = await exportPdf(await doc.save({ updateFieldAppearances: false }), [], [], { annotations: 'editable', formValues: { list: ['मंगलवार'] }, flattenForms: true });
    expect(await text(out.bytes)).toMatch(/सोमवार[\s\S]*मंगलवार/);
  });
});
