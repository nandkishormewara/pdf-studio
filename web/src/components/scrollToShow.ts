/** Like `scrollIntoView({ block: 'nearest' })`, but scrolls only the list the element is in, never the page around the editor. */
export function scrollToShow(el: Element | null | undefined) {
  let box = el?.parentElement;
  while (box && !/auto|scroll/.test(getComputedStyle(box).overflowY)) box = box.parentElement;
  if (!el || !box) return;
  const item = el.getBoundingClientRect(), view = box.getBoundingClientRect();
  if (item.top < view.top) box.scrollTop += item.top - view.top;
  else if (item.bottom > view.bottom) box.scrollTop += Math.min(item.bottom - view.bottom, item.top - view.top);
}
