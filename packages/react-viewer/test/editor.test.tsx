/**
 * The whole editor as a component (PdfEditor), with a real PDF: what the app around it gets back, and what the editor
 * leaves alone on the page.
 */
import { StrictMode, act, createRef } from 'react';
import { createRoot } from 'react-dom/client';
import type { Root } from 'react-dom/client';
import { PDFDocument, PDFName, PDFString } from 'pdf-lib';
import { afterEach, beforeAll, describe, expect, it, vi } from 'vitest';
import { LANGUAGE_CODES, PdfEditor, setPdfWorkerSrc } from '../src/editor';
import type { PdfEditorHandle, PdfEditorProps } from '../src/editor';
import { scopeSelector } from '../build-plugins';

const square = (name: string) => `<?xml version="1.0"?><xfdf xmlns="http://ns.adobe.com/xfdf/"><annots><square page="0" rect="100,400,300,500" color="#FF0000" name="${name}" title="A"/></annots></xfdf>`;

async function form() {
  const doc = await PDFDocument.create();
  const page = doc.addPage([300, 600]);
  doc.addPage([300, 600]);
  doc.getForm().createTextField('Name').addToPage(page, { x: 20, y: 500, width: 100, height: 20 });
  return doc.save();
}

class NoObserver { observe() {} unobserve() {} disconnect() {} }
beforeAll(() => {
  setPdfWorkerSrc(new URL('../node_modules/pdfjs-dist/build/pdf.worker.min.mjs', `file://${__filename}`).href);
  vi.stubGlobal('IS_REACT_ACT_ENVIRONMENT', true);
  vi.stubGlobal('ResizeObserver', NoObserver);
  vi.stubGlobal('IntersectionObserver', NoObserver);
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }));
  Blob.prototype.arrayBuffer ??= function (this: Blob) { // missing in jsdom
    return new Promise((resolve) => {
      const reader = new FileReader();
      reader.onload = () => resolve(reader.result as ArrayBuffer);
      reader.readAsArrayBuffer(this);
    });
  };
  Element.prototype.scrollTo ??= () => {};
  HTMLCanvasElement.prototype.getContext = (() => null) as never; // nothing is painted in jsdom
});

/** Lets React draw until `done`: inside a single act() it would draw only at the end. */
async function until(done: () => boolean) {
  for (const end = Date.now() + 4000; !done();) {
    if (Date.now() > end) throw new Error(`Nothing happened. On screen: ${box.textContent}`);
    await act(() => new Promise((r) => setTimeout(r, 10)));
  }
}
async function drawn(work: () => Promise<unknown>) {
  let state: 'busy' | 'done' | { error: unknown } = 'busy';
  await act(async () => { void work().then(() => { state = 'done'; }, (error: unknown) => { state = { error }; }); });
  await until(() => state !== 'busy');
  if (typeof state === 'object') throw (state as { error: unknown }).error;
}

let root: Root | null = null;
let box: HTMLElement;
async function show(props: PdfEditorProps) {
  const ref = createRef<PdfEditorHandle>();
  const onLoad = vi.fn();
  if (!root) {
    box = document.body.appendChild(document.createElement('div'));
    root = createRoot(box);
  }
  await act(async () => root!.render(<StrictMode><PdfEditor ref={ref} onLoad={onLoad} {...props} /></StrictMode>));
  if (props.document) await until(() => onLoad.mock.calls.length > 0);
  return { ref, onLoad };
}
const saveButton = () => box.querySelector<HTMLButtonElement>('.topbar button.primary');

afterEach(async () => {
  await act(async () => root?.unmount());
  root = null;
  box?.remove();
  localStorage.clear();
});

describe('PdfEditor', () => {
  it('opens a file once, also in StrictMode, and leaves the page and the browser storage alone', async () => {
    const before = document.documentElement.outerHTML.match(/<html[^>]*>/)![0];
    const file = await form();
    const { ref, onLoad } = await show({ document: file, documentName: 'lease.pdf', theme: 'dark' });
    expect(ref.current!.pageCount).toBe(2);
    expect(onLoad).toHaveBeenCalledTimes(1);
    expect(file.length).toBeGreaterThan(0); // the caller's bytes are still there
    expect(box.querySelector<HTMLElement>('.pdf-studio')!.dataset.theme).toBe('dark');
    expect(document.documentElement.outerHTML.match(/<html[^>]*>/)![0]).toBe(before);
    expect(localStorage.length).toBe(0);
  });

  it('starts with saved marks and answers, which are not unsaved changes', async () => {
    const { ref } = await show({ document: await form(), xfdf: square('kept'), formValues: { Name: 'Asha' } });
    expect(ref.current!.isDirty).toBe(false);
    expect(await ref.current!.exportXfdf()).toContain('kept');
    expect(await ref.current!.getFormValues()).toMatchObject({ Name: 'Asha' });
  });

  it('checks and calculates the form', async () => {
    const doc = await PDFDocument.create(), page = doc.addPage([300, 600]), f = doc.getForm();
    const js = (F: string) => doc.context.obj({ S: 'JavaScript', JS: PDFString.of(F) });
    for (const [i, name] of ['Name', 'Day', 'Qty', 'Price', 'Total'].entries()) f.createTextField(name).addToPage(page, { x: 20, y: 500 - i * 40, width: 100, height: 20 });
    f.getTextField('Name').enableRequired();
    f.getTextField('Day').acroField.dict.set(PDFName.of('AA'), doc.context.obj({ F: js('AFDate_FormatEx\\("dd/mm/yyyy"\\);') }));
    f.getTextField('Total').acroField.dict.set(PDFName.of('AA'), doc.context.obj({ C: js('AFSimple_Calculate\\("PRD", new Array \\("Qty", "Price"\\)\\);'), F: js('AFNumber_Format\\(2, 1, 0, 0, "", true\\);') }));
    const { ref } = await show({ document: await doc.save(), formValues: { Qty: '3', Price: '1.5' } });
    await until(() => box.querySelector<HTMLInputElement>('[aria-label="Total"]')?.value === '4.50');
    expect(ref.current!.isDirty).toBe(false);
    expect(await ref.current!.getFormProblems()).toEqual([{ name: 'Name', page: 1, problem: 'required' }]);
    await act(async () => ref.current!.setFormValues({ Day: '31/02/2027', Name: 'Asha', Qty: '4' }));
    await until(() => box.querySelector<HTMLInputElement>('[aria-label="Total"]')?.value === '6.00');
    expect(ref.current!.isDirty).toBe(true);
    expect(await ref.current!.getFormProblems()).toEqual([{ name: 'Day', page: 1, problem: 'date' }]);
    expect(box.querySelector('[aria-label="Day"]')!.getAttribute('aria-invalid')).toBe('true');
    const { pdf } = await (async () => ({ pdf: await ref.current!.getPdf() }))();
    expect((await PDFDocument.load(await pdf.arrayBuffer())).getForm().getTextField('Total').getText()).toBe('6.00');
  });

  it('counts marks added in onLoad as changes, and saves them', async () => {
    const onSave = vi.fn<(pdf: Blob, name: string) => Promise<void>>(async () => {});
    const onDirtyChange = vi.fn();
    const { ref } = await show({ document: await form(), documentName: 'lease.pdf', onSave, onDirtyChange });
    expect(saveButton()!.disabled).toBe(true);
    await act(async () => { ref.current!.importXfdf(square('new')); ref.current!.setFormValues({ Name: 'Ravi' }); });
    expect(ref.current!.isDirty).toBe(true);
    expect(saveButton()!.disabled).toBe(false);
    let after: boolean | undefined;
    await drawn(() => ref.current!.save().then(() => { after = ref.current!.isDirty; }));
    expect(after).toBe(false);
    expect(onSave).toHaveBeenCalledTimes(1);
    const [pdf, name] = onSave.mock.calls[0];
    expect(name).toBe('lease.pdf');
    const saved = await PDFDocument.load(await pdf.arrayBuffer());
    expect(saved.getForm().getTextField('Name').getText()).toBe('Ravi');
    expect(ref.current!.isDirty).toBe(false);
    expect(onDirtyChange.mock.calls).toEqual([[true], [false]]);

    // what was saved opens again with its marks
    await drawn(() => ref.current!.open(pdf, 'again.pdf'));
    expect(await ref.current!.exportXfdf()).toContain('new');
    expect(ref.current!.isDirty).toBe(false);
  });

  it('keeps the changes unsaved when saving fails, and says why', async () => {
    const onError = vi.fn();
    const { ref } = await show({ document: await form(), onSave: async () => { throw new Error('Disk full'); }, onError });
    await act(async () => ref.current!.importXfdf(square('new')));
    await drawn(() => ref.current!.save());
    expect(ref.current!.isDirty).toBe(true);
    expect(onError).toHaveBeenCalledWith('Disk full');
  });

  it('takes away the tools when it is read only', async () => {
    await show({ document: await form(), readOnly: true, onSave: vi.fn() });
    expect(box.querySelector('.toolbar')).toBeNull();
    expect(saveButton()).toBeNull();
  });

  it('turns features off', async () => {
    await show({ document: await form(), features: { measure: false, editText: false, open: false } });
    const tools = [...box.querySelectorAll('.tool')].map((b) => b.getAttribute('aria-label'));
    expect(tools).toContain('Highlight text');
    expect(tools).toContain('Build a form');
    expect(tools.join()).not.toMatch(/Measure|Edit the text/);
    expect(tools.join()).not.toMatch(/redact/); // needs a server
    expect(box.textContent).not.toContain('Open');
  });

  it('reports a file that is not a PDF', async () => {
    const onError = vi.fn();
    await show({ onError });
    await act(async () => root!.render(<PdfEditor document={new TextEncoder().encode('hello')} onError={onError} />));
    await until(() => onError.mock.calls.length > 0);
  });

  it('shows another language, and turns the layout around for Arabic', async () => {
    expect(LANGUAGE_CODES).toHaveLength(23);
    await show({ language: 'ar' });
    await until(() => !!box.querySelector('.app'));
    expect(box.querySelector<HTMLElement>('.pdf-studio')!.dir).toBe('rtl');
    expect(document.documentElement.dir).toBe('');
  });
});

describe('scopeSelector', () => {
  it.each([
    [':root', ['.pdf-studio']],
    ['body', ['.pdf-studio']],
    ['html', []],
    ['*', ['.pdf-studio', '.pdf-studio *']],
    [":root[data-theme='dark']", [".pdf-studio[data-theme='dark']"]],
    [":root[data-theme='dark'] .field", [".pdf-studio[data-theme='dark'] .field"]],
    ["[dir='rtl'] .icon", [".pdf-studio[dir='rtl'] .icon"]],
    ['button:hover', ['.pdf-studio button:hover']],
  ])('%s', (from, to) => expect(scopeSelector(from)).toEqual(to));
});
