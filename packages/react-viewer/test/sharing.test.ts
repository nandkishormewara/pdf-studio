import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { isValidMark, parseShareLink, shareLink, SharedSession } from '../../../web/src/sdk/sharing';
import type { ShareStatus } from '../../../web/src/sdk/sharing';
import type { LoadedDoc } from '../../../web/src/sdk/pdf';
import type { Annotation, FormValues } from '../../../web/src/sdk/types';
import { reducer } from '../../../web/src/state/store';

const mark = (id: string, more: Partial<Annotation> = {}): Annotation => ({
  id, page: 0, kind: 'rect', color: '#e5484d', opacity: 1, strokeWidth: 2, rect: { x: 1, y: 2, w: 30, h: 40 }, status: 'none',
  author: 'User 1', createdAt: '', modifiedAt: '', ...more,
});

/** The rules of server/app/sharing.py, in memory, with a delay each way. */
class Room {
  items = new Map<string, { value: unknown; seq: number; by: string }>();
  seq = 0;
  links = new Set<Link>();
  refuse: string | null = null;
  write(by: string, changes: { key: string; value: unknown; only?: string[] }[]) {
    this.seq++;
    const merged: { key: string; value: unknown; seq: number }[] = [];
    for (const c of changes) {
      const was = this.items.get(c.key)?.value as Record<string, unknown> | null | undefined;
      let { value } = c;
      if (c.only && was && value) {
        value = { ...was, ...Object.fromEntries(c.only.map((p) => [p, (c.value as Record<string, unknown>)[p]])) };
        const text = (v: unknown) => JSON.stringify(Object.entries(v as object).filter(([, x]) => x !== undefined).sort());
        if (text(value) !== text(c.value)) merged.push({ key: c.key, value, seq: this.seq });
      }
      this.items.set(c.key, { value, seq: this.seq, by });
    }
    return { seq: this.seq, ...(merged.length ? { merged } : {}) };
  }
  tell() { for (const l of this.links) l.update(); }
}
let ids = 0;
class Link {
  readyState = 1;
  onopen: (() => void) | null = null;
  onmessage: ((e: { data: unknown }) => void) | null = null;
  onclose: (() => void) | null = null;
  me = `c${++ids}`;
  seen = 0;
  dead = false;
  readonly room: Room;
  readonly role: string;
  readonly lag: () => number;
  constructor(room: Room, role: string, lag: () => number) {
    [this.room, this.role, this.lag] = [room, role, lag];
    this.later(() => this.onopen?.());
  }
  private last = 0;
  /** in order, as a socket delivers */
  private later(fn: () => void) {
    this.last = Math.max(this.last, Date.now() + this.lag());
    setTimeout(() => { if (!this.dead) fn(); }, this.last - Date.now());
  }
  private say(m: unknown) { const data = JSON.stringify(m); this.later(() => this.onmessage?.({ data })); }
  update() {
    const changes = [...this.room.items].filter(([, i]) => i.seq > this.seen && i.by !== this.me).map(([key, i]) => ({ key, value: i.value, seq: i.seq }));
    this.seen = this.room.seq;
    if (changes.length) this.say({ type: 'changes', seq: this.seen, changes });
  }
  send(data: string) {
    const m = JSON.parse(data);
    this.later(() => {
      if (m.type === 'hello') {
        this.seen = m.since;
        this.say({ type: 'welcome', you: this.me, role: this.role });
        this.update();
        this.say({ type: 'ready', seq: this.seen });
        this.room.links.add(this);
      } else if (m.type === 'ping') this.say({ type: 'pong' });
      else if (m.type === 'changes') {
        if (this.room.refuse || this.role === 'view') return this.say({ type: 'refused', n: m.n, error: this.room.refuse ?? 'view only' });
        this.say({ type: 'saved', n: m.n, ...this.room.write(this.me, m.changes) });
        this.room.tell();
      }
    });
  }
  end(type: string) { this.say({ type }); }
  close() { this.cut(); }
  /** the network goes away: nothing in flight arrives */
  cut() {
    if (this.dead) return;
    this.dead = true;
    this.room.links.delete(this);
    setTimeout(() => this.onclose?.(), 0);
  }
}

/** A user: the real store and session, joined as in App.tsx, with React's late redraw as a delay. */
class User {
  state = reducer(undefined as never, { type: 'reset', annotations: [], base: null });
  form: FormValues = {};
  link!: Link;
  statuses: ShareStatus[] = [];
  errors: string[] = [];
  session: SharedSession;
  constructor(room: Room, { role = 'edit', lag = (): number => 5, redraw = (): number => 0, start = undefined as Annotation[] | undefined } = {}) {
    if (start) this.state = reducer(this.state, { type: 'reset', annotations: start, base: null });
    this.redraw = redraw;
    this.session = new SharedSession({
      url: 'ws://x', key: 'k', name: 'User', start: start && { annotations: start, formValues: {}, seq: room.seq },
      connect: () => (this.link = new Link(room, role, lag)),
      onRemote: (b) => {
        this.state = reducer(this.state, { type: 'remote', marks: b.marks, version: b.version });
        for (const [k, v] of b.fields) { this.form = { ...this.form }; if (v === null) delete this.form[k]; else this.form[k] = v; }
        this.draw();
      },
      onPeople: () => {}, onStatus: (s) => this.statuses.push(s), onRefused: (m) => this.errors.push(m),
    });
  }
  private redraw: () => number;
  private draw() { setTimeout(() => this.session.push(this.state.annotations, this.form, this.state.remoteVersion), this.redraw()); }
  do(a: Parameters<typeof reducer>[1]) { this.state = reducer(this.state, a); this.draw(); }
  add(m: Annotation) { this.do({ type: 'edit', edit: (l) => [...l, m] }); }
  set(id: string, patch: Partial<Annotation>) { this.do({ type: 'edit', edit: (l) => l.map((a) => (a.id === id ? { ...a, ...patch } : a)) }); }
  remove(id: string) { this.do({ type: 'edit', edit: (l) => l.filter((a) => a.id !== id) }); }
  fill(k: string, v: string) { this.form = { ...this.form, [k]: v }; this.draw(); }
  get marks() { return Object.fromEntries(this.state.annotations.map((a) => [a.id, a])); }
}
const onServer = (r: Room, p = 'a:') => Object.fromEntries([...r.items].filter(([k, i]) => k.startsWith(p) && i.value !== null).map(([k, i]) => [k.slice(2), i.value]));

beforeEach(() => { vi.useFakeTimers(); });
afterEach(() => { vi.useRealTimers(); vi.restoreAllMocks(); });
const pass = (ms = 500) => vi.advanceTimersByTimeAsync(ms);

describe('a shared document', () => {
  it('keeps what two people change about the same mark at the same time', async () => {
    const room = new Room();
    room.write('', [{ key: 'a:m', value: mark('m', { comment: 'First' }) }]);
    const [a, b] = [new User(room, { lag: () => 50 }), new User(room, { lag: () => 50 })];
    await pass();
    const rect = { x: 90, y: 90, w: 30, h: 40 };
    a.set('m', { rect });
    b.set('m', { comment: 'Second' });
    b.set('m', { color: '#00ff00' });
    await pass(2000);
    for (const u of [a, b]) expect(u.marks.m).toMatchObject({ rect, comment: 'Second', color: '#00ff00' });
    // also when one of them was away, and a property was taken away
    a.link.cut();
    a.set('m', { comment: undefined });
    b.set('m', { strokeWidth: 7 });
    await pass(5000);
    expect(a.marks.m).toEqual(b.marks.m);
    expect(a.marks.m).toMatchObject({ rect, strokeWidth: 7 });
    expect(a.marks.m.comment).toBeUndefined();
    expect(a.session.unsaved || b.session.unsaved).toBe(false);
  });

  it('shows each person the other\'s marks, changes, deletions and form entries', async () => {
    const room = new Room();
    room.write('', [{ key: 'a:old', value: mark('old') }]);
    const [a, b] = [new User(room, { start: [mark('old')] }), new User(room)];
    await pass();
    expect(Object.keys(b.marks)).toEqual(['old']);
    a.add(mark('new'));
    b.set('old', { comment: 'Looks right' });
    b.fill('name', 'Asha');
    await pass();
    expect(a.marks).toEqual(b.marks);
    expect(a.marks.old.comment).toBe('Looks right');
    expect(a.form).toEqual({ name: 'Asha' });
    a.remove('old');
    await pass();
    expect(Object.keys(b.marks)).toEqual(['new']);
    expect(a.session.unsaved || b.session.unsaved).toBe(false);
  });

  it('undoes only the user\'s own changes', async () => {
    const room = new Room();
    const [a, b] = [new User(room), new User(room)];
    await pass();
    a.add(mark('mine'));
    await pass();
    b.add(mark('theirs'));
    await pass();
    a.do({ type: 'undo' });
    await pass();
    expect(Object.keys(a.marks)).toEqual(['theirs']);
    expect(b.marks).toEqual(a.marks);
    a.do({ type: 'redo' });
    await pass();
    expect(Object.keys(b.marks).sort()).toEqual(['mine', 'theirs']);
  });

  it('leaves a mark alone when someone else changed it after us, and undo goes on to the step before', async () => {
    const room = new Room();
    const [a, b] = [new User(room), new User(room)];
    await pass();
    a.add(mark('one'));
    a.add(mark('two'));
    a.set('two', { color: '#111111' });
    await pass();
    b.set('two', { color: '#222222' });
    await pass();
    a.do({ type: 'undo' }); // the colour and the adding of "two" are no longer ours alone
    await pass();
    expect(Object.keys(b.marks)).toEqual(['two']);
    expect(b.marks.two.color).toBe('#222222');
  });

  it('sends work done while away, and catches up with everyone else\'s', async () => {
    const room = new Room();
    const [a, b] = [new User(room), new User(room)];
    await pass();
    a.link.cut();
    await pass(1);
    a.add(mark('offline'));
    b.add(mark('meanwhile'));
    expect(a.session.status).toBe('connecting');
    await pass(100);
    expect(a.session.unsaved).toBe(true);
    await pass(3000);
    expect(a.session.status).toBe('live');
    expect(Object.keys(a.marks).sort()).toEqual(['meanwhile', 'offline']);
    expect(b.marks).toEqual(a.marks);
  });

  it('puts a refused change back', async () => {
    const room = new Room();
    room.write('', [{ key: 'a:old', value: mark('old') }]);
    const a = new User(room);
    await pass();
    room.refuse = 'too large';
    a.add(mark('big'));
    a.remove('old');
    await pass();
    expect(Object.keys(a.marks)).toEqual(['old']);
    expect(a.errors).toContain('too large');
    expect(a.session.unsaved).toBe(false);
  });

  it('never sends anything from a viewing link', async () => {
    const room = new Room();
    const v = new User(room, { role: 'view' });
    await pass();
    v.add(mark('x'));
    await pass();
    expect(room.seq).toBe(0);
  });

  it('stops for good when sharing ends', async () => {
    const room = new Room();
    const a = new User(room);
    await pass();
    a.link.end('ended');
    await pass(60_000);
    expect(a.statuses).toEqual(['live', 'ended']);
    expect(room.links.size).toBe(0);
  });

  it('ignores malformed marks from others', async () => {
    const room = new Room();
    const a = new User(room);
    await pass();
    room.write('z', [{ key: 'a:bad', value: { id: 'bad', page: 0, kind: 'ink' } }, { key: 'a:good', value: mark('good') }]);
    room.tell();
    await pass();
    expect(Object.keys(a.marks)).toEqual(['good']);
  });

  // Slow and broken networks, late redraws, three people on the same few marks: everyone must end up with what the server has.
  it('ends up the same for everyone after random edits, undo and lost connections', async () => {
    for (let seed = 1; seed <= 60; seed++) {
      let x = seed * 7919;
      const rnd = (n: number) => { x = (x * 1103515245 + 12345) & 0x7fffffff; return Math.floor(x / 65536) % n; };
      let y = seed;
      vi.spyOn(Math, 'random').mockImplementation(() => (y = (y * 48271) % 0x7fffffff) / 0x7fffffff); // the wait before reconnecting
      const room = new Room();
      const users = [0, 1, 2].map(() => new User(room, { lag: () => 1 + rnd(200), redraw: () => rnd(12) }));
      await pass(1500);
      for (let i = 0; i < 80; i++) {
        const u = users[rnd(3)];
        const id = `m${rnd(6)}`;
        const op = rnd(12);
        if (op < 4) { if (u.marks[id]) u.set(id, { strokeWidth: i }); else u.add(mark(id, { strokeWidth: i })); }
        else if (op < 6) u.remove(id);
        else if (op < 7) u.fill(`f${rnd(3)}`, `v${i}`);
        else if (op < 9) u.do({ type: 'undo' });
        else if (op < 10) u.do({ type: 'redo' });
        else if (op < 11) { u.do({ type: 'checkpoint' }); u.do({ type: 'edit', live: true, edit: (l) => l.map((a) => (a.id === id ? { ...a, opacity: i / 100 } : a)) }); }
        else u.link.cut();
        await pass(rnd(120));
      }
      await pass(40_000);
      for (const u of users) {
        expect(u.session.status, `seed ${seed}`).toBe('live');
        expect(u.session.unsaved, `seed ${seed}`).toBe(false);
        expect(u.marks, `seed ${seed}`).toEqual(onServer(room));
        expect(u.form, `seed ${seed}`).toEqual(onServer(room, 'f:'));
        expect(u.state.annotations.length, `seed ${seed}`).toBe(Object.keys(u.marks).length);
      }
      users.forEach((u) => u.session.close());
    }
  }, 30_000); // 60 long sessions: more than the usual 5 seconds on a busy computer
});

describe('the history with someone else\'s changes', () => {
  const doc = {} as LoadedDoc;
  it('forgets versions of the file from before it was shared', () => {
    let s = reducer(undefined as never, { type: 'reset', annotations: [], base: { bytes: new Uint8Array(1) } as LoadedDoc });
    s = reducer(s, { type: 'rebase', annotations: [mark('a')], base: doc });
    s = reducer(s, { type: 'commit', annotations: [] });
    s = reducer(s, { type: 'share' });
    expect(s.past).toHaveLength(1);
    expect(reducer(s, { type: 'undo' }).base).toBe(doc);
  });
});

describe('shared links', () => {
  it('keep the key after the #', () => {
    const l = { room: 'r'.repeat(22), key: 'k'.repeat(32) };
    const link = shareLink('https://pdf.example.com/app/?file=x.pdf#old', l);
    expect(link).toBe(`https://pdf.example.com/app/#share=${l.room}.${l.key}`);
    expect(parseShareLink(new URL(link).hash)).toEqual(l);
    const other = { ...l, server: 'https://tools.example.com/pdf-api' };
    expect(parseShareLink(new URL(shareLink('https://pdf.example.com/', other)).hash)).toEqual(other);
  });
  it('refuse anything else', () => {
    const ok = `${'r'.repeat(22)}.${'k'.repeat(32)}`;
    for (const h of ['', '#page=2', '#share=abc', `#share=../../x.${'k'.repeat(32)}`, `#share=${ok}&server=javascript:alert(1)`]) expect(parseShareLink(h)).toBeNull();
  });
});

describe('marks from other people', () => {
  it('are checked before they are drawn', () => {
    expect(isValidMark(mark('a'))).toBe(true);
    expect(isValidMark(mark('a', { kind: 'line', rect: undefined, points: [{ x: 0, y: 0 }, { x: 1, y: 1 }] }))).toBe(true);
    for (const bad of [
      { color: 'url(https://example.com/x)' }, { fill: 'red;x' }, { rect: undefined }, { rect: { x: 0, y: 0, w: NaN, h: 1 } }, { page: -1 }, { kind: 'script' },
      { kind: 'line' }, { kind: 'highlight', rects: [] }, { image: 'https://example.com/x.png' }, { status: 'x' }, { measure: { factor: 1, unit: 'm', precision: 500 } },
      { richText: [null] }, { comment: 5 },
    ]) expect(isValidMark(mark('a', bad as unknown as Partial<Annotation>)), JSON.stringify(bad)).toBe(false);
  });
});
