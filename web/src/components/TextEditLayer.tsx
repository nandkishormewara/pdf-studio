import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { PDFDocumentProxy } from 'pdfjs-dist';
import type { EditableBlock, EditableLine, TextLook } from '../sdk/editText';
import type { PageSize, Rect } from '../sdk/types';
import { useT } from '../i18n';

export interface PageText { blocks: EditableBlock[]; lines: EditableLine[] }

interface Props {
  pdf: PDFDocumentProxy;
  page: number;
  size: PageSize;
  scale: number;
  load: (page: number) => Promise<PageText>;
  /** Writes the change; resolves to a message when it could not be made, and to null when it was (or nothing changed). */
  save: (page: number, was: { block: EditableBlock } | { line: number; text: string }, text: string, look: TextLook) => Promise<string | null>;
}

/** A paragraph or line on the page; `only`: this one line of a paragraph. */
type Shown = EditableBlock & { box: Rect; parts: (EditableLine & { box: Rect })[]; only?: number };
interface Editing { line: Shown; /** the line that was clicked */ at: number; text: string; look: TextLook; error: string | null; saving: boolean }

const FAMILY = { sans: 'Arial, Helvetica, sans-serif', serif: '"Times New Roman", Times, serif', mono: '"Courier New", monospace' };
/** Light text is edited on a dark ground. */
const isLight = (hex: string) => {
  const n = parseInt(hex.slice(1), 16);
  return 0.3 * (n >> 16) + 0.59 * ((n >> 8) & 255) + 0.11 * (n & 255) > 170;
};

/** The line keyboard users come back to after saving or cancelling. Saving opens a new document, which builds the pages anew. */
let returnTo: { page: number; line: number } | null = null;

/** The paragraphs and single lines of a page as boxes to click; the chosen one turns into a text field. */
export function TextEditLayer({ pdf, page, size, scale, load, save }: Props) {
  const t = useT();
  const [lines, setLines] = useState<Shown[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [editing, setEditing] = useState<Editing | null>(null);
  const root = useRef<HTMLDivElement>(null);
  const form = useRef<HTMLFormElement>(null);
  const area = useRef<HTMLTextAreaElement>(null);
  /** the size as it is being typed */
  const [sizeText, setSizeText] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;
    (async () => {
      const [found, p] = await Promise.all([load(page), pdf.getPage(page + 1)]);
      const vp = p.getViewport({ scale: 1 });
      const place = <T extends { quad: EditableLine['quad'] }>(l: T): T & { box: Rect } => {
        const pts = l.quad.map(([x, y]) => vp.convertToViewportPoint(x, y));
        const xs = pts.map((q) => q[0]), ys = pts.map((q) => q[1]);
        const x = Math.min(...xs), y = Math.min(...ys);
        return { ...l, box: { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y } };
      };
      const shown = found.blocks.map((b): Shown => ({ ...place(b), parts: b.lines.map((i) => place(found.lines[i])) }));
      if (cancelled) return;
      setLines(shown);
      setFailed(false);
      setEditing(null);
    })().catch(() => !cancelled && setFailed(true));
    return () => { cancelled = true; };
  }, [pdf, page, load]);

  useEffect(() => {
    if (editing || !lines || returnTo?.page !== page) return;
    root.current?.querySelector<HTMLElement>(`[data-line="${returnTo.line}"]`)?.focus({ preventScroll: true });
    returnTo = null;
  }, [editing, lines, page]);

  // Near the edge of the page the field moves back as far as it needs to stay on the page. It grows with the text and the messages.
  useLayoutEffect(() => {
    const el = form.current;
    if (!el || !editing) return;
    if (area.current) { area.current.style.height = 'auto'; area.current.style.height = `${area.current.scrollHeight - 4}px`; }
    const { box, rtl } = editing.line, page = size.width * scale;
    // the form itself can be wider than what it shows, because its buttons wrap
    const most = page - Math.max(...Array.from(el.children, (c) => (c as HTMLElement).offsetWidth));
    const from = rtl ? page - (box.x + box.w) * scale - 4 : box.x * scale - 4;
    el.style[rtl ? 'right' : 'left'] = `${Math.max(0, Math.min(from, most))}px`;
  }, [editing, scale, size.width]);

  const close = () => {
    if (editing) returnTo = { page, line: editing.line.id };
    setEditing(null);
  };
  const submit = async () => {
    if (!editing || editing.saving) return;
    const { line, look } = editing;
    if (editing.text === line.text && !Object.keys(look).length) { close(); return; }
    setEditing({ ...editing, saving: true, error: null });
    returnTo = { page, line: editing.line.id };
    const error = await save(page, line.only === undefined ? { block: line } : { line: line.only, text: line.text }, editing.text, look);
    if (error === null) setEditing(null);
    else setEditing((e) => e && { ...e, saving: false, error });
  };

  if (failed) return <div className="edit-text-note" role="status">{t('The text of this page can\'t be edited.')}</div>;
  if (!lines) return null;
  if (!lines.length) return <div className="edit-text-note" role="status">{t('There is no text to edit on this page. The text of a scan is part of the picture.')}</div>;

  const e = editing, many = !!e && e.line.lines.length > 1;
  const look = { bold: false, italic: false, family: 'sans' as const, color: '#000000', ...e?.line, ...e?.look };
  const setLook = (l: TextLook) => {
    if (!e) return;
    setEditing({ ...e, look: Object.fromEntries(Object.entries({ ...e.look, ...l }).filter(([, v]) => v !== undefined)), error: null });
  };
  const size0 = Math.max(11, look.size! * scale);
  const font = {
    fontFamily: FAMILY[look.family], fontWeight: look.bold ? 700 : 400, fontStyle: look.italic ? 'italic' : 'normal',
    fontSize: size0, color: look.color, background: isLight(look.color) ? '#222' : '#fff',
  };
  const field = {
    dir: e?.line.rtl ? 'rtl' : 'ltr', value: e?.text ?? '', readOnly: e?.saving, 'aria-invalid': !!e?.error, spellCheck: true, 'aria-describedby': e?.error ? 'edit-text-error' : undefined,
    onChange: (ev: { target: { value: string } }) => e && setEditing({ ...e, text: ev.target.value, error: null }),
  };
  return (
    <div className="edit-text-layer" ref={root}>
      {!e && lines.map((l) => {
        const style = { left: l.box.x * scale - 2, top: l.box.y * scale - 1, width: l.box.w * scale + 4, height: l.box.h * scale + 2 };
        if (!l.locked) {
          return <button key={l.id} type="button" className="edit-line" data-line={l.id} style={style} aria-label={l.lines.length > 1 ? t('Edit paragraph: {text}', { text: l.text }) : t('Edit line: {text}', { text: l.text })}
            onClick={(ev) => {
              const y = ev.detail ? (ev.clientY - root.current!.getBoundingClientRect().top) / scale : 0;
              const at = Math.max(0, l.parts.findIndex((p) => y < p.box.y + p.box.h));
              setEditing({ line: l, at, text: l.text, look: {}, error: null, saving: false });
            }} />;
        }
        return <div key={l.id} className="edit-line locked" style={style}
          title={t('This text can\'t be edited, because the PDF doesn\'t say which letters it shows.')} />;
      })}
      {e && (
        <form className={`edit-text-form${e.line.rtl ? ' from-right' : ''}`} ref={form} style={{ top: e.line.box.y * scale - 4 }}
          onSubmit={(ev) => { ev.preventDefault(); submit(); }}
          onKeyDown={(ev) => {
            if (ev.key === 'Enter' && (ev.metaKey || ev.ctrlKey)) { ev.preventDefault(); submit(); }
            if (ev.key === 'Escape' && !ev.nativeEvent.isComposing) { ev.preventDefault(); close(); }
            ev.stopPropagation();
          }}>
          {many
            // eslint-disable-next-line jsx-a11y/no-autofocus -- the field replaces the text that was just chosen
            ? <textarea autoFocus {...field} aria-label={t('Text of the paragraph')} ref={area}
                style={{ ...font, width: e.line.box.w * scale + 8, lineHeight: `${Math.max(size0 * 1.1, (e.line.box.h - e.line.size * 1.07) / (e.line.lines.length - 1) * scale * (size0 / Math.max(11, e.line.size * scale)))}px`, maxWidth: size.width * scale - 8, maxHeight: '60vh' }} />
            // eslint-disable-next-line jsx-a11y/no-autofocus -- see above
            : <input autoFocus {...field} aria-label={t('Text of the line')} size={Math.max(4, e.text.length)}
                style={{
                  ...font, maxWidth: Math.min(size.width * scale, Math.max(480, (size.width - e.line.box.x) * scale)),
                  minWidth: (e.line.quad[0][1] === e.line.quad[1][1] ? e.line.box.w * scale : 0) + 24,
                }} />}
          <div className="edit-text-bar">
            <button type="submit" className="primary" disabled={e.saving}>{e.saving ? t('Saving…') : e.text.trim() ? t('Save text') : many ? t('Delete paragraph') : t('Delete line')}</button>
            <button type="button" disabled={e.saving} onClick={close}>{t('Cancel')}</button>
            {many && <button type="button" disabled={e.saving} title={t('Change this line without wrapping the paragraph again')} onClick={() => {
              const l = e.line.parts[e.at];
              setEditing({ ...e, line: { ...l, id: e.line.id, lines: [l.id], parts: [l], only: l.id }, text: l.text, look: {}, error: null });
            }}>{t('Only this line')}</button>}
            {e.line.only === undefined && <>
              <label>{t('Size')}<input type="number" min={2} max={200} step={0.5} disabled={e.saving} value={sizeText ?? Math.round((e.look.size ?? e.line.size) * 10) / 10}
                onChange={(ev) => { setSizeText(ev.target.value); const v = Number(ev.target.value); setLook({ size: v >= 2 && v <= 200 && Math.abs(v - e.line.size) > 0.05 ? v : undefined }); }}
                onBlur={() => setSizeText(null)} /></label>
              <label>{t('Colour')}<input type="color" disabled={e.saving} value={look.color} onChange={(ev) => setLook({ color: ev.target.value === e.line.color ? undefined : ev.target.value })} /></label>
              <label>{t('Font')}<select disabled={e.saving} value={e.look.family ?? ''} onChange={(ev) => setLook({ family: (ev.target.value || undefined) as TextLook['family'] })}>
                <option value="">{t('Keep')}</option><option value="sans">Helvetica</option><option value="serif">Times</option><option value="mono">Courier</option>
              </select></label>
              <button type="button" disabled={e.saving} aria-pressed={look.bold} aria-label={t('Bold')} onClick={() => setLook({ bold: !look.bold === e.line.bold ? undefined : !look.bold })}><b>B</b></button>
              <button type="button" disabled={e.saving} aria-pressed={look.italic} aria-label={t('Italic')} onClick={() => setLook({ italic: !look.italic === e.line.italic ? undefined : !look.italic })}><i>I</i></button>
            </>}
            {e.error && <span id="edit-text-error" role="alert">{e.error}</span>}
          </div>
        </form>
      )}
    </div>
  );
}
