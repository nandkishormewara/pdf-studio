/** A saved answer is on screen once: in the control, not also in the page below it. */
import { PDFDocument, PDFName, PDFNumber, rgb } from 'pdf-lib';
import { describe, expect, it } from 'vitest';
import { canLeaveOutFields, readPageInteractive } from '../../../web/src/sdk/forms';

async function filled(change?: (doc: PDFDocument) => void) {
  const doc = await PDFDocument.create();
  const page = doc.addPage([400, 300]);
  const form = doc.getForm();
  const name = form.createTextField('Name');
  name.setText('Asha');
  name.addToPage(page, { x: 20, y: 200, width: 150, height: 20, borderColor: rgb(1, 0, 0), backgroundColor: rgb(1, 1, 0.8), textColor: rgb(0, 0, 1) });
  const plain = form.createTextField('Plain');
  plain.setText('Ravi');
  plain.addToPage(page, { x: 20, y: 160, width: 150, height: 20, borderWidth: 0, backgroundColor: rgb(1, 1, 1) });
  form.createButton('Send').addToPage('Send', page, { x: 20, y: 100, width: 80, height: 20 });
  change?.(doc);
  const pdfjs = await import('pdfjs-dist/legacy/build/pdf.mjs');
  const pdf = await pdfjs.getDocument({ data: await doc.save(), verbosity: 0 }).promise;
  const p = await pdf.getPage(1);
  /** All text PDF.js draws on the page. */
  const drawn = async (annotationMode: number) => {
    const { argsArray, fnArray } = await p.getOperatorList({ annotationMode });
    return fnArray.map((fn, i) => (fn === pdfjs.OPS.showText ? argsArray[i][0].map((g: { unicode?: string }) => g.unicode ?? '').join('') : '')).join('|');
  };
  return { pdf, p, drawn, mode: pdfjs.AnnotationMode, annotations: await p.getAnnotations({ intent: 'display' }) };
}
const hide = (doc: PDFDocument, field: string) => doc.getForm().getField(field).acroField.getWidgets()[0].dict.set(PDFName.of('F'), PDFNumber.of(2));

describe('filled in fields', () => {
  it('are left out of the page, which keeps its buttons', async () => {
    const { drawn, mode, annotations } = await filled();
    expect(await drawn(mode.ENABLE)).toMatch(/Asha.*Ravi.*Send/);
    expect(canLeaveOutFields(annotations)).toBe(true);
    const page = await drawn(mode.ENABLE_FORMS);
    expect(page).toContain('Send');
    expect(page).not.toMatch(/Asha|Ravi/);
  });

  it('keep their own colours in the control', async () => {
    const { pdf, p } = await filled();
    const { widgets } = await readPageInteractive(pdf as never, p as never, 0, p.getViewport({ scale: 1 }) as never);
    expect(widgets.find((w) => w.name === 'Name')).toMatchObject({ initial: 'Asha', colors: { text: 'rgb(0 0 255)', border: 'rgb(255 0 0)', fill: 'rgb(255 255 204)' } });
    expect(widgets.find((w) => w.name === 'Plain')!.colors).toMatchObject({ border: undefined, fill: undefined });
  });

  it('are drawn as usual when leaving them out would show a hidden button', async () => {
    const { annotations } = await filled((doc) => hide(doc, 'Send'));
    expect(canLeaveOutFields(annotations)).toBe(false);
    const hiddenText = await filled((doc) => hide(doc, 'Name'));
    expect(canLeaveOutFields(hiddenText.annotations)).toBe(true);
  });
});
