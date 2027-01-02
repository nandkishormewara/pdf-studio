import {
  AcroFieldFlags, PDFAcroTerminal, PDFArray, PDFCheckBox, PDFDict, PDFDocument, PDFDropdown, PDFHexString, PDFName, PDFNumber, PDFOptionList,
  PDFRadioGroup, PDFRawStream, PDFRef, PDFSignature, PDFString, PDFTextField, StandardFonts, decodePDFRawStream,
} from 'pdf-lib';
import type { PDFField, PDFFont, PDFForm } from 'pdf-lib';
import type { PDFPageProxy, PageViewport } from 'pdfjs-dist';
import { calcOrder, readRules, writeRules } from './formRules';
import type { FieldRules, RuleScripts } from './formRules';
import { redrawField } from './forms';
import type { FieldType, Rect } from './types';

/** Adds, changes and removes the form fields of a PDF. Every call returns a new version of the file. */

export type NewFieldType = Exclude<FieldType, 'listbox'>;

export interface NewField {
  /** 0-based */
  page: number;
  /** in page units, as displayed */
  rect: Rect;
  type: NewFieldType;
  /** a number is added when the document already has a field with this name */
  name: string;
  /** what screen readers and tooltips say */
  label?: string;
  /** radio: the value of this button */
  value?: string;
  /** radio: the name of an existing group to add the button to */
  group?: string;
  /** dropdown */
  options?: string[];
}

export interface FieldChange {
  rect?: Rect;
  /** the full name, with dots between its parts; for a radio button, the name of its whole group */
  name?: string;
  label?: string;
  required?: boolean;
  readOnly?: boolean;
  border?: boolean;
  /** text */
  multiline?: boolean;
  /** text: null for no limit */
  maxLen?: number | null;
  /** text, dropdown and list: 0 fits the text to the box */
  fontSize?: number;
  /** dropdown and list */
  options?: string[];
  /** radio: the value of this button */
  value?: string;
  /** text: all its rules; what is left out is removed. Scripts that PDF Studio doesn't know stay. */
  rules?: FieldRules;
}

export interface BuildResult {
  bytes: Uint8Array;
  /** the field's widget, as PDF.js names it */
  id: string;
  name: string;
}

export type FormBuilderErrorCode = 'name-empty' | 'name-taken' | 'value-empty' | 'value-taken' | 'no-options' | 'signed' | 'not-found' | 'calc-loop' | 'min-max';

export class FormBuilderError extends Error {
  readonly code: FormBuilderErrorCode;
  constructor(code: FormBuilderErrorCode) {
    super(`Form builder: ${code}`);
    this.code = code;
  }
}

const n = PDFName.of;
const OFF = n('Off');
const GREY = [0.45, 0.45, 0.45];
const INHERITED = ['FT', 'Ff', 'V', 'DV', 'DA', 'Q', 'MaxLen', 'Opt'];
export const MIN_FIELD_SIZE = 6;

const idOf = (ref: PDFRef) => `${ref.objectNumber}R${ref.generationNumber || ''}`;
const text = (v: unknown) => (v instanceof PDFString || v instanceof PDFHexString ? v.decodeText() : v instanceof PDFName ? v.decodeText() : '');

interface Found { field: PDFField; ref: PDFRef; dict: PDFDict; index: number }

class Builder {
  readonly doc: PDFDocument;
  readonly form: PDFForm;
  private font?: PDFFont;

  private constructor(doc: PDFDocument) {
    this.doc = doc;
    this.form = doc.getForm();
  }

  static async open(bytes: Uint8Array) {
    return new Builder(await PDFDocument.load(bytes, { ignoreEncryption: true, updateMetadata: false }));
  }

  /** Helvetica, listed in the form under the name every reader knows it by, so that others can fill the field too. */
  private async helv(): Promise<PDFFont> {
    if (this.font) return this.font;
    const acro = this.form.acroForm.dict;
    const child = (d: PDFDict, key: string) => {
      const have = d.lookup(n(key));
      if (have instanceof PDFDict) return have;
      const made = this.doc.context.obj({}) as PDFDict;
      d.set(n(key), made);
      return made;
    };
    const font = this.font = await this.doc.embedFont(StandardFonts.Helvetica);
    const fonts = child(child(acro, 'DR'), 'Font');
    if (!fonts.has(n('Helv'))) fonts.set(n('Helv'), font.ref);
    if (!acro.has(n('DA'))) acro.set(n('DA'), PDFString.of('/Helv 0 Tf 0 g'));
    return font;
  }

  find(id: string): Found {
    const m = /^(\d+)R(\d*)$/.exec(id);
    if (m) {
      const ref = PDFRef.of(Number(m[1]), Number(m[2] || 0));
      const fields = this.form.getFields();
      for (const field of fields) {
        if (field.ref === ref && !field.acroField.Kids()) return { field, ref, dict: field.acroField.dict, index: 0 };
        const kids = field.acroField.Kids();
        const index = kids ? kids.asArray().indexOf(ref) : -1;
        if (index >= 0) return { field, ref, dict: this.doc.context.lookup(ref, PDFDict), index };
      }
    }
    throw new FormBuilderError('not-found');
  }

  names() {
    return this.form.getFields().map((f) => f.getName());
  }

  /** A name and the names of the groups it is in can't be used twice. */
  private taken(name: string, names: string[]) {
    return names.some((o) => o === name || o.startsWith(name + '.') || name.startsWith(o + '.'));
  }

  private freeName(wanted: string) {
    const base = wanted.replace(/\./g, ' ').replace(/\s+/g, ' ').trim() || 'field';
    const names = this.names();
    for (let i = 1; ; i++) {
      const name = i === 1 ? base : `${base} ${i}`;
      if (!this.taken(name, names)) return name;
    }
  }

  // ------------------------------------------------------------ adding

  async add(f: NewField, vp: PageViewport): Promise<{ ref: PDFRef; field: PDFField }> {
    const page = this.doc.getPage(f.page);
    const font = await this.helv();
    const { form } = this;
    if (f.type === 'signature') {
      const name = this.freeName(f.name);
      const dict = this.doc.context.obj({ Type: 'Annot', Subtype: 'Widget', FT: 'Sig', F: 4, T: PDFHexString.fromText(name) }) as PDFDict;
      const ref = this.doc.context.register(dict);
      form.acroForm.addField(ref);
      page.node.addAnnot(ref);
      this.dress(dict, page.ref, f.rect, vp, page.getRotation().angle);
      this.drawSignatureBox(dict);
      const { field } = this.find(idOf(ref));
      this.setLabel(field, f.label);
      return { ref, field };
    }
    let field: PDFField;
    let values: string[] = [];
    if (f.type === 'radio') {
      const group = f.group !== undefined ? form.getFieldMaybe(f.group) : undefined;
      if (group && !(group instanceof PDFRadioGroup)) throw new FormBuilderError('name-taken');
      const radio = group ?? form.createRadioGroup(this.freeName(f.name));
      values = this.radioValues(radio);
      let value = f.value?.trim() || `Option ${values.length + 1}`;
      for (let i = 2, base = value; values.includes(value); i++) value = `${base} ${i}`;
      radio.addOptionToPage(value, page, { width: 10, height: 10 });
      values.push(value);
      field = radio;
    } else if (f.type === 'checkbox') {
      const box = form.createCheckBox(this.freeName(f.name));
      box.addToPage(page, { width: 10, height: 10 });
      field = box;
    } else {
      const made = f.type === 'text' ? form.createTextField(this.freeName(f.name)) : form.createDropdown(this.freeName(f.name));
      if (made instanceof PDFDropdown) this.writeOptions(made, f.options ?? []);
      made.addToPage(page, { width: 10, height: 10, font });
      field = made;
    }
    const kids = field.acroField.Kids()!;
    const ref = kids.get(kids.size() - 1) as PDFRef;
    const dict = this.doc.context.lookup(ref, PDFDict);
    this.dress(dict, page.ref, f.rect, vp, page.getRotation().angle);
    if (f.type === 'text' || f.type === 'select') field.acroField.dict.set(n('DA'), PDFString.of('/Helv 0 Tf 0 g'));
    this.setLabel(field, f.group ? text(field.acroField.dict.lookup(n('TU'))) : f.label);
    this.redraw(field, font);
    if (field instanceof PDFRadioGroup) {
      this.writeRadioValues(field, values);
      return { ref, field };
    }
    // One object for the field and its box, as Acrobat writes it: Apple's PDFKit stores what is filled in on the box.
    for (const [key, value] of dict.entries()) if (key !== n('Parent')) field.acroField.dict.set(key, value);
    field.acroField.dict.delete(n('Kids'));
    page.node.removeAnnot(ref);
    page.node.addAnnot(field.ref);
    this.doc.context.delete(ref);
    return { ref: field.ref, field };
  }

  /** Place and look of a new widget: a thin grey outline and nothing behind it, so what is printed there stays visible. */
  private dress(dict: PDFDict, page: PDFRef, rect: Rect, vp: PageViewport, rotation: number) {
    dict.set(n('P'), page);
    dict.set(n('MK'), this.doc.context.obj({ BC: GREY, R: ((rotation % 360) + 360) % 360 }));
    dict.set(n('BS'), this.doc.context.obj({ W: 0.75, S: 'S' }));
    this.place(dict, rect, vp);
  }

  private place(dict: PDFDict, r: Rect, vp: PageViewport) {
    const w = Math.max(MIN_FIELD_SIZE, r.w), h = Math.max(MIN_FIELD_SIZE, r.h);
    const [x1, y1] = vp.convertToPdfPoint(r.x, r.y);
    const [x2, y2] = vp.convertToPdfPoint(r.x + w, r.y + h);
    dict.set(n('Rect'), this.doc.context.obj([Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)].map((v) => +v.toFixed(2))));
  }

  /** On the field, and on its widgets as well, since PDF.js looks only there. */
  private setLabel(field: PDFField, label?: string) {
    for (const d of [field.acroField.dict, ...field.acroField.getWidgets().map((w) => w.dict)]) {
      if (label?.trim()) d.set(n('TU'), PDFHexString.fromText(label.trim()));
      else d.delete(n('TU'));
    }
  }

  private redraw(field: PDFField, font: PDFFont) {
    if (field instanceof PDFSignature) return field.acroField.getWidgets().forEach((w) => this.drawSignatureBox(w.dict));
    try {
      redrawField(this.form, field, font);
    } catch {
      // a value the built-in font can't draw: readers draw it themselves
      this.form.acroForm.dict.set(n('NeedAppearances'), this.doc.context.obj(true));
    }
  }

  /** An empty signature field has no look of its own; the outline shows where to sign. */
  private drawSignatureBox(dict: PDFDict) {
    const [x1, y1, x2, y2] = dict.lookup(n('Rect'), PDFArray).asArray().map((v) => (v as PDFNumber).asNumber());
    const [w, h] = [Math.abs(x2 - x1), Math.abs(y2 - y1)];
    const outline = dict.lookupMaybe(n('MK'), PDFDict)?.has(n('BC'));
    const stream = this.doc.context.stream(outline ? `q 0.75 w ${GREY.join(' ')} RG 0.375 0.375 ${(w - 0.75).toFixed(2)} ${(h - 0.75).toFixed(2)} re S Q` : '', {
      Type: 'XObject', Subtype: 'Form', BBox: [0, 0, w, h], Resources: {},
    });
    dict.set(n('AP'), this.doc.context.obj({ N: this.doc.context.register(stream) }));
  }

  // ------------------------------------------------------------ options and radio values

  /** Options keep their stored value while their text stays the same. */
  private writeOptions(field: PDFDropdown | PDFOptionList, labels: string[]) {
    const wanted = [...new Set(labels.map((o) => o.trim()).filter(Boolean))];
    if (!wanted.length) throw new FormBuilderError('no-options');
    const { dict } = field.acroField;
    const old = new Map(field.acroField.getOptions().map((o) => [(o.display ?? o.value).decodeText(), o.value.decodeText()]));
    const pairs = wanted.map((label) => ({ label, value: old.get(label) ?? label }));
    dict.set(n('Opt'), this.doc.context.obj(pairs.map(({ label, value }) =>
      (label === value ? PDFHexString.fromText(label) : [PDFHexString.fromText(value), PDFHexString.fromText(label)]))));
    dict.delete(n('I'));
    const v = dict.lookup(n('V'));
    const chosen = v instanceof PDFArray ? v.asArray().map(text) : v ? [text(v)] : [];
    if (chosen.some((c) => c && !pairs.some((p) => p.value === c))) dict.delete(n('V'));
  }

  /** The value of each button of a group, in the order of its widgets. */
  private radioValues(field: PDFRadioGroup): string[] {
    const opt = field.acroField.getExportValues();
    return field.acroField.getWidgets().map((w, i) => opt?.[i]?.decodeText() ?? w.getOnValue()?.decodeText() ?? '');
  }

  /**
   * Buttons are named after their value, which every reader understands. Names in other scripts are not reliable, so
   * then the buttons are numbered and the values listed next to them.
   */
  private writeRadioValues(field: PDFRadioGroup, values: string[]) {
    const plain = values.every((v) => /^[\x21-\x7e]([\x20-\x7e]*[\x21-\x7e])?$/.test(v) && v !== 'Off');
    const { dict } = field.acroField;
    const chosen = field.acroField.getValue();
    let now: PDFName | null = null;
    field.acroField.getWidgets().forEach((w, i) => {
      const was = w.getOnValue();
      const name = n(plain ? values[i] : String(i));
      const on = !!was && was === chosen;
      if (on) now = name;
      const ap = w.dict.lookupMaybe(n('AP'), PDFDict);
      for (const key of ['N', 'D', 'R']) {
        const states = ap?.lookup(n(key));
        if (!(states instanceof PDFDict) || !was || !states.has(was)) continue;
        const look = states.get(was)!;
        states.delete(was);
        states.set(name, look);
      }
      w.setAppearanceState(on ? name : OFF);
    });
    if (now) dict.set(n('V'), now);
    else dict.delete(n('V'));
    if (plain) dict.delete(n('Opt'));
    else dict.set(n('Opt'), this.doc.context.obj(values.map((v) => PDFHexString.fromText(v))));
  }

  // ------------------------------------------------------------ changing

  async change(id: string, c: FieldChange, vp?: PageViewport) {
    const found = this.find(id);
    const { field, dict, index } = found;
    if (field instanceof PDFSignature && field.acroField.dict.has(n('V'))) throw new FormBuilderError('signed');
    const own = field.acroField.dict;
    let redraw = false;
    if (c.rect && vp) {
      const size = () => {
        const [x1, y1, x2, y2] = dict.lookup(n('Rect'), PDFArray).asArray().map((v) => (v as PDFNumber).asNumber());
        return [Math.abs(x2 - x1), Math.abs(y2 - y1)];
      };
      const [w, h] = size();
      this.place(dict, c.rect, vp);
      const [w2, h2] = size();
      if (Math.abs(w - w2) > 0.02 || Math.abs(h - h2) > 0.02) redraw = true;
    }
    if (c.label !== undefined) this.setLabel(field, c.label);
    if (c.required !== undefined) field.acroField.setFlagTo(AcroFieldFlags.Required, c.required);
    if (c.readOnly !== undefined) field.acroField.setFlagTo(AcroFieldFlags.ReadOnly, c.readOnly);
    if (c.border !== undefined) {
      const mk = dict.lookupMaybe(n('MK'), PDFDict) ?? (this.doc.context.obj({}) as PDFDict);
      dict.set(n('MK'), mk);
      if (c.border) {
        mk.set(n('BC'), this.doc.context.obj(GREY));
        dict.set(n('BS'), this.doc.context.obj({ W: 0.75, S: 'S' }));
      } else {
        mk.delete(n('BC'));
        dict.set(n('BS'), this.doc.context.obj({ W: 0, S: 'S' }));
      }
      dict.delete(n('Border'));
      redraw = true;
    }
    if (field instanceof PDFTextField) {
      if (c.multiline !== undefined) {
        if (c.multiline) field.enableMultiline();
        else field.disableMultiline();
        redraw = true;
      }
      if (c.maxLen !== undefined) {
        if (c.maxLen) own.set(n('MaxLen'), PDFNumber.of(Math.round(c.maxLen)));
        else {
          own.delete(n('MaxLen'));
          field.disableCombing(); // one box per character needs a limit
        }
        redraw = true;
      }
    }
    if (field instanceof PDFDropdown || field instanceof PDFOptionList) {
      if (c.options) {
        this.writeOptions(field, c.options);
        redraw = true;
      }
    }
    if (c.rules && field instanceof PDFTextField) this.setRules(field, c.rules);
    if (c.fontSize !== undefined && !(field instanceof PDFSignature)) {
      const now = text(dict.lookup(n('DA'))) || field.acroField.getDefaultAppearance() || '/Helv 0 Tf 0 g';
      const size = `${Math.max(0, c.fontSize)} Tf`;
      await this.helv();
      own.set(n('DA'), PDFString.of(/[\d.]+\s+Tf/.test(now) ? now.replace(/[\d.]+\s+Tf/, size) : `/Helv ${size} ${now}`));
      if (dict !== own) dict.delete(n('DA'));
      redraw = true;
    }
    if (c.value !== undefined && field instanceof PDFRadioGroup) {
      const value = c.value.trim();
      const values = this.radioValues(field);
      if (!value) throw new FormBuilderError('value-empty');
      if (values.some((v, i) => i !== index && v === value)) throw new FormBuilderError('value-taken');
      values[index] = value;
      this.writeRadioValues(field, values);
    }
    // checkboxes and radio buttons grow with their box
    const grows = field instanceof PDFCheckBox || field instanceof PDFRadioGroup;
    if (redraw && (!grows || c.border !== undefined)) this.redraw(field, await this.helv());
    if (c.name !== undefined) this.rename(field, c.name);
    return found;
  }

  private rename(field: PDFField, wanted: string) {
    const name = wanted.split('.').map((p) => p.trim()).join('.');
    if (!name || name.split('.').some((p) => !p)) throw new FormBuilderError('name-empty');
    const was = field.getName();
    if (name === was) return;
    const names = this.names();
    names.splice(names.indexOf(was), 1);
    if (this.taken(name, names)) throw new FormBuilderError('name-taken');
    const { acroField } = field;
    const { dict } = acroField;
    const own = name.slice(name.lastIndexOf('.') + 1);
    const group = name.slice(0, -own.length - 1);
    if (group !== was.slice(0, Math.max(0, was.lastIndexOf('.')))) {
      // what the old group said about the field goes with it
      for (const key of INHERITED) {
        const v = dict.has(n(key)) ? undefined : acroField.getInheritableAttribute(n(key));
        if (v) dict.set(n(key), v);
      }
      this.form.acroForm.removeField(acroField);
      const { findOrCreateNonTerminals } = this.form as unknown as {
        findOrCreateNonTerminals(parts: string[]): [{ addField(ref: PDFRef): void }, PDFRef | undefined];
      };
      const [parent, ref] = findOrCreateNonTerminals.call(this.form, group ? group.split('.') : []);
      parent.addField(field.ref);
      if (ref) dict.set(n('Parent'), ref);
      else dict.delete(n('Parent'));
    }
    dict.set(n('T'), PDFHexString.fromText(own));
    this.followName(was, name);
  }

  // ------------------------------------------------------------ rules

  /** On the field or, in some files, on its box. */
  private actionDicts(field: PDFField) {
    return [...new Set([field.acroField.dict, ...field.acroField.getWidgets().map((w) => w.dict)])];
  }

  private scripts(field: PDFField): RuleScripts {
    const out: RuleScripts = {};
    for (const d of this.actionDicts(field)) {
      const aa = d.lookup(n('AA'));
      if (!(aa instanceof PDFDict)) continue;
      for (const key of ['K', 'F', 'V', 'C'] as const) {
        const action = aa.lookup(n(key));
        const js = action instanceof PDFDict ? action.lookup(n('JS')) : undefined;
        const code = js instanceof PDFRawStream ? PDFString.of(new TextDecoder('latin1').decode(decodePDFRawStream(js).decode())).decodeText() : text(js);
        if (code && out[key] === undefined) out[key] = code;
      }
    }
    return out;
  }

  private setRules(field: PDFField, rules: FieldRules) {
    if (rules.min !== undefined && rules.max !== undefined && rules.min > rules.max) throw new FormBuilderError('min-max');
    const name = field.getName();
    const old = this.scripts(field);
    const calcs = this.calcs();
    if (rules.calc) calcs.set(name, rules.calc.fields);
    else calcs.delete(name);
    // one that was there before is not this change's fault
    if (rules.calc && calcOrder(calcs).loops.includes(name)) throw new FormBuilderError('calc-loop');
    this.writeScripts(field, old, writeRules(rules, old));
    this.writeOrder();
  }

  private writeScripts(field: PDFField, old: RuleScripts, next: RuleScripts) {
    const dicts = this.actionDicts(field);
    for (const key of ['K', 'F', 'V', 'C'] as const) {
      if (old[key] === next[key]) continue;
      for (const d of dicts) {
        const aa = d.lookup(n('AA'));
        if (aa instanceof PDFDict) aa.delete(n(key));
      }
      const code = next[key];
      if (code === undefined) continue;
      const have = dicts[0].lookup(n('AA'));
      const aa = have instanceof PDFDict ? have : (this.doc.context.obj({}) as PDFDict);
      dicts[0].set(n('AA'), aa);
      aa.set(n(key), this.doc.context.obj({ S: 'JavaScript', JS: PDFHexString.fromText(code) }));
    }
    for (const d of dicts) {
      const aa = d.lookup(n('AA'));
      if (aa instanceof PDFDict && !aa.keys().length) d.delete(n('AA'));
    }
  }

  private calculated() {
    return this.form.getFields().flatMap((field) => {
      if (!(field instanceof PDFTextField)) return [];
      const scripts = this.scripts(field);
      const { rules } = scripts.C ? readRules(scripts) : {};
      return rules?.calc ? [{ field, scripts, rules, calc: rules.calc }] : [];
    });
  }

  private calcs() {
    return new Map(this.calculated().map(({ field, calc }) => [field.getName(), calc.fields]));
  }

  /** The order in which readers calculate: each field after the ones it needs. Fields with scripts of their own keep their place. */
  private writeOrder() {
    const acro = this.form.acroForm.dict;
    const had = acro.lookup(n('CO'));
    const list = had instanceof PDFArray ? had.asArray().filter((r): r is PDFRef => r instanceof PDFRef) : [];
    const refs = new Map(this.form.getFields().map((f) => [f.getName(), f.ref]));
    const { order, loops } = calcOrder(this.calcs());
    const ours = [...order, ...loops].map((name) => refs.get(name)!);
    const scripted = new Set(this.form.getFields().filter((f) => this.scripts(f).C).map((f) => f.ref));
    const kept = list.filter((r) => scripted.has(r) || ![...refs.values()].includes(r));
    const all = [...kept, ...ours.filter((r) => !kept.includes(r))];
    let next = 0;
    const sorted = all.map((r) => (ours.includes(r) ? ours[next++] : r));
    if (sorted.length) acro.set(n('CO'), this.doc.context.obj(sorted));
    else acro.delete(n('CO'));
  }

  /** Calculations name the fields they use: they follow a new name, and forget a field that is gone. */
  private followName(was: string, now: string | null) {
    const names = this.names();
    for (const { field, scripts, rules, calc } of this.calculated()) {
      if (!calc.fields.some((f) => f === was || was.startsWith(`${f}.`))) continue;
      const fields = calc.fields.flatMap((f) => {
        if (f === was) return now === null ? [] : [now];
        // a group that the field has left still counts while something is in it
        if (!was.startsWith(`${f}.`) || now?.startsWith(`${f}.`)) return [f];
        return [...(names.some((x) => x.startsWith(`${f}.`)) ? [f] : []), ...(now === null ? [] : [now])];
      });
      this.writeScripts(field, scripts, writeRules({ ...rules, calc: fields.length ? { ...calc, fields: [...new Set(fields)] } : undefined }, scripts));
    }
    this.writeOrder();
  }

  // ------------------------------------------------------------ copying and removing

  async copy(id: string, rect: Rect, page: number, vp: PageViewport) {
    const { field, dict, index } = this.find(id);
    const own = field.acroField.dict;
    const type: NewFieldType = field instanceof PDFTextField ? 'text' : field instanceof PDFCheckBox ? 'checkbox'
      : field instanceof PDFRadioGroup ? 'radio' : field instanceof PDFSignature ? 'signature' : 'select';
    const name = field.getName();
    const listed = field instanceof PDFDropdown || field instanceof PDFOptionList
      ? field.acroField.getOptions().map((o) => (o.display ?? o.value).decodeText()) : undefined;
    const made = await this.add({
      page, rect, type, label: text(own.lookup(n('TU'))), options: listed,
      name: name.slice(name.lastIndexOf('.') + 1).replace(/ \d+$/, ''),
      ...(field instanceof PDFRadioGroup ? { group: name, value: this.radioValues(field)[index].replace(/ \d+$/, '') } : {}),
    }, vp);
    const da = text(dict.lookup(n('DA'))) || field.acroField.getDefaultAppearance() || '';
    const size = Number(/([\d.]+)\s+Tf/.exec(da)?.[1] ?? 0);
    const has = (flag: number) => field.acroField.hasFlag(flag);
    await this.change(idOf(made.ref), {
      border: !!dict.lookupMaybe(n('MK'), PDFDict)?.has(n('BC')),
      ...(type === 'radio' ? {} : { required: has(AcroFieldFlags.Required), readOnly: has(AcroFieldFlags.ReadOnly) }),
      ...(field instanceof PDFTextField ? { multiline: field.isMultiline(), maxLen: field.getMaxLength() ?? null } : {}),
      ...(type === 'text' || type === 'select' ? { fontSize: size } : {}),
    });
    const scripts = field instanceof PDFTextField ? this.scripts(field) : {};
    if (Object.keys(scripts).length) {
      this.writeScripts(made.field, {}, scripts);
      this.writeOrder();
    }
    return made;
  }

  remove(id: string) {
    const { field, ref, index } = this.find(id);
    if (field instanceof PDFSignature && field.acroField.dict.has(n('V'))) throw new FormBuilderError('signed');
    const name = field.getName();
    for (const page of this.doc.getPages()) page.node.removeAnnot(ref);
    const kids = field.acroField.Kids();
    if (kids && kids.size() > 1) {
      const values = field instanceof PDFRadioGroup ? this.radioValues(field) : [];
      kids.remove(index);
      if (field instanceof PDFRadioGroup) this.writeRadioValues(field, values.filter((_, i) => i !== index));
    } else {
      this.form.acroForm.removeField(field.acroField as PDFAcroTerminal);
      const order = this.form.acroForm.dict.lookup(n('CO'));
      const at = order instanceof PDFArray ? order.asArray().indexOf(field.ref) : -1;
      if (at >= 0) (order as PDFArray).remove(at);
      this.doc.context.delete(field.ref);
      this.doc.context.delete(ref);
      this.followName(name, null);
      return name;
    }
    this.doc.context.delete(ref);
    return name;
  }

  save() {
    return this.doc.save({ updateFieldAppearances: false });
  }
}

export async function addField(bytes: Uint8Array, field: NewField, vp: PageViewport): Promise<BuildResult> {
  const b = await Builder.open(bytes);
  const made = await b.add(field, vp);
  return { bytes: await b.save(), id: idOf(made.ref), name: made.field.getName() };
}

/** `vp` is the viewport of the field's page; it is needed to move or resize the field. */
export async function changeField(bytes: Uint8Array, id: string, change: FieldChange, vp?: PageViewport): Promise<BuildResult> {
  const b = await Builder.open(bytes);
  const { field } = await b.change(id, change, vp);
  return { bytes: await b.save(), id, name: field.getName() };
}

/** A copy with the same settings and a name of its own; a radio button's copy joins the same group. */
export async function copyField(bytes: Uint8Array, id: string, page: number, rect: Rect, vp: PageViewport): Promise<BuildResult> {
  const b = await Builder.open(bytes);
  const made = await b.copy(id, rect, page, vp);
  return { bytes: await b.save(), id: idOf(made.ref), name: made.field.getName() };
}

export async function removeField(bytes: Uint8Array, id: string): Promise<BuildResult> {
  const b = await Builder.open(bytes);
  const name = b.remove(id);
  return { bytes: await b.save(), id, name };
}

// ------------------------------------------------------------ help with drawing

export interface PlacedText { str: string; rect: Rect }

/** The words printed next to a new field, such as "Full name:", to name it after. Empty when there are none close by. */
export function nearbyLabel(items: PlacedText[], box: Rect, type: NewFieldType): string {
  const words = items.filter((i) => i.str.trim() && i.rect.w > 0);
  const middle = box.y + box.h / 2;
  // beside a tall box, its first line counts
  const line = (i: PlacedText) => {
    const y = i.rect.y + i.rect.h / 2;
    return Math.abs(y - middle) < Math.max(box.h / 2, i.rect.h * 0.6) || Math.abs(y - (box.y + i.rect.h / 2)) < i.rect.h * 0.8;
  };
  const collect = (list: PlacedText[], dir: 1 | -1, from: number, reach: number): string => {
    // from the box outwards, up to the first wide gap
    const edge = (i: PlacedText) => (dir > 0 ? i.rect.x : i.rect.x + i.rect.w);
    const sorted = list.filter((i) => (edge(i) - from) * dir > -3).sort((a, b) => (edge(a) - edge(b)) * dir);
    const found: PlacedText[] = [];
    let at = from;
    for (const i of sorted) {
      const gap = (edge(i) - at) * dir;
      if (gap > (found.length ? i.rect.h * 0.9 : reach)) break;
      if (found.length && Math.abs(i.rect.y + i.rect.h / 2 - (found[0].rect.y + found[0].rect.h / 2)) > i.rect.h * 0.6) continue;
      found.push(i);
      at = dir > 0 ? i.rect.x + i.rect.w : i.rect.x;
    }
    found.sort((a, b) => a.rect.x - b.rect.x);
    let out = '';
    found.forEach((i, k) => {
      const before = found[k - 1];
      out += (before && i.rect.x - (before.rect.x + before.rect.w) > i.rect.h * 0.12 ? ' ' : '') + i.str;
    });
    return out.replace(/[\s:._…*]+$/, '').replace(/\s+/g, ' ').trim();
  };
  const beside = words.filter(line);
  const left = () => collect(beside, -1, box.x, 160);
  const right = () => collect(beside, 1, box.x + box.w, type === 'checkbox' || type === 'radio' ? 40 : 60);
  const above = () => {
    const over = words.filter((i) => i.rect.y + i.rect.h <= box.y + 3 && box.y - (i.rect.y + i.rect.h) < i.rect.h * 1.2 && i.rect.x < box.x + box.w && i.rect.x + i.rect.w > box.x);
    const first = over.sort((a, b) => a.rect.x - b.rect.x)[0];
    return first ? collect(over, 1, first.rect.x, 10) : '';
  };
  const found = type === 'checkbox' || type === 'radio' ? right() || left() : left() || above() || right();
  return found.length > 60 ? '' : found;
}

/** Moves the edges of a box onto those of nearby fields, so that rows and columns line up. */
export function snapBox(box: Rect, others: Rect[], tolerance: number, resize = false): Rect {
  const best = (edges: number[], lines: number[]) => {
    let d = 0, near = tolerance;
    for (const e of edges) for (const l of lines) if (Math.abs(l - e) < near) { near = Math.abs(l - e); d = l - e; }
    return d;
  };
  const xs = others.flatMap((o) => [o.x, o.x + o.w]), ys = others.flatMap((o) => [o.y, o.y + o.h]);
  if (resize) {
    const dw = best([box.x + box.w], xs), dh = best([box.y + box.h], ys);
    return { ...box, w: Math.max(MIN_FIELD_SIZE, box.w + dw), h: Math.max(MIN_FIELD_SIZE, box.h + dh) };
  }
  return { ...box, x: box.x + best([box.x, box.x + box.w], xs), y: box.y + best([box.y, box.y + box.h], ys) };
}

/** The text of a page with its place in page units, for `nearbyLabel`. */
export async function pageText(page: PDFPageProxy, vp: PageViewport): Promise<PlacedText[]> {
  const { items } = await page.getTextContent();
  return items.flatMap((i) => {
    if (!('str' in i) || !i.str.trim()) return [];
    const [a, b, , , x, y] = i.transform as number[];
    const len = Math.hypot(a, b) || 1;
    const [cos, sin] = [a / len, b / len];
    const h = i.height || len;
    const corners = [[0, 0], [i.width, 0], [0, h], [i.width, h]].map(([u, v]) => vp.convertToViewportPoint(x + u * cos - v * sin, y + u * sin + v * cos));
    const xs = corners.map((c) => c[0]), ys = corners.map((c) => c[1]);
    return [{ str: i.str, rect: { x: Math.min(...xs), y: Math.min(...ys), w: Math.max(...xs) - Math.min(...xs), h: Math.max(...ys) - Math.min(...ys) } }];
  });
}
