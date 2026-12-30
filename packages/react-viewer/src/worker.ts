import { GlobalWorkerOptions } from 'pdfjs-dist';

/**
 * Overrides where the PDF.js worker is loaded from. Only needed when the host app's bundler does not understand
 * `new URL('pdfjs-dist/build/pdf.worker.min.mjs', import.meta.url)`. Vite, webpack 5, Next.js and Parcel do.
 */
export function setPdfWorkerSrc(url: string) {
  GlobalWorkerOptions.workerSrc = url;
}
