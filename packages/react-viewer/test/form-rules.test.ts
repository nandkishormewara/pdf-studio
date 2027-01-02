import { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName } from 'pdf-lib';
import type { PageViewport } from 'pdfjs-dist';
import { describe, expect, it } from 'vitest';
import { addField, changeField, copyField, removeField } from '../../../web/src/sdk/formBuilder';
import type { FieldChange, FormBuilderError, NewField } from '../../../web/src/sdk/formBuilder';
import { calcOrder, calculate, checkValue, findProblems, parseNumber, readRules, tidy, writeDate, writeNumber, writeRules } from '../../../web/src/sdk/formRules';
import type { FieldRules, RuledField } from '../../../web/src/sdk/formRules';
import { readForm } from '../../../web/src/sdk/forms';

const number = (decimals = 2): FieldRules => ({ format: { kind: 'number', decimals } });
const field = (name: string, initial: RuledField['initial'] = '', more: Partial<RuledField> = {}): RuledField => ({ id: name, page: 0, name, type: 'text', initial, ...more });

describe('numbers', () => {
  it.each([['1234.5', 1234.5], [' 1,234.50 ', 1234.5], ['12,34,567', 1234567], ['-3', -3], ['−3', -3], ['.5', 0.5], ['5.', 5], ['१२३', 123], ['٣٫٥', 3.5], ['1 234', 1234],
    ['', null], ['abc', null], ['1,2', null], ['12kg', null], ['1.2.3', null], ['1e5', null], ['-', null], ['.', null], ['Infinity', null]])('%s is %s', (s, v) => expect(parseNumber(s)).toBe(v));
  it.each([['1234,5', 1234.5], ['1.234,50', 1234.5], ['1234.5', 1234.5], ['1.234.567,8', 1234567.8], ['1,2,3', null]])('with a decimal comma %s is %s', (s, v) => expect(parseNumber(s, true)).toBe(v));
  it.each([[1.005, 2, '1.01'], [2.5, 0, '3'], [-2.5, 0, '-3'], [0.1 + 0.2, 2, '0.30'], [-0.001, 2, '0.00'], [1234567.891, 2, '1234567.89'], [0, 2, '0.00'], [1e-9, 2, '0.00'], [8.345, 2, '8.35']])('%s with %i decimals is %s', (v, decimals, s) => expect(writeNumber(v, { decimals })).toBe(s));
  it('keeps a decimal comma', () => expect(tidy({ format: { kind: 'number', decimals: 2, comma: true } }, '1.234,5')).toBe('1234,50'));
});

describe('dates', () => {
  it.each([['2/1/2027', 'dd/mm/yyyy', '02/01/2027'], ['2.1.27', 'dd/mm/yyyy', '02/01/2027'], ['2027-01-02', 'dd/mm/yyyy', '02/01/2027'], ['1-2-1999', 'yyyy-mm-dd', null], ['1999-2-1', 'yyyy-mm-dd', '1999-02-01'], ['02012027', 'dd/mm/yyyy', '02/01/2027'],
    ['29/02/2028', 'dd/mm/yyyy', '29/02/2028'], ['29/02/2027', 'dd/mm/yyyy', null], ['29/02/1900', 'dd/mm/yyyy', null], ['31/04/2027', 'dd/mm/yyyy', null], ['13/12/2027', 'mm/dd/yyyy', null], ['12/13/2027', 'mm/dd/yyyy', '12/13/2027'],
    ['1/1/85', 'd/m/yy', '1/1/85'], ['tomorrow', 'dd/mm/yyyy', null], ['1/2', 'dd/mm/yyyy', null], ['١/٢/٢٠٢٧', 'dd/mm/yyyy', '01/02/2027'], ['0/1/2027', 'dd/mm/yyyy', null], ['1/1/202', 'dd/mm/yyyy', null]])('%s as %s is %s', (s, p, out) => expect(writeDate(s, p)).toBe(out));
});

describe('the scripts of a field', () => {
  const all: FieldRules[] = [number(0), { ...number(3), min: 0, max: 10.5 }, { ...number(), min: -5 }, { format: { kind: 'date', pattern: 'dd.mm.yyyy' } }, { ...number(), calc: { op: 'AVG', fields: ['a.b', 'it\'s "q" \\ new', 'राशि'] } }, { format: { kind: 'number', decimals: 1, comma: true } }];
  it.each(all)('reads back what it writes: %j', (rules) => expect(readRules(writeRules(rules))).toEqual({ rules, unknown: false }));
  it('understands what Acrobat writes', () => {
    expect(readRules({ K: 'AFNumber_Keystroke(2, 0, 0, 0, "$", true);', F: 'AFNumber_Format(2, 0, 0, 0, "$", true);', V: 'AFRange_Validate(true, 1, false, "");', C: 'AFSimple_Calculate("SUM", new Array ("Row.1", "Row.2"));' }))
      .toEqual({ rules: { ...number(), min: 1, calc: { op: 'SUM', fields: ['Row.1', 'Row.2'] } }, unknown: false });
    expect(readRules({ C: 'AFSimple_Calculate("PRD", "Qty, Price")' }).rules?.calc).toEqual({ op: 'PRD', fields: ['Qty', 'Price'] });
  });
  it.each(['event.value = 1;', 'AFNumber_Format(2, 0, 0, 0, "", true); app.alert("x");', 'AFDate_FormatEx("mmmm d, yyyy");', 'AFPercent_Format(2, 0);'])('leaves %s alone', (F) => {
    expect(readRules({ F })).toEqual({ rules: undefined, unknown: true });
    expect(writeRules({ min: 1 }, { F })).toMatchObject({ F });
  });
  it('keeps a currency sign when only the decimals change', () => {
    const F = 'AFNumber_Format(2, 0, 0, 0, "$", true);';
    expect(writeRules(number(3), { F }).F).toBe('AFNumber_Format(3, 0, 0, 0, "$", true);');
    expect(writeRules(number(2), { F }).F).toBe(F);
  });
});

describe('checking', () => {
  const r = { ...number(), min: 1, max: 9 };
  it.each([['', null], ['5', null], ['0', 'min'], ['10', 'max'], ['x', 'number']])('"%s" between 1 and 9: %s', (v, kind) => expect(checkValue({ type: 'text', rules: r }, v)).toBe(kind));
  it('required: each kind of field', () => {
    const q = { required: true };
    const fields = [field('t', ' ', q), field('c', false, { ...q, type: 'checkbox' }), field('r', '', { ...q, type: 'radio', id: 'r1' }), field('r', '', { ...q, type: 'radio', id: 'r2' }), field('l', [], { ...q, type: 'listbox' }), field('s', '', { ...q, type: 'signature' }), field('locked', '', { ...q, readOnly: true })];
    expect(findProblems(fields, {}).map((p) => [p.name, p.kind])).toEqual([['t', 'required'], ['c', 'required'], ['r', 'required'], ['l', 'required']]);
    expect(findProblems(fields, { t: 'x', c: true, r: 'A', l: ['x'] })).toEqual([]);
  });
});

describe('a field that a calculation uses', () => {
  it.each([['1,250', '1250'], ['12.50', '12.50'], ['٥', '5'], ['two', 'two'], [' ', ' ']])('"%s" is stored as "%s"', (typed, out) => {
    expect(tidy(undefined, typed, true)).toBe(out);
    expect(tidy(undefined, typed)).toBe(typed);
  });
  it('has to be a number', () => {
    const fields = [field('t', '', { rules: { calc: { op: 'SUM', fields: ['row'] } } }), field('row.1', 'two'), field('note', 'two')];
    expect(findProblems(fields, {}).map((p) => [p.name, p.kind])).toEqual([['row.1', 'number']]);
  });
});

describe('calculating', () => {
  const calc = (op: 'SUM' | 'PRD' | 'AVG' | 'MIN' | 'MAX', ...fields: string[]) => ({ rules: { ...number(), calc: { op, fields } } });
  const order = [field('total', '', calc('SUM', 'row')), field('row.1', '', calc('PRD', 'q1', 'p1')), field('row.2', '', calc('PRD', 'q2', 'p2')), ...['q1', 'p1', 'q2', 'p2'].map((x) => field(x))];
  it('works through several steps, in whatever order the fields are', () => {
    expect(calculate(order, { q1: '3', p1: '19.99', q2: '2', p2: '0.05' })).toMatchObject({ 'row.1': '59.97', 'row.2': '0.10', total: '60.07' });
    expect(calculate(order, { q1: '3', p1: '2' })).toEqual({ q1: '3', p1: '2', 'row.1': '6.00', total: '6.00' });
    expect(calculate(order, { q1: '3' })).toEqual({ q1: '3' });
  });
  it('an emptied or wrong entry empties the result', () => {
    const v = calculate(order, { q1: '3', p1: '2' });
    expect(calculate(order, { ...v, p1: '' })).toMatchObject({ 'row.1': '', total: '' });
    expect(calculate(order, { ...v, p1: 'two' })).toMatchObject({ 'row.1': '', total: '' });
  });
  it.each([['SUM', '9.00'], ['AVG', '4.50'], ['MIN', '2.00'], ['MAX', '7.00']] as const)('%s', (op, out) => expect(calculate([field('x', '', calc(op, 'a', 'b', 'c')), field('a', '2'), field('b', '7'), field('c')], { a: '2' }).x).toBe(out));
  it('changes nothing in a form that was only opened, and settles at once', () => {
    const old = [field('x', '99', calc('SUM', 'a')), field('a', '1')];
    const none = {};
    expect(calculate(old, none)).toBe(none);
    expect(calculate(old, none, new Set(['x']))).toEqual({ x: '1.00' });
    const v = calculate(old, { a: '2' });
    expect(calculate(old, v)).toBe(v);
  });
  it('gives no answer when a field is missing or needs itself', () => {
    expect(calculate([field('x', '', calc('SUM', 'a', 'gone')), field('a')], { a: '2' })).toEqual({ a: '2' });
    expect(calculate([field('x', '', calc('SUM', 'y')), field('y', '', calc('SUM', 'x', 'a')), field('a')], { a: '2' })).toEqual({ a: '2' });
    expect(calcOrder(new Map([['x', ['y']], ['y', ['x']], ['z', ['a']]]))).toEqual({ order: ['z'], loops: ['x', 'y'] });
  });
});

async function open(bytes: Uint8Array) {
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const pdf = await pdfjs.getDocument({ data: bytes.slice(), verbosity: 0 }).promise;
  const vp = (await pdf.getPage(1)).getViewport({ scale: 1 }) as unknown as PageViewport;
  return { pdf, vp, fields: await readForm(pdf as never, [vp]) };
}
async function build(names: string[], type: NewField['type'] = 'text') {
  const doc = await PDFDocument.create();
  doc.addPage([400, 400]);
  let bytes = await doc.save();
  for (const [i, name] of names.entries()) {
    const { vp } = await open(bytes);
    bytes = (await addField(bytes, { page: 0, type, name: `f${i}`, rect: { x: 20, y: 10 + i * 30, w: 100, h: 20 } }, vp)).bytes;
    bytes = await set(bytes, `f${i}`, { name });
  }
  return bytes;
}
const idOf = async (bytes: Uint8Array, name: string) => (await open(bytes)).fields.find((f) => f.name === name)!.id;
const set = async (bytes: Uint8Array, name: string, c: FieldChange) => (await changeField(bytes, await idOf(bytes, name), c)).bytes;
const rulesOf = async (bytes: Uint8Array, name: string) => (await open(bytes)).fields.find((f) => f.name === name)?.rules;
const code = (p: Promise<unknown>) => p.then(() => 'none', (e: FormBuilderError) => e.code ?? String(e));
const co = async (bytes: Uint8Array) => {
  const form = (await PDFDocument.load(bytes)).getForm();
  const names = new Map(form.getFields().map((f) => [f.ref, f.getName()]));
  return (form.acroForm.dict.lookupMaybe(PDFName.of('CO'), PDFArray)?.asArray() ?? []).map((r) => names.get(r as never));
};
const sum = (...fields: string[]): FieldChange => ({ rules: { ...number(), calc: { op: 'SUM', fields } } });

describe('the builder', () => {
  it('saves rules and changes them', async () => {
    let bytes = await set(await build(['a']), 'a', { rules: { ...number(1), min: 0, max: 5 } });
    expect(await rulesOf(bytes, 'a')).toEqual({ ...number(1), min: 0, max: 5 });
    bytes = await set(bytes, 'a', { rules: { format: { kind: 'date', pattern: 'dd/mm/yyyy' } } });
    expect(await rulesOf(bytes, 'a')).toEqual({ format: { kind: 'date', pattern: 'dd/mm/yyyy' } });
    bytes = await set(bytes, 'a', { rules: {} });
    expect(await rulesOf(bytes, 'a')).toBeUndefined();
    expect((await PDFDocument.load(bytes)).getForm().getField('a').acroField.dict.has(PDFName.of('AA'))).toBe(false);
    expect(await code(set(bytes, 'a', { rules: { min: 2, max: 1 } }))).toBe('min-max');
  });

  it('calculations follow renamed, moved and removed fields, in the right order', async () => {
    let bytes = await build(['total', 'sub', 'a', 'b']);
    bytes = await set(bytes, 'total', sum('sub', 'b'));
    bytes = await set(bytes, 'sub', sum('a'));
    expect(await co(bytes)).toEqual(['sub', 'total']);
    expect(await code(set(bytes, 'sub', sum('total')))).toBe('calc-loop');
    expect(await code(set(bytes, 'sub', sum('sub')))).toBe('calc-loop');
    bytes = await set(bytes, 'b', { name: 'extra.राशि' });
    expect((await rulesOf(bytes, 'total'))?.calc?.fields).toEqual(['sub', 'extra.राशि']);
    bytes = (await removeField(bytes, await idOf(bytes, 'extra.राशि'))).bytes;
    expect((await rulesOf(bytes, 'total'))?.calc?.fields).toEqual(['sub']);
    bytes = (await removeField(bytes, await idOf(bytes, 'sub'))).bytes;
    expect(await rulesOf(bytes, 'total')).toEqual(number());
    expect(await co(bytes)).toEqual([]);
  });

  it('a group in a calculation', async () => {
    let bytes = await set(await build(['t', 'row.1', 'row.2']), 't', sum('row'));
    bytes = await set(bytes, 'row.1', { name: 'row.first' });
    expect((await rulesOf(bytes, 't'))?.calc?.fields).toEqual(['row']);
    bytes = await set(bytes, 'row.first', { name: 'other' });
    expect((await rulesOf(bytes, 't'))?.calc?.fields).toEqual(['row', 'other']);
    bytes = (await removeField(bytes, await idOf(bytes, 'row.2'))).bytes;
    expect((await rulesOf(bytes, 't'))?.calc?.fields).toEqual(['other']);
  });

  it('a copy has the same rules', async () => {
    let bytes = await set(await build(['t', 'a']), 't', sum('a'));
    const { vp } = await open(bytes);
    bytes = (await copyField(bytes, await idOf(bytes, 't'), 0, { x: 200, y: 10, w: 100, h: 20 }, vp)).bytes;
    expect(await rulesOf(bytes, 't 2')).toEqual({ ...number(), calc: { op: 'SUM', fields: ['a'] } });
    expect(await co(bytes)).toEqual(['t', 't 2']);
  });

  it('a script of the PDF\'s own stays, and is reported', async () => {
    const doc = await PDFDocument.load(await build(['a']));
    const own = doc.getForm().getField('a').acroField.dict;
    own.set(PDFName.of('AA'), doc.context.obj({ F: { S: 'JavaScript', JS: PDFHexString.fromText('event.value = "(" + event.value + ")";') } }));
    let bytes = await doc.save();
    expect((await open(bytes)).fields[0]).toMatchObject({ ownScript: true });
    bytes = await set(bytes, 'a', { rules: { min: 3 } });
    const aa = (await PDFDocument.load(bytes)).getForm().getField('a').acroField.dict.lookup(PDFName.of('AA'), PDFDict);
    expect((aa.lookup(PDFName.of('F'), PDFDict).lookup(PDFName.of('JS')) as PDFHexString).decodeText()).toContain('event.value');
    expect(aa.has(PDFName.of('V'))).toBe(true);
  });
});
