import { useEffect, useState } from 'react';
import type { PDFDocumentProxy } from 'pdfjs-dist';
import type { FieldChange } from '../sdk/formBuilder';
import { readPageInteractive } from '../sdk/forms';
import type { PageInteractive } from '../sdk/forms';
import { useT } from '../i18n';
import { FIELD_LABELS } from './labels';

type Widget = PageInteractive['widgets'][number];
type Save = (w: Widget, c: FieldChange) => Promise<boolean>;

interface Props {
  pdf: PDFDocumentProxy;
  selected: { id: string; page: number } | null;
  signedFields: string[];
  onChange: Save;
  onCopy: (w: Widget) => void;
  onRemove: (w: Widget) => void;
  /** radio buttons: the next one drawn starts a group of its own */
  onNewGroup: () => void;
}

/** Saved when it loses focus or on Enter. Goes back to the old text if that fails. */
function TextSetting({ label, value, lines, type, min, max, placeholder, hint, onSave }: {
  label: string; value: string; lines?: number; type?: 'number'; min?: number; max?: number; placeholder?: string; hint?: string; onSave: (v: string) => Promise<boolean>;
}) {
  const [draft, setDraft] = useState<string | null>(null);
  useEffect(() => setDraft(null), [value]);
  const save = async () => {
    if (draft === null) return;
    if (draft === value || !await onSave(draft)) setDraft(null);
  };
  const props = {
    value: draft ?? value, placeholder, dir: type ? undefined : 'auto',
    onChange: (e: { target: { value: string } }) => setDraft(e.target.value),
    onBlur: save,
    onKeyDown: (e: React.KeyboardEvent) => {
      e.stopPropagation();
      if (e.key === 'Escape') setDraft(null);
      if (e.key === 'Enter' && !lines) save();
    },
  };
  return (
    <label className="setting">
      <span>{label}</span>
      {lines ? <textarea rows={lines} {...props} /> : <input type={type ?? 'text'} min={min} max={max} {...props} />}
      {hint && <small className="muted">{hint}</small>}
    </label>
  );
}

/** The settings of the form field that is selected in the form building tool. */
export function FieldPanel({ pdf, selected, signedFields, onChange, onCopy, onRemove, onNewGroup }: Props) {
  const t = useT();
  const [w, setW] = useState<Widget | null>(null);
  const id = selected?.id, page = selected?.page;

  useEffect(() => {
    if (id === undefined || page === undefined) return setW(null);
    let cancelled = false;
    pdf.getPage(page + 1)
      .then((p) => readPageInteractive(pdf, p, page, p.getViewport({ scale: 1 })))
      .then((d) => { if (!cancelled) setW(d.widgets.find((x) => x.id === id) ?? null); }, () => { /* the document changed again */ });
    return () => { cancelled = true; };
  }, [pdf, id, page]);

  if (!w || !selected) {
    return (
      <div className="panel field-panel empty">
        {t('Choose a kind of field above, then drag on the page. Click a field to see its settings here.')}
      </div>
    );
  }
  const save = (c: FieldChange) => onChange(w, c);
  const check = (label: string, on: boolean, c: (v: boolean) => FieldChange) => (
    <label className="setting-check"><input type="checkbox" checked={on} onChange={(e) => save(c(e.target.checked))} /> {label}</label>
  );
  const locked = signedFields.includes(w.name);
  return (
    <div className="panel field-panel" key={w.id}>
      <div className="panel-head"><strong>{t(FIELD_LABELS[w.type])}</strong></div>
      {locked ? <p>{t('This field is signed, so it can\'t be changed.')}</p> : (
        <>
          <TextSetting label={w.type === 'radio' ? t('Group name') : t('Name')} value={w.name} onSave={(name) => save({ name })}
            hint={w.type === 'radio' ? t('Only one button of a group can be chosen.') : t('Used in exported form data. Each field needs its own name.')} />
          {w.type === 'radio' && <TextSetting label={t('Value of this button')} value={w.exportValue ?? ''} onSave={(value) => save({ value })} />}
          <TextSetting label={t('Description')} value={w.label ?? ''} onSave={(label) => save({ label })} hint={t('Read aloud by screen readers.')} />
          {w.options && (
            <TextSetting label={t('Options, one per line')} lines={Math.min(10, Math.max(4, w.options.length + 1))} value={w.options.map((o) => o.label).join('\n')}
              onSave={(v) => save({ options: v.split('\n') })} />
          )}
          {check(t('Required'), !!w.required, (required) => ({ required }))}
          {check(t('Read only'), !!w.readOnly, (readOnly) => ({ readOnly }))}
          {check(t('Border'), !!w.border, (border) => ({ border }))}
          {w.type === 'text' && check(t('Several lines'), !!w.multiline, (multiline) => ({ multiline }))}
          {w.type === 'text' && (
            <TextSetting label={t('Longest text (characters)')} type="number" min={1} placeholder={t('No limit')} value={w.maxLen ? String(w.maxLen) : ''}
              onSave={(v) => save({ maxLen: Number(v) > 0 ? Number(v) : null })} />
          )}
          {(w.type === 'text' || w.type === 'select' || w.type === 'listbox') && (
            <TextSetting label={t('Text size')} type="number" min={4} max={72} placeholder={t('Fits the box')} value={w.fontSize ? String(w.fontSize) : ''}
              onSave={(v) => save({ fontSize: Number(v) > 0 ? Math.min(72, Math.max(4, Number(v))) : 0 })} />
          )}
          <div className="setting-actions">
            <button onClick={() => onCopy(w)}>{t('Duplicate')}</button>
            <button className="danger" onClick={() => onRemove(w)}>{t('Delete field')}</button>
            {w.type === 'radio' && <button onClick={onNewGroup}>{t('Start a new group')}</button>}
          </div>
        </>
      )}
    </div>
  );
}
