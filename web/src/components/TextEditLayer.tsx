import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import type { PDFDocumentProxy } from 'pdfjs-dist';
import type { EditableLine } from '../sdk/editText';
import type { PageSize, Rect } from '../sdk/types';
import { useT } from '../i18n';

interface Props {
  pdf: PDFDocumentProxy;
  page: number;
  size: PageSize;
  scale: number;
  load: (page: number) => Promise<EditableLine[]>;
  /** Writes the change; resolves to a message when it could not be made, and to null when it was (or nothing changed). */
  save: (page: number, line: EditableLine, text: string) => Promise<string | null>;
}

type Shown = EditableLine & { box: Rect };

const FAMILY = { sans: 'Arial, Helvetica, sans-serif', serif: '"Times New Roman", Times, serif', mono: '"Courier New", monospace' };
/** Light text is edited on a dark ground. */
const isLight = (hex: string) => {
  const n = parseInt(hex.slice(1), 16);
  return 0.3 * (n >> 16) + 0.59 * ((n >> 8) & 255) + 0.11 * (n & 255) > 170;
};

/** The line keyboard users come back to after saving or cancelling. Saving opens a new document, which builds the pages anew. */
let returnTo: { page: number; line: number } | null = null;

/** The lines of text of a page as boxes to click; the chosen one turns into a text field. */
export function TextEditLayer({ pdf, page, size, scale, load, save }: Props) {
  const t = useT();
  const [lines, setLines] = useState<Shown[] | null>(null);
  const [failed, setFailed] = useState(false);
  const [editing, setEditing] = useState<{ line: Shown; text: string; error: string | null; saving: boolean } | null>(null);
  const root = useRef<HTMLDivElement>(null);
  const form = useRef<HTMLFormElement>(null);

  useEffect(() => {
    let cancelled = false;
    (async () => {
      const [found, p] = await Promise.all([load(page), pdf.getPage(page + 1)]);
      const vp = p.getViewport({ scale: 1 });
      const shown = found.map((l) => {
        const pts = l.quad.map(([x, y]) => vp.convertToViewportPoint(x, y));
        const xs = pts.map((q) => q[0]), ys = pts.map((q) => q[1]);
        const x = Math.min(...xs), y = Math.min(...ys);
        return { ...l, box: { x, y, w: Math.max(...xs) - x, h: Math.max(...ys) - y } };
      });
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

  // Near the right edge the field moves left as far as it needs to stay on the page. It grows with the text and the messages.
  useLayoutEffect(() => {
    const el = form.current;
    if (!el || !editing) return;
    const x = editing.line.box.x * scale - 4;
    el.style.left = `${Math.max(0, Math.min(x, size.width * scale - el.offsetWidth))}px`;
  }, [editing, scale, size.width]);

  const close = () => {
    if (editing) returnTo = { page, line: editing.line.id };
    setEditing(null);
  };
  const submit = async () => {
    if (!editing || editing.saving) return;
    if (editing.text === editing.line.text) { close(); return; }
    setEditing({ ...editing, saving: true, error: null });
    returnTo = { page, line: editing.line.id };
    const error = await save(page, editing.line, editing.text);
    if (error === null) setEditing(null);
    else setEditing((e) => e && { ...e, saving: false, error });
  };

  if (failed) return <div className="edit-text-note" role="status">{t('The text of this page can\'t be edited.')}</div>;
  if (!lines) return null;
  if (!lines.length) return <div className="edit-text-note" role="status">{t('There is no text to edit on this page. The text of a scan is part of the picture.')}</div>;

  const e = editing;
  return (
    <div className="edit-text-layer" ref={root}>
      {!e && lines.map((l) => {
        const style = { left: l.box.x * scale - 2, top: l.box.y * scale - 1, width: l.box.w * scale + 4, height: l.box.h * scale + 2 };
        if (!l.locked) {
          return <button key={l.id} type="button" className="edit-line" data-line={l.id} style={style} aria-label={t('Edit line: {text}', { text: l.text })}
            onClick={() => setEditing({ line: l, text: l.text, error: null, saving: false })} />;
        }
        return <div key={l.id} className="edit-line locked" style={style}
          title={l.locked === 'right-to-left' ? t('Right-to-left text can\'t be edited yet.') : t('This text can\'t be edited, because the PDF doesn\'t say which letters it shows.')} />;
      })}
      {e && (
        <form className="edit-text-form" ref={form} style={{ top: e.line.box.y * scale - 4 }}
          onSubmit={(ev) => { ev.preventDefault(); submit(); }}
          onKeyDown={(ev) => {
            if (ev.key === 'Escape' && !ev.nativeEvent.isComposing) { ev.preventDefault(); close(); }
            ev.stopPropagation();
          }}>
          {/* eslint-disable-next-line jsx-a11y/no-autofocus -- the field replaces the line that was just chosen */}
          <input autoFocus dir="ltr" value={e.text} readOnly={e.saving} aria-label={t('Text of the line')} aria-invalid={!!e.error} spellCheck
            aria-describedby={e.error ? 'edit-text-error' : undefined} size={Math.max(4, e.text.length)}
            style={{
              fontFamily: FAMILY[e.line.family], fontWeight: e.line.bold ? 700 : 400, fontStyle: e.line.italic ? 'italic' : 'normal',
              fontSize: Math.max(11, e.line.size * scale), maxWidth: Math.min(size.width * scale, Math.max(480, (size.width - e.line.box.x) * scale)),
              minWidth: (e.line.quad[0][1] === e.line.quad[1][1] ? e.line.box.w * scale : 0) + 24,
              color: e.line.color, background: isLight(e.line.color) ? '#222' : '#fff',
            }}
            onChange={(ev) => setEditing({ ...e, text: ev.target.value, error: null })} />
          <div className="edit-text-bar">
            <button type="submit" className="primary" disabled={e.saving}>{e.saving ? t('Saving…') : e.text.trim() ? t('Save text') : t('Delete line')}</button>
            <button type="button" disabled={e.saving} onClick={close}>{t('Cancel')}</button>
            {e.error && <span id="edit-text-error" role="alert">{e.error}</span>}
          </div>
        </form>
      )}
    </div>
  );
}
