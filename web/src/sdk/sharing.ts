/**
 * Live collaboration: keeps one document's marks and form values the same for everyone who has it open.
 *
 * The server (server/app/sharing.py) keeps the current value of each mark and field and numbers every change. This side
 * sends what the user changed, applies what others changed, and after a break asks for what it missed. A change to a mark
 * says which of its properties it is about (`only`), and the server keeps the others as they are: two people can change
 * different things about the same mark. For each property the last change wins. While a change of ours is on its way, the
 * server's older value for that mark is ignored.
 */
import type { Annotation, AnnotationKind, FormValues, Pt, Rect } from './types';

export type SharedValue = Annotation | string | boolean | string[];
/** `key` is `a:<mark id>` or `f:<form field>`; null removes it. */
export interface SharedChange { key: string; value: SharedValue | null }
export type ShareRole = 'owner' | 'edit' | 'view';
export interface SharePerson { id: string; name: string; page: number; canEdit: boolean }
/** `connecting` covers the first connection and every reconnection; the last three are final. */
export type ShareStatus = 'connecting' | 'live' | 'ended' | 'full' | 'closed';

export interface RemoteBatch {
  /** goes up by one with every batch; the app hands back the last one it applied in `push` */
  version: number;
  marks: Map<string, Annotation | null>;
  fields: Map<string, FormValues[string] | null>;
}

interface Socket {
  send(data: string): void;
  close(code?: number): void;
  readyState: number;
  onopen: (() => void) | null;
  onmessage: ((e: { data: unknown }) => void) | null;
  onclose: (() => void) | null;
}

export interface SharedSessionOptions {
  url: string;
  key: string;
  name: string;
  /** what this side already has: the marks and values the document was shared with */
  start?: { annotations: Annotation[]; formValues: FormValues; seq: number };
  onRemote: (batch: RemoteBatch) => void;
  onPeople: (people: SharePerson[], me: string) => void;
  onStatus: (status: ShareStatus) => void;
  /** the server did not accept a change; it has been put back */
  onRefused: (message: string) => void;
  connect?: (url: string) => Socket;
}

const KINDS = new Set<AnnotationKind>(['highlight', 'underline', 'strikeout', 'rect', 'ellipse', 'line', 'arrow', 'ink', 'freetext', 'note',
  'stamp', 'signature', 'distance', 'perimeter', 'area', 'redact']);
const POINT_KINDS: Partial<Record<AnnotationKind, number>> = { line: 2, arrow: 2, distance: 2, perimeter: 2, area: 3 };
const num = (v: unknown): v is number => typeof v === 'number' && Number.isFinite(v);
const isPt = (p: unknown): p is Pt => !!p && num((p as Pt).x) && num((p as Pt).y);
const isPts = (p: unknown): p is Pt[] => Array.isArray(p) && p.every(isPt);
const isRect = (r: unknown): r is Rect => isPt(r) && num((r as Rect).w) && num((r as Rect).h);
const isColor = (c: unknown) => typeof c === 'string' && /^#[0-9a-f]{3,8}$/i.test(c);
const optional = (v: unknown, ok: (v: unknown) => boolean) => v === undefined || ok(v);
const isText = (v: unknown) => typeof v === 'string';

/** Marks from other people are drawn and saved like our own, so a malformed one must not get in. */
export function isValidMark(v: unknown): v is Annotation {
  const a = v as Annotation;
  if (!a || typeof a !== 'object' || !isText(a.id) || !KINDS.has(a.kind) || !Number.isInteger(a.page) || a.page < 0) return false;
  if (!isColor(a.color) || !optional(a.fill, isColor) || !num(a.opacity) || !num(a.strokeWidth)) return false;
  if (![a.author, a.createdAt, a.modifiedAt].every(isText) || !['none', 'accepted', 'rejected', 'completed'].includes(a.status)) return false;
  if (![a.text, a.comment, a.calloutEnd, a.intent].every((s) => optional(s, isText)) || !optional(a.fontSize, num) || !optional(a.rotation, num)) return false;
  if (!optional(a.image, (i) => isText(i) && /^data:image\//.test(i as string))) return false;
  if (!optional(a.inset, (i) => Array.isArray(i) && i.length === 4 && i.every(num)) || !optional(a.callout, (c) => isPts(c) && c.length >= 2)) return false;
  if (!optional(a.measure, (m) => !!m && num((m as { factor: number }).factor) && num((m as { precision: number }).precision)
    && (m as { precision: number }).precision >= 0 && (m as { precision: number }).precision <= 20 && isText((m as { unit: string }).unit))) return false;
  if (!optional(a.richText, (r) => Array.isArray(r) && r.every((x) => !!x && isText(x.text) && optional(x.color, isColor)))) return false;
  if (a.kind === 'highlight' || a.kind === 'underline' || a.kind === 'strikeout') return Array.isArray(a.rects) && a.rects.length > 0 && a.rects.every(isRect);
  if (a.kind === 'ink') return Array.isArray(a.paths) && a.paths.length > 0 && a.paths.every((p) => isPts(p) && p.length > 0);
  const points = POINT_KINDS[a.kind];
  return points ? isPts(a.points) && a.points.length >= points : isRect(a.rect);
}

const isField = (v: unknown): v is FormValues[string] => isText(v) || typeof v === 'boolean' || (Array.isArray(v) && v.every(isText));

/** The document's marks and values as changes: what a new shared document starts with. */
export function toChanges(annotations: Annotation[], formValues: FormValues): SharedChange[] {
  return [...annotations.map((a) => ({ key: `a:${a.id}`, value: a })), ...Object.entries(formValues).map(([k, value]) => ({ key: `f:${k}`, value }))];
}

/** The properties in which two versions of a mark differ. */
function differences(a: Annotation, b: Annotation): string[] {
  const text = (v: unknown) => JSON.stringify(v);
  return ([...new Set([...Object.keys(a), ...Object.keys(b)])] as (keyof Annotation)[]).filter((k) => a[k] !== b[k] && text(a[k]) !== text(b[k]));
}

const MIN_GAP_MS = 80;
/** Dragging a mark sends it many times a second; bigger ones (a signature's picture) go less often. */
const BYTES_PER_MS = 100;
const MAX_BATCH = 500;
const MAX_BATCH_CHARS = 4_000_000;

export class SharedSession {
  status: ShareStatus = 'connecting';
  role: ShareRole | null = null;
  private socket: Socket | null = null;
  private me = '';
  private seq: number;
  /** what the app's state held when it last called `push` */
  private known = new Map<string, SharedValue>();
  /** batches given to the app that its state may not show yet */
  private handed: RemoteBatch[] = [];
  private version = 0;
  /** the server's value and number of each key */
  private server = new Map<string, SharedValue>();
  private revs = new Map<string, number>();
  private waiting = new Map<string, SharedValue | null>();
  private sent = new Map<number, Map<string, SharedValue | null>>();
  /** for each change to a mark that is not confirmed yet: the properties it is about; none for a new or deleted mark */
  private edits = new Map<string, Set<string>>();
  private sentEdits = new Map<number, Map<string, Set<string>>>();
  private n = 0;
  private ready = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private retry: ReturnType<typeof setTimeout> | null = null;
  private beat: ReturnType<typeof setInterval> | null = null;
  private heard = 0;
  private attempts = 0;
  private nextSend = 0;
  private page = 0;
  private name: string;
  private readonly o: SharedSessionOptions;

  constructor(o: SharedSessionOptions) {
    this.o = o;
    this.name = o.name;
    this.seq = o.start?.seq ?? 0;
    for (const { key, value } of o.start ? toChanges(o.start.annotations, o.start.formValues) : []) {
      this.known.set(key, value!);
      this.server.set(key, value!);
      this.revs.set(key, this.seq);
    }
    this.open();
  }

  /** Changes of ours that the server has not confirmed yet. */
  get unsaved(): boolean {
    return this.waiting.size > 0 || this.sent.size > 0;
  }

  private get over() {
    return this.status === 'ended' || this.status === 'full' || this.status === 'closed';
  }

  private setStatus(s: ShareStatus) {
    if (this.status === s || this.over) return;
    this.status = s;
    this.o.onStatus(s);
  }

  private open() {
    if (this.over) return;
    if (this.retry) clearTimeout(this.retry);
    this.retry = null;
    const socket = (this.o.connect ?? ((url) => new WebSocket(url) as unknown as Socket))(this.o.url);
    this.socket = socket;
    this.heard = Date.now();
    socket.onopen = () => socket.send(JSON.stringify({ type: 'hello', key: this.o.key, name: this.name, since: this.seq }));
    socket.onmessage = (e) => { if (this.socket === socket) this.receive(JSON.parse(String(e.data))); };
    socket.onclose = () => { if (this.socket === socket) this.lost(); };
    if (this.beat) clearInterval(this.beat);
    // a network that went away without a word: ask regularly, and start again when nothing has come back
    this.beat = setInterval(() => {
      if (Date.now() - this.heard > 35_000) {
        this.lost();
        try { socket.close(); } catch { /* already closed */ }
      } else if (this.ready) socket.send('{"type":"ping"}');
    }, 12_000);
  }

  private lost() {
    this.socket = null;
    this.ready = false;
    if (this.beat) clearInterval(this.beat);
    if (this.over) return;
    // whatever was not confirmed goes out again, unless the same mark has changed since
    for (const [n, batch] of this.sent) {
      for (const k of batch.keys()) {
        const [was, later] = [this.sentEdits.get(n)?.get(k), this.edits.get(k)];
        if (!was || (this.waiting.has(k) && !later)) this.edits.delete(k);
        else this.edits.set(k, new Set([...was, ...later ?? []]));
        // counts as waiting for the next batch in this loop
        if (!this.waiting.has(k)) this.waiting.set(k, batch.get(k)!);
      }
    }
    this.sentEdits.clear();
    for (const batch of this.sent.values()) for (const [k, v] of batch) if (!this.waiting.has(k)) this.waiting.set(k, v);
    // several unconfirmed batches can hold the same key: the newest is the state the app shows
    for (const k of this.waiting.keys()) this.waiting.set(k, this.current(k));
    this.sent.clear();
    this.setStatus('connecting');
    this.retry = setTimeout(() => this.open(), Math.min(10_000, 500 * 2 ** this.attempts++) * (0.75 + Math.random() / 2));
  }

  private current(key: string): SharedValue | null {
    return this.known.get(key) ?? null;
  }

  /** Try again now, for example because the device is back online. */
  reconnect() {
    if (!this.socket) this.open();
  }

  private receive(m: { type: string; [k: string]: unknown }) {
    this.heard = Date.now();
    switch (m.type) {
      case 'welcome':
        this.me = m.you as string;
        this.role = m.role as ShareRole;
        break;
      case 'ready':
        this.seq = Math.max(this.seq, m.seq as number);
        this.ready = true;
        this.attempts = 0;
        this.setStatus('live');
        this.socket!.send(JSON.stringify({ type: 'here', page: this.page }));
        this.flush();
        break;
      case 'changes':
        this.remote(m.changes as { key: string; value: unknown; seq: number }[]);
        this.seq = Math.max(this.seq, m.seq as number);
        break;
      case 'people':
        this.o.onPeople(m.people as SharePerson[], this.me);
        break;
      case 'saved': {
        for (const [k, v] of this.sent.get(m.n as number) ?? []) this.confirm(k, v, m.seq as number);
        this.forget(m.n as number);
        // what the server made of our change and someone else's
        this.remote((m.merged ?? []) as { key: string; value: unknown; seq: number }[], true);
        break;
      }
      case 'refused': {
        const batch = this.sent.get(m.n as number);
        this.forget(m.n as number);
        // put back what the server has, except where a newer change of ours is on its way
        this.hand([...(batch?.keys() ?? [])].filter((k) => !this.pending(k)).map((k) => [k, this.server.get(k) ?? null]));
        this.o.onRefused(String(m.error));
        break;
      }
      case 'ended':
      case 'full':
        this.finish(m.type);
        break;
    }
  }

  private forget(n: number) {
    this.sent.delete(n);
    this.sentEdits.delete(n);
  }

  private pending(key: string) {
    return this.waiting.has(key) || [...this.sent.values()].some((b) => b.has(key));
  }

  private confirm(key: string, value: SharedValue | null, seq: number) {
    if (seq < (this.revs.get(key) ?? 0)) return;
    this.revs.set(key, seq);
    if (value === null) this.server.delete(key);
    else this.server.set(key, value);
  }

  private remote(changes: { key: string; value: unknown; seq: number }[], merged = false) {
    const news: [string, SharedValue | null][] = [];
    for (const { key, value, seq } of changes) {
      if (seq < (this.revs.get(key) ?? 0) + (merged ? 0 : 1)) continue; // our own change, heard again after a reconnection
      if (value !== null && !(key.startsWith('a:') ? isValidMark(value) && value.id === key.slice(2) : isField(value))) continue;
      this.confirm(key, value as SharedValue | null, seq);
      if (!this.pending(key)) news.push([key, value as SharedValue | null]);
    }
    this.hand(news);
  }

  private hand(news: [string, SharedValue | null][]) {
    if (!news.length) return;
    const batch: RemoteBatch = { version: ++this.version, marks: new Map(), fields: new Map() };
    for (const [k, v] of news) {
      if (k.startsWith('a:')) batch.marks.set(k.slice(2), v as Annotation | null);
      else batch.fields.set(k.slice(2), v as FormValues[string] | null);
    }
    this.handed.push(batch);
    this.o.onRemote(batch);
  }

  /**
   * Tells the session what the app shows now; whatever differs from last time is the user's own work and is sent.
   * `version` is the last remote batch included in it (0: none).
   */
  push(annotations: Annotation[], formValues: FormValues, version: number) {
    while (this.handed.length && this.handed[0].version <= version) {
      const b = this.handed.shift()!;
      const put = (k: string, v: SharedValue | null) => (v === null ? this.known.delete(k) : this.known.set(k, v));
      for (const [id, v] of b.marks) put(`a:${id}`, v);
      for (const [name, v] of b.fields) put(`f:${name}`, v);
    }
    const now = new Map(toChanges(annotations, formValues).map((c) => [c.key, c.value!]));
    if (!this.over && this.role !== 'view') {
      for (const [k, v] of now) {
        const was = this.known.get(k);
        if (was === v) continue;
        const [first, sofar] = [!this.waiting.has(k), this.edits.get(k)];
        if (was && k.startsWith('a:') && (first || sofar)) this.edits.set(k, new Set([...sofar ?? [], ...differences(was as Annotation, v as Annotation)]));
        else this.edits.delete(k);
        this.waiting.set(k, v);
      }
      for (const k of this.known.keys()) {
        if (now.has(k)) continue;
        this.waiting.set(k, null);
        this.edits.delete(k);
      }
    }
    this.known = now;
    this.flush();
  }

  private flush() {
    if (!this.ready || !this.waiting.size || this.timer) return;
    this.timer = setTimeout(() => {
      this.timer = null;
      if (!this.ready || !this.socket) return;
      const batch = new Map<string, SharedValue | null>();
      const parts: string[] = [];
      const edits = new Map<string, Set<string>>();
      let size = 0;
      for (const [k, v] of this.waiting) {
        const only = this.edits.get(k);
        const part = JSON.stringify({ key: k, value: v, ...(only && v !== null ? { only: [...only] } : {}) });
        if (batch.size && (batch.size >= MAX_BATCH || size + part.length > MAX_BATCH_CHARS)) break;
        batch.set(k, v);
        parts.push(part);
        size += part.length;
        this.waiting.delete(k);
        if (only) edits.set(k, only);
        this.edits.delete(k);
      }
      if (!batch.size) return;
      this.sent.set(++this.n, batch);
      this.sentEdits.set(this.n, edits);
      this.nextSend = Date.now() + Math.max(MIN_GAP_MS, size / BYTES_PER_MS);
      this.socket.send(`{"type":"changes","n":${this.n},"changes":[${parts.join(',')}]}`);
      this.flush();
    }, Math.max(0, this.nextSend - Date.now()));
  }

  /** The page the user is on, and their name, for the list of people. */
  here(info: { page?: number; name?: string }) {
    if (info.page !== undefined) this.page = info.page;
    if (info.name !== undefined) this.name = info.name;
    if (this.ready) this.socket?.send(JSON.stringify({ type: 'here', ...info }));
  }

  private finish(status: 'ended' | 'full' | 'closed') {
    this.setStatus(status);
    for (const timer of [this.timer, this.retry]) if (timer) clearTimeout(timer);
    if (this.beat) clearInterval(this.beat);
    this.waiting.clear();
    this.sent.clear();
    this.edits.clear();
    this.sentEdits.clear();
    this.ready = false;
    const s = this.socket;
    this.socket = null;
    if (s) try { s.close(1000); } catch { /* not open yet */ }
  }

  close() {
    if (!this.over) this.finish('closed');
  }
}

// ------------------------------------------------------------------ links

export interface ShareLink { room: string; key: string; server?: string }

/** The key goes after the #, which browsers never send to a server. */
export function shareLink(page: string, l: ShareLink): string {
  const url = new URL(page);
  url.search = '';
  url.hash = `share=${l.room}.${l.key}${l.server ? `&server=${encodeURIComponent(l.server)}` : ''}`;
  return url.href;
}

export function parseShareLink(hash: string): ShareLink | null {
  const params = new URLSearchParams(hash.replace(/^#/, ''));
  const m = /^([\w-]{16,64})\.([\w-]{16,128})$/.exec(params.get('share') ?? '');
  if (!m) return null;
  const server = params.get('server') || undefined;
  if (server && !/^https?:\/\//i.test(server)) return null;
  return { room: m[1], key: m[2], ...(server ? { server } : {}) };
}
