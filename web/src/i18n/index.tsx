/**
 * UI translations. English strings are the keys (gettext style): `t('Open')`, `t('Page {n}', { n })`.
 * Missing translations fall back to English, so a new string never shows a raw key.
 *
 * Add a language: create `xx.json` ({ English: translation }) and add it to LANGUAGES. Only the chosen language is loaded.
 * `npm run i18n:check` lists strings that are missing from each file.
 */
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react';
import type { ReactNode } from 'react';

type Strings = Record<string, string>;
export interface Language {
  code: string;
  name: string; // in its own language
  dir: 'ltr' | 'rtl';
  load?: () => Promise<{ default: Strings }>;
}

export const LANGUAGES: Language[] = [
  { code: 'en', name: 'English', dir: 'ltr' },
  { code: 'id', name: 'Bahasa Indonesia', dir: 'ltr', load: () => import('./id.json') },
  { code: 'ms', name: 'Bahasa Melayu', dir: 'ltr', load: () => import('./ms.json') },
  { code: 'de', name: 'Deutsch', dir: 'ltr', load: () => import('./de.json') },
  { code: 'es', name: 'Español', dir: 'ltr', load: () => import('./es.json') },
  { code: 'fr', name: 'Français', dir: 'ltr', load: () => import('./fr.json') },
  { code: 'it', name: 'Italiano', dir: 'ltr', load: () => import('./it.json') },
  { code: 'pt', name: 'Português (Brasil)', dir: 'ltr', load: () => import('./pt.json') },
  { code: 'vi', name: 'Tiếng Việt', dir: 'ltr', load: () => import('./vi.json') },
  { code: 'tr', name: 'Türkçe', dir: 'ltr', load: () => import('./tr.json') },
  { code: 'ru', name: 'Русский', dir: 'ltr', load: () => import('./ru.json') },
  { code: 'ar', name: 'العربية', dir: 'rtl', load: () => import('./ar.json') },
  { code: 'ur', name: 'اردو', dir: 'rtl', load: () => import('./ur.json') },
  { code: 'hi', name: 'हिन्दी', dir: 'ltr', load: () => import('./hi.json') },
  { code: 'mr', name: 'मराठी', dir: 'ltr', load: () => import('./mr.json') },
  { code: 'bn', name: 'বাংলা', dir: 'ltr', load: () => import('./bn.json') },
  { code: 'gu', name: 'ગુજરાતી', dir: 'ltr', load: () => import('./gu.json') },
  { code: 'ta', name: 'தமிழ்', dir: 'ltr', load: () => import('./ta.json') },
  { code: 'te', name: 'తెలుగు', dir: 'ltr', load: () => import('./te.json') },
  { code: 'zh-Hans', name: '简体中文', dir: 'ltr', load: () => import('./zh-Hans.json') },
  { code: 'zh-Hant', name: '繁體中文', dir: 'ltr', load: () => import('./zh-Hant.json') },
  { code: 'ja', name: '日本語', dir: 'ltr', load: () => import('./ja.json') },
  { code: 'ko', name: '한국어', dir: 'ltr', load: () => import('./ko.json') },
];

/** The language for a browser's setting such as `pt-PT` or `zh-TW`. */
export function matchLanguage(wanted: readonly string[]): string {
  for (const w of wanted) {
    const l = w.toLowerCase(), base = l.split('-')[0];
    const code = base === 'zh' ? (/hant|-(tw|hk|mo)\b/.test(l) ? 'zh-Hant' : 'zh-Hans') : base;
    if (LANGUAGES.some((x) => x.code === code)) return code;
  }
  return 'en';
}

export type Translate = (text: string, vars?: Record<string, string | number>) => string;

const format = (s: string, vars?: Record<string, string | number>) =>
  vars ? s.replace(/\{(\w+)\}/g, (m, k) => (k in vars ? String(vars[k]) : m)) : s;

const Ctx = createContext<{ lang: Language; t: Translate; setLang: (code: string) => void }>({
  lang: LANGUAGES[0],
  t: format,
  setLang: () => {},
});

function initialLanguage(): string {
  try {
    const saved = localStorage.getItem('pdfstudio.lang');
    if (saved && LANGUAGES.some((l) => l.code === saved)) return saved;
  } catch { /* storage unavailable */ }
  return matchLanguage(navigator.languages?.length ? navigator.languages : [navigator.language || 'en']);
}

interface Loaded { lang: Language; strings: Strings }
const ENGLISH: Loaded = { lang: LANGUAGES[0], strings: {} };
async function load(code: string): Promise<Loaded> {
  const lang = LANGUAGES.find((l) => l.code === code) ?? LANGUAGES[0];
  return { lang, strings: lang.load ? (await lang.load()).default : {} };
}
/** The language to start with, loaded before the first screen is drawn; English when it can't be. */
export const loadInitial = (): Promise<Loaded> => load(initialLanguage()).catch(() => ENGLISH);

/** Translations for an editor inside another app's page: `code` decides, and the page keeps its own language. */
export function EmbeddedI18n({ code, waiting, children }: { code: string; waiting: ReactNode; children: (lang: Language) => ReactNode }) {
  const [initial, setInitial] = useState<Loaded | null>(code === 'en' ? ENGLISH : null);
  useEffect(() => {
    let current = true;
    load(code).then((l) => { if (current) setInitial(l); }, () => { if (current) setInitial((l) => l ?? ENGLISH); });
    return () => { current = false; };
  }, [code]);
  if (!initial) return waiting;
  return <I18nProvider initial={initial} page={false}><WithLanguage>{children}</WithLanguage></I18nProvider>;
}
const WithLanguage = ({ children }: { children: (lang: Language) => ReactNode }) => children(useContext(Ctx).lang);

export function I18nProvider({ children, initial = ENGLISH, page = true }: { children: ReactNode; initial?: Loaded; page?: boolean }) {
  const [{ lang, strings }, setLoaded] = useState(initial);
  const wanted = useRef(lang.code);
  useEffect(() => { wanted.current = initial.lang.code; setLoaded(initial); }, [initial]);

  useEffect(() => {
    if (!page) return;
    document.documentElement.lang = lang.code;
    document.documentElement.dir = lang.dir;
  }, [lang, page]);

  const t = useCallback<Translate>((text, vars) => format(strings[text] ?? text, vars), [strings]);
  const setLang = useCallback((c: string) => {
    wanted.current = c;
    // without a connection the language stays as it is
    load(c).then((l) => {
      if (wanted.current !== c) return;
      setLoaded(l);
      if (page) try { localStorage.setItem('pdfstudio.lang', c); } catch { /* storage unavailable */ }
    }, () => {});
  }, [page]);
  const value = useMemo(() => ({ lang, t, setLang }), [lang, t, setLang]);
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>;
}

export const useT = () => useContext(Ctx).t;
export const useLanguage = () => useContext(Ctx);
