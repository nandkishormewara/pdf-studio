import { useMemo, useReducer } from 'react';
import type { LoadedDoc } from '../sdk/pdf';
import type { Annotation } from '../sdk/types';

/** A step in the history: the annotations, and the document they belong to (page changes make a new one). */
export interface Step {
  annotations: Annotation[];
  base: LoadedDoc | null;
}

interface State extends Step {
  past: Step[];
  future: Step[];
  selectedId: string | null;
  /** shared documents: the last batch of other people's changes included in this state */
  remoteVersion: number;
}

type Edit = (list: Annotation[]) => Annotation[];

type Action =
  | { type: 'commit'; annotations: Annotation[] } // undoable change
  // computed from the state at that moment, so a change that arrives from someone else in between is not lost
  | { type: 'edit'; edit: Edit; live?: boolean }
  | { type: 'remote'; marks: ReadonlyMap<string, Annotation | null>; version: number } // someone else's change: not ours to undo
  | { type: 'share' } // from here on the file stays as it is, so earlier versions of it leave the history
  | { type: 'live'; annotations: Annotation[] } // in-progress drag, no history entry
  | { type: 'checkpoint' } // remember state before a drag
  | { type: 'undo' }
  | { type: 'redo' }
  | { type: 'select'; id: string | null }
  | { type: 'deselect'; id: string } // only if it is the selected one
  | { type: 'rebase'; annotations: Annotation[]; base: LoadedDoc } // undoable page change
  | { type: 'reset'; annotations: Annotation[]; base: LoadedDoc | null };

const LIMIT = 200;
/** Page changes keep earlier versions of the file for undo, up to this many bytes in all. */
const MAX_KEPT_BYTES = 400 * 1048576;

const step = (s: State): Step => ({ annotations: s.annotations, base: s.base });

/** The most recent steps whose document versions fit in memory. */
export function trimHistory(past: Step[], current: LoadedDoc | null, maxBytes = MAX_KEPT_BYTES): Step[] {
  const seen = new Set<LoadedDoc | null>([current, null]);
  let kept = 0;
  let from = past.length;
  while (from > 0 && past.length - from < LIMIT) {
    const { base } = past[from - 1];
    if (!seen.has(base)) {
      kept += base!.bytes.length;
      if (kept > maxBytes) break;
      seen.add(base);
    }
    from--;
  }
  return past.slice(from);
}

/** A list with someone else's changes in it; the same list when none apply. */
export function applyRemote(list: Annotation[], marks: ReadonlyMap<string, Annotation | null>): Annotation[] {
  const seen = new Set<string>();
  let changed = false;
  const out: Annotation[] = [];
  for (const a of list) {
    const m = marks.get(a.id);
    if (m === undefined) { out.push(a); continue; }
    seen.add(a.id);
    if (m !== a) changed = true;
    if (m) out.push(m);
  }
  for (const [id, m] of marks) if (m && !seen.has(id)) { out.push(m); changed = true; }
  return changed ? out : list;
}

const sameMarks = (a: Annotation[], b: Annotation[]) => {
  if (a === b) return true;
  if (a.length !== b.length) return false;
  if (a.every((x, i) => x === b[i])) return true;
  const all = new Set(a); // the order can differ after a remote change
  return b.every((x) => all.has(x));
};

/** Steps that a remote change made pointless (it replaced the very thing they changed) are dropped, so undo never seems stuck. */
function dropEmpty(before: Annotation[][], after: Annotation[][]): boolean[] {
  return after.map((a, i) => i + 1 < after.length && sameMarks(a, after[i + 1]) && !sameMarks(before[i], before[i + 1]));
}

export function reducer(s: State, a: Action): State {
  switch (a.type) {
    case 'commit':
      return { ...s, annotations: a.annotations, past: trimHistory([...s.past, step(s)], s.base), future: [] };
    case 'edit': {
      const annotations = a.edit(s.annotations);
      return a.live ? { ...s, annotations } : { ...s, annotations, past: trimHistory([...s.past, step(s)], s.base), future: [] };
    }
    case 'remote': {
      // Also in every remembered step: undo then takes back our own changes and leaves everyone else's alone.
      const lists = [...s.past.map((p) => p.annotations), s.annotations, ...s.future.map((f) => f.annotations)];
      const next = lists.map((l) => applyRemote(l, a.marks));
      const drop = dropEmpty(lists, next);
      const now = s.past.length;
      const gone = s.selectedId !== null && a.marks.get(s.selectedId) === null;
      return {
        ...s, annotations: next[now], remoteVersion: a.version, selectedId: gone ? null : s.selectedId,
        past: s.past.map((p, i) => ({ ...p, annotations: next[i] })).filter((_, i) => !drop[i]),
        // a later step equal to the one before it is dropped, not the current state
        future: s.future.map((f, i) => ({ ...f, annotations: next[now + 1 + i] })).filter((_, i) => !drop[now + i]),
      };
    }
    case 'share':
      return { ...s, past: s.past.filter((p) => p.base === s.base), future: s.future.filter((f) => f.base === s.base), remoteVersion: 0 };
    case 'live':
      return { ...s, annotations: a.annotations };
    case 'checkpoint':
      return { ...s, past: trimHistory([...s.past, step(s)], s.base), future: [] };
    case 'rebase':
      return { ...s, annotations: a.annotations, base: a.base, past: trimHistory([...s.past, step(s)], a.base), future: [], selectedId: null };
    case 'undo': {
      if (!s.past.length) return s;
      const prev = s.past[s.past.length - 1];
      return { ...s, ...prev, past: s.past.slice(0, -1), future: [step(s), ...s.future] };
    }
    case 'redo': {
      if (!s.future.length) return s;
      const [next, ...rest] = s.future;
      return { ...s, ...next, past: [...s.past, step(s)], future: rest };
    }
    case 'select':
      return { ...s, selectedId: a.id };
    case 'deselect':
      return s.selectedId === a.id ? { ...s, selectedId: null } : s;
    case 'reset':
      return { annotations: a.annotations, base: a.base, past: [], future: [], selectedId: null, remoteVersion: 0 };
  }
}

/** `readOnly`: the marks can be looked at and selected, not changed (a shared document opened with a viewing link). */
export function useAnnotationStore(readOnly = false) {
  const [state, dispatch] = useReducer(reducer, { annotations: [], base: null, past: [], future: [], selectedId: null, remoteVersion: 0 });

  const actions = useMemo(() => {
    const change = (action: Action) => { if (!readOnly) dispatch(action); };
    return {
      add: (a: Annotation) => {
        change({ type: 'edit', edit: (list) => [...list, a] });
        change({ type: 'select', id: a.id });
      },
      update: (id: string, patch: Partial<Annotation>, live = false) => {
        const now = new Date().toISOString();
        change({ type: 'edit', live, edit: (list) => list.map((a) => (a.id === id ? { ...a, ...patch, modifiedAt: now } : a)) });
      },
      remove: (id: string) => {
        change({ type: 'edit', edit: (list) => list.filter((a) => a.id !== id) });
        change({ type: 'deselect', id });
      },
      checkpoint: () => change({ type: 'checkpoint' }),
      undo: () => change({ type: 'undo' }),
      redo: () => change({ type: 'redo' }),
      importMany: (added: Annotation[]) => change({ type: 'edit', edit: (list) => [...list, ...added] }),
      replaceAll: (edit: Edit) => change({ type: 'edit', edit }),
      select: (id: string | null) => dispatch({ type: 'select', id }),
      reset: (annotations: Annotation[], base: LoadedDoc | null) => dispatch({ type: 'reset', annotations, base }),
      rebase: (annotations: Annotation[], base: LoadedDoc) => dispatch({ type: 'rebase', annotations, base }),
      share: () => dispatch({ type: 'share' }),
      remote: (marks: ReadonlyMap<string, Annotation | null>, version: number) => dispatch({ type: 'remote', marks, version }),
    };
  }, [readOnly]);

  return useMemo(
    () => ({ ...state, ...actions, readOnly, canUndo: !readOnly && state.past.length > 0, canRedo: !readOnly && state.future.length > 0 }),
    [state, actions, readOnly],
  );
}

export type AnnotationStore = ReturnType<typeof useAnnotationStore>;
