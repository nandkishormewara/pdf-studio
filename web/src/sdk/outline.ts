import type { PDFDocumentProxy, PDFPageProxy } from 'pdfjs-dist';
import type { OutlineEntry } from './types';

type Page = Pick<PDFPageProxy, 'getViewport'>;

/** Where a link or outline item leads: the page (0-based) and, when it says, how far down (page units). Null if nowhere. */
export async function resolveDestination(pdf: PDFDocumentProxy, dest: unknown): Promise<{ page: number; y?: number } | null> {
  try {
    const d = (typeof dest === 'string' ? await pdf.getDestination(dest) : dest) as unknown[] | null;
    if (!Array.isArray(d)) return null;
    const page = typeof d[0] === 'number' ? d[0] : d[0] ? await pdf.getPageIndex(d[0] as never) : -1;
    if (page < 0 || page >= pdf.numPages) return null;
    const kind = (d[1] as { name?: string } | undefined)?.name;
    const top = kind === 'XYZ' ? d[3] : kind === 'FitH' || kind === 'FitBH' ? d[2] : undefined;
    if (typeof top !== 'number') return { page };
    const vp = ((await pdf.getPage(page + 1)) as Page).getViewport({ scale: 1 });
    return { page, y: Math.max(0, vp.convertToViewportPoint(kind === 'XYZ' && typeof d[2] === 'number' ? d[2] : 0, top)[1]) };
  } catch {
    return null; // broken, or its page was deleted
  }
}

const LIMIT = 5000;

/** The document's outline (bookmarks) in reading order; empty when it has none. */
export async function readOutline(pdf: PDFDocumentProxy): Promise<OutlineEntry[]> {
  const out: OutlineEntry[] = [];
  type Item = NonNullable<Awaited<ReturnType<PDFDocumentProxy['getOutline']>>>[number];
  const walk = async (items: Item[], level: number) => {
    for (const it of items) {
      if (out.length >= LIMIT) return;
      const title = it.title.trim();
      if (title) {
        const target = await resolveDestination(pdf, it.dest);
        out.push({ title, level, page: target?.page ?? null, y: target?.y });
      }
      if (it.items?.length && level < 32) await walk(it.items, level + 1);
    }
  };
  await walk(((await pdf.getOutline()) ?? []) as Item[], 0);
  return out;
}
