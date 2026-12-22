import { useEffect, useMemo, useRef, useState } from 'react';
import type { PDFDocumentProxy } from 'pdfjs-dist';
import { useT } from '../i18n';
import { compareText } from '../sdk/compare';
import type { CompareSide, TextChange } from '../sdk/compare';
import { ExtractCancelled, extractText } from '../sdk/extract';
import type { PageText } from '../sdk/extract';
import type { PageSize } from '../sdk/types';
import { Icon } from './Icon';

export interface CompareDoc {
  pdf: PDFDocumentProxy;
  name: string;
  pageSizes: PageSize[];
}
type Which = 'before' | 'after';

const pageList = (pages: number[]) => (pages.length > 8 ? `${pages.slice(0, 8).map((p) => p + 1).join(', ')}…` : pages.map((p) => p + 1).join(', '));

/** Draws a page `width` CSS pixels wide on a new canvas. Null once cancelled. */
async function drawPage(pdf: PDFDocumentProxy, index: number, width: number, onTask: (cancel: () => void) => void): Promise<HTMLCanvasElement | null> {
  const page = await pdf.getPage(index + 1);
  const dpr = Math.min(window.devicePixelRatio || 1, 2);
  const viewport = page.getViewport({ scale: (width * dpr) / page.getViewport({ scale: 1 }).width });
  const canvas = document.createElement('canvas');
  canvas.width = Math.round(viewport.width);
  canvas.height = Math.round(viewport.height);
  const task = page.render({ canvas, viewport });
  onTask(() => task.cancel());
  try {
    await task.promise;
    return canvas;
  } catch {
    return null; // cancelled
  }
}

/** One page with the changes on it marked. Drawn only while near the visible part of its column. */
function ComparedPage({ doc, index, width, marks, active, which }: {
  doc: CompareDoc; index: number; width: number; which: Which; active: number;
  marks: { change: number; box: { x: number; y: number; w: number; h: number } }[];
}) {
  const t = useT();
  const ref = useRef<HTMLDivElement>(null);
  const holder = useRef<HTMLDivElement>(null);
  const [near, setNear] = useState(false);
  const size = doc.pageSizes[index];

  useEffect(() => {
    const obs = new IntersectionObserver(([e]) => setNear(e.isIntersecting), { root: ref.current!.closest('.compare-column'), rootMargin: '600px' });
    obs.observe(ref.current!);
    return () => obs.disconnect();
  }, []);
  useEffect(() => {
    const el = holder.current!;
    if (!near || !width) { el.replaceChildren(); return; }
    let stop: (() => void) | null = null, cancelled = false;
    drawPage(doc.pdf, index, width, (c) => { stop = c; if (cancelled) c(); }).then((c) => { if (c && !cancelled) el.replaceChildren(c); }, () => {});
    return () => { cancelled = true; stop?.(); };
  }, [doc, index, near, width]);

  const pct = (v: number, of: number) => `${(100 * v) / of}%`;
  return (
    <div className="compare-page" ref={ref} data-page={index} style={{ aspectRatio: `${size.width} / ${size.height}` }} role="img" aria-label={t('Page {n}', { n: index + 1 })}>
      <div ref={holder} className="compare-canvas" />
      {marks.map((m, i) => (
        <span key={i} data-change={m.change} className={`compare-mark ${which} ${m.change === active ? 'active' : ''}`}
          style={{ left: pct(m.box.x, size.width), top: pct(m.box.y, size.height), width: pct(m.box.w, size.width), height: pct(m.box.h, size.height) }} />
      ))}
    </div>
  );
}

function Column({ doc, which, changes, active, onPick }: { doc: CompareDoc; which: Which; changes: TextChange[]; active: number; onPick: (i: number) => void }) {
  const t = useT();
  const ref = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(0);
  const marks = useMemo(() => {
    const byPage: { change: number; box: CompareSide['boxes'][number]['box'] }[][] = doc.pageSizes.map(() => []);
    changes.forEach((c, change) => c[which].boxes.forEach((b) => byPage[b.page]?.push({ change, box: b.box })));
    return byPage;
  }, [doc, changes, which]);

  useEffect(() => {
    const el = ref.current!;
    const obs = new ResizeObserver(() => setWidth(Math.max(0, el.clientWidth - 24)));
    obs.observe(el);
    return () => obs.disconnect();
  }, []);
  // bring the chosen change into the upper third of the column
  useEffect(() => {
    const at = changes[active]?.[which].at;
    const el = ref.current!;
    const page = at && el.querySelector<HTMLElement>(`[data-page="${at.page}"]`);
    if (page) el.scrollTo({ top: page.offsetTop + (at.y / doc.pageSizes[at.page].height) * page.offsetHeight - el.clientHeight / 3 });
  }, [active, changes, which, doc, width]);

  return (
    <section className="compare-side" aria-label={which === 'before' ? t('Before') : t('After')}>
      <h3><span className={`compare-tag ${which}`}>{which === 'before' ? t('Before') : t('After')}</span> <span className="compare-name" dir="auto" title={doc.name}>{doc.name}</span></h3>
      <div className="compare-column" ref={ref} tabIndex={0} onClick={(e) => {
        // marks let clicks through to nothing else, so find the one under the pointer
        const hit = (e.target as HTMLElement).dataset.change;
        if (hit) onPick(Number(hit));
      }}>
        {doc.pageSizes.map((_, i) => <ComparedPage key={i} doc={doc} index={i} width={width} which={which} marks={marks[i]} active={active} />)}
      </div>
    </section>
  );
}

/** Both pages on top of each other: what only the first has in red, what only the second has in blue, the rest in grey. */
function Overlay({ before, after }: { before: CompareDoc; after: CompareDoc }) {
  const t = useT();
  const [pages, setPages] = useState({ before: 0, after: 0 });
  const canvas = useRef<HTMLCanvasElement>(null);
  const box = useRef<HTMLDivElement>(null);
  const [zoom, setZoom] = useState(1);
  const [differs, setDiffers] = useState<boolean | null>(null);

  useEffect(() => {
    let cancelled = false;
    const stops: (() => void)[] = [];
    const onTask = (c: () => void) => { stops.push(c); if (cancelled) c(); };
    setDiffers(null);
    const width = Math.min(1600, Math.max(320, (box.current!.clientWidth - 32) * zoom));
    Promise.all([drawPage(before.pdf, pages.before, width, onTask), drawPage(after.pdf, pages.after, width, onTask)]).then(([a, b]) => {
      const out = canvas.current;
      if (cancelled || !a || !b || !out) return;
      const w = Math.max(a.width, b.width), h = Math.max(a.height, b.height);
      const pixels = (c: HTMLCanvasElement) => {
        const full = document.createElement('canvas');
        full.width = w;
        full.height = h;
        const g = full.getContext('2d', { willReadFrequently: true })!;
        g.fillStyle = '#fff';
        g.fillRect(0, 0, w, h);
        g.drawImage(c, 0, 0);
        return g.getImageData(0, 0, w, h);
      };
      const pa = pixels(a).data, img = pixels(b), pb = img.data;
      let count = 0;
      for (let i = 0; i < pb.length; i += 4) {
        const ia = 255 - (pa[i] * 0.3 + pa[i + 1] * 0.59 + pa[i + 2] * 0.11), ib = 255 - (pb[i] * 0.3 + pb[i + 1] * 0.59 + pb[i + 2] * 0.11);
        const both = Math.min(ia, ib), onlyA = ia - both, onlyB = ib - both;
        if (onlyA > 64 || onlyB > 64) count++;
        // red #d6202b and blue #1455d9 on white; shared ink at 45%
        pb[i] = 255 - both * 0.45 - onlyA * 0.16 - onlyB * 0.92;
        pb[i + 1] = 255 - both * 0.45 - onlyA * 0.87 - onlyB * 0.67;
        pb[i + 2] = 255 - both * 0.45 - onlyA * 0.83 - onlyB * 0.15;
        pb[i + 3] = 255;
      }
      out.width = w;
      out.height = h;
      out.style.width = `${width}px`;
      out.getContext('2d')!.putImageData(img, 0, 0);
      setDiffers(count > 0);
    }, () => {});
    return () => { cancelled = true; stops.forEach((s) => s()); };
  }, [before, after, pages, zoom]);

  const picker = (which: Which, doc: CompareDoc) => (
    <label>
      <span className={`compare-tag ${which}`}>{which === 'before' ? t('Before') : t('After')}</span>{' '}
      <select value={pages[which]} aria-label={which === 'before' ? t('Page of the first PDF') : t('Page of the second PDF')}
        onChange={(e) => setPages((p) => ({ ...p, [which]: Number(e.target.value) }))}>
        {doc.pageSizes.map((_, i) => <option key={i} value={i}>{t('Page {n}', { n: i + 1 })}</option>)}
      </select>
    </label>
  );
  const step = (d: number) => setPages((p) => ({
    before: Math.min(before.pageSizes.length - 1, Math.max(0, p.before + d)), after: Math.min(after.pageSizes.length - 1, Math.max(0, p.after + d)),
  }));
  return (
    <div className="compare-overlay">
      <div className="compare-overlay-bar">
        <button onClick={() => step(-1)} disabled={!pages.before && !pages.after}>{t('Previous page')}</button>
        {picker('before', before)}{picker('after', after)}
        <button onClick={() => step(1)} disabled={pages.before === before.pageSizes.length - 1 && pages.after === after.pageSizes.length - 1}>{t('Next page')}</button>
        <button onClick={() => setZoom((z) => (z === 1 ? 2 : 1))} aria-pressed={zoom === 2}>{t('Zoom in')}</button>
        <span className="muted" role="status">{differs === null ? t('Comparing…') : differs ? t('Red was removed, blue was added.') : t('These two pages look the same.')}</span>
      </div>
      <div className="compare-overlay-page" ref={box} tabIndex={0}><canvas ref={canvas} role="img" aria-label={t('Both pages on top of each other')} /></div>
    </div>
  );
}

/** Full-screen comparison of the open document with another PDF. */
export function CompareView({ first, second, onClose }: { first: CompareDoc; second: CompareDoc; onClose: () => void }) {
  const t = useT();
  const dialog = useRef<HTMLDialogElement>(null);
  const [swapped, setSwapped] = useState(false);
  const [mode, setMode] = useState<'text' | 'overlay'>('text');
  const [ignoreCase, setIgnoreCase] = useState(false);
  const [active, setActive] = useState(0);
  const [texts, setTexts] = useState<{ first: PageText[]; second: PageText[] } | null>(null);
  const [progress, setProgress] = useState({ done: 0, total: 1 });
  const [error, setError] = useState<string | null>(null);

  useEffect(() => { if (!dialog.current!.open) dialog.current!.showModal(); }, []);
  useEffect(() => {
    const signal = { cancelled: false };
    const total = first.pdf.numPages + second.pdf.numPages;
    const read = (doc: CompareDoc, offset: number) => extractText(doc.pdf, doc.pageSizes.map((_, i) => i), {
      signal, onProgress: (p) => !signal.cancelled && setProgress({ done: offset + p.done, total }),
    });
    (async () => {
      const a = await read(first, 0);
      const b = await read(second, first.pdf.numPages);
      if (!signal.cancelled) setTexts({ first: a, second: b });
    })().catch((e) => { if (!signal.cancelled && !(e instanceof ExtractCancelled)) setError(e instanceof Error ? e.message : String(e)); });
    return () => { signal.cancelled = true; };
  }, [first, second]);

  const [before, after] = swapped ? [second, first] : [first, second];
  const result = useMemo(() => texts && (swapped ? compareText(texts.second, texts.first, { ignoreCase }) : compareText(texts.first, texts.second, { ignoreCase })), [texts, swapped, ignoreCase]);
  const changes = useMemo(() => result?.changes ?? [], [result]);
  useEffect(() => setActive(0), [changes]);
  useEffect(() => { dialog.current?.querySelector(`[data-item="${active}"]`)?.scrollIntoView({ block: 'nearest' }); }, [active]);
  const step = (d: number) => changes.length && setActive((a) => (a + d + changes.length) % changes.length);
  const LABEL = { added: t('Added'), removed: t('Removed'), changed: t('Changed') };

  return (
    <dialog ref={dialog} className="compare" aria-label={t('Compare PDFs')} onCancel={(e) => { e.preventDefault(); onClose(); }} onKeyDown={(e) => e.stopPropagation()}>
      <header className="compare-bar">
        <h2>{t('Compare PDFs')}</h2>
        <div className="compare-modes" role="group" aria-label={t('How to compare')}>
          <button aria-pressed={mode === 'text'} onClick={() => setMode('text')}>{t('Text')}</button>
          <button aria-pressed={mode === 'overlay'} onClick={() => setMode('overlay')} title={t('Lays the pages on top of each other, for drawings and scans')}>{t('Overlay')}</button>
        </div>
        <button onClick={() => setSwapped((s) => !s)}>{t('Swap before and after')}</button>
        {mode === 'text' && <label className="check-row"><input type="checkbox" checked={ignoreCase} onChange={(e) => setIgnoreCase(e.target.checked)} /> {t('Ignore capital letters')}</label>}
        <span className="spacer" />
        <button className="primary" onClick={onClose}>{t('Close')}</button>
      </header>

      {mode === 'overlay' ? <Overlay key={String(swapped)} before={before} after={after} /> : (
        <div className="compare-body">
          <aside className="compare-list">
            {error ? <p className="warning" role="alert">{error}</p> : !result ? (
              <div role="status">
                <p>{t('Reading page {done} of {total}…', { done: Math.min(progress.done + 1, progress.total), total: progress.total })}</p>
                <progress max={progress.total} value={progress.done} />
              </div>
            ) : (
              <>
                <p role="status"><strong>{changes.length ? t('{n} change(s)', { n: changes.length }) : t('No changes in the text')}</strong>
                  {changes.length > 0 && <span className="muted"> {t('{added} words added, {removed} removed', { added: result.added, removed: result.removed })}</span>}</p>
                {(['before', 'after'] as const).map((w) => result.noText[w].length > 0 && (
                  <p key={w} className="warning">{t('"{name}" has no text on page(s) {pages}, so they were not compared. Use Overlay, or recognise their text first.', { name: (w === 'before' ? before : after).name, pages: pageList(result.noText[w]) })}</p>
                ))}
                {changes.length > 1 && (
                  <div className="compare-steps">
                    <button onClick={() => step(-1)}><Icon name="prev" size={16} /> {t('Previous')}</button>
                    <span dir="ltr">{active + 1} / {changes.length}</span>
                    <button onClick={() => step(1)}>{t('Next')} <Icon name="next" size={16} /></button>
                  </div>
                )}
                <ol>
                  {changes.map((c, i) => (
                    <li key={i}>
                      <button data-item={i} aria-current={i === active} onClick={() => setActive(i)}>
                        <span className="compare-kind">{LABEL[c.kind]} <span className="muted">{t('Page {n}', { n: (c.after.boxes.length ? c.after : c.before).at.page + 1 })}</span></span>
                        {c.before.text && <del dir="auto">{c.before.text}</del>}
                        {c.after.text && <ins dir="auto">{c.after.text}</ins>}
                      </button>
                    </li>
                  ))}
                </ol>
                <p className="muted compare-note">{t('Compares the text of the pages. Annotations, form entries and pictures are not compared.')}</p>
              </>
            )}
          </aside>
          <Column doc={before} which="before" changes={changes} active={active} onPick={setActive} />
          <Column doc={after} which="after" changes={changes} active={active} onPick={setActive} />
        </div>
      )}
    </dialog>
  );
}
