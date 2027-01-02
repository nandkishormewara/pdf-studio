/**
 * mobile/shared/form-builder.json: small PDFs, changes made to their forms one after the other, and the fields the web
 * builder leaves after each. The iOS and Android suites run the same file, so the three builders can't drift apart.
 *
 * After an intended change of the builder: UPDATE_FIXTURES=1 npx vitest run test/form-builder-fixtures.test.ts
 */
import { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNumber, PDFString, StandardFonts, degrees } from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';
import { addField, changeField, copyField, nearbyLabel, removeField, snapBox } from '../../../web/src/sdk/formBuilder';
import type { BuildResult, FieldChange, FormBuilderError, NewField, NewFieldType } from '../../../web/src/sdk/formBuilder';
import type { CalcOp, FieldRules } from '../../../web/src/sdk/formRules';
import { readPageInteractive } from '../../../web/src/sdk/forms';
import type { Rect } from '../../../web/src/sdk/types';

const file = join(dirname(fileURLToPath(import.meta.url)), '../../../mobile/shared/form-builder.json');
const n = PDFName.of;

/** `at` is the place of a field's box among all boxes of the document, page by page. */
type Step =
  | { add: Omit<NewField, 'page'> & { page?: number } }
  | { change: number; set: FieldChange }
  | { copy: number; rect: Rect }
  | { remove: number };

const page = async (rotate = 0, crop = false) => {
  const doc = await PDFDocument.create({ updateMetadata: false });
  const p = doc.addPage([400, 300]);
  p.setRotation(degrees(rotate));
  if (crop) p.setCropBox(50, 40, 300, 200);
  return doc.save({ useObjectStreams: false });
};

/** Fields in groups, filled in, with settings that the groups hold for them. */
const form = async () => {
  const doc = await PDFDocument.create({ updateMetadata: false });
  const p = doc.addPage([400, 500]), q = doc.addPage([400, 500]);
  const f = doc.getForm();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const box = (y: number, w = 150, h = 20) => ({ x: 40, y, width: w, height: h, font });
  const name = f.createTextField('applicant.name'); name.addToPage(p, box(450)); name.setText('Asha Rao');
  const mail = f.createTextField('applicant.email'); mail.addToPage(p, box(420));
  const pin = f.createTextField('applicant.pin'); pin.setMaxLength(6); pin.enableCombing(); pin.addToPage(p, box(390)); pin.setText('1234');
  const country = f.createDropdown('applicant.country'); country.addToPage(p, box(360));
  country.acroField.setOptions([{ value: PDFString.of('IN'), display: PDFString.of('India') }, { value: PDFString.of('OM'), display: PDFString.of('Oman') }]);
  country.select('OM');
  const mode = f.createRadioGroup('applicant.mode');
  for (const [i, v] of ['Online', 'Classroom', 'Both'].entries()) mode.addOptionToPage(v, p, { x: 40 + i * 60, y: 330, width: 14, height: 14 });
  mode.select('Classroom');
  const agree = f.createCheckBox('agree'); agree.addToPage(p, { x: 40, y: 300, width: 14, height: 14 }); agree.check();
  const list = f.createOptionList('subjects'); list.addOptions(['Maths', 'Physics', 'Art']); list.addToPage(p, { ...box(230, 150, 60) }); list.select('Physics');
  // one field shown twice, on two pages
  const again = f.createTextField('again'); again.addToPage(p, box(200)); again.addToPage(q, box(450)); again.setText('Both');
  // what the group says counts for the field
  const group = f.getTextField('applicant.email').acroField.getParent()!;
  for (const key of ['DA', 'Q', 'Ff']) mail.acroField.dict.delete(n(key));
  for (const w of mail.acroField.getWidgets()) w.dict.delete(n('DA'));
  group.dict.set(n('DA'), PDFString.of('/Helv 9 Tf 0 0 1 rg'));
  group.dict.set(n('Ff'), PDFNumber.of(2));
  f.updateFieldAppearances(font);
  for (const [i, signed] of [true, false].entries()) {
    const ref = doc.context.register(doc.context.obj({ Type: 'Annot', Subtype: 'Widget', FT: 'Sig', F: 4, T: PDFHexString.fromText(signed ? 'signed' : 'sign'), Rect: [40, 140 - i * 60, 200, 180 - i * 60], P: p.ref, ...(signed ? { V: { Type: 'Sig', Filter: 'Adobe.PPKLite' } } : {}) }));
    f.acroForm.addField(ref);
    p.node.addAnnot(ref);
  }
  return doc.save({ useObjectStreams: false, updateFieldAppearances: false });
};

/** Rules written by other programs, one of them on the box instead of the field, and scripts that are not understood. */
const scripted = async () => {
  const doc = await PDFDocument.create({ updateMetadata: false });
  const p = doc.addPage([400, 400]);
  const f = doc.getForm();
  const js = (code: string) => ({ S: 'JavaScript', JS: PDFString.of(code.replace(/[()\\]/g, '\\$&')) });
  const fields = ['own', 'price', 'qty', 'amount', 'twice'].map((name, i) => {
    const t = f.createTextField(name);
    t.addToPage(p, { x: 40, y: 350 - i * 30, width: 150, height: 20 });
    if (name === 'twice') t.addToPage(p, { x: 200, y: 350 - i * 30, width: 150, height: 20 });
    return t;
  });
  const [own, price, , amount, twice] = fields.map((t) => t.acroField.dict);
  own.set(n('AA'), doc.context.obj({ C: js('event.value = "(" + getField("price").value + ")";'), F: js('mine()') }));
  price.set(n('AA'), doc.context.obj({ K: js('AFNumber_Keystroke(2, 0, 0, 0, "$", true);'), F: js('AFNumber_Format(2, 0, 0, 0, "$", true);') }));
  const code = doc.context.register(doc.context.flateStream('AFSimple_Calculate("PRD", new Array ("price", "qty"));'));
  amount.set(n('AA'), doc.context.register(doc.context.obj({ C: doc.context.register(doc.context.obj({ S: 'JavaScript', JS: code })) })));
  twice.lookup(n('Kids'), PDFArray).lookup(1, PDFDict).set(n('AA'), doc.context.obj({ V: js('AFRange_Validate(true, 1, true, 5);') }));
  f.acroForm.dict.set(n('CO'), doc.context.obj([fields[3].ref, fields[0].ref]));
  return doc.save({ useObjectStreams: false });
};

const rect = { x: 40, y: 60, w: 120, h: 22 };
const at = (y: number, w = 14, h = 14) => ({ x: 40, y, w, h });
const text = (name: string, y = 60, more: Partial<NewField> = {}): Step => ({ add: { type: 'text', name, rect: { ...rect, y }, ...more } });
const radio = (value: string | undefined, y: number, group?: string): Step => ({ add: { type: 'radio', name: 'Mode', rect: at(y), value, group } });

const two: FieldRules = { format: { kind: 'number', decimals: 2 } };
const rules = (change: number, r: FieldRules): Step => ({ change, set: { rules: r } });
const calc = (change: number, op: CalcOp, ...names: string[]) => rules(change, { ...two, calc: { op, fields: names } });
const named = (change: number, name: string): Step => ({ change, set: { name } });

const CASES: { name: string; source: string; steps: Step[] }[] = [
  { name: 'one of each', source: 'plain', steps: [
    text('Full name', 20, { label: 'पूरा नाम' }), { add: { type: 'checkbox', name: 'I agree', label: ' I agree ', rect: at(50) } }, radio('Online', 80), radio('Class room', 100, 'Mode'),
    { add: { type: 'select', name: 'Country', rect: { ...rect, y: 130 }, options: ['India', 'Oman', 'India', ' ', 'भारत'] } }, { add: { type: 'signature', name: 'Sign here', rect: { x: 200, y: 200, w: 150, h: 48 } } },
  ] },
  ...['turned 90', 'turned 180', 'turned 270', 'cropped', 'turned 90 and cropped'].map((source) => ({ name: `a page ${source}`, source, steps: [
    text('a'), { add: { type: 'signature', name: 's', rect: { x: 20, y: 100, w: 60, h: 30 } } }, { change: 0, set: { rect: { x: 10, y: 12, w: 70, h: 30 } } },
  ] as Step[] })),
  { name: 'used and unusual names', source: 'plain', steps: [
    text('Name'), text('Name'), { add: { type: 'checkbox', name: 'Name', rect: at(90) } }, text('a.b'), text('  '), text('  two   spaces '), text('field'),
    { add: { type: 'radio', name: 'x', group: 'Name', rect: at(90) } }, { add: { type: 'select', name: 'x', options: [' '], rect } },
  ] },
  { name: 'radio values', source: 'plain', steps: [
    radio(undefined, 20), radio(undefined, 40, 'Mode'), radio('Option 1', 60, 'Mode'), { change: 1, set: { value: 'हाँ' } }, { change: 0, set: { value: 'Off' } }, { change: 2, set: { value: 'हाँ' } }, { change: 2, set: { value: ' ' } },
    { remove: 1 }, { change: 0, set: { value: 'On' } }, { remove: 0 }, { remove: 0 }, radio('A', 20), { change: 0, set: { value: 'x#y/(z)' } },
  ] },
  { name: 'settings', source: 'plain', steps: [
    text('a'), { change: 0, set: { required: true, readOnly: true, multiline: true, maxLen: 20, fontSize: 9, label: 'Your name', border: false } }, { change: 0, set: { fontSize: 10.5 } }, { change: 0, set: { required: false, readOnly: false, multiline: false, maxLen: null, fontSize: 0, label: '', border: true } },
    { change: 0, set: { rect: { x: 100, y: 200, w: 2, h: 3 } } }, { add: { type: 'checkbox', name: 'c', rect: at(90) } }, { change: 1, set: { rect: at(80, 20, 20), border: false, required: true, multiline: true, options: ['x'], value: 'y' } }, { change: 9, set: { required: true } },
  ] },
  { name: 'options of a dropdown', source: 'plain', steps: [
    { add: { type: 'select', name: 'c', rect, options: ['One', 'Two'] } }, { change: 0, set: { options: ['Two', 'तीन', 'Two'] } }, { change: 0, set: { options: [' ', ''] } }, { change: 0, set: { fontSize: 8 } },
  ] },
  { name: 'copies', source: 'plain', steps: [
    text('Name 2', 20, { label: 'L' }), { change: 0, set: { required: true, multiline: true, maxLen: 5, fontSize: 8, border: false } }, { copy: 0, rect: { ...rect, y: 200 } }, { copy: 0, rect: { ...rect, y: 220 } },
    radio('A', 50), { copy: 3, rect: at(70) }, { copy: 4, rect: at(90) }, { add: { type: 'select', name: 'c', rect: { ...rect, y: 110 }, options: ['x', 'y'] } }, { copy: 6, rect: { ...rect, y: 140 } }, { add: { type: 'signature', name: 's', rect } }, { copy: 8, rect },
  ] },
  { name: 'a filled form: options and values', source: 'form', steps: [
    { change: 3, set: { options: ['Qatar', 'Oman'] } }, { change: 3, set: { options: ['Qatar', 'India'] } }, { change: 5, set: { value: 'Campus' } }, { remove: 4 }, { change: 4, set: { value: 'Online' } }, { change: 5, set: { value: 'Both ways' } }, { remove: 4 },
    { change: 6, set: { options: ['Physics', 'Music'] } }, { change: 6, set: { options: ['Music'], fontSize: 7 } },
  ] },
  { name: 'a filled form: names', source: 'form', steps: [
    { change: 0, set: { name: 'applicant.full name' } }, { change: 1, set: { name: 'contact.mail.home' } }, { change: 4, set: { name: ' mode ' } }, { change: 2, set: { name: 'contact.pin' } }, { change: 7, set: { name: 'applicant.agree' } },
    ...['mode', 'mode.x', 'contact', 'contact.mail', '', '  ', 'a..b', '.a'].map((name): Step => ({ change: 7, set: { name } })), { change: 7, set: { name: 'applicant.agree' } }, text('applicant'),
  ] },
  { name: 'a filled form: settings', source: 'form', steps: [
    { change: 2, set: { maxLen: null } }, { change: 2, set: { maxLen: 3 } }, { change: 1, set: { fontSize: 12 } }, { change: 1, set: { required: false, border: true } }, { change: 0, set: { rect: { x: 60, y: 20, w: 100, h: 40 }, multiline: true } }, { change: 7, set: { border: false } }, { change: 9, set: { label: 'Twice', readOnly: true } },
  ] },
  { name: 'a filled form: removing and copying', source: 'form', steps: [
    { copy: 3, rect }, { copy: 8, rect }, { copy: 2, rect }, { remove: 9 }, { remove: 9 }, { change: 9, set: { label: 'x' } }, { remove: 10 }, { remove: 7 }, { remove: 0 }, { remove: 0 }, { remove: 0 }, { remove: 0 }, { remove: 0 }, { remove: 0 }, { remove: 0 },
  ] },
];

CASES.push(
  { name: 'rules', source: 'plain', steps: [
    text('a'), rules(0, { ...two, min: 0, max: 5.5 }), rules(0, { min: 2, max: 1 }), rules(0, { format: { kind: 'date', pattern: 'dd/mm/yyyy' } }), rules(0, { format: { kind: 'number', decimals: 0, comma: true }, max: 9 }), rules(0, {}),
    { change: 0, set: { rules: { ...two, min: 1 }, required: true, name: 'b.c' } }, { add: { type: 'checkbox', name: 'c', rect: at(90) } }, rules(1, two),
  ] },
  { name: 'calculations follow their fields', source: 'plain', steps: [
    text('total'), text('sub'), text('a'), text('b'), calc(0, 'SUM', 'sub', 'b'), calc(1, 'SUM', 'a'), calc(1, 'SUM', 'total'), calc(1, 'MAX', 'sub'), named(3, 'extra.राशि'), named(0, 'sum.total'), { copy: 1, rect: { ...rect, y: 200 } }, { remove: 3 }, { remove: 1 }, calc(1, 'SUM', 'gone'), rules(0, two), rules(1, {}),
  ] },
  { name: 'a group in a calculation', source: 'plain', steps: [
    text('t'), text('x'), text('y'), named(1, 'row.1'), named(2, 'row.2'), calc(0, 'SUM', 'row'), named(1, 'row.first'), named(1, 'other'), { remove: 2 }, { remove: 1 },
  ] },
  { name: 'scripts of other programs', source: 'scripts', steps: [
    rules(1, { format: { kind: 'number', decimals: 3 } }), rules(0, { min: 3 }), rules(0, two), calc(1, 'SUM', 'qty'), rules(4, { min: 1, max: 6 }), named(2, 'count'), { copy: 3, rect }, { copy: 0, rect: { ...rect, y: 90 } }, calc(0, 'SUM', 'count'), { remove: 2 }, rules(4, {}), { remove: 3 },
  ] },
);

const word = (str: string, x: number, y: number, w = str.length * 6, h = 12) => ({ str, rect: { x, y, w, h } });
const WORDS = [word('Full', 40, 100), word('name:', 68, 100), word('Unrelated', 40, 300), word('I agree', 200, 200), word('to this', 246, 200), word('Address', 120, 400), word('पता', 40, 500), word('*', 60, 500), word('Date of', 300, 100), word('birth __', 345, 101), word(`${'long '.repeat(14)}`, 40, 700, 100)];
const LABELS: [Rect, NewFieldType][] = [
  [{ x: 110, y: 95, w: 100, h: 20 }, 'text'], [{ x: 180, y: 199, w: 14, h: 14 }, 'checkbox'], [{ x: 180, y: 199, w: 14, h: 14 }, 'text'], [{ x: 300, y: 199, w: 14, h: 14 }, 'radio'], [{ x: 118, y: 415, w: 200, h: 60 }, 'text'], [{ x: 118, y: 600, w: 200, h: 20 }, 'text'],
  [{ x: 90, y: 495, w: 100, h: 20 }, 'select'], [{ x: 400, y: 95, w: 100, h: 60 }, 'signature'], [{ x: 220, y: 95, w: 60, h: 20 }, 'text'], [{ x: 150, y: 695, w: 60, h: 20 }, 'text'], [{ x: 110, y: 130, w: 100, h: 60 }, 'text'],
];
const SNAPS: [Rect, Rect[], number, boolean][] = [
  [{ x: 103, y: 90, w: 60, h: 20 }, [{ x: 100, y: 50, w: 200, h: 20 }], 4, false], [{ x: 100, y: 90, w: 197, h: 20 }, [{ x: 100, y: 50, w: 200, h: 20 }], 4, true], [{ x: 120, y: 90, w: 60, h: 20 }, [{ x: 100, y: 50, w: 200, h: 20 }], 4, false],
  [{ x: 238, y: 48, w: 60, h: 20 }, [{ x: 100, y: 50, w: 200, h: 20 }, { x: 100, y: 70, w: 199, h: 20 }], 4, false], [{ x: 98, y: 48, w: 3, h: 4 }, [{ x: 98, y: 50, w: 2, h: 1 }], 4, true], [{ x: 98, y: 48, w: 30, h: 40 }, [], 4, false],
];

async function open(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const pdf = await pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
  const pages = [];
  for (let i = 0; i < pdf.numPages; i++) {
    const p = await pdf.getPage(i + 1);
    const vp = p.getViewport({ scale: 1 }) as unknown as PageViewport;
    pages.push({ vp, widgets: (await readPageInteractive(pdf as never, p as never, i, vp)).widgets });
  }
  return pages;
}

/** The rules as they are in the file, letter by letter. */
function scriptsOf(...dicts: (PDFDict | PDFDict[])[]) {
  const out: Record<string, string> = {};
  for (const d of dicts.flat()) for (const key of ['K', 'F', 'V', 'C']) {
    const js = (d.lookup(n('AA')) as PDFDict | undefined)?.lookupMaybe(n(key), PDFDict)?.lookup(n('JS'));
    if (js instanceof PDFString || js instanceof PDFHexString) out[key] ??= js.decodeText();
  }
  return Object.keys(out).length ? out : undefined;
}

/** The names of the fields that are calculated, in the order the file gives. */
async function order(bytes: Uint8Array) {
  const form = (await PDFDocument.load(bytes)).getForm();
  const names = new Map(form.getFields().map((f) => [f.ref, f.getName()]));
  return form.acroForm.dict.lookupMaybe(n('CO'), PDFArray)?.asArray().map((r) => names.get(r as never) ?? '?');
}

const round = (v: number) => Math.round(v * 10) / 10;

/** Every field box, without what is as usual. */
async function fields(bytes: Uint8Array) {
  const doc = await PDFDocument.load(bytes);
  const own = new Map(doc.getForm().getFields().map((f) => [f.getName(), f.acroField]));
  return (await open(bytes)).flatMap((p) => p.widgets).map((w) => {
    const acro = own.get(w.name)!;
    const box = doc.context.lookup([...doc.context.enumerateIndirectObjects()].find(([r]) => `${r.objectNumber}R` === w.id)![0], PDFDict);
    const states = box.lookupMaybe(n('AP'), PDFDict)?.lookup(n('N'));
    const button = w.type === 'checkbox' || w.type === 'radio';
    const all = {
      page: w.page, type: w.type, name: w.name, rect: [w.rect.x, w.rect.y, w.rect.w, w.rect.h].map(round), label: w.label, required: w.required, readOnly: w.readOnly, border: w.border, multiline: w.multiline,
      maxLen: w.maxLen, comb: w.comb, fontSize: w.type === 'signature' || button ? undefined : w.fontSize, options: w.options?.map((o) => (o.value === o.label ? o.label : [o.value, o.label])),
      value: w.type === 'radio' ? w.exportValue : undefined, filled: Array.isArray(w.initial) ? w.initial.join('|') : w.initial, signed: acro.dict.has(n('V')) && w.type === 'signature',
      /** the names of its drawings, and the one shown */
      states: button && states instanceof PDFDict ? states.keys().map((k) => k.decodeText()).filter((k) => k !== 'Off') : undefined,
      shown: button ? (box.lookup(n('AS')) as PDFName | undefined)?.decodeText() : undefined,
      /** the field and its box are one object */
      one: !acro.Kids(),
      rules: w.rules, ownScript: w.ownScript, scripts: w.type === 'text' ? scriptsOf(acro.dict, acro.getWidgets().map((x) => x.dict)) : undefined,
      turned: (box.lookupMaybe(n('MK'), PDFDict)?.lookup(n('R')) as PDFNumber | undefined)?.asNumber(),
    };
    return Object.fromEntries(Object.entries(all).filter(([, v]) => v !== undefined && v !== false && v !== '' && v !== 0));
  });
}

async function run(source: Uint8Array, step: Step): Promise<BuildResult> {
  const pages = await open(source);
  const box = (i: number) => pages.flatMap((p) => p.widgets)[i];
  if ('add' in step) return addField(source, { page: 0, ...step.add }, pages[step.add.page ?? 0].vp);
  if ('change' in step) { const w = box(step.change); return changeField(source, w?.id ?? '99999R', step.set, pages[w?.page ?? 0].vp); }
  if ('copy' in step) { const w = box(step.copy); return copyField(source, w.id, w.page, step.rect, pages[w.page].vp); }
  return removeField(source, box(step.remove).id);
}

it('the shared cases are what the builder does', async () => {
  const old = JSON.parse(process.env.UPDATE_FIXTURES ? 'null' : readFileSync(file, 'utf8')) as { sources: Record<string, string> } | null;
  const sources: Record<string, string> = old?.sources ?? Object.fromEntries(Object.entries({
    plain: await page(), 'turned 90': await page(90), 'turned 180': await page(180), 'turned 270': await page(270), cropped: await page(0, true), 'turned 90 and cropped': await page(90, true), form: await form(), scripts: await scripted(),
  }).map(([k, v]) => [k, Buffer.from(v).toString('base64')]));
  const cases = [];
  for (const c of CASES) {
    let bytes: Uint8Array = Uint8Array.from(Buffer.from(sources[c.source], 'base64'));
    const steps = [];
    let before = '';
    for (const step of c.steps) {
      try {
        const r = await run(bytes, step);
        bytes = r.bytes;
        const now = await fields(bytes);
        const at = (await open(bytes)).flatMap((p) => p.widgets).findIndex((w) => w.id === r.id);
        steps.push({ ...step, name: r.name, ...(at >= 0 ? { at } : {}), fields: now, order: await order(bytes) });
        before = JSON.stringify(now);
      } catch (e) {
        const { code } = e as FormBuilderError;
        if (!code) throw e;
        steps.push({ ...step, error: code });
        if (before) expect(JSON.stringify(await fields(bytes))).toBe(before);
      }
    }
    cases.push({ name: c.name, source: c.source, start: await fields(Uint8Array.from(Buffer.from(sources[c.source], 'base64'))), steps });
  }
  const out = {
    about: 'Changes to the form of a PDF and the fields they leave. Written by packages/react-viewer/test/form-builder-fixtures.test.ts, read by the iOS and Android tests. Only what is not as usual is listed for a field.',
    sources, cases, words: WORDS, labels: LABELS.map(([box, type]) => ({ box, type, label: nearbyLabel(WORDS, box, type) })),
    snaps: SNAPS.map(([box, others, tolerance, resize]) => ({ box, others, tolerance, resize, to: snapBox(box, others, tolerance, resize) })),
  };
  if (process.env.UPDATE_FIXTURES) writeFileSync(file, `${JSON.stringify(out, null, 1).replace(/\n\s+(?=[^{}[\]"]*[\d\]])/g, ' ')}\n`);
  expect(JSON.parse(JSON.stringify(out))).toEqual(JSON.parse(readFileSync(file, 'utf8')));
}, 60_000);
