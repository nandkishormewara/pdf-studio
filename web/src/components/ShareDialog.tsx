import { useState } from 'react';
import type { SharePerson, ShareRole } from '../sdk/sharing';
import { useT } from '../i18n';
import { Modal } from './ServerDialogs';

const COLORS = ['#1f6feb', '#b4236a', '#2f7d32', '#7c3aed', '#b45309', '#0f766e', '#c02626', '#4b5563'];
const colorOf = (p: SharePerson) => COLORS[[...p.name].reduce((n, c) => (n * 31 + c.codePointAt(0)!) % 9973, 7) % COLORS.length];
const initials = (name: string) => name.trim().split(/\s+/).slice(0, 2).map((w) => [...w][0] ?? '').join('').toUpperCase();

/** Everyone who has the shared document open; a click goes to the page that person is on. */
export function People({ people, me, onOpen, max = 5 }: { people: SharePerson[]; me: string; onOpen: (page: number) => void; max?: number }) {
  const t = useT();
  const others = people.filter((p) => p.id !== me);
  return (
    <div className="people" role="group" aria-label={t('People in this document')}>
      {others.slice(0, max).map((p) => {
        const label = t('{name}, page {n}', { name: p.name, n: p.page + 1 });
        return <button key={p.id} className="person" style={{ background: colorOf(p) }} title={label} aria-label={label} onClick={() => onOpen(p.page)}>{initials(p.name)}</button>;
      })}
      {others.length > max && <span className="muted">+{others.length - max}</span>}
    </div>
  );
}

function LinkRow({ label, hint, link }: { label: string; hint: string; link: string }) {
  const t = useT();
  const [copied, setCopied] = useState(false);
  return (
    <div className="share-link">
      <strong>{label}</strong> <span className="muted">{hint}</span>
      <div>
        <input readOnly value={link} aria-label={label} onFocus={(e) => e.currentTarget.select()} />
        <button onClick={(e) => {
          const input = e.currentTarget.previousElementSibling as HTMLInputElement;
          input.select();
          // the clipboard is only there on https and localhost; the selected text can be copied by hand
          navigator.clipboard?.writeText(link).then(() => setCopied(true), () => {});
        }}>{copied ? t('Copied') : t('Copy')}</button>
      </div>
    </div>
  );
}

const cleanName = (n: string) => (n.trim() === 'Me' ? '' : n);

/** Before sharing: what happens to the file, and the name others will see. */
export function StartSharingDialog({ host, days, author, onShare, onClose }: {
  host: string; days: number; author: string; onShare: (name: string) => void; onClose: () => void;
}) {
  const t = useT();
  const [name, setName] = useState(cleanName(author));
  return (
    <Modal title={t('Share this document')} onClose={onClose} actions={<>
      <button onClick={onClose}>{t('Cancel')}</button>
      <button className="primary" disabled={!name.trim()} onClick={() => onShare(name.trim())}>{t('Upload and share')}</button>
    </>}>
      <p>{t('Several people can mark up the document at the same time. Everyone sees the changes as they are made.')}</p>
      <p className="warning">{t('The PDF, its marks and form entries are uploaded to {host}. Anyone with the link can open them.', { host })}</p>
      <p className="muted">{t('They stay on the server until you stop sharing, or until nobody has opened the document for {n} days.', { n: days })}</p>
      <label className="share-name">{t('Your name, as others see it')}
        <input autoFocus maxLength={60} value={name} onChange={(e) => setName(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && name.trim() && onShare(name.trim())} />
      </label>
    </Modal>
  );
}

/** Before opening someone else's document. */
export function JoinDialog({ author, onJoin, onClose }: { author: string; onJoin: (name: string) => void; onClose: () => void }) {
  const t = useT();
  const [name, setName] = useState(cleanName(author));
  return (
    <Modal title={t('Open a shared document')} onClose={onClose} actions={<>
      <button onClick={onClose}>{t('Cancel')}</button>
      <button className="primary" disabled={!name.trim()} onClick={() => onJoin(name.trim())}>{t('Open')}</button>
    </>}>
      <p>{t('Others who have this document open see your name and the page you are on.')}</p>
      <label className="share-name">{t('Your name, as others see it')}
        <input autoFocus maxLength={60} value={name} onChange={(e) => setName(e.target.value)} onKeyDown={(e) => e.key === 'Enter' && name.trim() && onJoin(name.trim())} />
      </label>
    </Modal>
  );
}

/** While sharing: the links, who is here, and how to end it. */
export function SharingDialog({ role, editLink, viewLink, people, me, onLeave, onStop, onClose }: {
  role: ShareRole | null; editLink?: string; viewLink?: string; people: SharePerson[]; me: string;
  onLeave: () => void; onStop: () => void; onClose: () => void;
}) {
  const t = useT();
  return (
    <Modal title={t('Shared document')} onClose={onClose} actions={<>
      {role === 'owner' && <button className="danger" onClick={onStop}>{t('Stop sharing')}</button>}
      <button onClick={onLeave}>{t('Leave')}</button>
      <button className="primary" onClick={onClose}>{t('Done')}</button>
    </>}>
      {editLink && <LinkRow label={t('Editing link')} hint={t('Can add, change and delete marks and fill in the form.')} link={editLink} />}
      {viewLink && <LinkRow label={t('Viewing link')} hint={t('Can only look.')} link={viewLink} />}
      <div>
        <strong>{t('In this document now')}</strong>
        <ul className="share-people">
          {people.map((p) => (
            <li key={p.id}>
              <span className="person" style={{ background: colorOf(p) }} aria-hidden="true">{initials(p.name)}</span>
              {p.name}{p.id === me ? ` (${t('you')})` : ''}
              <span className="muted">{t('page {n}', { n: p.page + 1 })}{p.canEdit ? '' : ` · ${t('view only')}`}</span>
            </li>
          ))}
        </ul>
      </div>
      {role === 'owner' && <p className="muted">{t('Stop sharing deletes the document from the server and closes both links. Everyone keeps what is on their screen.')}</p>}
      <p className="muted">{t('Changing pages, editing text, OCR, applying redactions and digital signing are off while the document is shared.')}</p>
    </Modal>
  );
}
