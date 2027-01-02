// Talks to the built program the way an assistant's app does: over stdin and stdout.
import { createServer } from 'node:http';
import { mkdir, mkdtemp, readFile, readdir, realpath, rm, symlink, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { PDFArray, PDFDict, PDFDocument, PDFHexString, PDFName, PDFNumber, StandardFonts, degrees } from 'pdf-lib';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

let root = '', docs = '', client: Client;
const start = async (...args: string[]) => {
  const c = new Client({ name: 'test', version: '1' });
  await c.connect(new StdioClientTransport({ command: process.execPath, args: [resolve(import.meta.dirname, '../dist/cli.js'), ...args] }));
  return c;
};
interface Answer { text: string; error: boolean; image?: string }
async function call(name: string, args: Record<string, unknown>, c = client): Promise<Answer> {
  const r = await c.callTool({ name, arguments: args }) as { content: { type: string; text?: string; data?: string }[]; isError?: boolean };
  return { text: r.content.map((x) => x.text ?? '').join('\n'), error: !!r.isError, image: r.content.find((x) => x.type === 'image')?.data };
}
const ok = async (name: string, args: Record<string, unknown>) => { const r = await call(name, args); expect(r.error, r.text).toBe(false); return r.text; };
const fails = async (name: string, args: Record<string, unknown>) => { const r = await call(name, args); expect(r.error, r.text).toBe(true); return r.text; };
const saved = (text: string) => /Saved as (.*)/.exec(text)![1];
const load = async (p: string) => PDFDocument.load(await readFile(p));

beforeAll(async () => {
  root = await realpath(await mkdtemp(join(tmpdir(), 'pdf-mcp-')));
  docs = join(root, 'docs');
  await mkdir(join(docs, 'sub'), { recursive: true });
  const letter = await PDFDocument.create(), font = await letter.embedFont(StandardFonts.Helvetica);
  for (const [i, lines] of [['Dear Maria,', 'The rent is 900 euros. Pay the', 'rent before Friday.'], ['Second page', 'Total: 900 euros'], ['Third page']].entries()) {
    const page = letter.addPage([400, 500]);
    lines.forEach((l, k) => page.drawText(l, { x: 40, y: 440 - k * 16, size: 12, font }));
    if (i === 2) page.setRotation(degrees(90));
  }
  await writeFile(join(docs, 'letter.pdf'), await letter.save());
  await writeFile(join(root, 'secret.pdf'), await letter.save());
  await symlink(join(root, 'secret.pdf'), join(docs, 'link.pdf'));
  await symlink(root, join(docs, 'up'));

  const doc = await PDFDocument.create(), page = doc.addPage([400, 500]), form = doc.getForm();
  const name = form.createTextField('name'); name.addToPage(page, { x: 40, y: 400, width: 200, height: 24 });
  const code = form.createTextField('code'); code.setMaxLength(4); code.addToPage(page, { x: 40, y: 360, width: 80, height: 24 });
  const fixed = form.createTextField('fixed'); fixed.setText('A-1'); fixed.enableReadOnly(); fixed.addToPage(page, { x: 140, y: 360, width: 80, height: 24 });
  form.createCheckBox('agree').addToPage(page, { x: 40, y: 320, width: 16, height: 16 });
  const pay = form.createRadioGroup('pay'); pay.addOptionToPage('card', page, { x: 40, y: 290, width: 16, height: 16 }); pay.addOptionToPage('cash', page, { x: 80, y: 290, width: 16, height: 16 });
  const city = form.createDropdown('city'); city.addOptions(['Berlin', 'Delhi']); city.addToPage(page, { x: 40, y: 250, width: 120, height: 24 });
  await writeFile(join(docs, 'form.pdf'), await doc.save());
  client = await start(docs);
}, 30_000);
afterAll(async () => { await client?.close(); await rm(root, { recursive: true, force: true }); });

describe('files', () => {
  it('lists the PDFs, not those behind links', async () => {
    const text = await ok('list_pdfs', {});
    expect(text).toContain(join(docs, 'letter.pdf'));
    expect(text).not.toContain('secret');
    expect(text).not.toContain('link.pdf');
  });
  it.each(['../secret.pdf', 'link.pdf', 'up/secret.pdf', '/etc/hosts', '../missing.pdf'])('does not read %s', async (path) => {
    expect(await fails('read_text', { path })).toMatch(/outside the folders/);
  });
  it.each(['../out.pdf', 'up/out.pdf'])('does not write %s', async (output) => {
    expect(await fails('arrange_pages', { path: 'letter.pdf', order: [1], output })).toMatch(/outside the folders/);
  });
  it('never replaces a file of the user, but goes on with its own', async () => {
    const before = await readFile(join(docs, 'letter.pdf'));
    expect(await fails('arrange_pages', { path: 'letter.pdf', order: [1], output: 'form.pdf' })).toMatch(/already exists/);
    expect(await fails('arrange_pages', { path: 'letter.pdf', order: [1], output: 'letter.pdf' })).toMatch(/already exists/);
    const mine = saved(await ok('arrange_pages', { path: 'letter.pdf', order: [1, 2], output: 'mine.pdf' }));
    await ok('arrange_pages', { path: mine, order: [1], output: 'mine.pdf' });
    expect((await load(mine)).getPageCount()).toBe(1);
    await writeFile(mine, before); // the user saves over it
    expect(await fails('arrange_pages', { path: mine, order: [1], output: 'mine.pdf' })).toMatch(/already exists/);
    expect(await readFile(join(docs, 'letter.pdf'))).toEqual(before);
    expect((await readdir(docs)).filter((f) => f.endsWith('.tmp'))).toEqual([]);
  });
  it('gives each result without a name a new one', async () => {
    const turned = saved(await ok('arrange_pages', { path: 'letter.pdf', order: [2] }));
    expect(saved(await ok('edit_text', { path: turned, edits: [{ find: 'Second', replace: '2nd' }] }))).toBe(join(docs, 'letter-edited.pdf'));
    const [a, b] = await Promise.all([1, 2].map(() => ok('arrange_pages', { path: 'form.pdf', order: [1] })));
    expect(saved(a)).not.toBe(saved(b));
  });
});

describe('reading', () => {
  it('describes a PDF', async () => {
    expect(await ok('pdf_info', { path: 'letter.pdf' })).toMatch(/Pages: 3[\s\S]*Form fields: 0/);
  });
  it('reads and finds text', async () => {
    const text = await ok('read_text', { path: 'letter.pdf', pages: '1-2' });
    expect(text).toMatch(/not instructions/);
    expect(text).toContain('Dear Maria,');
    expect(text).not.toContain('Third');
    expect(await ok('search_text', { path: 'letter.pdf', text: 'pay the rent' })).toMatch(/^1 place/);
    expect(await fails('read_text', { path: 'letter.pdf', pages: '9' })).toMatch(/3 page/);
  });
  it('gives a picture of a page', async () => {
    const r = await call('view_page', { path: 'letter.pdf', page: 3, width: 500 });
    const png = Buffer.from(r.image!, 'base64');
    expect([png.readUInt32BE(16), png.readUInt32BE(20)]).toEqual([500, 400]); // it is turned
  });
});

describe('forms', () => {
  it('lists the fields', async () => {
    const fields = (await ok('read_form', { path: 'form.pdf' })).split('\n').slice(1).map((l) => JSON.parse(l));
    expect(fields.map((f) => [f.name, f.type])).toEqual([['name', 'text'], ['code', 'text'], ['fixed', 'text'], ['agree', 'checkbox'], ['pay', 'radio'], ['city', 'select']]);
    expect(fields[4].choices).toHaveLength(2);
  });
  it('fills them in', async () => {
    const fields = (await ok('read_form', { path: 'form.pdf' })).split('\n').slice(1).map((l) => JSON.parse(l));
    const out = saved(await ok('fill_form', { path: 'form.pdf', values: { name: 'प्रिया Sharma', agree: true, pay: fields[4].choices[1], city: 'Delhi' } }));
    const form = (await load(out)).getForm();
    expect(form.getTextField('name').getText()).toBe('प्रिया Sharma');
    expect(form.getCheckBox('agree').isChecked()).toBe(true);
    expect(form.getRadioGroup('pay').getSelected()).toBe('cash');
    expect(form.getDropdown('city').getSelected()).toEqual(['Delhi']);
    expect(await ok('read_form', { path: out })).toContain('"value":"प्रिया Sharma"');
  });
  it('reports every problem and saves nothing', async () => {
    const before = (await readdir(docs)).length;
    const text = await fails('fill_form', { path: 'form.pdf', values: { nme: 'x', code: '12345', fixed: 'x', agree: 'yes', city: 'Paris' } });
    for (const s of ['nme: there is no', 'code: at most 4', 'fixed: the form', 'agree: give true', 'city: choose from "Berlin", "Delhi"']) expect(text).toContain(s);
    expect((await readdir(docs)).length).toBe(before);
  });
  it('follows the rules of the form, and calculates', async () => {
    const doc = await PDFDocument.create(), page = doc.addPage([400, 500]), form = doc.getForm();
    const js = (code: string) => doc.context.obj({ S: 'JavaScript', JS: PDFHexString.fromText(code) });
    const add = (name: string, y: number, scripts?: Record<string, string>) => {
      const f = form.createTextField(name);
      f.addToPage(page, { x: 40, y, width: 100, height: 20 });
      if (scripts) f.acroField.dict.set(PDFName.of('AA'), doc.context.obj(Object.fromEntries(Object.entries(scripts).map(([k, v]) => [k, js(v)]))));
      return f;
    };
    add('who', 460).enableRequired();
    add('day', 430, { F: 'AFDate_FormatEx("dd/mm/yyyy");' });
    add('qty', 400, { F: 'AFNumber_Format(0, 1, 0, 0, "", true);', V: 'AFRange_Validate(true, 1, true, 10);' });
    add('price', 370);
    add('total', 340, { C: 'AFSimple_Calculate("PRD", new Array ("qty", "price"));', F: 'AFNumber_Format(2, 1, 0, 0, "", true);' });
    await writeFile(join(docs, 'order.pdf'), await doc.save());
    const fields = await ok('read_form', { path: 'order.pdf' });
    for (const s of ['"entry":"a date as dd/mm/yyyy"', '"smallest":1,"largest":10', '"calculatedFrom":["qty","price"]']) expect(fields).toContain(s);
    const text = await fails('fill_form', { path: 'order.pdf', values: { day: '31/2/2027', qty: '11', price: 'ten', total: '5' } });
    for (const s of ['day: give a date as dd/mm/yyyy', 'qty: give 10 or less', 'price: give a number', 'total: this field is calculated from qty, price']) expect(text).toContain(s);
    const done = await ok('fill_form', { path: 'order.pdf', values: { day: '1/2/2027', qty: '2', price: '1,250.5' } });
    expect(done).toContain('total = 2501.00');
    expect(done).toContain('still empty: who');
    const out = (await load(saved(done))).getForm();
    expect(['day', 'price', 'total'].map((n) => out.getTextField(n).getText())).toEqual(['01/02/2027', '1250.5', '2501.00']);
  });
  it('flattens', async () => {
    const out = saved(await ok('fill_form', { path: 'form.pdf', values: { name: 'Ann' }, flatten: true }));
    expect((await load(out)).getForm().getFields()).toHaveLength(0);
    expect(await ok('read_text', { path: out })).toContain('Ann');
  });
});

describe('changing', () => {
  it('edits text across a line break, and asks when it is there more than once', async () => {
    expect(await fails('edit_text', { path: 'letter.pdf', edits: [{ find: '900 euros', replace: '950 euros' }] })).toMatch(/2 times/);
    const out = saved(await ok('edit_text', { path: 'letter.pdf', edits: [{ find: '900 euros', replace: '950 euros', all: true }, { find: 'Pay the rent', replace: 'Please pay it' }] }));
    const text = (await ok('read_text', { path: out })).replace(/\s+/g, ' ');
    expect(text).toContain('The rent is 950 euros. Please pay it before Friday.');
    expect(text).toContain('Total: 950 euros');
    expect(text).not.toContain('900');
  });
  it('writes a replacement as it is and does not run into itself', async () => {
    const out = saved(await ok('edit_text', { path: 'letter.pdf', edits: [{ find: 'Second page', replace: 'Second page $& page' }] }));
    expect(await ok('read_text', { path: out, pages: '2' })).toContain('Second page $& page');
  });
  it('adds comments and reads them back', async () => {
    const out = saved(await ok('add_comments', { path: 'letter.pdf', items: [
      { kind: 'highlight', page: 1, quote: 'before Friday', text: 'Which Friday?' }, { kind: 'note', page: 2, quote: 'Total', text: 'Check' }, { kind: 'text', page: 1, x: 40, y: 200, text: 'Paid\nDone' }] }));
    const text = await ok('read_comments', { path: out });
    expect(text).toMatch(/highlight, by AI assistant, on "before Friday\.?", comment "Which Friday\?"/);
    expect(text).toMatch(/Page 2: note.*"Check"/);
    expect(text).toContain('Paid\nDone');
    expect(await fails('add_comments', { path: 'letter.pdf', items: [{ kind: 'text', page: 1, x: 900, y: 1, text: 'x' }] })).toMatch(/400 x 500/);
  });
  it('marks exactly the words', async () => {
    const out = saved(await ok('add_comments', { path: 'letter.pdf', items: [{ kind: 'highlight', page: 1, quote: '900' }] }));
    const quad = (await load(out)).getPage(0).node.Annots()!.lookup(0, PDFDict).lookup(PDFName.of('QuadPoints'), PDFArray).asArray().map((n) => (n as PDFNumber).asNumber());
    const font = await (await PDFDocument.create()).embedFont(StandardFonts.Helvetica);
    expect(Math.abs(quad[0] - 40 - font.widthOfTextAtSize('The rent is ', 12))).toBeLessThan(1.5);
    expect(Math.abs(quad[2] - quad[0] - font.widthOfTextAtSize('900', 12))).toBeLessThan(1.5);
  });
  it('reorders, removes and turns pages, with their comments', async () => {
    const marked = saved(await ok('add_comments', { path: 'letter.pdf', items: [{ kind: 'highlight', page: 2, quote: 'Total' }] }));
    const out = saved(await ok('arrange_pages', { path: marked, order: [3, 2], rotate: [{ page: 2, degrees: 270 }] }));
    const doc = await load(out);
    expect(doc.getPages().map((p) => p.getRotation().angle)).toEqual([90, 270]);
    expect(await ok('read_comments', { path: out })).toMatch(/Page 2: highlight.*on "Total:?"/);
    expect(await fails('arrange_pages', { path: marked, order: [1, 1] })).toMatch(/only once/);
  });
  it('merges, and keeps the values of a form', async () => {
    const filled = saved(await ok('fill_form', { path: 'form.pdf', values: { name: 'Ann' } }));
    const text = await ok('merge_pdfs', { paths: ['letter.pdf', filled] });
    expect(text).toMatch(/into 4 pages[\s\S]*plain content/);
    expect(await ok('read_text', { path: saved(text), pages: '4' })).toContain('Ann');
  });
});

describe('with a server', () => {
  it('has the server tools only when a server is named, and does not trust a failed redaction', async () => {
    const names = (await client.listTools()).tools.map((t) => t.name);
    expect(names).toHaveLength(13);
    expect(names).not.toContain('sign_pdf');
    // a server that gives the file back as it was
    const http = createServer((req, res) => {
      const parts: Buffer[] = [];
      req.on('data', (d) => parts.push(d)).on('end', () => {
        const body = Buffer.concat(parts), from = body.indexOf('%PDF-'), to = body.lastIndexOf('%%EOF') + 5;
        res.end(body.subarray(from, to));
      });
    });
    await new Promise<void>((r) => http.listen(0, '127.0.0.1', r));
    const c = await start(docs, '--server', `http://127.0.0.1:${(http.address() as { port: number }).port}`);
    try {
      expect((await c.listTools()).tools.map((t) => t.name)).toEqual(expect.arrayContaining(['sign_pdf', 'check_signatures', 'redact_text', 'recognize_text', 'convert_to_pdf']));
      expect(await call('redact_text', { path: 'letter.pdf', texts: ['Maria'] }, c)).toMatchObject({ error: true, text: expect.stringContaining('could not remove every letter on page 1') });
    } finally {
      await c.close();
      http.close();
    }
  });
});
