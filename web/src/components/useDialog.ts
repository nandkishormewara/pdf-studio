import { useEffect, useRef, useState } from 'react';
import type { RefObject } from 'react';

const REACHABLE = 'a[href], button:not(:disabled), input:not(:disabled):not([hidden]), select:not(:disabled), textarea:not(:disabled), [tabindex="0"]';

/** Keyboard and screen readers in a dialog: focus goes in, stays in, and returns to where it was. Escape closes. */
export function useDialog(ref: RefObject<HTMLElement | null>, onClose: () => void) {
  const close = useRef(onClose);
  const [before] = useState(() => document.activeElement as HTMLElement | null); // before autoFocus moves it
  useEffect(() => { close.current = onClose; }, [onClose]);
  useEffect(() => {
    const box = ref.current!;
    const all = () => [...box.querySelectorAll<HTMLElement>(REACHABLE)].filter((e) => e.getClientRects().length);
    if (!box.contains(document.activeElement)) (box.querySelector<HTMLElement>('.modal-body :is(input, select, textarea, button):not(:disabled)') ?? all()[0] ?? box).focus();
    // capture: the dialog keeps its keys from the page
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') { e.stopPropagation(); close.current(); return; }
      if (e.key !== 'Tab') return;
      const items = all(), at = document.activeElement, inside = box.contains(at);
      const end = e.shiftKey ? items[0] : items[items.length - 1];
      if (inside && at !== end && at !== box) return;
      e.preventDefault();
      (e.shiftKey ? items[items.length - 1] : items[0])?.focus();
    };
    window.addEventListener('keydown', onKey, true);
    return () => {
      window.removeEventListener('keydown', onKey, true);
      if (before?.isConnected) before.focus();
    };
  }, [ref, before]);
}
