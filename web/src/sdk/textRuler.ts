let ruler: CanvasRenderingContext2D | null | undefined;

/**
 * How far along a run its character `i` starts (0 to 1). pdf.js gives one width per run, so in a browser the share is
 * measured in a font of the same kind; elsewhere it is the share of characters.
 */
export function along(str: string, i: number, family: string): number {
  if (i <= 0) return 0;
  if (i >= str.length) return 1;
  if (ruler === undefined) ruler = typeof document === 'undefined' ? null : document.createElement('canvas').getContext('2d');
  if (ruler) {
    ruler.font = `100px ${family}`;
    const all = ruler.measureText(str).width;
    if (all > 0) return Math.min(1, ruler.measureText(str.slice(0, i)).width / all);
  }
  return i / str.length;
}
