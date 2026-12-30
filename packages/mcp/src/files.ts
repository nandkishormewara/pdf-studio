/**
 * Which files the assistant can reach. It reads files inside the folders the user named, and nothing else. A result goes
 * to a new file: only files that this server made, and that nobody changed since, are written again.
 */
import { randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { open, readdir, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { homedir } from 'node:os';
import { basename, dirname, extname, isAbsolute, join, relative, resolve, sep } from 'node:path';

export class UserError extends Error {}

const MAX_MB = 200;
const LISTED = 200, DEPTH = 6;

const inside = (folder: string, path: string) => { const r = relative(folder, path); return r === '' || (!isAbsolute(r) && r !== '..' && !r.startsWith('..' + sep)); };
const isCode = (e: unknown, code: string) => (e as NodeJS.ErrnoException)?.code === code;

export class Files {
  readonly folders: string[];
  /** files made here, and when they were last written */
  private made = new Map<string, number>();
  /** the names of results without the endings given here, so that they don't pile up */
  private stems = new Map<string, string>();

  private constructor(folders: string[]) { this.folders = folders; }

  static async in(folders: string[]): Promise<Files> {
    const real: string[] = [];
    for (const f of folders) {
      const path = await realpath(resolve(home(f))).catch(() => { throw new UserError(`There is no folder ${f}.`); });
      if (!(await stat(path)).isDirectory()) throw new UserError(`${f} is not a folder.`);
      real.push(path);
    }
    return new Files(real);
  }

  private full(path: string) {
    const p = home(path);
    return isAbsolute(p) ? resolve(p) : resolve(this.folders[0], p);
  }

  /** The path with links followed, or an error when it isn't in one of the folders. */
  private async allowed(path: string, shown: string): Promise<string> {
    const real = await realpath(path).catch(() => null);
    // the same answer for a file outside that exists and one that doesn't
    const place = real ?? await nearest(path);
    if (!this.folders.some((f) => inside(f, place)))
      throw new UserError(`${shown} is outside the folders this server may use: ${this.folders.join(', ')}.`);
    if (!real) throw new UserError(`There is no file ${shown}. Use list_pdfs to see the files.`);
    return real;
  }

  async read(path: string, types = ['.pdf']): Promise<{ bytes: Uint8Array; path: string; name: string }> {
    const real = await this.allowed(this.full(path), path);
    if (!types.includes(extname(real).toLowerCase())) throw new UserError(`${path} is not a ${types.join(', ')} file.`);
    if (!(await stat(real)).isFile()) throw new UserError(`${path} is not a file.`);
    const file = await open(real, constants.O_RDONLY);
    try {
      const s = await file.stat();
      if (s.size > MAX_MB * 1024 * 1024) throw new UserError(`${path} is larger than ${MAX_MB} MB.`);
      return { bytes: new Uint8Array(await file.readFile()), path: real, name: basename(real) };
    } finally {
      await file.close();
    }
  }

  /** Where a result goes. Fails before any work is done when the file can't be made. */
  async target(output: string | undefined, input: string, suffix: string): Promise<string> {
    if (!output) {
      const stem = this.stems.get(input) ?? join(dirname(input), basename(input, extname(input)));
      for (let i = 1; ; i++) {
        const path = `${stem}-${suffix}${i > 1 ? `-${i}` : ''}.pdf`;
        if (await exists(path)) continue;
        this.stems.set(path, stem);
        return path;
      }
    }
    const full = this.full(output);
    if (extname(full).toLowerCase() !== '.pdf') throw new UserError('The output file needs a name that ends in .pdf.');
    const folder = await realpath(dirname(full)).catch(() => null), place = folder ?? await nearest(dirname(full));
    if (!this.folders.some((f) => inside(f, place)))
      throw new UserError(`${output} is outside the folders this server may use: ${this.folders.join(', ')}.`);
    if (!folder) throw new UserError(`There is no folder ${dirname(full)}.`);
    const path = join(folder, basename(full));
    if (await exists(path) && !(await this.isOurs(path)))
      throw new UserError(`${output} already exists. This server only changes files it made itself in this session: choose another name.`);
    return path;
  }

  private async isOurs(path: string) {
    const at = this.made.get(path);
    return at !== undefined && (await stat(path).catch(() => null))?.mtimeMs === at;
  }

  async write(path: string, bytes: Uint8Array): Promise<void> {
    if (await this.isOurs(path)) {
      const temp = join(dirname(path), `.${basename(path)}.${randomUUID()}.tmp`);
      try {
        await writeFile(temp, bytes, { flag: 'wx' });
        await rename(temp, path);
      } catch (e) {
        await rm(temp, { force: true });
        throw e;
      }
    } else {
      await writeFile(path, bytes, { flag: 'wx' }).catch((e) => {
        throw isCode(e, 'EEXIST') ? new UserError(`${path} already exists. Choose another name.`) : e;
      });
    }
    this.made.set(path, (await stat(path)).mtimeMs);
  }

  async list(folder?: string, name?: string): Promise<{ files: { path: string; size: number; modified: Date }[]; more: boolean }> {
    const from = folder ? [await this.allowed(this.full(folder), folder)] : this.folders;
    const files: { path: string; size: number; modified: Date }[] = [];
    let more = false;
    const walk = async (dir: string, depth: number): Promise<void> => {
      const entries = await readdir(dir, { withFileTypes: true }).catch(() => []);
      for (const e of entries.sort((a, b) => a.name.localeCompare(b.name))) {
        if (e.name.startsWith('.') || e.name === 'node_modules') continue;
        const path = join(dir, e.name);
        if (e.isFile() && /\.pdf$/i.test(e.name) && (!name || e.name.toLowerCase().includes(name.toLowerCase()))) {
          if (files.length >= LISTED) { more = true; return; }
          const s = await stat(path).catch(() => null);
          if (s) files.push({ path, size: s.size, modified: s.mtime });
        } else if (e.isDirectory()) {
          if (depth < DEPTH) await walk(path, depth + 1); else more = true;
          if (files.length >= LISTED && more) return;
        }
      }
    };
    for (const f of from) await walk(f, 0);
    return { files, more };
  }
}

const home = (p: string) => (p === '~' || p.startsWith('~/') || p.startsWith('~\\') ? join(homedir(), p.slice(1)) : p);
/** Where a missing file would be, with the links in its existing folders followed. */
async function nearest(path: string): Promise<string> {
  const up = dirname(path);
  if (up === path) return path;
  return join(await realpath(up).catch(() => nearest(up)), basename(path));
}
const exists = (p: string) => open(p, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0)).then(async (f) => { await f.close(); return true; }, (e) => !isCode(e, 'ENOENT'));
