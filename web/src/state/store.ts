import { useCallback, useMemo, useReducer } from 'react';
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
}

type Action =
  | { type: 'commit'; annotations: Annotation[] } // undoable change
  | { type: 'live'; annotations: Annotation[] } // in-progress drag, no history entry
  | { type: 'checkpoint' } // remember state before a drag
  | { type: 'undo' }
  | { type: 'redo' }
  | { type: 'select'; id: string | null }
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

export function reducer(s: State, a: Action): State {
  switch (a.type) {
    case 'commit':
      return { ...s, annotations: a.annotations, past: trimHistory([...s.past, step(s)], s.base), future: [] };
    case 'live':
      return { ...s, annotations: a.annotations };
    case 'checkpoint':
      return { ...s, past: trimHistory([...s.past, step(s)], s.base), future: [] };
    case 'rebase':
      return { annotations: a.annotations, base: a.base, past: trimHistory([...s.past, step(s)], a.base), future: [], selectedId: null };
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
    case 'reset':
      return { annotations: a.annotations, base: a.base, past: [], future: [], selectedId: null };
  }
}

export function useAnnotationStore() {
  const [state, dispatch] = useReducer(reducer, { annotations: [], base: null, past: [], future: [], selectedId: null });

  const add = useCallback(
    (a: Annotation) => {
      dispatch({ type: 'commit', annotations: [...state.annotations, a] });
      dispatch({ type: 'select', id: a.id });
    },
    [state.annotations],
  );

  const update = useCallback(
    (id: string, patch: Partial<Annotation>, live = false) => {
      const now = new Date().toISOString();
      const annotations = state.annotations.map((a) => (a.id === id ? { ...a, ...patch, modifiedAt: now } : a));
      dispatch({ type: live ? 'live' : 'commit', annotations });
    },
    [state.annotations],
  );

  const remove = useCallback(
    (id: string) => {
      dispatch({ type: 'commit', annotations: state.annotations.filter((a) => a.id !== id) });
      if (state.selectedId === id) dispatch({ type: 'select', id: null });
    },
    [state.annotations, state.selectedId],
  );

  return useMemo(
    () => ({
      ...state,
      canUndo: state.past.length > 0,
      canRedo: state.future.length > 0,
      add,
      update,
      remove,
      checkpoint: () => dispatch({ type: 'checkpoint' }),
      undo: () => dispatch({ type: 'undo' }),
      redo: () => dispatch({ type: 'redo' }),
      select: (id: string | null) => dispatch({ type: 'select', id }),
      reset: (annotations: Annotation[], base: LoadedDoc | null) => dispatch({ type: 'reset', annotations, base }),
      rebase: (annotations: Annotation[], base: LoadedDoc) => dispatch({ type: 'rebase', annotations, base }),
      importMany: (list: Annotation[]) => dispatch({ type: 'commit', annotations: [...state.annotations, ...list] }),
      replaceAll: (list: Annotation[]) => dispatch({ type: 'commit', annotations: list }),
    }),
    [state, add, update, remove],
  );
}

export type AnnotationStore = ReturnType<typeof useAnnotationStore>;
