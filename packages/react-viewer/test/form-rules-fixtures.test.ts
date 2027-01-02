/**
 * mobile/shared/form-rules.json: what the web app makes of the rules of a form (numbers, dates, scripts, limits, totals).
 * The iOS and Android suites run the same file, so a form gives the same results everywhere.
 *
 * After an intended change of the rules: UPDATE_FIXTURES=1 npx vitest run test/form-rules-fixtures.test.ts
 */
import { readFileSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';
import { calcOrder, calculate, checkValue, findProblems, parseNumber, readRules, tidy, writeDate, writeNumber, writeRules } from '../../../web/src/sdk/formRules';
import type { CalcOp, FieldRules, RuledField, RuleScripts } from '../../../web/src/sdk/formRules';

const file = join(dirname(fileURLToPath(import.meta.url)), '../../../mobile/shared/form-rules.json');

const number = (decimals = 2, more: Partial<FieldRules> = {}): FieldRules => ({ format: { kind: 'number', decimals }, ...more });
const comma = (decimals = 2): FieldRules => ({ format: { kind: 'number', decimals, comma: true } });
const date = (pattern: string): FieldRules => ({ format: { kind: 'date', pattern } });

const NUMBERS = ['1234.5', ' 1,234.50 ', '12,34,567', '1,234,567', '-3', '−3', '+4', '.5', '5.', '१२३', '٣٫٥', '٬١', '١٬٢٣٤', '۱۲', '1 234', '1\u00a0234', '1\u202f234', '', ' ', 'abc', '1,2', '12kg', '1.2.3', '1e5', '-', '.', 'Infinity', 'NaN', '0x10', '1234,5',
  '1.234,50', '1.234.567,8', '1,2,3', '1.234', '1.23', '00012', '1,234\n', '५', '１２', '1,23,456.7', '12,345,67', '999999999999999'];

const WRITTEN: [number, number, boolean?][] = [[1.005, 2], [2.5, 0], [-2.5, 0], [0.1 + 0.2, 2], [-0.001, 2], [1234567.891, 2], [0, 2], [1e-9, 2], [8.345, 2], [1.5, 6], [1234.5, 2, true], [0.000125, 5], [99.995, 2], [1e15, 2], [123456789012.345, 2], [-7, 3, true], [0.5, 0], [1 / 3, 6]];

const DATES: [string, string][] = [['2/1/2027', 'dd/mm/yyyy'], ['2.1.27', 'dd/mm/yyyy'], ['2027-01-02', 'dd/mm/yyyy'], ['1-2-1999', 'yyyy-mm-dd'], ['1999-2-1', 'yyyy-mm-dd'], ['02012027', 'dd/mm/yyyy'], ['20270102', 'yyyy-mm-dd'], ['29/02/2028', 'dd/mm/yyyy'],
  ['29/02/2027', 'dd/mm/yyyy'], ['29/02/1900', 'dd/mm/yyyy'], ['29/02/2000', 'dd/mm/yyyy'], ['31/04/2027', 'dd/mm/yyyy'], ['13/12/2027', 'mm/dd/yyyy'], ['12/13/2027', 'mm/dd/yyyy'], ['1/1/85', 'd/m/yy'], ['1/1/49', 'dd/mm/yyyy'], ['1/1/50', 'dd/mm/yyyy'], ['tomorrow', 'dd/mm/yyyy'],
  ['1/2', 'dd/mm/yyyy'], ['١/٢/٢٠٢٧', 'dd/mm/yyyy'], ['०१.०२.२०२७', 'dd.mm.yyyy'], ['0/1/2027', 'dd/mm/yyyy'], ['1/13/2027', 'dd/mm/yyyy'], ['1/1/202', 'dd/mm/yyyy'], [' 3 4 2027 ', 'dd-mm-yyyy'], ['3.4.2027.', 'dd.mm.yyyy'], ['3 - 4 - 2027', 'dd-mm-yyyy'], ['', 'dd/mm/yyyy'],
  ['123/1/2027', 'dd/mm/yyyy'], ['1/1/0000', 'dd/mm/yyyy'], ['x', 'mmmm d, yyyy'], ['2027/1/2', 'mm/dd/yyyy'], ['27-01-02', 'yy-mm-dd']];

const SCRIPTS: RuleScripts[] = [
  {}, { F: '  ' },
  { K: 'AFNumber_Keystroke(2, 0, 0, 0, "$", true);', F: 'AFNumber_Format(2, 0, 0, 0, "$", true);', V: 'AFRange_Validate(true, 1, false, "");', C: 'AFSimple_Calculate("SUM", new Array ("Row.1", "Row.2"));' },
  { F: 'AFNumber_Format(0, 2, 0, 0, "\\u20ac ", false)' }, { F: ' AFNumber_Format ( 9 , 3 ) ; ' }, { K: 'AFNumber_Keystroke(1, 1, 0, 0, "", true);' },
  { K: 'AFDate_KeystrokeEx("dd/mm/yyyy");', F: 'AFDate_FormatEx("dd/mm/yyyy");' }, { F: "AFDate_FormatEx('d.m.yy')" }, { F: 'AFDate_FormatEx("mmmm d, yyyy");' }, { F: 'AFDate_FormatEx("dd/dd/yyyy");' },
  { F: 'event.value = 1;' }, { F: 'AFNumber_Format(2, 0, 0, 0, "", true); app.alert("x");' }, { F: 'AFPercent_Format(2, 0);' }, { F: 'app.alert(1); AFNumber_Format(2, 0)' }, { K: 'event.rc = true;', F: 'AFNumber_Format(2, 1, 0, 0, "", true);' },
  { V: 'AFRange_Validate(true, 0, true, 10.5);' }, { V: 'AFRange_Validate(true, "-5", true, \'+7\')' }, { V: 'AFRange_Validate(false, 0, false, 0);' }, { V: 'AFRange_Validate(true, "", true, 1.2.3);' }, { V: 'AFRange_Validate(true, x, true, 1);' }, { V: 'check()' },
  { C: 'AFSimple_Calculate("PRD", "Qty, Price")' }, { C: "AFSimple_Calculate('avg', ['a', \"b\"])" }, { C: 'AFSimple_Calculate("SUM", new Array ("a", "a", "it\'s \\"q\\" \\\\ new", "\\u0930\\x41"));' }, { C: 'AFSimple_Calculate("SUM", new Array ("a", ""));' },
  { C: 'AFSimple_Calculate("SUM", new Array ());' }, { C: 'AFSimple_Calculate("XYZ", "a");' }, { C: 'event.value = getField("a").value;' }, { C: 'AFSimple_Calculate("SUM", "a"); app.alert(1)' }, { C: 'AFSimple_Calculate(\n "SUM",\n new Array (\n  "a" ,\n "b"\n )\n);\n' },
  { C: `AFSimple_Calculate("SUM", new Array (${Array.from({ length: 300 }, (_, i) => `"row.${i}"`).join(', ')}));` }, { F: `AFNumber_Format(2, 0, 0, 0, "${'x'.repeat(20000)}` },
];

const calc = (op: CalcOp, ...fields: string[]): FieldRules => number(2, { calc: { op, fields } });
const WRITES: [FieldRules, RuleScripts?][] = [
  [{}], [number(0)], [number(3, { min: 0, max: 10.5 })], [number(2, { min: -5 })], [{ max: 1000000 }], [{ min: 0.00001 }], [{ min: -0.00000015, max: 1.5e22 }], [date('dd.mm.yyyy')], [comma(1)], [number(99)],
  [number(2, { calc: { op: 'AVG', fields: ['a.b', 'it\'s "q" \\ new/old', 'राशि', 'tab\there'] } })], [{ calc: { op: 'SUM', fields: [] } }],
  [number(3), SCRIPTS[2]], [number(2), SCRIPTS[2]], [comma(2), SCRIPTS[2]], [{ ...number(2), min: 1, max: 4, calc: { op: 'SUM', fields: ['Row.1', 'Row.2'] } }, SCRIPTS[2]], [date('dd/mm/yyyy'), SCRIPTS[2]], [{}, SCRIPTS[2]],
  [{ min: 1 }, { F: 'event.value = 1;', C: 'mine()' }], [number(2), { F: 'event.value = 1;', K: 'x()' }], [calc('MAX', 'x'), { C: 'mine()' }],
];

const TIDY: [FieldRules | undefined, string, boolean?][] = [[undefined, '1,250', true], [undefined, '1,250'], [undefined, '12.50', true], [undefined, '٥', true], [undefined, 'two', true], [undefined, ' ', true], [undefined, '5.', true], [undefined, '1,234,567.125', true], [undefined, '.0000005', true],
  [comma(), '1.234,5'], [number(), '1,234.5'], [number(), ' '], [number(), 'x'], [number(0), '2.5'], [date('dd/mm/yyyy'), '2.1.27'], [date('dd/mm/yyyy'), 'soon'], [{ min: 1 }, '3,000', true]];

type Kind = RuledField['type'];
const between = number(2, { min: 1, max: 9 });
const CHECKS: { type?: Kind; required?: boolean; readOnly?: boolean; rules?: FieldRules; value: string; counted?: boolean }[] = [
  ...['', '5', '0', '10', 'x', '1', '9', '9.001'].map((value) => ({ rules: between, value })), { rules: date('dd/mm/yyyy'), value: '31/2/2027' }, { rules: date('dd/mm/yyyy'), value: '1/2/27' }, { rules: { max: 5 }, value: '6' }, { rules: { max: 5 }, value: 'six' },
  { value: 'two', counted: true }, { value: 'two' }, { rules: comma(), value: '1,5' }, { rules: number(), value: '1,5' },
  { required: true, value: ' ' }, { required: true, value: 'x' }, { required: true, readOnly: true, value: '' }, { type: 'checkbox', required: true, value: 'false' }, { type: 'checkbox', required: true, value: 'true' }, { type: 'radio', required: true, value: '' }, { type: 'radio', required: true, value: 'A' },
  { type: 'select', required: true, value: '' }, { type: 'listbox', required: true, value: '' }, { type: 'select', value: 'two', counted: true }, { type: 'signature', required: true, value: '' },
];

const field = (name: string, initial = '', more: Partial<RuledField> = {}): RuledField => ({ id: name, page: 0, name, type: 'text', initial, ...more });
const sum = (name: string, rules: FieldRules, initial = '') => field(name, initial, { rules });
const invoice = [sum('total', calc('SUM', 'row')), sum('row.1', calc('PRD', 'q1', 'p1')), sum('row.2', calc('PRD', 'q2', 'p2')), ...['q1', 'p1', 'q2', 'p2'].map((x) => field(x))];
type Calculation = { fields: RuledField[]; values: Record<string, string>; force?: string[] };
const CALCULATIONS: Calculation[] = [
  { fields: invoice, values: { q1: '3', p1: '19.99', q2: '2', p2: '0.05' } }, { fields: invoice, values: { q1: '3', p1: '2' } }, { fields: invoice, values: { q1: '3' } },
  { fields: invoice, values: { q1: '3', p1: '', 'row.1': '6.00', total: '6.00' } }, { fields: invoice, values: { q1: '3', p1: 'two', 'row.1': '6.00', total: '6.00' } },
  ...(['SUM', 'PRD', 'AVG', 'MIN', 'MAX'] as const).flatMap((op): Calculation[] => [
    { fields: [sum('x', calc(op, 'a', 'b', 'c')), field('a', '2'), field('b', '7'), field('c')], values: { a: '2' } }, { fields: [sum('x', calc(op, 'a', 'b')), field('a', '2'), field('b', '-7.5')], values: { b: '-7.5' } },
  ]),
  { fields: [sum('x', calc('SUM', 'a'), '99'), field('a', '1')], values: {} }, { fields: [sum('x', calc('SUM', 'a'), '99'), field('a', '1')], values: {}, force: ['x'] },
  { fields: [sum('x', calc('SUM', 'a', 'gone')), field('a')], values: { a: '2' } }, { fields: [sum('x', calc('SUM', 'y')), sum('y', calc('SUM', 'x', 'a')), field('a')], values: { a: '2' } },
  { fields: [sum('x', { calc: { op: 'AVG', fields: ['a', 'b', 'c'] } }), field('a'), field('b'), field('c')], values: { a: '1', b: '1', c: '0' } }, { fields: [sum('x', { calc: { op: 'SUM', fields: ['a', 'b'] } }), field('a'), field('b')], values: { a: '0.1', b: '0.2' } },
  { fields: [sum('x', { ...comma(), calc: { op: 'SUM', fields: ['a', 'b'] } }), field('a', '', { rules: comma() }), field('b')], values: { a: '1.250,5', b: '1,250' } },
  { fields: [sum('x', calc('SUM', 'c', 'd', 'r')), field('c', '5', { type: 'select' }), field('d', '', { type: 'listbox' }), field('r', '2', { type: 'radio', id: 'r1' }), field('r', '2', { type: 'radio', id: 'r2' })], values: { c: '7' } },
  { fields: [sum('x', { calc: { op: 'PRD', fields: ['a', 'b'] } }), field('a'), field('b')], values: { a: '0.0001', b: '0.00025' } }, { fields: [sum('x', { calc: { op: 'PRD', fields: ['a', 'b'] } }), field('a'), field('b')], values: { a: '999999999999999', b: '-9000000000' } },
  { fields: [sum('g.total', calc('SUM', 'g')), field('g.a'), field('g.b')], values: { 'g.a': '4', 'g.b': '5' } }, { fields: [sum('x', calc('SUM', 'a')), field('a')], values: { a: '1', x: '1.00' } },
  { fields: [sum('x', calc('MIN', 'a', 'b')), field('a'), field('b', '', { rules: { min: 5 } }), field('must', '', { required: true })], values: { a: '4', b: '3' } },
];

const ORDERS: [string, string[]][][] = [[['x', ['y']], ['y', ['x']], ['z', ['a']]], [['t', ['row']], ['row.1', ['a']], ['row.2', ['row.1']]], [['a', ['a']]], [['x', ['y']], ['y', ['z']], ['z', ['y']], ['w', ['x']]], [['g.t', ['g']]], []];

it('the shared cases are what the rules do', () => {
  const plain = <T,>(v: T) => JSON.parse(JSON.stringify(v)) as T;
  const out = plain({
    about: 'The rules of form fields: entries, scripts, limits and calculations, and what comes of them. Written by packages/react-viewer/test/form-rules-fixtures.test.ts, read by the iOS and Android tests.',
    numbers: NUMBERS.map((typed) => ({ typed, value: parseNumber(typed), comma: parseNumber(typed, true) })),
    written: WRITTEN.map(([value, decimals, c]) => ({ value, decimals, comma: !!c, text: writeNumber(value, { decimals, comma: c }) })),
    dates: DATES.map(([typed, pattern]) => ({ typed, pattern, text: writeDate(typed, pattern) })),
    scripts: SCRIPTS.map((scripts) => ({ scripts, ...readRules(scripts) })),
    writes: WRITES.map(([rules, old]) => ({ rules, old: old ?? {}, scripts: writeRules(rules, old) })),
    tidy: TIDY.map(([rules, typed, counted]) => ({ rules, typed, counted: !!counted, text: tidy(rules, typed, counted) })),
    checks: CHECKS.map((c) => ({ ...c, problem: checkValue({ type: 'text', ...c }, c.value, c.counted) })),
    calculations: CALCULATIONS.map(({ fields, values, force }) => {
      const result = calculate(fields, values, force && new Set(force)) as Record<string, string>;
      return { fields: fields.map(({ name, type, rules, initial, required }) => ({ name, type, rules, initial, required })), values, force, result, problems: findProblems(fields, result).map((p) => [p.name, p.kind]) };
    }),
    orders: ORDERS.map((calcs) => ({ calcs, ...calcOrder(new Map(calcs)) })),
  });
  if (process.env.UPDATE_FIXTURES) writeFileSync(file, `{\n${Object.entries(out).map(([k, v]) => `${JSON.stringify(k)}: ${Array.isArray(v) ? `[\n ${v.map((x) => JSON.stringify(x)).join(',\n ')}\n]` : JSON.stringify(v)}`).join(',\n')}\n}\n`);
  expect(out).toEqual(JSON.parse(readFileSync(file, 'utf8')));
});
