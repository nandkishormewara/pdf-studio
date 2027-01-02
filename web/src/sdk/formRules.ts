import type { FieldType, FormValues } from './types';

/**
 * What a form asks of its entries: numbers, dates, limits, and values worked out from other fields.
 *
 * PDFs keep these rules as JavaScript. Nothing from a PDF is run here: the standard calls that Acrobat writes
 * (AFNumber_Format and so on) are recognised by their text, and every other script is left alone.
 */
export type CalcOp = 'SUM' | 'PRD' | 'AVG' | 'MIN' | 'MAX';

export interface FieldRules {
  format?: NumberFormat | DateFormat;
  /** number: the smallest and largest value allowed */
  min?: number;
  max?: number;
  /** the value is worked out from these fields; the name of a group stands for all fields in it */
  calc?: { op: CalcOp; fields: string[] };
}
export interface NumberFormat {
  kind: 'number';
  decimals: number;
  /** a comma separates the decimals */
  comma?: boolean;
}
export interface DateFormat {
  kind: 'date';
  /** such as dd/mm/yyyy */
  pattern: string;
}

/** The four scripts of a field that hold its rules, by their key in the PDF. */
export interface RuleScripts { K?: string; F?: string; V?: string; C?: string }

export type ProblemKind = 'required' | 'number' | 'date' | 'min' | 'max';
export interface FieldProblem { name: string; page: number; id: string; kind: ProblemKind; label?: string; rules?: FieldRules }

export interface RuledField {
  id: string; page: number; name: string; type: FieldType; label?: string;
  required?: boolean; readOnly?: boolean; rules?: FieldRules; initial: FormValues[string];
}

export const DATE_PATTERNS = ['dd/mm/yyyy', 'mm/dd/yyyy', 'yyyy-mm-dd', 'dd.mm.yyyy', 'dd-mm-yyyy'];
const OPS: CalcOp[] = ['SUM', 'PRD', 'AVG', 'MIN', 'MAX'];
export const MAX_DECIMALS = 6;

// ------------------------------------------------------------ reading and writing the scripts

const NUMBER = String.raw`\s*([-+]?[\d.]+|"[-+]?[\d.]*"|'[-+]?[\d.]*')\s*`;
const STRING = /"((?:[^"\\]|\\.)*)"|'((?:[^'\\]|\\.)*)'/g;
const TEXT = String.raw`(?:"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*')`;
const TEXTS = String.raw`${TEXT}(?:\s*,\s*${TEXT})*`;
const call = (name: string, args: string) => new RegExp(String.raw`^\s*${name}\s*\(${args}\)\s*;?\s*$`, 's');
const unescape = (s: string) => s.replace(/\\(?:u([\da-f]{4})|x([\da-f]{2})|(.))/gis, (_, u, x, c) => (u || x ? String.fromCharCode(parseInt(u ?? x, 16)) : ({ n: '\n', r: '\r', t: '\t' } as Record<string, string>)[c] ?? c));
const strings = (s: string) => [...s.matchAll(STRING)].map((m) => unescape(m[1] ?? m[2]));
const num = (s: string) => Number(s.replace(/["']/g, '') || NaN);

/** `unknown`: the field has a script that is none of the standard ones. It stays in the file, but has no effect here. */
export function readRules(s: RuleScripts): { rules?: FieldRules; unknown: boolean } {
  const rules: FieldRules = {};
  let unknown = false;
  const format = (script: string, part: 'Format' | 'Keystroke'): FieldRules['format'] => {
    const n = call(`AFNumber_${part}`, String.raw`\s*(\d+)\s*,\s*(\d)\s*(?:,\s*(?:${TEXT}|\w+)\s*)*`).exec(script);
    if (n) return { kind: 'number', decimals: Math.min(MAX_DECIMALS, Number(n[1])), ...(n[2] === '2' || n[2] === '3' ? { comma: true } : {}) };
    const d = call(`AFDate_${part}Ex`, String.raw`\s*(?:"([^"]*)"|'([^']*)')\s*`).exec(script);
    const pattern = d?.[1] ?? d?.[2];
    return pattern && datePattern(pattern) ? { kind: 'date', pattern } : undefined;
  };
  if (s.F?.trim()) {
    rules.format = format(s.F, 'Format');
    if (!rules.format) unknown = true;
  } else if (s.K?.trim()) {
    rules.format = format(s.K, 'Keystroke');
    if (!rules.format) unknown = true;
  }
  if (s.V?.trim()) {
    const r = call('AFRange_Validate', String.raw`\s*(true|false)\s*,${NUMBER},\s*(true|false)\s*,${NUMBER}`).exec(s.V);
    if (!r) unknown = true;
    else {
      if (r[1] === 'true' && Number.isFinite(num(r[2]))) rules.min = num(r[2]);
      if (r[3] === 'true' && Number.isFinite(num(r[4]))) rules.max = num(r[4]);
    }
  }
  if (s.C?.trim()) {
    const c = call('AFSimple_Calculate', String.raw`\s*["'](\w+)["']\s*,\s*(new\s+Array\s*\(\s*${TEXTS}\s*\)|\[\s*${TEXTS}\s*\]|${TEXT})\s*`).exec(s.C);
    const op = c?.[1].toUpperCase() as CalcOp;
    const list = c && /^(?:new\b|\[)/.test(c[2]) ? strings(c[2]) : c ? strings(c[2]).flatMap((x) => x.split(',').map((y) => y.trim())) : [];
    if (OPS.includes(op) && list.length && list.every(Boolean)) rules.calc = { op, fields: [...new Set(list)] };
    else unknown = true;
  }
  return { rules: Object.values(rules).some((v) => v !== undefined) ? (JSON.parse(JSON.stringify(rules)) as FieldRules) : undefined, unknown };
}

const quote = (s: string) => JSON.stringify(s);

/** In digits only. String() writes very small and very large numbers as 5e-7, which neither fields nor scripts take. */
function plain(v: number): string {
  const m = /^(-?)(\d)(?:\.(\d+))?e([+-]\d+)$/.exec(String(v));
  if (!m) return String(v);
  const digits = m[2] + (m[3] ?? ''), at = Number(m[4]);
  return m[1] + (at < 0 ? `0.${'0'.repeat(-at - 1)}${digits}` : digits.padEnd(at + 1, '0'));
}

/**
 * The scripts for `next`. Parts that stay the same keep the script they have, which may say more than is understood here
 * (a currency sign, for example). undefined: the field has no such script.
 */
export function writeRules(next: FieldRules, old: RuleScripts = {}): RuleScripts {
  const { rules: was = {} } = readRules(old);
  const out: RuleScripts = { ...old };
  const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
  const { format } = next;
  if (!same(format, was.format)) {
    delete out.K;
    delete out.F;
    if (format?.kind === 'number') {
      const decimals = Math.max(0, Math.min(MAX_DECIMALS, Math.round(format.decimals)));
      const keeps = was.format?.kind === 'number' && !!was.format.comma === !!format.comma;
      const write = (part: string, script?: string) => (keeps && script ? script.replace(/^(\s*AFNumber_\w+\s*\(\s*)\d+/, `$1${decimals}`)
        : `AFNumber_${part}(${decimals}, ${format.comma ? 3 : 1}, 0, 0, "", true);`);
      out.K = write('Keystroke', old.K);
      out.F = write('Format', old.F);
    } else if (format) {
      out.K = `AFDate_KeystrokeEx(${quote(format.pattern)});`;
      out.F = `AFDate_FormatEx(${quote(format.pattern)});`;
    }
  }
  if (!same([next.min, next.max], [was.min, was.max])) {
    if (next.min === undefined && next.max === undefined) delete out.V;
    else out.V = `AFRange_Validate(${next.min !== undefined}, ${plain(next.min ?? 0)}, ${next.max !== undefined}, ${plain(next.max ?? 0)});`;
  }
  if (!same(next.calc, was.calc)) {
    if (next.calc?.fields.length) out.C = `AFSimple_Calculate("${next.calc.op}", new Array (${next.calc.fields.map(quote).join(', ')}));`;
    else delete out.C;
  }
  return out;
}

// ------------------------------------------------------------ numbers and dates

/** Arabic, Persian and Devanagari digits as 0 to 9. */
const latin = (s: string) => s.replace(/[\u0660-\u0669\u06f0-\u06f9\u0966-\u096f]/g, (c) => {
  const code = c.charCodeAt(0);
  return String(code - (code >= 0x966 ? 0x966 : code >= 0x6f0 ? 0x6f0 : 0x660));
}).replace(/\u066b/g, '.').replace(/\u066c/g, ',');

/** What was typed as a number. null: it isn't one. */
export function parseNumber(typed: string, comma = false): number | null {
  let s = latin(typed).replace(/[\s\u00a0\u202f]/g, '').replace(/\u2212/g, '-');
  if (comma) s = s.includes(',') ? s.replace(/\.(?=\d{3}(?:\D|$))/g, '').replace(',', '.') : s;
  else if (/^[-+]?\d{1,3}(,\d{2,3})*,\d{3}(\.\d*)?$/.test(s)) s = s.replace(/,/g, ''); // 1,234,567 and 12,34,567
  return /^[-+]?(\d+\.?\d*|\.\d+)$/.test(s) && Number.isFinite(Number(s)) ? Number(s) : null;
}

/** Rounded the way people do it on paper: 1.005 with two decimals is 1.01. */
export function writeNumber(v: number, { decimals, comma }: Pick<NumberFormat, 'decimals' | 'comma'>): string {
  const exact = String(Math.abs(Number(v.toPrecision(15))));
  const rounded = /e/.test(exact) ? Math.abs(v) : Number(`${Math.round(Number(`${exact}e${decimals}`))}e-${decimals}`);
  const s = rounded.toFixed(decimals);
  return (v < 0 && Number(s) !== 0 ? '-' : '') + (comma ? s.replace('.', ',') : s);
}

interface DateParts { order: ('d' | 'm' | 'y')[]; widths: number[]; between: string[] }

/** Only dates written in numbers. Names of months and times are left to the reader that knows them. */
function datePattern(pattern: string): DateParts | null {
  const m = /^(d{1,2}|m{1,2}|yy|yyyy)([^\w])(d{1,2}|m{1,2}|yy|yyyy)([^\w])(d{1,2}|m{1,2}|yy|yyyy)$/.exec(pattern);
  if (!m) return null;
  const parts = [m[1], m[3], m[5]];
  const order = parts.map((p) => p[0]) as DateParts['order'];
  return new Set(order).size === 3 ? { order, widths: parts.map((p) => p.length), between: [m[2], m[4]] } : null;
}

/** A date as the field wants it written. null: it isn't a date, or there is no such day. */
export function writeDate(typed: string, pattern: string): string | null {
  const p = datePattern(pattern);
  const s = latin(typed).trim();
  if (!p) return typed;
  const m = /^(\d{1,4})\s*[/.\-\s]\s*(\d{1,2})\s*[/.\-\s]\s*(\d{1,4})\.?$/.exec(s);
  let got = m ? [m[1], m[2], m[3]] : null;
  if (!got && /^\d+$/.test(s) && s.length === p.order.reduce((n, o) => n + (o === 'y' ? 4 : 2), 0)) { // 02012027
    let at = 0;
    got = p.order.map((o) => s.slice(at, at += o === 'y' ? 4 : 2));
  }
  if (!got) return null;
  // a year written first is unmistakable, whatever the field's own order is
  const order = m && m[1].length > 2 && p.order[0] !== 'y' ? (['y', 'm', 'd'] as const) : p.order;
  const v = { d: 0, m: 0, y: 0 };
  for (const [i, o] of order.entries()) {
    if (o !== 'y' ? got[i].length > 2 : got[i].length !== 2 && got[i].length !== 4) return null;
    v[o] = Number(got[i]);
    if (o === 'y' && got[i].length === 2) v.y += v.y < 50 ? 2000 : 1900;
  }
  const days = [31, v.y % 4 === 0 && (v.y % 100 !== 0 || v.y % 400 === 0) ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
  if (v.y < 1 || v.m < 1 || v.m > 12 || v.d < 1 || v.d > days[v.m - 1]) return null;
  const out = p.order.map((o, i) => (o === 'y' ? String(v.y).padStart(4, '0').slice(-p.widths[i]) : String(v[o]).padStart(p.widths[i], '0')));
  return out[0] + p.between[0] + out[1] + p.between[1] + out[2];
}

/**
 * The entry in the field's own way of writing, once it is complete. What isn't right stays as it was typed.
 * `counted`: the field is used in a calculation. Other readers take 1,250 for 1.25, so it is written as 1250.
 */
export function tidy(rules: FieldRules | undefined, typed: string, counted = false): string {
  const f = rules?.format;
  if (!typed.trim()) return typed;
  if (!f) {
    const v = counted && !/^-?\d+(\.\d+)?$/.test(typed) ? parseNumber(typed) : null;
    return v === null ? typed : plain(v);
  }
  if (f.kind === 'date') return writeDate(typed, f.pattern) ?? typed;
  const v = parseNumber(typed, f.comma);
  return v === null ? typed : writeNumber(v, f);
}

// ------------------------------------------------------------ checking

const isEmpty = (f: Pick<RuledField, 'type'>, v: FormValues[string] | undefined) =>
  (f.type === 'checkbox' ? v === false || v === undefined || v === '' || v === 'Off' || v === 'false' : Array.isArray(v) ? !v.length : !String(v ?? '').trim());

/** What is wrong with the value of one field. */
export function checkValue(f: Pick<RuledField, 'type' | 'required' | 'readOnly' | 'rules'>, value: FormValues[string] | undefined, counted = false): ProblemKind | null {
  if (f.type === 'signature') return null;
  if (isEmpty(f, value)) return f.required && !f.readOnly ? 'required' : null;
  const { format, min, max } = f.rules ?? {};
  if (f.type !== 'text') return null;
  if (format?.kind === 'date') return writeDate(String(value), format.pattern) === null ? 'date' : null;
  if (!format && !counted && min === undefined && max === undefined) return null;
  const v = parseNumber(String(value), format?.comma);
  if (v === null) return 'number';
  return min !== undefined && v < min ? 'min' : max !== undefined && v > max ? 'max' : null;
}

const valueOf = (f: RuledField, values: FormValues) => (f.name in values ? values[f.name] : f.initial);

/** One entry per name. The buttons of a radio group share their value, so any of them stands for the group. */
function byName(fields: RuledField[]): Map<string, RuledField> {
  const out = new Map<string, RuledField>();
  for (const f of fields) {
    const have = out.get(f.name);
    if (!have || (isEmpty(have, have.initial) && !isEmpty(f, f.initial))) out.set(f.name, have ? { ...have, initial: f.initial } : f);
  }
  return out;
}

/** Everything that is still missing or wrong, in the order of the document. */
export function findProblems(fields: RuledField[], values: FormValues): FieldProblem[] {
  const counted = calcSources(fields);
  return [...byName(fields).values()].flatMap((f) => {
    const kind = checkValue(f, valueOf(f, values), counted.has(f.name));
    return kind ? [{ name: f.name, page: f.page, id: f.id, kind, label: f.label, rules: f.rules }] : [];
  });
}

// ------------------------------------------------------------ calculating

/** The fields a name in a calculation stands for. */
const members = (name: string, names: Iterable<string>) => [...names].filter((n) => n === name || n.startsWith(`${name}.`));

/** The fields that calculations use. */
export function calcSources(fields: RuledField[]): Set<string> {
  const names = new Set(fields.map((f) => f.name));
  return new Set(fields.flatMap((f) => (isCalculated(f) ? f.rules!.calc!.fields.flatMap((s) => members(s, names)) : [])));
}

/** Calculated fields in an order in which each comes after the ones it needs. Those in a circle are left out. */
export function calcOrder(calcs: Map<string, string[]>): { order: string[]; loops: string[] } {
  const order: string[] = [], state = new Map<string, 1 | 2 | 3>(); // 1: being looked at, 2: fine, 3: needs itself
  const visit = (name: string): boolean => {
    const s = state.get(name);
    if (s) return s === 2;
    state.set(name, 1);
    const fine = (calcs.get(name) ?? []).flatMap((f) => members(f, calcs.keys())).map(visit).every(Boolean);
    state.set(name, fine ? 2 : 3);
    if (fine) order.push(name);
    return fine;
  };
  for (const name of calcs.keys()) visit(name);
  return { order, loops: [...calcs.keys()].filter((n) => state.get(n) === 3) };
}

function result(op: CalcOp, sources: RuledField[], values: FormValues): number | null | 'wrong' {
  const list: number[] = [];
  let blanks = 0;
  for (const f of sources) {
    const v = valueOf(f, values);
    if (f.type !== 'text' && isEmpty(f, v)) { blanks++; continue; }
    const typed = String(Array.isArray(v) ? v[0] ?? '' : v ?? '');
    if (!typed.trim()) { blanks++; continue; }
    const n = parseNumber(typed, f.rules?.format?.kind === 'number' && f.rules.format.comma);
    if (n === null) return 'wrong';
    list.push(n);
  }
  // a product needs all its parts: a price without a quantity is not an amount
  if (!list.length || (op === 'PRD' && blanks)) return null;
  const sum = () => list.reduce((a, b) => a + b, 0);
  const v = op === 'SUM' ? sum() : op === 'AVG' ? sum() / list.length : op === 'PRD' ? list.reduce((a, b) => a * b, 1) : op === 'MIN' ? Math.min(...list) : Math.max(...list);
  return Number.isFinite(v) ? v : 'wrong';
}

/**
 * `values` with the calculated fields brought up to date; the same object when nothing changes. Only what depends on an
 * edited value is worked out, and the fields in `force`: opening a form changes nothing in it.
 */
export function calculate(fields: RuledField[], values: FormValues, force?: ReadonlySet<string>): FormValues {
  const all = byName(fields);
  const calcs = new Map([...all.values()].flatMap((f) => (f.type === 'text' && f.rules?.calc ? [[f.name, f.rules.calc.fields] as const] : [])));
  if (!calcs.size) return values;
  let out = values;
  const touched = new Set(Object.keys(values));
  for (const name of calcOrder(calcs).order) {
    const f = all.get(name)!;
    const sources = calcs.get(name)!.map((s) => members(s, all.keys()).filter((n) => n !== name));
    if (sources.some((s) => !s.length)) continue; // a field that is not in the document: better no answer than a wrong one
    const names = [...new Set(sources.flat())];
    if (!force?.has(name) && !names.some((n) => touched.has(n))) continue;
    const v = result(f.rules!.calc!.op, names.map((n) => all.get(n)!), out);
    const format = f.rules?.format?.kind === 'number' ? f.rules.format : undefined;
    const text = v === null || v === 'wrong' ? '' : format ? writeNumber(v, format) : plain(Number(v.toPrecision(12)));
    touched.add(name);
    if (valueOf(f, out) !== text) out = { ...out, [name]: text };
  }
  return out;
}

/** Whether people fill this field in, or the form does. */
export const isCalculated = (w: { type: FieldType; rules?: FieldRules }) => w.type === 'text' && !!w.rules?.calc;
