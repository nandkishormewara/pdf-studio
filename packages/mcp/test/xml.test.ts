import { afterAll, beforeAll, describe, expect, it, vi } from 'vitest';
import { runsToXhtml, xhtmlToRuns } from '../../../web/src/sdk/richtext';
import { DOMParser } from '../src/xml';

beforeAll(() => { vi.stubGlobal('DOMParser', DOMParser); });
afterAll(() => { vi.unstubAllGlobals(); });

describe('rich text of comments', () => {
  it('reads what the editor writes', () => {
    const runs = [{ text: 'Pay ' }, { text: '< 5 & "now"', bold: true, color: '#d92d20' }, { text: '\nनमस्ते', italic: true }];
    const read = xhtmlToRuns(runsToXhtml(runs, '#000000', 12))!;
    expect(read.map((r) => r.text).join('')).toBe('Pay < 5 & "now"\nनमस्ते');
    expect(read.find((r) => r.text.includes('now'))).toMatchObject({ bold: true, color: '#d92d20' });
  });
  it('reads entities, CDATA, comments, prefixes and empty elements', () => {
    expect(xhtmlToRuns('<?xml version="1.0"?><!DOCTYPE x><h:body xmlns:h="x"><!-- <b> --><h:p>&#65;&#x1F600;<![CDATA[<&>]]><h:br/>b</h:p></h:body>')!.map((r) => r.text).join('')).toBe('A😀<&>\nb');
  });
  it.each(['', 'text', '<p>', '<p></b>', '</p>', '<p a=1></p>', '<p a="1></p>', '<', '<p', '<!--', '<![CDATA['])('refuses %j', (xml) => {
    expect(xhtmlToRuns(xml)).toBeNull();
  });
  it('is quick with hostile input', () => {
    const start = performance.now(), n = 300_000;
    for (const s of ['<b>'.repeat(n), `<p ${'a '.repeat(n)}`, `<p${' '.repeat(n)}`, '<p>' + '&'.repeat(n) + '</p>', '<'.repeat(n), `<p ${'a="1" '.repeat(100_000)}`, `<p>${'<b/>'.repeat(100_000)}</p>`]) xhtmlToRuns(s);
    expect(performance.now() - start).toBeLessThan(3000);
  });
});
