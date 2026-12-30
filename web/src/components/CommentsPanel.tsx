import { scrollToShow } from './scrollToShow';
import { useEffect, useRef, useState } from 'react';
import { measureLabel } from '../sdk/measure';
import type { Annotation, ReviewStatus } from '../sdk/types';
import type { AnnotationStore } from '../state/store';
import { useT } from '../i18n';
import { LABELS } from './labels';

interface Props {
  store: AnnotationStore;
  focusId: string | null;
  onJump: (a: Annotation) => void;
}

/** Saved when it loses focus. Someone else's edit shows at once, except while this one is being typed in. */
function CommentBox({ comment, readOnly, onChange }: { comment: string; readOnly: boolean; onChange: (c: string) => void }) {
  const t = useT();
  const [draft, setDraft] = useState<string | null>(null);
  return (
    <textarea
      placeholder={readOnly ? '' : t('Add a comment…')}
      aria-label={t('Comment')}
      value={draft ?? comment}
      readOnly={readOnly}
      rows={comment ? 2 : 1}
      onChange={(e) => setDraft(e.target.value)}
      onClick={(e) => e.stopPropagation()}
      onKeyDown={(e) => e.stopPropagation()}
      onBlur={() => { if (draft !== null && draft !== comment) onChange(draft); setDraft(null); }}
    />
  );
}

export function CommentsPanel({ store, focusId, onJump }: Props) {
  const t = useT();
  const listRef = useRef<HTMLDivElement>(null);
  const sorted = [...store.annotations].sort((a, b) => a.page - b.page || a.createdAt.localeCompare(b.createdAt));

  useEffect(() => {
    if (!focusId) return;
    const el = listRef.current?.querySelector<HTMLTextAreaElement>(`[data-id="${focusId}"] textarea`);
    el?.focus();
    scrollToShow(el);
  }, [focusId]);

  if (!sorted.length)
    return <div className="panel empty">{t('No annotations yet. Pick a tool from the toolbar to start marking up the document.')}</div>;

  return (
    <div className="panel comments" ref={listRef}>
      {sorted.map((a) => (
        <div
          key={a.id}
          data-id={a.id}
          role="group"
          aria-label={`${t(LABELS[a.kind])}, ${t('Page {n}', { n: a.page + 1 })}`}
          className={`comment ${a.id === store.selectedId ? 'selected' : ''} status-${a.status}`}
          onClick={() => {
            store.select(a.id);
            onJump(a);
          }}
        >
          <div className="comment-head">
            <span className="swatch" style={{ background: a.color }} />
            <button className="linkish" aria-current={a.id === store.selectedId}>{t(LABELS[a.kind])}</button>
            <small>{t('Page {n}', { n: a.page + 1 })} · {a.author} · {new Date(a.modifiedAt).toLocaleString()}</small>
            {!store.readOnly && <button className="icon" title={t('Delete')} aria-label={t('Delete')} onClick={(e) => { e.stopPropagation(); store.remove(a.id); }}>✕</button>}
          </div>
          {a.kind === 'freetext' && a.text && <p className="quote">{a.text}</p>}
          {a.measure && <p className="quote">{measureLabel(a)}</p>}
          <CommentBox comment={a.comment ?? ''} readOnly={store.readOnly} onChange={(comment) => store.update(a.id, { comment })} />
          <select
            value={a.status}
            aria-label={t('Status')}
            disabled={store.readOnly}
            onClick={(e) => e.stopPropagation()}
            onChange={(e) => store.update(a.id, { status: e.target.value as ReviewStatus })}
          >
            <option value="none">{t('No status')}</option>
            <option value="accepted">{t('Accepted')}</option>
            <option value="rejected">{t('Rejected')}</option>
            <option value="completed">{t('Completed')}</option>
          </select>
        </div>
      ))}
    </div>
  );
}
