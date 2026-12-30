import { useEffect, useRef, useState } from 'react';
import type { KeyboardEvent as RKeyboardEvent, PointerEvent as RPointerEvent } from 'react';
import { MIN_FIELD_SIZE, snapBox } from '../sdk/formBuilder';
import type { NewFieldType } from '../sdk/formBuilder';
import { normRect } from '../sdk/geometry';
import type { PageInteractive } from '../sdk/forms';
import type { PageSize, Pt, Rect } from '../sdk/types';
import { useT } from '../i18n';
import { FIELD_LABELS } from './labels';

type Widget = PageInteractive['widgets'][number];

/** What the form building tool offers the pages. The promises tell whether the change was made. */
export interface FormBuildContext {
  /** what dragging on the page adds; null: nothing */
  kind: NewFieldType | null;
  selected: string | null;
  select: (page: number, w: Widget | null) => void;
  add: (page: number, rect: Rect) => Promise<boolean>;
  place: (page: number, w: Widget, rect: Rect) => Promise<boolean>;
  remove: (page: number, w: Widget) => void;
}

const DEFAULT_SIZE: Record<NewFieldType, [number, number]> = {
  text: [180, 22], checkbox: [14, 14], radio: [14, 14], select: [160, 22], signature: [180, 48],
};

type Drag =
  | { mode: 'draw'; start: Pt; now: Pt }
  | { mode: 'move' | 'resize'; w: Widget; start: Pt; moved: boolean };

interface Props {
  page: number;
  size: PageSize;
  scale: number;
  widgets: Widget[];
  signedFields: string[];
  build: FormBuildContext;
}

/** Form building: drag on the page to add a field, or drag a field to move it. */
export function FormBuildLayer({ page, size, scale, widgets, signedFields, build }: Props) {
  const t = useT();
  const layer = useRef<HTMLDivElement>(null);
  const [drag, setDrag] = useState<Drag | null>(null);
  /** where a field is while it is being moved, until the new version of the file shows it there */
  const [draft, setDraft] = useState<{ id: string; rect: Rect } | null>(null);
  const [adding, setAdding] = useState<Rect | null>(null);
  const { kind, selected } = build;

  /** changes on their way: the field stays where it was put until the last one is in */
  const pending = useRef(0);
  useEffect(() => { if (!pending.current) setDraft(null); setAdding(null); }, [widgets]);
  // A new field takes the keyboard, unless someone is typing elsewhere.
  useEffect(() => {
    if (selected && document.activeElement === document.body) layer.current?.querySelector<HTMLElement>(`[data-field="${selected}"]`)?.focus({ preventScroll: true });
  }, [selected, widgets]);

  const at = (e: { clientX: number; clientY: number }): Pt => {
    const r = layer.current!.getBoundingClientRect();
    return { x: Math.max(0, Math.min(size.width, (e.clientX - r.left) / scale)), y: Math.max(0, Math.min(size.height, (e.clientY - r.top) / scale)) };
  };
  const inside = (r: Rect): Rect => {
    const w = Math.min(r.w, size.width), h = Math.min(r.h, size.height);
    return { w, h, x: Math.max(0, Math.min(size.width - w, r.x)), y: Math.max(0, Math.min(size.height - h, r.y)) };
  };
  const rectOf = (w: Widget) => (draft?.id === w.id ? draft.rect : w.rect);
  const locked = (w: Widget) => signedFields.includes(w.name);
  const others = (id?: string) => widgets.filter((w) => w.id !== id).map((w) => w.rect);

  const commit = async (w: Widget, rect: Rect) => {
    pending.current++;
    const ok = await build.place(page, w, rect);
    pending.current--;
    if (!ok) setDraft(null);
  };

  function drawn(d: Drag & { mode: 'draw' }): Rect {
    const r = normRect(d.start, d.now);
    if (r.w < 5 && r.h < 5) {
      const [w, h] = DEFAULT_SIZE[kind!];
      return inside(snapBox({ x: d.start.x, y: d.start.y - (h < 30 ? h / 2 : 0), w, h }, others(), 5 / scale));
    }
    const s = snapBox({ ...r, w: Math.max(MIN_FIELD_SIZE, r.w), h: Math.max(MIN_FIELD_SIZE, r.h) }, others(), 5 / scale);
    return inside(s);
  }

  function onLayerDown(e: RPointerEvent) {
    if (e.button !== 0 || e.target !== layer.current) return;
    (document.activeElement as HTMLElement | null)?.blur(); // saves what is being typed in the settings
    if (!kind) return build.select(page, null);
    if (adding) return;
    e.preventDefault();
    layer.current!.setPointerCapture(e.pointerId);
    const p = at(e);
    setDrag({ mode: 'draw', start: p, now: p });
  }

  function onFieldDown(e: RPointerEvent<HTMLElement>, w: Widget, mode: 'move' | 'resize') {
    if (e.button !== 0) return;
    e.stopPropagation();
    if (selected !== w.id) build.select(page, w);
    if (locked(w)) return;
    layer.current!.setPointerCapture(e.pointerId);
    setDrag({ mode, w: { ...w, rect: rectOf(w) }, start: at(e), moved: false });
  }

  function onMove(e: RPointerEvent) {
    if (!drag) return;
    const p = at(e);
    if (drag.mode === 'draw') return setDrag({ ...drag, now: p });
    const dx = p.x - drag.start.x, dy = p.y - drag.start.y;
    if (!drag.moved && Math.hypot(dx, dy) * scale < 3) return;
    if (!drag.moved) setDrag({ ...drag, moved: true });
    const r = drag.w.rect;
    const tolerance = e.altKey ? 0 : 5 / scale;
    const next = drag.mode === 'move'
      ? inside(snapBox({ ...r, x: r.x + dx, y: r.y + dy }, others(drag.w.id), tolerance))
      : snapBox({ ...r, w: Math.min(size.width - r.x, Math.max(MIN_FIELD_SIZE, r.w + dx)), h: Math.min(size.height - r.y, Math.max(MIN_FIELD_SIZE, r.h + dy)) }, others(drag.w.id), tolerance, true);
    setDraft({ id: drag.w.id, rect: next });
  }

  function onUp() {
    if (!drag) return;
    setDrag(null);
    if (drag.mode === 'draw') {
      const rect = drawn(drag);
      setAdding(rect);
      build.add(page, rect).then((ok) => { if (!ok) setAdding(null); });
    } else if (drag.moved && draft) commit(drag.w, draft.rect);
  }

  function onKeyDown(e: RKeyboardEvent, w: Widget) {
    const step = e.shiftKey ? 10 : 1;
    const d = ({ ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] } as Record<string, number[]>)[e.key];
    if (d) {
      e.preventDefault();
      e.stopPropagation();
      if (locked(w)) return;
      const r = rectOf(w);
      setDraft({ id: w.id, rect: e.altKey ? { ...r, w: Math.max(MIN_FIELD_SIZE, r.w + d[0]), h: Math.max(MIN_FIELD_SIZE, r.h + d[1]) } : inside({ ...r, x: r.x + d[0], y: r.y + d[1] }) });
    } else if (e.key === 'Delete' || e.key === 'Backspace') {
      e.preventDefault();
      e.stopPropagation();
      build.remove(page, w);
    } else if (e.key === 'Escape' && selected) {
      e.stopPropagation();
      build.select(page, null);
    } else if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault();
      build.select(page, w);
      requestAnimationFrame(() => layer.current?.closest('.app')?.querySelector<HTMLElement>('.field-panel input')?.focus());
    }
  }

  const box = (r: Rect) => ({ left: r.x * scale, top: r.y * scale, width: r.w * scale, height: r.h * scale });
  const ghost = drag?.mode === 'draw' ? drawn(drag) : adding;

  return (
    <div ref={layer} className={`form-build-layer ${kind ? 'drawing' : ''}`} onPointerDown={onLayerDown} onPointerMove={onMove} onPointerUp={onUp}
      onPointerCancel={() => { setDrag(null); setDraft(null); }}>
      {widgets.map((w) => {
        const r = rectOf(w);
        const caption = w.type === 'radio' ? `${w.name}: ${w.exportValue ?? ''}` : w.name;
        return (
          <div key={w.id} data-field={w.id} role="button" tabIndex={0} aria-pressed={selected === w.id} title={caption}
            className={`build-field ${w.type} ${selected === w.id ? 'selected' : ''} ${locked(w) ? 'locked' : ''}`} style={box(r)}
            aria-label={[t(FIELD_LABELS[w.type]), caption, w.required ? t('Required') : ''].filter(Boolean).join(', ')}
            onPointerDown={(e) => onFieldDown(e, w, 'move')}
            onFocus={() => { if (selected !== w.id && !drag) build.select(page, w); }}
            onKeyDown={(e) => onKeyDown(e, w)}
            onKeyUp={(e) => { if (e.key.startsWith('Arrow') && draft?.id === w.id) commit(w, draft.rect); }}>
            {r.w * scale > 40 && <span dir="auto" style={{ fontSize: Math.max(9, Math.min(13, r.h * scale * 0.55)) }}>{w.name}{w.required ? ' *' : ''}</span>}
            {selected === w.id && !locked(w) && <i className="build-handle" onPointerDown={(e) => onFieldDown(e, w, 'resize')} />}
          </div>
        );
      })}
      {ghost && <div className="build-field ghost" style={box(ghost)} />}
    </div>
  );
}
