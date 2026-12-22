import { useT } from '../i18n';
import type { OutlineEntry } from '../sdk/types';

interface Props {
  entries: OutlineEntry[];
  onOpen: (page: number, y?: number) => void;
}

/** The document's outline (bookmarks). Entries that lead nowhere, such as those of a deleted page, can't be clicked. */
export function OutlinePanel({ entries, onOpen }: Props) {
  const t = useT();
  return (
    <div className="panel outline-panel">
      <div className="panel-head"><strong>{t('Outline')}</strong></div>
      <ul className="outline-list" aria-label={t('Outline')}>
        {entries.map((e, i) => (
          <li key={i}>
            <button type="button" disabled={e.page === null} style={{ paddingInlineStart: 8 + Math.min(e.level, 6) * 16 }}
              onClick={() => onOpen(e.page!, e.y)}>
              <span dir="auto">{e.title}</span>
              {e.page !== null && <span className="muted">{e.page + 1}</span>}
            </button>
          </li>
        ))}
      </ul>
    </div>
  );
}
