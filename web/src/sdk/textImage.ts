/** True when every character can be written with the standard Helvetica (WinAnsi) font. */
export const isLatin = (s: string) => /^[\x20-\x7E\xA0-\xFF\n\r\t]*$/.test(s);

export interface TextImage {
  png: Uint8Array;
  /** size in PDF points at the requested font size */
  width: number;
  height: number;
}

const FAMILIES = '"Noto Sans", "Noto Sans Devanagari", "Nirmala UI", "Kohinoor Devanagari", system-ui, sans-serif';
const RES = 4; // pixels per point, keeps print output sharp

/**
 * Renders text with the browser's own shaping engine (correct for Devanagari,
 * Arabic, CJK, emoji …) into a transparent PNG for embedding in a PDF.
 */
export async function renderTextImage(text: string, fontSize: number, color: string, bold = false): Promise<TextImage> {
  const lines = text.split('\n');
  const font = `${bold ? '700 ' : ''}${fontSize * RES}px ${FAMILIES}`;
  const probe = document.createElement('canvas').getContext('2d')!;
  probe.font = font;
  const widthPx = Math.ceil(Math.max(1, ...lines.map((l) => probe.measureText(l).width))) + 2;
  const lineH = fontSize * 1.25 * RES;
  const canvas = document.createElement('canvas');
  canvas.width = widthPx;
  canvas.height = Math.ceil(lineH * lines.length);
  const ctx = canvas.getContext('2d')!;
  ctx.font = font;
  ctx.fillStyle = color;
  ctx.textBaseline = 'top';
  lines.forEach((l, i) => ctx.fillText(l, 1, i * lineH + fontSize * 0.1 * RES));
  const blob = await new Promise<Blob>((res) => canvas.toBlob((b) => res(b!), 'image/png'));
  return { png: new Uint8Array(await blob.arrayBuffer()), width: canvas.width / RES, height: canvas.height / RES };
}

/** User-perceived characters: a letter with its marks, a whole emoji sequence. */
export function graphemes(text: string): string[] {
  if (typeof Intl !== 'undefined' && 'Segmenter' in Intl) return Array.from(new Intl.Segmenter().segment(text), (s) => s.segment);
  return Array.from(text);
}

/** A run of text as a picture, with where each of its characters sits, so the text can be written behind it. */
export interface RunImage {
  png: Uint8Array;
  /** in PDF points; the picture is [pad] wider than the text on both sides */
  width: number;
  ascent: number;
  descent: number;
  pad: number;
  /** left to right */
  clusters: { text: string; width: number }[];
}

/** One run of text in one style and direction, drawn by the browser: for scripts and emoji no embedded font covers. */
export async function renderRunImage(
  text: string, fontSize: number, color: string, style: { bold?: boolean; italic?: boolean; rtl?: boolean } = {},
): Promise<RunImage> {
  const font = `${style.italic ? 'italic ' : ''}${style.bold ? '700 ' : ''}${fontSize * RES}px ${FAMILIES}`;
  const canvas = document.createElement('canvas');
  const ctx = canvas.getContext('2d')!;
  const setup = () => {
    ctx.font = font;
    ctx.direction = style.rtl ? 'rtl' : 'ltr';
    ctx.textAlign = 'left';
    ctx.textBaseline = 'alphabetic';
    ctx.fillStyle = color;
  };
  setup();
  let before = 0, prefix = '';
  const clusters = graphemes(text).map((c) => {
    prefix += c;
    const end = Math.max(before, ctx.measureText(prefix).width);
    const width = (end - before) / RES;
    before = end;
    return { text: c, width };
  });
  if (style.rtl) clusters.reverse();
  const pad = fontSize * 0.15, ascent = fontSize * 1.1, descent = fontSize * 0.4;
  const width = before / RES;
  canvas.width = Math.max(1, Math.ceil((width + 2 * pad) * RES));
  canvas.height = Math.ceil((ascent + descent) * RES);
  setup(); // resizing a canvas resets its state
  ctx.fillText(text, pad * RES, ascent * RES);
  const blob = await new Promise<Blob>((res) => canvas.toBlob((b) => res(b!), 'image/png'));
  return { png: new Uint8Array(await blob.arrayBuffer()), width, ascent, descent, pad, clusters };
}

export function dataUrlToBytes(url: string): Uint8Array {
  const b64 = url.slice(url.indexOf(',') + 1);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
