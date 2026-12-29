import { PDFDict, PDFDocument, PDFName, PDFNumber, StandardFonts, degrees } from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { describe, expect, it } from 'vitest';
import { addField, changeField, copyField, nearbyLabel, removeField, snapBox } from '../../../web/src/sdk/formBuilder';
import type { FieldChange, FormBuilderError, NewField } from '../../../web/src/sdk/formBuilder';
import { exportPdf } from '../../../web/src/sdk/export';
import { readPageInteractive, valuesInDocument } from '../../../web/src/sdk/forms';
import { createSamplePdf } from '../../../web/src/sdk/pdf';

async function open(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  return pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
}
async function read(bytes: Uint8Array, page = 0) {
  const pdf = await open(bytes);
  const p = await pdf.getPage(page + 1);
  const vp = p.getViewport({ scale: 1 }) as unknown as PageViewport;
  const { widgets } = await readPageInteractive(pdf as never, p as never, page, vp);
  return { widgets, vp, pdf };
}
const blank = async (rotate = 0, crop = false) => {
  const doc = await PDFDocument.create();
  const page = doc.addPage([400, 300]);
  page.setRotation(degrees(rotate));
  if (crop) page.setCropBox(50, 40, 300, 200);
  return doc.save();
};
const rect = { x: 40, y: 60, w: 120, h: 22 };
/** Adds fields one after the other to an empty page. */
async function build(...fields: Partial<NewField>[]) {
  let bytes = await blank();
  const ids: string[] = [], names: string[] = [];
  for (const [i, f] of fields.entries()) {
    const { vp } = await read(bytes);
    const r = await addField(bytes, { page: 0, rect: { ...rect, y: 20 + i * 30 }, type: 'text', name: 'field', ...f }, vp);
    bytes = r.bytes; ids.push(r.id); names.push(r.name);
  }
  return { bytes, ids, names };
}
const fields = async (bytes: Uint8Array) => (await PDFDocument.load(bytes)).getForm();
const failure = (p: Promise<unknown>) => p.then(() => 'none', (e: FormBuilderError) => e.code ?? String(e));
const change = async (bytes: Uint8Array, id: string, c: FieldChange) => changeField(bytes, id, c, (await read(bytes)).vp);

describe('adding fields', () => {
  it.each(['text', 'checkbox', 'radio', 'select', 'signature'] as const)('adds a %s where it was drawn', async (type) => {
    const { bytes, ids, names } = await build({ type, name: 'My field', label: 'पूरा नाम', options: ['A', 'B'], rect });
    const { widgets } = await read(bytes);
    expect(widgets).toHaveLength(1);
    expect(widgets[0]).toMatchObject({ id: ids[0], type, name: 'My field', label: 'पूरा नाम', border: true, required: false });
    for (const k of ['x', 'y', 'w', 'h'] as const) expect(widgets[0].rect[k]).toBeCloseTo(rect[k], 1);
    expect(names).toEqual(['My field']);
  });

  it.each([[90, false], [180, false], [270, false], [0, true], [90, true]])('page turned by %i, cropped %s: in place and upright', async (turn, crop) => {
    const bytes = await blank(turn, crop);
    const { vp } = await read(bytes);
    const r = await addField(bytes, { page: 0, rect, type: 'text', name: 'a' }, vp);
    const { widgets } = await read(r.bytes);
    for (const k of ['x', 'y', 'w', 'h'] as const) expect(widgets[0].rect[k]).toBeCloseTo(rect[k], 1);
    const w = (await fields(r.bytes)).getTextField('a').acroField.getWidgets()[0];
    expect(w.getAppearanceCharacteristics()!.getRotation()).toBe(turn);
  });

  it('gives a used name a number, also when it is the name of a group', async () => {
    const { bytes, names } = await build({ name: 'Name' }, { name: 'Name' }, { name: 'Name', type: 'checkbox' }, { name: 'a.b' });
    expect(names).toEqual(['Name', 'Name 2', 'Name 3', 'a b']);
    const sample = await createSamplePdf();
    const { vp } = await read(sample, 3);
    expect((await addField(sample, { page: 3, rect, type: 'text', name: 'applicant' }, vp)).name).toBe('applicant 2');
    expect((await read(bytes)).widgets).toHaveLength(4);
  });

  it('puts radio buttons in one group and keeps their values apart', async () => {
    const { bytes } = await build({ type: 'radio', name: 'Mode', value: 'Online' }, { type: 'radio', name: 'x', group: 'Mode', value: 'Class room' }, { type: 'radio', name: 'x', group: 'Mode', value: 'Online' });
    const { widgets } = await read(bytes);
    expect(widgets.map((w) => [w.name, w.exportValue])).toEqual([['Mode', 'Online'], ['Mode', 'Class room'], ['Mode', 'Online 2']]);
    const on = (await fields(bytes)).getRadioGroup('Mode').acroField.getWidgets().map((w) => w.getOnValue());
    expect(on).toEqual([PDFName.of('Online'), PDFName.of('Class room'), PDFName.of('Online 2')]);
  });

  it('radio values in any script survive filling in', async () => {
    const { bytes } = await build({ type: 'radio', name: 'm', value: 'हाँ' }, { type: 'radio', name: 'm', group: 'm', value: 'لا' }, { type: 'radio', name: 'm', group: 'm', value: 'Off' });
    expect((await read(bytes)).widgets.map((w) => w.exportValue)).toEqual(['हाँ', 'لا', 'Off']);
    const out = await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { m: 'لا' } });
    expect(out.warnings).toEqual([]);
    expect((await read(out.bytes)).widgets[0].initial).toBe('لا');
  });

  it('names its font so that other readers can fill the field', async () => {
    const { bytes } = await build({ name: 'a' }, { name: 'b', type: 'select', options: ['x'] });
    const form = await fields(bytes);
    expect(form.acroForm.dict.lookup(PDFName.of('DR'), PDFDict).lookup(PDFName.of('Font'), PDFDict).has(PDFName.of('Helv'))).toBe(true);
    for (const f of form.getFields()) expect(f.acroField.getDefaultAppearance()).toBe('/Helv 0 Tf 0 g');
  });

  it('writes a field and its box as one object, except for groups of buttons', async () => {
    const { bytes } = await build({ name: 'a' }, { type: 'checkbox', name: 'b' }, { type: 'select', name: 'c', options: ['x'] }, { type: 'radio', name: 'd', value: 'A' });
    expect((await fields(bytes)).getFields().map((f) => !!f.acroField.Kids())).toEqual([false, false, false, true]);
  });

  it('text that fits its box still does after filling in', async () => {
    const { bytes } = await build({ name: 'a' });
    const out = await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { a: 'Hello' } });
    expect((await fields(out.bytes)).getTextField('a').acroField.getDefaultAppearance()).toBe('/Helv 0 Tf 0 g');
    expect((await read(out.bytes)).widgets[0].initial).toBe('Hello');
  });
});

describe('changing fields', () => {
  it('moves and resizes', async () => {
    const { bytes, ids } = await build({}, { type: 'signature', name: 's' });
    for (const id of ids) {
      const to = { x: 100, y: 200, w: 90, h: 40 };
      const { widgets } = await read((await change(bytes, id, { rect: to })).bytes);
      const w = widgets.find((x) => x.id === id)!;
      for (const k of ['x', 'y', 'w', 'h'] as const) expect(w.rect[k]).toBeCloseTo(to[k], 1);
    }
  });

  it('text settings', async () => {
    const { bytes, ids } = await build({});
    const r = await change(bytes, ids[0], { required: true, readOnly: true, multiline: true, maxLen: 20, fontSize: 9, label: 'Your name', border: false });
    expect((await read(r.bytes)).widgets[0]).toMatchObject({ required: true, readOnly: true, multiline: true, maxLen: 20, fontSize: 9, label: 'Your name', border: false });
    const back = await change(r.bytes, ids[0], { required: false, readOnly: false, multiline: false, maxLen: null, fontSize: 0, label: '', border: true });
    const w = (await read(back.bytes)).widgets[0];
    expect(w).toMatchObject({ required: false, readOnly: false, multiline: false, border: true });
    expect([w.maxLen, w.fontSize, w.label]).toEqual([undefined, undefined, undefined]);
  });

  it('dropdown options: clears a choice that is gone, keeps one that is not, refuses none', async () => {
    const { bytes, ids } = await build({ type: 'select', name: 'c', options: ['One', 'Two', 'Two', ' '] });
    expect((await read(bytes)).widgets[0].options!.map((o) => o.label)).toEqual(['One', 'Two']);
    const filled = (await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { c: 'Two' } })).bytes;
    const kept = (await read((await change(filled, ids[0], { options: ['Two', 'तीन'] })).bytes)).widgets[0];
    expect([kept.initial, kept.options!.map((o) => o.value)]).toEqual(['Two', ['Two', 'तीन']]);
    expect((await read((await change(filled, ids[0], { options: ['One'] })).bytes)).widgets[0].initial).toBe('');
    expect(await failure(change(bytes, ids[0], { options: ['  '] }))).toBe('no-options');
  });

  it('options keep the value stored behind their text', async () => {
    const doc = await PDFDocument.create();
    const page = doc.addPage([300, 300]);
    const d = doc.getForm().createDropdown('c');
    d.addToPage(page, { font: await doc.embedFont(StandardFonts.Helvetica) });
    d.acroField.setOptions([{ value: (await import('pdf-lib')).PDFString.of('IN'), display: (await import('pdf-lib')).PDFString.of('India') }]);
    const bytes = await doc.save();
    const { widgets } = await read(bytes);
    const after = await read((await change(bytes, widgets[0].id, { options: ['Oman', 'India'] })).bytes);
    expect(after.widgets[0].options).toEqual([{ value: 'Oman', label: 'Oman' }, { value: 'IN', label: 'India' }]);
  });

  it('a radio value: renames, keeps the choice, refuses a used or empty one', async () => {
    const { bytes, ids } = await build({ type: 'radio', name: 'm', value: 'A' }, { type: 'radio', name: 'm', group: 'm', value: 'B' });
    const filled = (await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { m: 'B' } })).bytes;
    const r = await change(filled, ids[1], { value: 'Beta' });
    expect((await read(r.bytes)).widgets.map((w) => [w.exportValue, w.initial])).toEqual([['A', 'Beta'], ['Beta', 'Beta']]);
    expect(await failure(change(filled, ids[1], { value: 'A' }))).toBe('value-taken');
    expect(await failure(change(filled, ids[1], { value: ' ' }))).toBe('value-empty');
  });

  it('renames within a group, into another and out of it', async () => {
    let bytes = await createSamplePdf();
    const id = async (name: string) => (await read(bytes, 3)).widgets.find((w) => w.name === name)!.id;
    bytes = (await changeField(bytes, await id('applicant.name'), { name: 'applicant.full name' })).bytes;
    bytes = (await changeField(bytes, await id('applicant.email'), { name: 'contact.mail.home' })).bytes;
    bytes = (await changeField(bytes, await id('applicant.mode'), { name: 'mode' })).bytes;
    const names = (await read(bytes, 3)).widgets.map((w) => w.name);
    expect(new Set(names)).toEqual(new Set(['applicant.full name', 'contact.mail.home', 'applicant.course', 'mode', 'applicant.comments', 'applicant.agree']));
    expect(names.filter((x) => x === 'mode')).toHaveLength(2);
    const out = await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { 'contact.mail.home': 'a@b.c', mode: 'Classroom', 'applicant.full name': 'N' } });
    expect(out.warnings).toEqual([]);
    for (const bad of ['mode', 'mode.x', 'contact', 'contact.mail']) expect(await failure(changeField(bytes, await id('applicant.agree'), { name: bad }))).toBe('name-taken');
    for (const bad of ['', '  ', 'a..b', '.a']) expect(await failure(changeField(bytes, await id('applicant.agree'), { name: bad }))).toBe('name-empty');
  });

  it('copies a field with its settings; a radio button joins the group', async () => {
    const { bytes, ids } = await build({ name: 'Name 2', label: 'L' }, { type: 'radio', name: 'm', value: 'A' }, { type: 'select', name: 'c', options: ['x', 'y'] }, { type: 'signature', name: 's' });
    const set = (await change(bytes, ids[0], { required: true, multiline: true, maxLen: 5, fontSize: 8, border: false })).bytes;
    const { vp } = await read(set);
    const text = await copyField(set, ids[0], 0, { ...rect, y: 200 }, vp);
    expect(text.name).toBe('Name');
    expect((await read(text.bytes)).widgets.at(-1)).toMatchObject({ id: text.id, label: 'L', required: true, multiline: true, maxLen: 5, fontSize: 8, border: false });
    const radio = await copyField(set, ids[1], 0, { ...rect, y: 200 }, vp);
    expect((await read(radio.bytes)).widgets.filter((w) => w.name === 'm').map((w) => w.exportValue)).toEqual(['A', 'A 2']);
    expect((await read((await copyField(set, ids[2], 0, rect, vp)).bytes)).widgets.at(-1)!.options).toHaveLength(2);
    expect((await copyField(set, ids[3], 0, rect, vp)).name).toBe('s 2');
  });
});

describe('removing fields', () => {
  it('removes the field and leaves nothing behind', async () => {
    const { bytes, ids } = await build({ name: 'a' }, { name: 'b', type: 'signature' }, { name: 'c', type: 'checkbox' });
    let left = bytes;
    for (const id of ids) left = (await removeField(left, id)).bytes;
    expect((await read(left)).widgets).toEqual([]);
    expect((await fields(left)).getFields()).toHaveLength(0);
  });

  it('one button of a group: the others keep their values and the choice', async () => {
    for (const values of [['A', 'B', 'C'], ['एक', 'दो', 'तीन']]) {
      const { bytes, ids } = await build(...values.map((value, i) => ({ type: 'radio' as const, name: 'm', value, group: i ? 'm' : undefined })));
      const filled = (await exportPdf(bytes, [], [], { annotations: 'editable', formValues: { m: values[2] } })).bytes;
      const r = await removeField(filled, ids[0]);
      expect((await read(r.bytes)).widgets.map((w) => [w.exportValue, w.initial])).toEqual([[values[1], values[2]], [values[2], values[2]]]);
      const gone = await removeField(filled, ids[2]);
      expect((await read(gone.bytes)).widgets.map((w) => w.initial)).toEqual(['', '']);
    }
  });

  it('works on the fields of an existing form, in groups', async () => {
    const sample = await createSamplePdf();
    const before = (await read(sample, 3)).widgets;
    let bytes = sample;
    for (const w of before) bytes = (await removeField(bytes, w.id)).bytes;
    expect((await read(bytes, 3)).widgets).toEqual([]);
    expect((await fields(bytes)).getFields()).toHaveLength(0);
  });

  it('a signed signature field stays as it is', async () => {
    const { bytes, ids } = await build({ name: 's', type: 'signature' });
    const doc = await PDFDocument.load(bytes);
    doc.getForm().getFields()[0].acroField.dict.set(PDFName.of('V'), doc.context.obj({ Type: 'Sig', X: PDFNumber.of(1) }));
    const signed = await doc.save();
    expect(await failure(removeField(signed, ids[0]))).toBe('signed');
    expect(await failure(change(signed, ids[0], { rect }))).toBe('signed');
    expect(await failure(removeField(signed, '9999R'))).toBe('not-found');
  });
});

it('values of fields the builder took away are left out, other unknown ones are not', async () => {
  const { bytes } = await build({ name: 'a' }, { type: 'radio', name: 'm', value: 'A' });
  const { pdf } = await read(bytes);
  const values = { a: '1', old: '2', m: 'A', imported: '3' };
  expect(await valuesInDocument(pdf as never, values, new Set(['a', 'old', 'm']))).toEqual({ a: '1', m: 'A', imported: '3' });
});

describe('help with drawing', () => {
  const at = (str: string, x: number, y: number, w = str.length * 6) => ({ str, rect: { x, y, w, h: 12 } });
  it('names a field after the words next to it', () => {
    const page = [at('Full', 40, 100), at('name:', 68, 100), at('Unrelated', 40, 300), at('I agree', 200, 200), at('to this', 246, 200), at('Address', 120, 400)];
    expect(nearbyLabel(page, { x: 110, y: 95, w: 100, h: 20 }, 'text')).toBe('Full name');
    expect(nearbyLabel(page, { x: 180, y: 199, w: 14, h: 14 }, 'checkbox')).toBe('I agree to this');
    expect(nearbyLabel(page, { x: 118, y: 415, w: 200, h: 60 }, 'text')).toBe('Address');
    expect(nearbyLabel(page, { x: 118, y: 600, w: 200, h: 20 }, 'text')).toBe('');
  });
  it('lines boxes up', () => {
    const others = [{ x: 100, y: 50, w: 200, h: 20 }];
    expect(snapBox({ x: 103, y: 90, w: 60, h: 20 }, others, 4)).toEqual({ x: 100, y: 90, w: 60, h: 20 });
    expect(snapBox({ x: 100, y: 90, w: 197, h: 20 }, others, 4, true)).toEqual({ x: 100, y: 90, w: 200, h: 20 });
    expect(snapBox({ x: 120, y: 90, w: 60, h: 20 }, others, 4)).toEqual({ x: 120, y: 90, w: 60, h: 20 });
  });
});
