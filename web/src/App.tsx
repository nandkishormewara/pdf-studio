import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { CommentsPanel } from './components/CommentsPanel';
import { Icon } from './components/Icon';
import { Menu } from './components/Menu';
import type { PageContext } from './components/PageView';
import { SearchPanel } from './components/SearchPanel';
import { SignatureDialog } from './components/SignatureDialog';
import { Thumbnails } from './components/Thumbnails';
import type { PageActions } from './components/Thumbnails';
import { Viewer } from './components/Viewer';
import type { PageLayout, ViewerApi } from './components/Viewer';
import { pageRows } from './components/Viewer';
import { annotationsFromJson, annotationsToJson, download, exportPdf } from './sdk/export';
import { collectFormData, readForm, valuesInDocument } from './sdk/forms';
import type { PageInteractive } from './sdk/forms';
import { calcSources, calculate, findProblems } from './sdk/formRules';
import { problemText } from './components/formProblems';
import { bbox } from './sdk/geometry';
import { DEFAULT_SCALE, PAPER_UNITS, WORLD_UNITS, calibrate, describeScale, toMeasureScale } from './sdk/measure';
import type { ScaleSetting } from './sdk/measure';
import { deletePages, extractPages, blankPdf, insertBlankPage, insertImages, insertPdf, movePage, rotatePages } from './sdk/pages';
import type { PageOpResult } from './sdk/pages';
import { createSamplePdf, fileNameFromUrl, loadPdf, streamPdf, UNSIGNED } from './sdk/pdf';
import type { LoadedDoc } from './sdk/pdf';
import type { Annotation, FormValues, PageLink, Rect, SearchHit, Tool, ToolStyle } from './sdk/types';
import { fromXfdf, mergeXfdf, toXfdf } from './sdk/xfdf';
import { DEFAULT_SERVER, PdfServer } from './sdk/server';
import type { RedactRegion, ServerHealth } from './sdk/server';
import { unlockAsOwner } from './sdk/encryption';
import type { PdfPermissions } from './sdk/encryption';
import { readPageInteractive } from './sdk/forms';
import { dataUrlToBytes } from './sdk/textImage';
import { OcrDialog, RedactDialog, ServerAddressDialog, SignDialog, VerifyDialog } from './components/ServerDialogs';
import type { SignChoice } from './components/ServerDialogs';
import { JoinDialog, People, SharingDialog, StartSharingDialog } from './components/ShareDialog';
import { SharedSession, parseShareLink, shareLink, toChanges } from './sdk/sharing';
import type { ShareLink, SharePerson, ShareRole, ShareStatus } from './sdk/sharing';
import { useAnnotationStore } from './state/store';
import { LayersPanel } from './components/LayersPanel';
import { OutlinePanel } from './components/OutlinePanel';
import { readOutline } from './sdk/outline';
import type { OutlineEntry } from './sdk/types';
import { ExtractDialog } from './components/ExtractDialog';
import { CompareView } from './components/CompareView';
import { applyByName, applyLayerState, layerState, readLayers, stateByName } from './sdk/layers';
import type { Layers } from './sdk/layers';
import { addField, changeField, copyField, nearbyLabel, pageText, removeField } from './sdk/formBuilder';
import type { BuildResult, FieldChange, FormBuilderError, NewFieldType } from './sdk/formBuilder';
import type { FormBuildContext } from './components/FormBuildLayer';
import { FieldPanel } from './components/FieldPanel';
import { COLOR_LABELS, FIELD_LABELS } from './components/labels';
import type { EditableBlock, EditTextError, TextEditSession, TextLook } from './sdk/editText';
import './App.css';
import { LANGUAGES, useLanguage, useT } from './i18n';
import { browserStore, memoryStore } from './embed';
import type { EditorApi, EditorFeature, EmbedOptions } from './embed';

const TOOLS: { id: Tool; label: string; key?: string }[] = [
  { id: 'select', label: 'Select', key: 'v' },
  { id: 'highlight', label: 'Highlight text', key: 'h' },
  { id: 'underline', label: 'Underline text', key: 'u' },
  { id: 'strikeout', label: 'Strikeout text', key: 'k' },
  { id: 'freetext', label: 'Text box', key: 't' },
  { id: 'note', label: 'Sticky note', key: 'n' },
  { id: 'ink', label: 'Freehand', key: 'p' },
  { id: 'rect', label: 'Rectangle', key: 'r' },
  { id: 'ellipse', label: 'Ellipse', key: 'o' },
  { id: 'line', label: 'Line', key: 'l' },
  { id: 'arrow', label: 'Arrow', key: 'a' },
  { id: 'stamp', label: 'Stamp', key: 's' },
  { id: 'signature', label: 'Signature', key: 'g' },
  { id: 'distance', label: 'Measure distance', key: 'm' },
  { id: 'perimeter', label: 'Measure perimeter (double-click to finish)' },
  { id: 'area', label: 'Measure area (double-click to finish)' },
  { id: 'redact', label: 'Mark area for redaction', key: 'x' },
  { id: 'edittext', label: 'Edit the text of the PDF', key: 'e' },
  { id: 'formedit', label: 'Build a form', key: 'f' },
];

const NEW_FIELDS: { type: NewFieldType; icon: string; name: string }[] = [
  { type: 'text', icon: 'textfield', name: 'Text' },
  { type: 'checkbox', icon: 'checkbox', name: 'Checkbox' },
  { type: 'radio', icon: 'radio', name: 'Choice' },
  { type: 'select', icon: 'dropdown', name: 'Dropdown' },
  { type: 'signature', icon: 'signature', name: 'Signature' },
];
const MEASURE_TOOLS = new Set<Tool>(['distance', 'perimeter', 'area']);
const COLORS = { yellow: '#ffd84d', green: '#7ee081', lightBlue: '#5ab0ff', pink: '#ff7aa8', red: '#e5484d', blue: '#1f6feb', black: '#111111', purple: '#7c3aed' } as const;
const STAMPS = ['APPROVED', 'REJECTED', 'DRAFT', 'CONFIDENTIAL', 'REVIEWED', 'VOID', 'स्वीकृत'];
const ZOOMS = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4];
const FILE_ORIGINS = ((import.meta.env.VITE_PDFSTUDIO_FILE_ORIGINS as string | undefined) ?? '').split(',').map((o) => o.trim()).filter(Boolean);
const allowedFileOrigin = (origin: string) => origin === location.origin || FILE_ORIGINS.includes(origin);
const IMAGE_RE = /\.(png|jpe?g|gif|webp|bmp|avif)$/i;
const PDF_RE = /\.pdf$/i;

/** Tools an embedding app can turn off. */
const TOOL_FEATURE: Partial<Record<Tool, EditorFeature>> = {
  distance: 'measure', perimeter: 'measure', area: 'measure', redact: 'redact', edittext: 'editText', formedit: 'buildForms', signature: 'signature',
};
const toolFeature = (id: Tool): EditorFeature | null => (id === 'select' ? null : TOOL_FEATURE[id] ?? 'annotate');
/** Where the toolbar has a divider before a tool: at the start of these groups. */
const toolGroup = (id: Tool) => (id === 'redact' ? 2 : MEASURE_TOOLS.has(id) ? 1 : id === 'edittext' || id === 'formedit' ? 3 : 0);

/** The shared document that is open. */
interface Shared {
  session: SharedSession;
  /** the file it belongs to: marks of any other document must never reach the session */
  doc: LoadedDoc;
  server: PdfServer;
  room: string;
  role: ShareRole | null;
  status: ShareStatus;
  people: SharePerson[];
  me: string;
  keys: ShareKeys;
}
/** Kept in this browser by whoever shared the document; others only know the key in their link. */
interface ShareKeys { owner?: string; edit?: string; view?: string }

const errMsg = (e: unknown) => (e instanceof Error ? e.message : String(e));

export default function App({ embed }: { embed?: EmbedOptions }) {
  const t = useT();
  const { lang, setLang } = useLanguage();
  const [store$] = useState(() => (embed ? memoryStore() : browserStore));
  const embedRef = useRef(embed);
  embedRef.current = embed;
  const readOnly = !!embed?.readOnly;
  const has = (f: EditorFeature) => !embed || embed.features[f];
  const root = useRef<HTMLDivElement>(null);
  const [narrow, setNarrow] = useState(false);
  const [doc, setDoc] = useState<LoadedDoc | null>(null);
  const [loading, setLoading] = useState(false);
  const [busy, setBusy] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [notice, setNotice] = useState<string | null>(null);
  const [scale, setScale] = useState(1);
  const [page, setPage] = useState(0);
  const [tool, setTool] = useState<Tool>('select');
  const [style, setStyle] = useState<ToolStyle>({ color: '#ffd84d', opacity: 0.4, strokeWidth: 2, fontSize: 14, stampText: 'APPROVED' });
  const [showThumbs, setShowThumbs] = useState(true);
  const [panel, setPanel] = useState<'comments' | 'search' | 'layers' | 'outline' | null>(null);
  const [outline, setOutline] = useState<OutlineEntry[]>([]);
  const [layers, setLayers] = useState<Layers | null>(null);
  const [layerHash, setLayerHash] = useState('');
  const [keepLayers, setKeepLayers] = useState(() => store$.get('pdfstudio.layersKeep') === '1');
  const layersByName = useRef<Record<string, boolean> | null>(null);
  const [hits, setHits] = useState<SearchHit[]>([]);
  const [activeHit, setActiveHit] = useState(0);
  const [signature, setSignature] = useState<string | null>(() => store$.get('pdfstudio.signature'));
  const [sigDialog, setSigDialog] = useState(false);
  const [editingId, setEditingId] = useState<string | null>(null);
  const [focusComment, setFocusComment] = useState<string | null>(null);
  const [formValues, setFormValues] = useState<FormValues>({});
  const [flattenForms, setFlattenForms] = useState(false);
  const [scaleSetting, setScaleSetting] = useState<ScaleSetting>(() => {
    try { return { ...DEFAULT_SCALE, ...JSON.parse(store$.get('pdfstudio.scale') ?? '{}') }; } catch { return DEFAULT_SCALE; }
  });
  const [theme, setTheme] = useState<'light' | 'dark'>(() =>
    embed?.theme ?? (store$.get('pdfstudio.theme') as 'light' | 'dark') ??
    (window.matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light'));
  const [author, setAuthor] = useState(() => embed?.author ?? store$.get('pdfstudio.author') ?? 'Me');
  const [dragOver, setDragOver] = useState(false);
  const [layout, setLayout] = useState<PageLayout>(() => (store$.get('pdfstudio.layout') as PageLayout) || 'continuous');
  const [rtlPages, setRtlPages] = useState(() => store$.get('pdfstudio.rtlPages') === '1');
  const [coverPage, setCoverPage] = useState(() => store$.get('pdfstudio.cover') !== '0');
  const [serverUrl, setServerUrl] = useState(() => embed?.serverUrl ?? store$.get('pdfstudio.server') ?? DEFAULT_SERVER);
  const [health, setHealth] = useState<ServerHealth | null | 'offline'>(null);
  const [dialog, setDialog] = useState<'ocr' | 'redact' | 'sign' | 'verify' | 'extract' | 'share' | 'server' | null>(null);
  const [emptySigFields, setEmptySigFields] = useState<string[]>([]);
  const server = useMemo(() => new PdfServer(serverUrl), [serverUrl]);
  const online = health && health !== 'offline' ? health : null;
  const [shared, setShared] = useState<Shared | null>(null);
  const sharedRef = useRef<Shared | null>(null);
  sharedRef.current = shared;
  const [joining, setJoining] = useState<ShareLink | null>(null);
  /** a document someone else shared, also after sharing has ended */
  const [guestDoc, setGuestDoc] = useState<LoadedDoc | null>(null);
  const viewOnly = readOnly || (!!shared && shared.role !== 'owner' && shared.role !== 'edit');
  const store = useAnnotationStore(viewOnly);
  const annotationsRef = useRef<Annotation[]>([]);
  const [downloaded, setDownloaded] = useState<number | null>(null);
  annotationsRef.current = store.annotations;
  /** the document on screen, also before React has drawn it */
  const docRef = useRef<LoadedDoc | null>(null);
  /** form building: the selected field */
  const [buildField, setBuildField] = useState<{ id: string; page: number; name: string; radio: boolean } | null>(null);
  const buildFieldRef = useRef(buildField);
  /** names the form builder gave or took away: what is filled in under one that is gone is kept for undo, but not saved */
  const builtNames = useRef(new Set<string>());
  /** calculations that were set up just now: their result is worked out without waiting for an entry */
  const recalculate = useRef(new Set<string>());
  const readingForm = useRef<Promise<PageInteractive['widgets']>>(Promise.resolve([]));
  const viewerApi = useRef<ViewerApi | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);
  const annotInput = useRef<HTMLInputElement>(null);
  const formInput = useRef<HTMLInputElement>(null);
  const insertPdfInput = useRef<HTMLInputElement>(null);
  const insertImgInput = useRef<HTMLInputElement>(null);
  const compareInput = useRef<HTMLInputElement>(null);
  const [compareWith, setCompareWith] = useState<LoadedDoc | null>(null);

  useEffect(() => {
    (embedRef.current ? root.current!.parentElement! : document.documentElement).dataset.theme = theme;
    store$.set('pdfstudio.theme', theme);
  }, [theme, store$]);
  useEffect(() => { if (embed) setTheme(embed.theme); }, [embed?.theme]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { if (embed?.author !== undefined) setAuthor(embed.author); }, [embed?.author]);
  useEffect(() => { if (embed) setServerUrl(embed.serverUrl); }, [embed?.serverUrl]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { if (error) embedRef.current?.onError?.(error); }, [error]);
  // the editor's own width decides, not the window's: it can be one part of a page
  useEffect(() => {
    const watch = new ResizeObserver(([e]) => setNarrow(e.contentRect.width <= 760));
    watch.observe(root.current!);
    return () => watch.disconnect();
  }, []);
  useEffect(() => store$.set('pdfstudio.scale', JSON.stringify(scaleSetting)), [scaleSetting, store$]);
  const checkServer = useCallback(() => {
    // An empty address (e.g. the GitHub Pages demo, built with VITE_PDFSTUDIO_SERVER='') means no server.
    if (!serverUrl.trim()) return setHealth('offline');
    setHealth(null);
    server.health().then(setHealth, () => setHealth('offline'));
  }, [server, serverUrl]);
  useEffect(() => {
    store$.set('pdfstudio.server', serverUrl);
    checkServer();
  }, [serverUrl, checkServer, store$]);
  useEffect(() => {
    if (!notice) return;
    const timer = setTimeout(() => setNotice(null), 6000);
    return () => clearTimeout(timer);
  }, [notice]);

  // ------------------------------------------------------------ opening
  /** What was last opened or saved: anything else is unsaved. */
  const baseline = useRef<{ doc: LoadedDoc; annotations: Annotation[]; formValues: FormValues } | 'changed' | null>(null);
  const showDoc = useCallback((loaded: LoadedDoc, annotations: Annotation[], keepView: boolean, undoable = false) => {
    if (!keepView || docRef.current?.partial) baseline.current = null;
    docRef.current?.pdf.loadingTask.destroy();
    docRef.current = loaded;
    setDoc(loaded);
    setHits([]);
    if (undoable) store.rebase(annotations, loaded);
    else store.reset(annotations, loaded);
    if (!keepView) {
      buildFieldRef.current = null;
      setBuildField(null);
      builtNames.current.clear();
      recalculate.current.clear();
      setShowMissing(false);
      setShownField(null);
      setPage(0);
      const avail = (viewerApi.current?.containerWidth() ?? window.innerWidth - 400) - 48;
      setScale(Math.min(1.5, Math.max(0.5, avail / loaded.pageSizes[0].width)));
    }
  }, [store]);

  // a document that is replaced is closed in showDoc; this is for the last one
  useEffect(() => () => {
    docRef.current?.pdf.loadingTask.destroy();
    docRef.current = null;
  }, []);

  const askPassword = (name: string) => (retry: boolean) =>
    window.prompt(retry ? t('Incorrect password. Try again:') : t('"{name}" is password protected. Enter password:', { name }));

  /** Leaves the shared document; it stays on this screen, and on the server for the others. */
  const leaveShared = useCallback(() => {
    if (!sharedRef.current) return;
    sharedRef.current.session.close();
    sharedRef.current = null;
    setShared(null);
    if (!embedRef.current && parseShareLink(location.hash)) history.replaceState(null, '', location.pathname + location.search);
  }, []);

  const openBytes = useCallback(async (bytes: Uint8Array, name: string): Promise<LoadedDoc | null> => {
    setLoading(true);
    setError(null);
    try {
      const loaded = await loadPdf(bytes, name, askPassword(name));
      leaveShared();
      const saved = store$.get(`pdfstudio.annots.${loaded.key}`);
      const savedForm = store$.get(`pdfstudio.form.${loaded.key}`);
      setFormValues(savedForm ? JSON.parse(savedForm) : {});
      showDoc(loaded, saved ? (JSON.parse(saved) as Annotation[]) : loaded.imported, false);
      if (!saved && loaded.imported.length && !embedRef.current) setNotice(t('{n} existing annotation(s) imported and ready to edit.', { n: loaded.imported.length }));
      return loaded;
    } catch (e) {
      const msg = errMsg(e);
      setError(/password/i.test(msg) ? t('The document could not be opened without its password.') : t('Couldn\'t open "{name}": {msg}', { name, msg }));
      return null;
    } finally {
      setLoading(false);
    }
  }, [showDoc]);

  /** Large files from a URL: first pages show via range requests, the rest downloads behind. */
  const openUrl = useCallback(async (url: string) => {
    const name = fileNameFromUrl(url);
    setLoading(true);
    setError(null);
    try {
      setDownloaded(0);
      const s = await streamPdf(url, askPassword(name), name, setDownloaded);
      leaveShared();
      const empty = new Uint8Array();
      showDoc({ ...s, partial: true, original: empty, bytes: empty, signed: false, signature: UNSIGNED, signedFields: [], imported: [], key: '' }, [], false);
      setLoading(false);
      const loaded = await loadPdf(await s.complete, name, askPassword(name));
      const saved = store$.get(`pdfstudio.annots.${loaded.key}`);
      const savedForm = store$.get(`pdfstudio.form.${loaded.key}`);
      if (savedForm) setFormValues(JSON.parse(savedForm));
      // keep anything drawn while the file was downloading
      showDoc(loaded, [...(saved ? (JSON.parse(saved) as Annotation[]) : loaded.imported), ...annotationsRef.current], true);
      s.pdf.loadingTask.destroy();
    } catch (e) {
      setError(t('Couldn\'t open "{name}": {msg}', { name, msg: errMsg(e) }));
    } finally {
      setLoading(false);
      setDownloaded(null);
    }
  }, [showDoc]);


  const openFiles = async (files: File[]) => {
    if (!files.length) return;
    const images = files.filter((f) => f.type.startsWith('image/') || IMAGE_RE.test(f.name));
    if (images.length === files.length) {
      setLoading(true);
      try {
        const { bytes } = await insertImages(null, images, 0, []);
        await openBytes(bytes, images.length === 1 ? images[0].name.replace(/\.[^.]+$/, '.pdf') : 'images.pdf');
      } catch (e) {
        setError(t('Couldn\'t convert images: {msg}', { msg: errMsg(e) }));
      } finally {
        setLoading(false);
      }
      return;
    }
    const pdf = files.find((f) => f.type === 'application/pdf' || PDF_RE.test(f.name));
    if (!pdf) {
      const office = files[0];
      const ext = office.name.slice(office.name.lastIndexOf('.')).toLowerCase();
      if (online?.features.convert && online.convertExtensions.includes(ext)) {
        setBusy(t('Converting {name}…', { name: office.name }));
        try {
          const { bytes } = await server.convert(office);
          await openBytes(bytes, office.name.replace(/\.[^.]+$/, '.pdf'));
        } catch (e) {
          setError(t('Couldn\'t convert "{name}": {msg}', { name: office.name, msg: errMsg(e) }));
        } finally {
          setBusy(null);
        }
        return;
      }
      return setError(online?.features.convert
        ? `"${office.name}" can't be converted (unsupported type).`
        : `"${office.name}" is not a PDF or image. Start the PDF Studio server to open Office documents.`);
    }
    openBytes(new Uint8Array(await pdf.arrayBuffer()), pdf.name);
  };

  // ?file=<url> opens a document by link (same origin, or an origin listed in VITE_PDFSTUDIO_FILE_ORIGINS).
  useEffect(() => {
    const file = embed ? null : new URLSearchParams(location.search).get('file');
    if (!file) return;
    const url = new URL(file, location.href);
    if (allowedFileOrigin(url.origin)) openUrl(url.href);
    else setError(t('Links from {origin} are not allowed.', { origin: url.origin }));
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  // Outline: read on every (re)load, as page changes move its targets.
  useEffect(() => {
    let cancelled = false;
    const show = (entries: OutlineEntry[]) => {
      if (cancelled) return;
      setOutline(entries);
      if (!entries.length) setPanel((p) => (p === 'outline' ? null : p));
    };
    (doc ? readOutline(doc.pdf) : Promise.resolve([])).then(show, () => show([]));
    return () => { cancelled = true; };
  }, [doc]);

  // Layers: read on every (re)load. Choices are kept per document version, and carried over by name
  // when the same document reloads after a page change or a finished download.
  useEffect(() => {
    if (!doc) { setLayers(null); return; }
    let cancelled = false;
    readLayers(doc.pdf).then((found) => {
      if (cancelled) return;
      if (found) {
        const saved = doc.key ? store$.get(`pdfstudio.layers.${doc.key}`) : null;
        if (saved) applyLayerState(found.config, JSON.parse(saved));
        else if (layersByName.current) applyByName(found, layersByName.current);
        layersByName.current = stateByName(found);
        setLayerHash(found.config.getHash());
      } else {
        layersByName.current = null;
        setPanel((p) => (p === 'layers' ? null : p));
      }
      setLayers(found);
    }, () => !cancelled && setLayers(null));
    return () => { cancelled = true; };
  }, [doc]);
  const layersChanged = (l: Layers) => {
    setLayerHash(l.config.getHash());
    layersByName.current = stateByName(l);
    if (doc?.key && !doc.partial) store$.set(`pdfstudio.layers.${doc.key}`, JSON.stringify(layerState(l.config)));
  };
  const toggleLayer = (id: string, visible: boolean) => {
    if (!layers) return;
    layers.config.setVisibility(id, visible); // radio groups switch their other members off
    layersChanged(layers);
  };
  const allLayers = (visible: boolean) => {
    if (!layers) return;
    for (const r of layers.rows) if (r.kind === 'layer' && r.id) layers.config.setVisibility(r.id, visible, false);
    layersChanged(layers);
  };
  const resetLayers = () => {
    if (!layers) return;
    applyLayerState(layers.config, layers.initial);
    layersChanged(layers);
  };

  // Autosave per document version. Someone else's shared document is not kept on this device.
  const autosave = doc !== guestDoc && !embed;
  useEffect(() => {
    if (doc && !doc.partial && autosave) store$.set(`pdfstudio.annots.${doc.key}`, JSON.stringify(store.annotations));
  }, [doc, store.annotations, autosave, store$]);
  useEffect(() => {
    if (doc && !doc.partial && autosave) store$.set(`pdfstudio.form.${doc.key}`, JSON.stringify(formValues));
  }, [doc, formValues, autosave, store$]);

  // ------------------------------------------------------------ sharing
  const startSession = (d: LoadedDoc, srv: PdfServer, room: string, key: string, name: string, keys: ShareKeys,
    start?: { annotations: Annotation[]; formValues: FormValues; seq: number }) => {
    const mine = (s: Shared | null) => s?.session === session;
    const patch = (p: Partial<Shared>) => setShared((s) => (mine(s) ? { ...s!, ...p } : s));
    const session: SharedSession = new SharedSession({
      url: srv.liveUrl(room), key, name, start,
      onRemote: (b) => {
        if (!mine(sharedRef.current)) return;
        store.remote(b.marks, b.version);
        if (b.fields.size) setFormValues((v) => {
          const next = { ...v };
          for (const [k, value] of b.fields) { if (value === null) delete next[k]; else next[k] = value; }
          return next;
        });
      },
      onPeople: (people, me) => patch({ people, me, role: session.role }),
      onStatus: (status) => {
        if (status === 'closed' || !mine(sharedRef.current)) return;
        if (status === 'live' || status === 'connecting') return patch({ status, role: session.role });
        leaveShared();
        setDialog((x) => (x === 'share' ? null : x));
        store$.remove(`pdfstudio.shared.${room}`);
        if (status === 'full') setError(t('Too many people have this document open. Try again later.'));
        else setNotice(t('This document is no longer shared. What is on your screen stays until you close it.'));
      },
      onRefused: (msg) => setError(t('A change could not be shared and was undone: {msg}', { msg })),
    });
    store.share();
    const s: Shared = { session, doc: d, server: srv, room, role: session.role, status: session.status, people: [], me: '', keys };
    sharedRef.current = s;
    setShared(s);
    session.here({ page });
  };

  const linkFor = (s: Shared, key: string) =>
    shareLink(location.href, { room: s.room, key, server: s.server.base === new PdfServer(DEFAULT_SERVER).base ? undefined : new URL(s.server.base, location.href).href });

  const rename = (name: string) => { setAuthor(name); store$.set('pdfstudio.author', name); };

  const share = (name: string) => withBusy(t('Uploading…'), async () => {
    setDialog(null);
    rename(name);
    const annotations = annotationsRef.current;
    const values = await liveValues();
    setFormValues(values);
    // A signed file goes as it is, so its signature can still be checked. Any other goes without the marks it came with,
    // which travel separately: one that was deleted here is then not hidden inside the shared file.
    const { id, ownerKey, editKey, viewKey } = await server.share(doc!.signed ? doc!.original : doc!.bytes, doc!.name, toChanges(annotations, values));
    const keys: ShareKeys = { owner: ownerKey, edit: editKey, view: viewKey };
    store$.set(`pdfstudio.shared.${id}`, JSON.stringify(keys));
    startSession(doc!, server, id, ownerKey, name, keys, { annotations, formValues: values, seq: 1 });
    // the address bar holds the editing link: reloading comes back here, and copying it gives nobody the owner's key
    history.replaceState(null, '', linkFor(sharedRef.current!, editKey));
    setDialog('share');
  });

  const openShared = async (link: ShareLink, name: string) => {
    setJoining(null);
    rename(name);
    setLoading(true);
    setError(null);
    try {
      const srv = new PdfServer(link.server ?? DEFAULT_SERVER);
      let keys: ShareKeys = {};
      try { keys = JSON.parse(store$.get(`pdfstudio.shared.${link.room}`) ?? '{}'); } catch { /* not ours */ }
      const key = keys.owner ?? link.key;
      const { bytes, report } = await srv.sharedFile(link.room, key);
      const loaded = await loadPdf(bytes, report.name ?? 'document.pdf', askPassword(report.name ?? 'document.pdf'));
      leaveShared();
      setFormValues({});
      setTool('select');
      setGuestDoc(keys.owner ? null : loaded);
      showDoc(loaded, [], false);
      startSession(loaded, srv, link.room, key, name, keys.owner ? keys : { edit: link.key });
      history.replaceState(null, '', shareLink(location.href, link));
    } catch (e) {
      setError(t('Couldn\'t open the shared document: {msg}', { msg: errMsg(e) }));
    } finally {
      setLoading(false);
    }
  };

  // #share=… in the address opens a shared document.
  const openHash = () => {
    if (embed) return;
    const link = parseShareLink(location.hash);
    if (!link || link.room === sharedRef.current?.room) return;
    const trusted = [location.href, DEFAULT_SERVER, serverUrl].filter(Boolean).map((u) => new URL(u, location.href).origin);
    if (link.server && !trusted.includes(new URL(link.server).origin)
      && !window.confirm(t('This link opens a document from {origin}. Continue?', { origin: new URL(link.server).origin }))) return;
    if (author.trim() && author !== 'Me') openShared(link, author);
    else setJoining(link);
  };
  const openHashRef = useRef(openHash);
  useEffect(() => { openHashRef.current = openHash; });
  useEffect(() => {
    // a moment later, so that React's double run of effects in development opens it once
    const first = setTimeout(() => openHashRef.current());
    const onHash = () => openHashRef.current();
    const onOnline = () => sharedRef.current?.session.reconnect();
    const onLeave = (e: BeforeUnloadEvent) => { if (sharedRef.current?.session.unsaved) e.preventDefault(); };
    window.addEventListener('hashchange', onHash);
    window.addEventListener('online', onOnline);
    window.addEventListener('beforeunload', onLeave);
    return () => {
      clearTimeout(first);
      window.removeEventListener('hashchange', onHash);
      window.removeEventListener('online', onOnline);
      window.removeEventListener('beforeunload', onLeave);
    };
  }, []);

  useEffect(() => {
    if (shared && shared.doc === doc) shared.session.push(store.annotations, formValues, store.remoteVersion);
  }, [shared, doc, store.annotations, formValues, store.remoteVersion]);
  const session = shared?.session;
  useEffect(() => session?.here({ page }), [session, page]);
  useEffect(() => {
    if (!session) return;
    const timer = setTimeout(() => session.here({ name: author }), 600);
    return () => clearTimeout(timer);
  }, [session, author]);

  const stopSharing = async () => {
    const s = shared;
    if (!s?.keys.owner || !window.confirm(t('Stop sharing? The document is deleted from the server and the links stop working.'))) return;
    try {
      await s.server.stopSharing(s.room, s.keys.owner);
      store$.remove(`pdfstudio.shared.${s.room}`);
      leaveShared();
      setDialog(null);
      setNotice(t('Sharing has stopped.'));
    } catch (e) {
      setError(errMsg(e));
    }
  };

  const openShareDialog = () => {
    if (stillLoading()) return;
    if (doc?.security) return setError(t('Password-protected PDFs can\'t be shared.'));
    setDialog('share');
  };

  /** Everyone has the same file open, so the file itself can't change while it is shared. */
  const fileLocked = () => {
    if (readOnly) return true;
    if (!shared) return false;
    setNotice(viewOnly ? t('This link is for viewing only.') : t('This changes the file itself, which is off while the document is shared.'));
    return true;
  };

  // ------------------------------------------------------------ page operations
  /** Editing the file itself needs all of it; true (with a notice) while a URL is still downloading. */
  const stillLoading = () => {
    if (!doc?.partial) return false;
    setNotice(t('The document is still downloading. Try again in a moment.'));
    return true;
  };

  /**
   * True if the document allows `what`. For a protected PDF that doesn't, asks for the owner password, which allows
   * everything from then on.
   */
  const allowed = async (what: keyof PdfPermissions): Promise<boolean> => {
    const security = doc?.security;
    if (!security || security.can[what]) return true;
    let retry = false;
    for (;;) {
      const pw = window.prompt(retry
        ? t('That is not the owner password. Try again:')
        : t('The owner of this PDF doesn\'t allow this change. Enter the owner password to continue:'));
      if (pw === null) return false;
      const owner = await unlockAsOwner(doc.original, pw);
      if (owner) {
        doc.security = owner;
        return true;
      }
      retry = true;
    }
  };

  const runPageOp = async (label: string, op: () => Promise<PageOpResult>, goTo?: number) => {
    if (!doc || stillLoading() || fileLocked() || !await allowed('assemble')) return;
    setBusy(label);
    try {
      const res = await op();
      const loaded = { ...await loadPdf(res.bytes, doc.name, askPassword(doc.name)), security: doc.security };
      showDoc(loaded, [...res.annotations, ...loaded.imported], true, true);
      if (goTo !== undefined) requestAnimationFrame(() => viewerApi.current?.scrollToPage(Math.min(goTo, loaded.pdf.numPages - 1)));
    } catch (e) {
      setError(errMsg(e));
    } finally {
      setBusy(null);
    }
  };

  // ------------------------------------------------------------ editing the text of the PDF
  const textSession = useRef<{ doc: LoadedDoc; session: Promise<TextEditSession> } | null>(null);
  const openTextSession = useCallback((d: LoadedDoc) => {
    if (textSession.current?.doc !== d) textSession.current = { doc: d, session: import('./sdk/editText').then((m) => m.TextEditSession.open(d.bytes)) };
    return textSession.current.session;
  }, []);
  const textLines = useCallback(async (i: number) => {
    if (!doc || doc.partial) return { blocks: [], lines: [] };
    const s = await openTextSession(doc);
    return { blocks: s.blocks(i), lines: s.lines(i) };
  }, [doc, openTextSession]);
  const editMessage = (e: unknown): string => {
    const { code, chars } = e as Partial<EditTextError>;
    switch (code) {
      case 'too-long': return t('This text is too long for the line. Shorten it, or put part of it on another line.');
      case 'no-room': return t('There is no room for this much text here. Shorten it, or choose a smaller size.');
      case 'no-font': return t('These characters can\'t be written into this PDF: {chars}', { chars: chars ?? '' });
      case 'line-break': return t('A line can\'t contain a line break.');
      case 'changed': return t('The document has changed. Try again.');
      default: return errMsg(e);
    }
  };
  const writeText = async (i: number, was: { block: EditableBlock } | { line: number; text: string }, text: string, look: TextLook): Promise<string | null> => {
    if (!doc || stillLoading() || fileLocked()) return '';
    if (doc.signature.signed && !window.confirm(t('This document is digitally signed. Changing its text makes the signature invalid. Continue?'))) return '';
    if (!await allowed('modify')) return '';
    try {
      const session = await openTextSession(doc);
      const res = 'block' in was ? await session.replaceBlock(i, was.block.id, was.block.text, text, look) : await session.replace(i, was.line, was.text, text);
      const loaded = { ...await loadPdf(res.bytes, doc.name, askPassword(doc.name)), security: doc.security };
      showDoc(loaded, [...store.annotations, ...loaded.imported], true, true);
      if (res.substitute && !('family' in look || 'bold' in look || 'italic' in look)) setNotice(t('The PDF\'s own font lacks some of these characters, so part of the text is in {font}.', { font: res.substitute }));
      else if (res.narrowed < 1) setNotice(t('The text was made narrower to fit.'));
      return null;
    } catch (e) {
      textSession.current = null; // a session is good for one change
      return editMessage(e);
    }
  };
  const writeTextRef = useRef(writeText);
  useEffect(() => { writeTextRef.current = writeText; });
  const saveText = useCallback((...a: Parameters<typeof writeText>) => writeTextRef.current(...a), []);

  // ------------------------------------------------------------ building a form
  const [buildKind, setBuildKind] = useState<NewFieldType | null>('text');
  const selectField = (f: typeof buildField) => { buildFieldRef.current = f; setBuildField(f); };
  const liveValues = async (): Promise<FormValues> => {
    const values = await valuesInDocument(doc!.pdf, formValues, builtNames.current);
    return viewOnly ? values : calculate(await readingForm.current, values, recalculate.current);
  };
  const buildMessage = (e: unknown): string => {
    switch ((e as Partial<FormBuilderError>).code) {
      case 'name-empty': return t('A field needs a name. Dots divide a name into groups, so there must be text on both sides.');
      case 'name-taken': return t('Another field or group already has this name.');
      case 'value-empty': return t('A radio button needs a value.');
      case 'value-taken': return t('Another button of this group already has this value.');
      case 'no-options': return t('Enter at least one option.');
      case 'signed': return t('This field is signed, so it can\'t be changed.');
      case 'not-found': return t('This field can\'t be changed.');
      case 'calc-loop': return t('A field can\'t be calculated from its own result.');
      case 'min-max': return t('The smallest number allowed is larger than the largest one.');
      default: return errMsg(e);
    }
  };
  const signedChangeAgreed = useRef('');
  const formChange = async (op: (d: LoadedDoc) => Promise<BuildResult>): Promise<BuildResult | null> => {
    const d = docRef.current;
    if (!d || stillLoading() || fileLocked()) return null;
    const viewKey = d.viewKey ?? d.key;
    if (d.signature.signed && signedChangeAgreed.current !== viewKey) {
      if (!window.confirm(t('This document is digitally signed. Changing its form makes the signature invalid. Continue?'))) return null;
      signedChangeAgreed.current = viewKey;
    }
    if (!await allowed('modify')) return null;
    try {
      const res = await op(d);
      const loaded: LoadedDoc = { ...await loadPdf(res.bytes, d.name, askPassword(d.name)), security: d.security, signedFields: d.signedFields, viewKey };
      if (docRef.current !== d) { // another document was opened, or a step undone, in the meantime
        loaded.pdf.loadingTask.destroy();
        return null;
      }
      showDoc(loaded, [...annotationsRef.current, ...loaded.imported], true, true);
      return res;
    } catch (e) {
      setError(buildMessage(e));
      return null;
    }
  };
  const formChangeRef = useRef(formChange);
  useEffect(() => { formChangeRef.current = formChange; });
  /** One change at a time, each made to the version the one before it left. */
  const formQueue = useRef<Promise<unknown>>(Promise.resolve());
  const queueFormChange = useCallback((op: (d: LoadedDoc) => Promise<BuildResult>) => {
    const next = formQueue.current.then(() => formChangeRef.current(op));
    formQueue.current = next;
    return next;
  }, []);

  const changeFormField = async (w: { id: string; name: string; exportValue?: string; type: string; options?: { value: string }[] }, c: FieldChange, p?: number) => {
    if (c.rules?.calc) recalculate.current.add(w.name);
    const res = await queueFormChange((d) => changeField(d.bytes, w.id, c, p === undefined ? undefined : d.viewports[p]));
    if (!res) return false;
    if (res.name !== w.name) {
      builtNames.current.add(w.name).add(res.name);
      if (recalculate.current.has(w.name)) recalculate.current.add(res.name);
    }
    setFormValues((v) => {
      if (!(w.name in v)) return v;
      let value = v[w.name];
      if (c.value !== undefined && value === w.exportValue) value = c.value.trim();
      const next = { ...v, [res.name]: value };
      // a choice that is no longer offered
      if (c.options && !c.options.some((o) => o.trim() === value)) delete next[res.name];
      return next;
    });
    if (buildFieldRef.current?.id === w.id) selectField({ ...buildFieldRef.current, name: res.name });
    return true;
  };
  /** A new field starts empty, also when one with its name was removed before. */
  const forgetValue = (name: string) => {
    builtNames.current.add(name);
    setFormValues((v) => (name in v ? Object.fromEntries(Object.entries(v).filter(([k]) => k !== name)) : v));
  };
  const removeFormField = async (w: { id: string; name: string }) => {
    const res = await queueFormChange((d) => removeField(d.bytes, w.id));
    if (!res) return;
    builtNames.current.add(w.name);
    if (buildFieldRef.current?.id === w.id) selectField(null);
  };
  const copyFormField = async (w: { id: string; type: string; rect: Rect }, p: number) => {
    const res = await queueFormChange((d) => {
      const { height } = d.pageSizes[p];
      const down = w.rect.y + w.rect.h + 8;
      return copyField(d.bytes, w.id, p, { ...w.rect, y: down + w.rect.h <= height ? down : Math.max(0, w.rect.y - w.rect.h - 8) }, d.viewports[p]);
    });
    if (!res) return;
    if (w.type !== 'radio') forgetValue(res.name);
    selectField({ id: res.id, page: p, name: res.name, radio: w.type === 'radio' });
  };
  const formBuild: FormBuildContext = {
    kind: buildKind,
    selected: buildField?.id ?? null,
    select: (p, w) => selectField(w && { id: w.id, page: p, name: w.name, radio: w.type === 'radio' }),
    add: async (p, rect) => {
      const kind = buildKind;
      if (!kind) return false;
      const res = await queueFormChange(async (d) => {
        const label = nearbyLabel(await pageText(await d.pdf.getPage(p + 1), d.viewports[p]), rect, kind);
        const base = NEW_FIELDS.find((f) => f.type === kind)!.name;
        const chosen = buildFieldRef.current;
        return addField(d.bytes, {
          page: p, rect, type: kind, ...(kind === 'radio'
            ? { name: base, value: label || undefined, group: chosen?.radio ? chosen.name : undefined }
            : { name: label || base, label }),
          options: [t('Option {n}', { n: 1 }), t('Option {n}', { n: 2 })],
        }, d.viewports[p]);
      });
      if (res) {
        if (kind !== 'radio') forgetValue(res.name);
        selectField({ id: res.id, page: p, name: res.name, radio: kind === 'radio' });
      }
      return !!res;
    },
    place: (p, w, rect) => changeFormField(w, { rect }, p),
    remove: (_, w) => { removeFormField(w); },
  };
  const formBuildRef = useRef(formBuild);
  useEffect(() => { formBuildRef.current = formBuild; });
  /** The same functions as long as what they show stays the same, so that pages are not drawn again for nothing. */
  const pageBuild = useMemo<FormBuildContext>(() => ({
    kind: buildKind, selected: buildField?.id ?? null,
    select: (p, w) => formBuildRef.current.select(p, w),
    add: (p, r) => formBuildRef.current.add(p, r),
    place: (p, w, r) => formBuildRef.current.place(p, w, r),
    remove: (p, w) => formBuildRef.current.remove(p, w),
  }), [buildKind, buildField?.id]);

  /** Undo or redo. A step across a page change opens that version of the file again. */
  const travelling = useRef(false);
  const travel = async (dir: 'undo' | 'redo') => {
    const to = dir === 'undo' ? store.past[store.past.length - 1] : store.future[0];
    if (!to || travelling.current) return;
    if (!to.base || !doc || to.base === store.base) return store[dir]();
    travelling.current = true;
    setBusy(t(dir === 'undo' ? 'Undoing…' : 'Redoing…'));
    try {
      const { pdf } = await loadPdf(to.base.bytes, to.base.name, askPassword(to.base.name));
      doc.pdf.loadingTask.destroy();
      // the same object in the history and on screen, so later steps can tell which version is open
      to.base.pdf = pdf;
      if (doc.security?.isOwner) to.base.security = doc.security;
      docRef.current = to.base;
      setDoc(to.base);
      setHits([]);
      store[dir]();
      setPage((p) => Math.min(p, pdf.numPages - 1));
    } catch (e) {
      setError(errMsg(e));
    } finally {
      travelling.current = false;
      setBusy(null);
    }
  };

  const pageActions: PageActions = {
    rotate: (i, cw) => runPageOp(t('Rotating…'), () => rotatePages(doc!.bytes, [i], cw, doc!.pageSizes, store.annotations)),
    remove: (i) => {
      const n = store.annotations.filter((a) => a.page === i).length;
      if (!window.confirm(n ? t('Delete page {page} and its {n} annotation(s)?', { page: i + 1, n }) : t('Delete page {page}?', { page: i + 1 }))) return;
      runPageOp(t('Deleting page…'), () => deletePages(doc!.bytes, [i], store.annotations));
    },
    move: (from, to) => runPageOp(t('Reordering…'), () => movePage(doc!.bytes, from, to, store.annotations), to),
    insertBlank: (at) => runPageOp(t('Inserting page…'), () =>
      insertBlankPage(doc!.bytes, at, doc!.pageSizes[Math.max(0, at - 1)], store.annotations), at),
    extract: async (i) => {
      if (!await allowed('assemble')) return;
      try {
        const res = await extractPages(doc!.bytes, [i], store.annotations);
        const loaded = await loadPdf(res.bytes, 'page.pdf', () => null);
        const out = await exportPdf(loaded.bytes, loaded.viewports, res.annotations, { annotations: 'editable', security: doc!.security });
        download(out.bytes, `${baseName}-page-${i + 1}.pdf`, 'application/pdf');
      } catch (e) {
        setError(errMsg(e));
      }
    },
  };

  // ------------------------------------------------------------ zoom & navigation
  const pagesPerRow = layout === 'spread' ? 2 : 1;
  const fitWidth = useCallback(() => {
    if (!doc) return;
    const w = (viewerApi.current?.containerWidth() ?? 800) - 48 - (pagesPerRow - 1) * 12;
    if (w > 50) setScale(Math.min(4, Math.max(0.1, w / (pagesPerRow * Math.max(...doc.pageSizes.map((s) => s.width))))));
  }, [doc, pagesPerRow]);
  const fitPage = useCallback(() => {
    if (!doc) return;
    const w = (viewerApi.current?.containerWidth() ?? 800) - 48 - (pagesPerRow - 1) * 12;
    const h = (viewerApi.current?.containerHeight() ?? 600) - 44;
    const size = doc.pageSizes[page] ?? doc.pageSizes[0];
    if (w > 50 && h > 50) setScale(Math.min(4, Math.max(0.1, Math.min(w / (pagesPerRow * size.width), h / size.height))));
  }, [doc, page, pagesPerRow]);

  /** Moves by one screen-full in the current layout: one page, or one spread. */
  const stepPage = useCallback((dir: 1 | -1) => {
    if (!doc) return;
    const rows = pageRows(doc.pdf.numPages, layout, coverPage);
    const r = rows.findIndex((row) => row.includes(page));
    const next = rows[Math.max(0, Math.min(rows.length - 1, r + dir))];
    if (next) viewerApi.current?.scrollToPage(next[0]);
  }, [doc, layout, coverPage, page]);

  const chooseLayout = (l: PageLayout) => {
    setLayout(l);
    store$.set('pdfstudio.layout', l);
    requestAnimationFrame(() => viewerApi.current?.scrollToPage(page));
  };
  const zoomStep = (dir: 1 | -1) =>
    setScale((s) => (dir > 0 ? ZOOMS.find((z) => z > s + 0.01) ?? 4 : [...ZOOMS].reverse().find((z) => z < s - 0.01) ?? 0.25));

  const activateHit = useCallback((i: number) => setActiveHit(i), []);
  useEffect(() => {
    const h = hits[activeHit];
    if (h) viewerApi.current?.scrollToPage(h.page, h.rects[0]?.y);
  }, [hits, activeHit]);

  const onLink = useCallback((l: PageLink) => {
    if (l.url) window.open(l.url, '_blank', 'noopener,noreferrer');
    else if (l.destPage !== undefined) viewerApi.current?.scrollToPage(l.destPage, l.destY);
  }, []);

  // ------------------------------------------------------------ tools & styles
  const chooseTool = (t: Tool) => {
    if ((t === 'edittext' || t === 'formedit') && (stillLoading() || fileLocked())) return;
    if (t !== 'select' && viewOnly) return;
    setTool(t);
    selectField(null);
    if (t !== 'highlight' && t !== 'underline' && t !== 'strikeout') window.getSelection()?.removeAllRanges(); // those mark it
    if (t === 'signature' && !signature) setSigDialog(true);
    if (t === 'highlight') setStyle((s) => ({ ...s, color: '#ffd84d', opacity: 0.4 }));
    else if (t === 'underline' || t === 'strikeout') setStyle((s) => ({ ...s, color: '#e5484d', opacity: 1, strokeWidth: 1.5 }));
    else if (MEASURE_TOOLS.has(t)) setStyle((s) => ({ ...s, color: '#1f6feb', opacity: 1, strokeWidth: 1.5 }));
    else if (t !== 'select' && t !== 'edittext' && t !== 'formedit') setStyle((s) => ({ ...s, color: s.color === '#ffd84d' ? '#e5484d' : s.color, opacity: s.opacity < 0.6 ? 1 : s.opacity }));
  };

  const selected = store.annotations.find((a) => a.id === store.selectedId) ?? null;

  const applyStyle = (patch: Partial<ToolStyle>) => {
    setStyle((s) => ({ ...s, ...patch }));
    if (!selected) return;
    const p: Partial<Annotation> = {};
    if (patch.color) p.color = patch.color;
    if (patch.opacity !== undefined) p.opacity = patch.opacity;
    if (patch.strokeWidth !== undefined) p.strokeWidth = patch.strokeWidth;
    if (patch.fontSize !== undefined && selected.kind === 'freetext') p.fontSize = patch.fontSize;
    if (patch.stampText && selected.kind === 'stamp') p.text = patch.stampText;
    store.update(selected.id, p);
  };
  const shown = selected
    ? { ...style, color: selected.color, opacity: selected.opacity, strokeWidth: selected.strokeWidth, fontSize: selected.fontSize ?? style.fontSize }
    : style;

  const measure = useMemo(() => toMeasureScale(scaleSetting), [scaleSetting]);
  const updateScale = (patch: Partial<ScaleSetting>) => {
    const next = { ...scaleSetting, ...patch };
    setScaleSetting(next);
    if (selected?.measure) store.update(selected.id, { measure: toMeasureScale(next) });
  };
  const doCalibrate = () => {
    if (selected?.kind !== 'distance') return;
    const input = window.prompt(t('Real length of the selected line, in {unit}:', { unit: scaleSetting.worldUnit }));
    const real = Number(input);
    if (!input || !(real > 0)) return;
    const factor = calibrate(selected, real); // world units per point
    const next = { ...scaleSetting, paperValue: 1, paperUnit: 'in', worldValue: +(factor * PAPER_UNITS.in).toPrecision(6) };
    setScaleSetting(next);
    store.update(selected.id, { measure: { ...toMeasureScale(next), factor } });
    setNotice(t('Scale set to {scale}.', { scale: describeScale(next) }));
  };

  // ------------------------------------------------------------ export / import
  const baseName = doc?.name.replace(/\.pdf$/i, '') ?? 'document';
  /** Opens a second PDF next to this one and shows what differs. */
  const openCompare = async (file: File) => {
    setBusy(t('Opening {name}…', { name: file.name }));
    try {
      setCompareWith(await loadPdf(new Uint8Array(await file.arrayBuffer()), file.name, askPassword(file.name)));
    } catch (e) {
      const msg = errMsg(e);
      setError(/password/i.test(msg) ? t('The document could not be opened without its password.') : t('Couldn\'t open "{name}": {msg}', { name: file.name, msg }));
    } finally {
      setBusy(null);
    }
  };

  const withBusy = async (label: string, fn: () => Promise<void>) => {
    if (stillLoading()) return;
    setBusy(label);
    try { await fn(); } catch (e) { setError(errMsg(e)); } finally { setBusy(null); }
  };
  /** forPrint: the printout always shows the layers that are on screen. */
  const build = async (mode: 'editable' | 'flatten', forPrint = false) =>
    exportPdf(doc!.bytes, doc!.viewports, store.annotations, {
      annotations: mode, formValues: await liveValues(), flattenForms,
      annotationsChanged: store.annotations !== doc!.imported,
      signed: forPrint ? undefined : doc!,
      security: forPrint ? null : doc!.security, // the printer gets a plain copy; it is not saved
      layers: layers && (forPrint || keepLayers) ? layerState(layers.config) : undefined,
    });

  const optimizeForWeb = (shrink: boolean) => withBusy(t('Optimising…'), async () => {
    if (doc!.signed) throw new Error(t('Signed documents can\'t be optimised without breaking the signature.'));
    if (doc!.security) throw new Error(t('Password-protected PDFs can\'t be optimised.'));
    const { bytes } = await build('editable');
    const { bytes: out, report } = await server.optimize(bytes, shrink ? { maxImageDpi: 150 } : {});
    download(out, `${baseName}-web.pdf`, 'application/pdf');
    const mb = (n: number) => (n / 1048576).toFixed(1);
    setNotice(t('Optimised: {before} MB → {after} MB.', { before: mb(report.bytesBefore), after: mb(report.bytesAfter) }));
  });

  /** Asks for the owner password when the marks or form values can't be saved without it. */
  const canSave = async () =>
    (store.annotations === doc!.imported || await allowed('annotate')) &&
    (!Object.keys(formValues).length || await allowed('fillForms')) &&
    (!flattenForms || await allowed('modify'));

  const doDownload = (mode: 'editable' | 'flatten') => formAgreed() && withBusy(t('Preparing PDF…'), async () => {
    if (!await canSave()) return;
    const { bytes, warnings, signaturesKept } = await build(mode);
    if (doc!.signature.signed && !signaturesKept) warnings.push(t('The saved copy no longer has a valid signature.'));
    download(bytes, `${baseName}${mode === 'flatten' ? '-flattened' : '-annotated'}.pdf`, 'application/pdf');
    if (warnings.length) setNotice(warnings.join(' '));
  });

  const doPrint = () => withBusy(t('Preparing print…'), async () => {
    const { bytes } = await build('flatten', true);
    const url = URL.createObjectURL(new Blob([bytes as BlobPart], { type: 'application/pdf' }));
    const frame = document.createElement('iframe');
    frame.style.cssText = 'position:fixed;right:0;bottom:0;width:0;height:0;border:0';
    frame.src = url;
    frame.onload = () => {
      frame.contentWindow?.print();
      setTimeout(() => { frame.remove(); URL.revokeObjectURL(url); }, 60_000);
    };
    document.body.appendChild(frame);
  });

  const exportXfdf = () => withBusy(t('Exporting XFDF…'), async () => {
    const fields = await collectFormData(doc!.pdf, doc!.viewports, await liveValues());
    download(toXfdf(store.annotations, doc!.viewports, fields), `${baseName}.xfdf`, 'application/vnd.adobe.xfdf');
  });

  const importAnnotations = async (file: File) => {
    if (viewOnly) return void fileLocked();
    try {
      const text = await file.text();
      let list: Annotation[];
      if (/^\s*</.test(text)) {
        const res = fromXfdf(text, doc!.viewports);
        if (Object.keys(res.fields).length) setFormValues((v) => ({ ...v, ...res.fields }));
        // Apryse/Acrobat command files can modify or delete existing annotations.
        const before = store.annotations.length;
        const usable = { ...res, annotations: res.annotations.filter((a) => a.page < doc!.pdf.numPages) };
        store.replaceAll((list) => mergeXfdf(list, usable));
        setNotice(t('Imported XFDF: {added} added, {updated} updated, {deleted} deleted ({before} → {after}).', {
          added: res.annotations.length - res.modifiedIds.length, updated: res.modifiedIds.length, deleted: res.deletedIds.length,
          before, after: before + res.annotations.length - res.modifiedIds.length - res.deletedIds.length,
        }));
        return;
      } else list = annotationsFromJson(text);
      const ids = new Set(store.annotations.map((a) => a.id));
      const fresh = list.filter((a) => a.page < doc!.pdf.numPages && !ids.has(a.id));
      store.importMany(fresh);
      setNotice(t('Imported {n} annotation(s).', { n: fresh.length }));
    } catch (e) {
      setError(errMsg(e));
    }
  };

  const exportForm = () => withBusy(t('Exporting form data…'), async () => {
    const fields = await collectFormData(doc!.pdf, doc!.viewports, await liveValues());
    download(JSON.stringify({ format: 'pdf-studio-form', version: 1, file: doc!.name, fields }, null, 2), `${baseName}-form.json`, 'application/json');
  });

  const importForm = async (file: File) => {
    if (viewOnly) return void fileLocked();
    try {
      const data = JSON.parse(await file.text());
      const fields = data?.format === 'pdf-studio-form' ? data.fields : data;
      if (!fields || typeof fields !== 'object' || Array.isArray(fields)) throw new Error('Expected a JSON object of field names to values.');
      setFormValues((v) => ({ ...v, ...fields }));
      setNotice(t('Filled {n} field(s).', { n: Object.keys(fields).length }));
    } catch (e) {
      setError(t('Couldn\'t import form data: {msg}', { msg: errMsg(e) }));
    }
  };


  // ------------------------------------------------------------ server tools
  const toPdfBox = (pageIdx: number, r: { x: number; y: number; w: number; h: number }): [number, number, number, number] => {
    const vp = doc!.viewports[pageIdx];
    const [x1, y1] = vp.convertToPdfPoint(r.x, r.y);
    const [x2, y2] = vp.convertToPdfPoint(r.x + r.w, r.y + r.h);
    return [Math.min(x1, x2), Math.min(y1, y2), Math.max(x1, x2), Math.max(y1, y2)];
  };

  const runOcr = (languages: string[], force: boolean) => withBusy(t('Recognising text… this can take a few seconds per page'), async () => {
    setDialog(null);
    if (!await allowed('modify')) return;
    const { bytes, report } = await server.ocr(doc!.bytes, languages, { force });
    const loaded = { ...await loadPdf(bytes, doc!.name, askPassword(doc!.name)), security: doc!.security };
    showDoc(loaded, [...store.annotations, ...loaded.imported], true);
    setNotice(report.ocrPages.length
      ? t('Text recognised on {n} page(s); {skipped} already had text. Search and highlighting now work there.', { n: report.ocrPages.length, skipped: report.skippedPages.length })
      : t('Every page already contains text; nothing to recognise.'));
  });

  const redactMarks = store.annotations.filter((a) => a.kind === 'redact' && a.rect);
  const runRedact = (opts: { sanitize: boolean; ocrLanguages: string[] }) => withBusy(t('Redacting…'), async () => {
    setDialog(null);
    if (!await allowed('modify')) return;
    const others = store.annotations.filter((a) => a.kind !== 'redact');
    const { bytes } = await exportPdf(doc!.bytes, doc!.viewports, others, { annotations: 'editable', formValues: await liveValues() });
    const byPage = new Map<number, RedactRegion>();
    for (const m of redactMarks) {
      const region = byPage.get(m.page) ?? { page: m.page, rects: [], texts: [] };
      const box = toPdfBox(m.page, m.rect!);
      region.rects.push(box);
      if (m.text) region.texts!.push({ text: m.text, near: box });
      byPage.set(m.page, region);
    }
    const regions = [...byPage.values()];
    const res = await server.redact(bytes, regions, opts);
    const loaded = { ...await loadPdf(res.bytes, doc!.name.replace(/(\.pdf)?$/i, '-redacted.pdf'), askPassword(doc!.name)), security: doc!.security };
    setFormValues({}); // now stored in the document itself
    showDoc(loaded, loaded.imported, true);
    const r = res.report;
    setNotice(t('Redacted {regions} area(s) on {pages} page(s); removed {removed} overlapping annotation(s); hidden information cleaned: {cleaned}. Use Save to download the redacted file.', {
      regions: r.regions, pages: r.pages.length, removed: r.annotationsRemoved, cleaned: r.sanitized.join(', ') || '—',
    }));
  });

  const markHitsForRedaction = (list: SearchHit[]) => {
    const now = new Date().toISOString();
    const marks: Annotation[] = list.flatMap((h) => h.rects.map((r) => ({
      id: Math.random().toString(36).slice(2, 12), page: h.page, kind: 'redact' as const, rect: { x: r.x - 1, y: r.y - 1, w: r.w + 2, h: r.h + 2 },
      text: h.context.split('\u0001')[1]?.split('\u0002')[0],
      color: '#e5484d', opacity: 1, strokeWidth: 1, status: 'none' as const, author, createdAt: now, modifiedAt: now,
    })));
    store.importMany(marks);
    setNotice(t('Marked {n} area(s) for redaction. Review them, then choose Tools ▸ Apply redactions.', { n: marks.length }));
  };

  const openSignDialog = async () => {
    if (stillLoading() || fileLocked()) return;
    const names: string[] = [];
    for (let i = 0; i < doc!.pdf.numPages; i++) {
      const page = await doc!.pdf.getPage(i + 1);
      const { widgets } = await readPageInteractive(doc!.pdf, page, i, doc!.viewports[i]);
      for (const w of widgets) if (w.type === 'signature' && !doc!.signedFields.includes(w.name) && !names.includes(w.name)) names.push(w.name);
    }
    setEmptySigFields(names);
    setDialog('sign');
  };

  // Unchanged documents are signed as opened, so existing signatures stay valid.
  const unchanged = !store.canUndo && Object.keys(formValues).length === 0;

  /** Saving now adds the changes after the signatures, which stay valid. */
  const keepsSignatures = !!doc?.signature.signed && !doc.security && !flattenForms
    && (doc.signature.allows.annotate || store.annotations === doc.imported)
    && (doc.signature.allows.fillForms || Object.keys(formValues).length === 0);

  const runSign = (c: SignChoice) => withBusy(t('Signing…'), async () => {
    setDialog(null);
    if (doc!.security) throw new Error(t('Password-protected PDFs can\'t be signed yet.'));
    const source = unchanged ? doc!.original : (await exportPdf(doc!.bytes, doc!.viewports, store.annotations,
      { annotations: 'editable', formValues: await liveValues(), flattenForms, signed: doc! })).bytes;
    const size = doc!.pageSizes[page];
    const box = c.placement === 'visible'
      ? toPdfBox(page, { x: size.width - 236, y: size.height - 96, w: 200, h: 64 })
      : undefined;
    const { bytes, report } = await server.sign(source, {
      signerName: c.signerName, reason: c.reason, location: c.location, certify: c.certify,
      fieldName: c.placement.startsWith('field:') ? c.placement.slice(6) : undefined,
      page, box,
      imagePng: c.useHandwritten && signature && c.placement !== 'invisible'
        ? new Blob([dataUrlToBytes(signature) as BlobPart], { type: 'image/png' }) : undefined,
    });
    const name = `${baseName}-signed.pdf`;
    if (embed?.onSave) { // the app around the editor stores it
      if (!await openBytes(bytes, doc!.name)) return;
      baseline.current = 'changed';
      return;
    }
    download(bytes, name, 'application/pdf');
    await openBytes(bytes, name);
    setNotice(t(report.development ? 'Signed by {signer} (development certificate) and downloaded as {name}.' : 'Signed by {signer} and downloaded as {name}.', { signer: report.signer, name }));
  });

  const verifyLoad = useCallback(() => server.verify(doc!.original), [server, doc]);

  // ------------------------------------------------------------ inside another app
  const toolOn = (id: Tool) => { const f = toolFeature(id); return !f || has(f); };
  const tools = TOOLS.filter((x) => toolOn(x.id));
  const canOpen = has('open'), canPages = has('pages') && !readOnly;
  const hasTools = !embed || has('compare') || !!serverUrl;
  const [dirty, setDirty] = useState(false);
  const onScreen = useRef<LoadedDoc | null>(null);
  const waiting = useRef<(() => boolean)[]>([]);
  /** Done once `loaded` (or a document opened after it) is on screen, so that the app around the editor can work with it. */
  const untilShown = (loaded: LoadedDoc) => new Promise<void>((resolve) => {
    const check = () => {
      const done = (onScreen.current === loaded || docRef.current !== loaded) && !!baseline.current;
      if (done) resolve();
      return done;
    };
    if (!check()) waiting.current.push(check);
  });
  const isDirty = () => {
    const b = baseline.current;
    return b === 'changed' || (!!b && (b.doc !== doc || b.annotations !== store.annotations || b.formValues !== formValues));
  };
  useEffect(() => {
    // after every change: what counts is what is on screen now
    if (!embed || !doc) return;
    if (!baseline.current) baseline.current = { doc, annotations: store.annotations, formValues };
    setDirty(isDirty());
    onScreen.current = doc;
    waiting.current = waiting.current.filter((check) => !check());
  });
  const toldDirty = useRef(false);
  useEffect(() => {
    if (toldDirty.current === dirty) return;
    toldDirty.current = dirty;
    embedRef.current?.onDirtyChange?.(dirty);
  }, [dirty]);

  const fileNow = async (o: { flatten?: boolean; flattenForms?: boolean } = {}) => {
    if (!doc || doc.partial) throw new Error('No document is open.');
    if (!o.flatten && !o.flattenForms && doc.bytes === doc.original && store.annotations === doc.imported && !Object.keys(formValues).length) return { bytes: doc.original, name: doc.name };
    const { bytes } = await exportPdf(doc.bytes, doc.viewports, store.annotations, {
      annotations: o.flatten ? 'flatten' : 'editable', formValues: await liveValues(), flattenForms: o.flattenForms ?? (o.flatten || flattenForms),
      annotationsChanged: store.annotations !== doc.imported, signed: doc, security: doc.security,
    });
    return { bytes, name: doc.name };
  };
  const saveBack = () => withBusy(t('Saving…'), async () => {
    if (!embed?.onSave || !doc || !await canSave()) return;
    const saved = { doc, annotations: store.annotations, formValues };
    await embed.onSave(await fileNow());
    if (docRef.current === saved.doc) baseline.current = saved; // changes made while it was saving stay unsaved
  });
  const apiNow: EditorApi = {
    open: async (bytes, name) => {
      const loaded = await openBytes(bytes, name);
      if (!loaded) throw new Error(`Couldn't open "${name}".`);
      await untilShown(loaded);
      embedRef.current?.onLoad?.();
    },
    pdf: fileNow, save: saveBack,
    exportXfdf: async () => {
      if (!doc) throw new Error('No document is open.');
      return toXfdf(store.annotations, doc.viewports, await collectFormData(doc.pdf, doc.viewports, await liveValues()));
    },
    importXfdf: (xfdf) => {
      if (!doc) throw new Error('No document is open.');
      const res = fromXfdf(xfdf, doc.viewports);
      if (Object.keys(res.fields).length) setFormValues((v) => ({ ...v, ...res.fields }));
      const usable = { ...res, annotations: res.annotations.filter((a) => a.page < doc.pdf.numPages) };
      if (readOnly) store.reset(mergeXfdf(store.annotations, usable), doc);
      else store.replaceAll((list) => mergeXfdf(list, usable));
    },
    formValues: async () => (doc ? collectFormData(doc.pdf, doc.viewports, await liveValues()) : {}),
    formProblems: async () => (doc ? findProblems(await readForm(doc.pdf, doc.viewports), await liveValues()) : []),
    fill: (values) => setFormValues((v) => ({ ...v, ...values })),
    goToPage: (i) => viewerApi.current?.scrollToPage(i),
    pageCount: doc?.pdf.numPages ?? 0, page, annotations: store.annotations,
    get dirty() { return isDirty(); }, // right after save() too, before the next render
  };
  const api = useRef(apiNow);
  api.current = apiNow;
  useEffect(() => { if (embedRef.current) embedRef.current.apiRef.current = api.current; });

  const load = embed?.load;
  useEffect(() => {
    if (!load) return;
    const stop = new AbortController();
    setLoading(true);
    setError(null);
    (async () => {
      try {
        const file = await load(stop.signal, (f) => { if (!stop.signal.aborted) setDownloaded(f); });
        if (stop.signal.aborted) return;
        const loaded = await openBytes(file.bytes, file.name);
        if (!loaded || stop.signal.aborted) return;
        // saved marks and answers belong to the document: they are not unsaved changes
        let values = file.formValues ?? {};
        if (file.xfdf) {
          const res = fromXfdf(file.xfdf, loaded.viewports);
          values = { ...res.fields, ...values };
          store.reset(mergeXfdf(loaded.imported, { ...res, annotations: res.annotations.filter((a) => a.page < loaded.pdf.numPages) }), loaded);
        }
        setFormValues(values);
        baseline.current = null;
        await untilShown(loaded);
        if (stop.signal.aborted) return;
        embedRef.current?.onLoad?.();
      } catch (e) {
        if (!stop.signal.aborted) setError(errMsg(e));
      } finally {
        if (!stop.signal.aborted) { setLoading(false); setDownloaded(null); }
      }
    })();
    return () => stop.abort();
    // eslint-disable-next-line react-hooks/exhaustive-deps -- `store` is new after every change
  }, [load]);

  /** The last click was in the editor: keys that no element has go to it. */
  const lastInside = useRef(false);
  useEffect(() => {
    const onDown = (e: PointerEvent) => { lastInside.current = !!root.current?.contains(e.target as Node); };
    window.addEventListener('pointerdown', onDown, true);
    return () => window.removeEventListener('pointerdown', onDown, true);
  }, []);

  // ------------------------------------------------------------ keyboard
  useEffect(() => {
    const onKey = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement;
      if (embed && !root.current!.contains(target) && !(target === document.body && lastInside.current)) return; // keys for the page around it
      if (/INPUT|TEXTAREA|SELECT/.test(target.tagName)) return;
      const mod = e.metaKey || e.ctrlKey;
      const k = e.key.toLowerCase();
      if (mod && k === 's' && embed?.onSave && !viewOnly) { e.preventDefault(); if (formAgreed()) saveBack(); return; }
      if (mod && k === 'z') { e.preventDefault(); travel(e.shiftKey ? 'redo' : 'undo'); return; }
      if (mod && k === 'y') { e.preventDefault(); travel('redo'); return; }
      if (mod && k === 'f') { e.preventDefault(); setPanel('search'); return; }
      if (mod && (e.key === '=' || e.key === '+')) { e.preventDefault(); zoomStep(1); return; }
      if (mod && e.key === '-') { e.preventDefault(); zoomStep(-1); return; }
      if (mod) return;
      if ((e.key === 'Delete' || e.key === 'Backspace') && store.selectedId) { store.remove(store.selectedId); return; }
      if (e.key === 'Escape') { setTool('select'); store.select(null); return; }
      // Page by page in single/spread layouts (and Page Up/Down everywhere).
      if (doc && !store.selectedId && (e.key === 'PageDown' || e.key === 'PageUp' || (layout !== 'continuous' && (e.key === 'ArrowRight' || e.key === 'ArrowLeft')))) {
        e.preventDefault();
        const forward = e.key === 'PageDown' || e.key === (lang.dir === 'rtl' || rtlPages ? 'ArrowLeft' : 'ArrowRight');
        stepPage(forward ? 1 : -1);
        return;
      }
      const t = TOOLS.find((x) => x.key === k);
      if (t && doc && toolOn(t.id)) chooseTool(t.id);
    };
    window.addEventListener('keydown', onKey);
    return () => window.removeEventListener('keydown', onKey);
  });

  // ------------------------------------------------------------ filling in a form
  const [form, setForm] = useState<{ doc: LoadedDoc; fields: PageInteractive['widgets'] } | null>(null);
  const [showMissing, setShowMissing] = useState(false);
  const [shownField, setShownField] = useState<string | null>(null);
  useEffect(() => {
    if (!doc || doc.partial) { readingForm.current = Promise.resolve([]); return setForm(null); }
    const reading = readingForm.current = readForm(doc.pdf, doc.viewports).catch(() => []);
    let current = true;
    reading.then((fields) => { if (current) setForm({ doc, fields }); });
    return () => { current = false; };
  }, [doc]);
  // Here and not where a value is typed, so that answers from a file or from someone else count too.
  useEffect(() => {
    if (!form || form.doc !== doc || viewOnly) return;
    const next = calculate(form.fields, formValues, recalculate.current);
    if (next === formValues) return;
    const b = baseline.current; // the totals of saved answers are no change of the person's own
    if (b && b !== 'changed' && b.formValues === formValues) b.formValues = next;
    setFormValues((v) => (v === formValues ? next : calculate(form.fields, v, recalculate.current)));
  }, [form, doc, formValues, viewOnly]);
  const counted = useMemo(() => calcSources(form?.doc === doc ? form?.fields ?? [] : []), [form, doc]);
  const formStarted = !viewOnly && Object.keys(formValues).length > 0;
  const problems = useMemo(() => (form && form.doc === doc && !viewOnly ? findProblems(form.fields, formValues) : []), [form, doc, formValues, viewOnly]);
  const shownProblem = problems.find((p) => p.name === shownField);
  const showProblem = (i: number) => {
    const p = problems[i % problems.length];
    setShowMissing(true);
    setShownField(p.name);
    setTool('select');
    viewerApi.current?.scrollToPage(p.page, form?.fields.find((f) => f.id === p.id)?.rect.y);
    let tries = 0;
    const focus = () => { // the page may still have to be drawn
      const el = root.current?.querySelector<HTMLElement>(`[data-widget="${p.id}"]`);
      if (el) el.focus({ preventScroll: true });
      else if (++tries < 40) setTimeout(focus, 50);
    };
    requestAnimationFrame(focus);
  };
  /** An unfinished form can be saved, but not by accident. */
  const formAgreed = () => {
    if (!formStarted || !problems.length) return true;
    if (window.confirm(t('{n} field(s) are empty or not right yet. Save anyway?', { n: problems.length }))) return true;
    showProblem(0);
    return false;
  };

  const setFormValue = useCallback((name: string, value: string | boolean | string[]) => {
    if (!viewOnly) setFormValues((v) => ({ ...v, [name]: value }));
  }, [viewOnly]);

  const ctx: PageContext | null = useMemo(() => doc && {
    pdf: doc.pdf, scale, tool, style, store, signature, author, editingId: viewOnly ? null : editingId, setEditingId,
    onNoteCreated: (id: string) => { setPanel('comments'); setFocusComment(id); },
    onToolDone: () => setTool('select'),
    measure, formValues, setFormValue, showMissing, counted, onLink, signedFields: doc.signedFields,
    layerConfig: layers?.config ?? null, layerHash, textLines, saveText, build: pageBuild,
  }, [pageBuild, textLines, saveText, doc, scale, tool, style, store, signature, author, editingId, measure, formValues, setFormValue, showMissing, counted, onLink, layers, layerHash, viewOnly]);

  const counts = useMemo(() => {
    const m = new Map<number, number>();
    for (const a of store.annotations) m.set(a.page, (m.get(a.page) ?? 0) + 1);
    return m;
  }, [store.annotations]);

  const jumpTo = (a: Annotation) => viewerApi.current?.scrollToPage(a.page, bbox(a).y);
  const onPageChange = useCallback((p: number) => setPage(p), []);
  // the box is a new one for each page: keep the focus of someone who typed a number
  const pageInput = useRef<HTMLInputElement>(null), refocusPage = useRef(false);
  const [spokenPage, setSpokenPage] = useState<number | null>(null);
  useEffect(() => {
    if (refocusPage.current) { refocusPage.current = false; pageInput.current?.focus(); }
    const later = setTimeout(() => setSpokenPage(page), 600);
    return () => clearTimeout(later);
  }, [page]);
  const showMeasure = MEASURE_TOOLS.has(tool) || !!selected?.measure;
  const [editedFields, setEditedFields] = useState(0);
  useEffect(() => {
    let current = true;
    const count = (v: FormValues) => { if (current) setEditedFields(Object.keys(v).length); };
    if (doc) valuesInDocument(doc.pdf, formValues, builtNames.current).then(count, () => count(formValues));
    return () => { current = false; };
  }, [doc, formValues]);

  const hint =
    tool === 'highlight' || tool === 'underline' || tool === 'strikeout' ? t('Select text on the page to mark it.')
      : tool === 'signature' ? (signature ? t('Click or drag on the page to place your signature.') : t('Create a signature first.'))
        : tool === 'perimeter' || tool === 'area' ? t('Click to add points, double-click to finish, Esc to cancel.')
          : tool === 'distance' ? t('Drag between two points to measure.')
            : tool === 'redact' ? t('Drag over content to remove. Nothing is removed until Tools ▸ Apply redactions.')
            : tool === 'edittext' ? t('Click a paragraph or line to change its text.')
            : tool === 'formedit' ? (buildKind ? t('Drag on the page to add a field. Click a field to change it, or drag it to move it.') : t('Click a field to change it, or drag it to move it.'))
            : tool === 'select' ? '' : t('Click or drag on the page.');

  return (
    <div
      ref={root}
      className={`app ${dragOver ? 'drag-over' : ''} ${narrow ? 'narrow' : ''}`}
      onDragOver={(e) => { if (canOpen && e.dataTransfer.types.includes('Files')) { e.preventDefault(); setDragOver(true); } }}
      onDragLeave={(e) => e.currentTarget === e.target && setDragOver(false)}
      onDrop={(e) => {
        if (!canOpen || !e.dataTransfer.files.length) return;
        e.preventDefault();
        setDragOver(false);
        openFiles(Array.from(e.dataTransfer.files));
      }}
    >
      <a className="skip-link" href="#document" onClick={(e) => { e.preventDefault(); root.current?.querySelector<HTMLElement>('.viewer, .welcome .primary')?.focus(); }}>
        {t('Skip to document')}
      </a>
      <header className="topbar">
        <button className="icon" title={t('Toggle page panel')} aria-pressed={showThumbs} onClick={() => setShowThumbs((v) => !v)} disabled={!doc}><Icon name="menu" /></button>
        {!embed && <h1 className="brand">{t('PDF Studio')}</h1>}
        {canOpen && <button onClick={() => fileInput.current?.click()} title={t('Open a PDF, or images to convert')}><Icon name="open" /> {t('Open')}</button>}
        <input ref={fileInput} type="file" accept={["application/pdf", ".pdf", "image/*", ...(online?.convertExtensions ?? [])].join(",")} multiple hidden
          onChange={(e) => { openFiles(Array.from(e.target.files ?? [])); e.target.value = ''; }} />
        {doc && <span className="filename" title={doc.name}>{doc.name}</span>}
        {doc?.partial && downloaded !== null && (
          <span className="download-progress" role="status">{t('Downloading {pct}%', { pct: Math.round(downloaded * 100) })}</span>
        )}
        <span className="spacer" />
        {doc && (
          <>
            <div className="group">
              <button className="icon" title={t('Zoom out (Ctrl -)')} onClick={() => zoomStep(-1)}><Icon name="minus" /></button>
              <select value={ZOOMS.includes(scale) ? scale : 'custom'} onChange={(e) => setScale(Number(e.target.value))} aria-label={t('Zoom')}>
                {!ZOOMS.includes(scale) && <option value="custom">{Math.round(scale * 100)}%</option>}
                {ZOOMS.map((z) => <option key={z} value={z}>{z * 100}%</option>)}
              </select>
              <button className="icon" title={t('Zoom in (Ctrl +)')} onClick={() => zoomStep(1)}><Icon name="plus" /></button>
              <button className="icon" title={t('Fit width')} onClick={fitWidth}><Icon name="fit" /></button>
              <button className="icon" title={t('Fit page')} onClick={fitPage}><Icon name="fitpage" /></button>
              <Menu title={t('Page layout')} label={<Icon name={layout === 'spread' ? 'spread' : layout === 'single' ? 'single' : 'continuous'} />}>
                {(close) => (
                  <>
                    <div className="menu-heading">{t('Page layout')}</div>
                    {([['continuous', t('Continuous scroll')], ['single', t('Single page')], ['spread', t('Two pages side by side')]] as const).map(([l, label]) => (
                      <button key={l} role="menuitemradio" aria-checked={layout === l} onClick={() => { close(); chooseLayout(l); }}>
                        <Icon name={l} size={16} /> {label}{layout === l ? ' ✓' : ''}
                      </button>
                    ))}
                    <label className="menu-check"><input type="checkbox" role="menuitemcheckbox" checked={coverPage} disabled={layout !== 'spread'}
                      onChange={(e) => { setCoverPage(e.target.checked); store$.set('pdfstudio.cover', e.target.checked ? '1' : '0'); }} /> {t('First page alone (cover)')}</label>
                    <label className="menu-check"><input type="checkbox" role="menuitemcheckbox" checked={rtlPages} disabled={layout !== 'spread'}
                      onChange={(e) => { setRtlPages(e.target.checked); store$.set('pdfstudio.rtlPages', e.target.checked ? '1' : '0'); }} /> {t('Right-to-left page order')}</label>
                  </>
                )}
              </Menu>
            </div>
            <div className="group pager">
              <button className="icon" title={t('Previous page (Page Up)')} disabled={page === 0} onClick={() => stepPage(-1)}><Icon name="prev" /></button>
              <input ref={pageInput} key={page} defaultValue={page + 1} aria-label={t('Page number')}
                onKeyDown={(e) => {
                  e.stopPropagation();
                  if (e.key !== 'Enter') return;
                  const n = Number(e.currentTarget.value);
                  if (n >= 1 && n <= doc.pdf.numPages) { viewerApi.current?.scrollToPage(n - 1); refocusPage.current = true; }
                }} />
              <span>/ {doc.pdf.numPages}</span>
              <button className="icon" title={t('Next page (Page Down)')} disabled={page >= doc.pdf.numPages - 1} onClick={() => stepPage(1)}><Icon name="next" /></button>
            </div>
            <div className="group">
              <button className="icon" title={t('Undo (Ctrl Z)')} disabled={!store.canUndo} onClick={() => travel('undo')}><Icon name="undo" /></button>
              <button className="icon" title={t('Redo (Ctrl Shift Z)')} disabled={!store.canRedo} onClick={() => travel('redo')}><Icon name="redo" /></button>
            </div>
            <div className="group">
              <button className={`icon ${panel === 'search' ? 'on' : ''}`} title={t('Search (Ctrl F)')} aria-pressed={panel === 'search'} onClick={() => setPanel(panel === 'search' ? null : 'search')}><Icon name="search" /></button>
              <button className={`icon ${panel === 'comments' ? 'on' : ''}`} title={t('Annotations & comments')} aria-pressed={panel === 'comments'} onClick={() => setPanel(panel === 'comments' ? null : 'comments')}><Icon name="comments" /></button>
              {outline.length > 0 && (
                <button className={`icon ${panel === 'outline' ? 'on' : ''}`} title={t('Outline')} aria-label={t('Outline')} aria-pressed={panel === 'outline'}
                  onClick={() => setPanel(panel === 'outline' ? null : 'outline')}><Icon name="outline" /></button>
              )}
              {layers && (
                <button className={`icon ${panel === 'layers' ? 'on' : ''}`} title={t('Layers')} aria-label={t('Layers')} aria-pressed={panel === 'layers'}
                  onClick={() => setPanel(panel === 'layers' ? null : 'layers')}><Icon name="layers" /></button>
              )}
            </div>
            <div className="group">
              {canPages && <Menu title={t('Insert pages')} disabled={!!busy} label={<><Icon name="insert" /> {t('Insert')} <Icon name="chevron" size={14} /></>}>
                {(close) => (
                  <>
                    <button role="menuitem" onClick={() => { close(); pageActions.insertBlank(page + 1); }}>{t('Blank page after page {n}', { n: page + 1 })}</button>
                    <button role="menuitem" onClick={() => { close(); insertPdfInput.current?.click(); }}>{t('Pages from another PDF…')}</button>
                    <button role="menuitem" onClick={() => { close(); insertImgInput.current?.click(); }}>{t('Images as pages…')}</button>
                  </>
                )}
              </Menu>}
              {hasTools && <Menu title={t('Tools: compare, OCR, redaction, digital signatures')} label={<><Icon name="tools" /> {t('Tools')} <Icon name="chevron" size={14} /></>} disabled={!!busy}>
                {(close) => (
                  <>
                    {has('compare') && <button role="menuitem" onClick={() => { close(); if (!stillLoading()) compareInput.current?.click(); }}><Icon name="compare" size={16} /> {t('Compare with another PDF…')}</button>}
                    {(!embed || serverUrl) && <><div className="menu-heading">
                      <span className={`status-dot ${online ? 'on' : health === 'offline' ? 'off' : ''}`} />
                      {online ? t('Server connected') : health === 'offline' ? t('Server not reachable') : t('Checking server…')}
                    </div>
                    <button role="menuitem" disabled={!online?.features.ocr || readOnly} onClick={() => { close(); if (!stillLoading() && !fileLocked()) setDialog('ocr'); }}>{t('Recognise text (OCR)…')}</button>
                    {has('redact') && <><button role="menuitem" disabled={viewOnly} onClick={() => { close(); chooseTool('redact'); }}>{t('Mark areas for redaction (X)')}</button>
                    <button role="menuitem" disabled={!online || !redactMarks.length} onClick={() => { close(); if (!stillLoading() && !fileLocked()) setDialog('redact'); }}>
                      {redactMarks.length ? t('Apply {n} redaction(s)…', { n: redactMarks.length }) : t('Apply redactions…')}
                    </button></>}
                    {has('signature') && <button role="menuitem" disabled={!online || readOnly} onClick={() => { close(); openSignDialog(); }}>{t('Sign digitally…')}</button>}
                    <button role="menuitem" disabled={!online} onClick={() => { close(); if (!stillLoading()) setDialog('verify'); }}>{t('Verify signatures')}</button>
                    {has('save') && <><button role="menuitem" disabled={!online?.features.optimize} onClick={() => { close(); optimizeForWeb(false); }}>{t('Optimise for web (fast first page)')}</button>
                    <button role="menuitem" disabled={!online?.features.optimize} onClick={() => { close(); optimizeForWeb(true); }}>{t('Optimise and shrink images (150 dpi)')}</button></>}
                    {!embed && <button role="menuitem" onClick={() => { close(); setDialog('server'); }}>{t('Server address')}…</button>}
                    {online?.signer.development && <a className="menu-link" role="menuitem" href={server.certificateUrl()}>{t('Download development signing certificate')}</a>}</>}
                  </>
                )}
              </Menu>}
              {(has('save') || has('print') || has('extract')) && <Menu title={t('Save, print and exchange')} disabled={!!busy} label={<><Icon name="download" /> {!embed?.onSave && t('Save')} <Icon name="chevron" size={14} /></>}>
                {(close) => (
                  <>
                    {has('save') && <><div className="menu-heading">{t('PDF')}</div>
                    <button role="menuitem" onClick={() => { close(); doDownload('editable'); }}>{t('Download with editable annotations')}</button>
                    <button role="menuitem" onClick={() => { close(); doDownload('flatten'); }}>{t('Download flattened')}</button>
                    <label className="menu-check"><input type="checkbox" role="menuitemcheckbox" checked={flattenForms} onChange={(e) => setFlattenForms(e.target.checked)} /> {t('Flatten form fields')}</label></>}
                    {has('print') && <button role="menuitem" onClick={() => { close(); doPrint(); }}><Icon name="print" size={16} /> {t('Print')}</button>}
                    {has('save') && <div className="menu-heading">{t('Annotations')}</div>}
                    {has('extract') && <button role="menuitem" onClick={() => { close(); if (!stillLoading()) setDialog('extract'); }}><Icon name="extract" size={16} /> {t('Extract text, tables, images and fonts…')}</button>}
                    {has('save') && <><button role="menuitem" onClick={() => { close(); exportXfdf(); }}>{t('Export XFDF')}</button>
                    <button role="menuitem" onClick={() => { close(); download(annotationsToJson(doc.name, store.annotations), `${baseName}-annotations.json`, 'application/json'); }}>{t('Export JSON')}</button>
                    <button role="menuitem" onClick={() => { close(); annotInput.current?.click(); }}>{t('Import XFDF or JSON…')}</button>
                    <div className="menu-heading">{t('Form data')}</div>
                    <button role="menuitem" onClick={() => { close(); exportForm(); }}>{t('Export form data (JSON)')}</button>
                    <button role="menuitem" onClick={() => { close(); formInput.current?.click(); }}>{t('Fill from JSON…')}</button>
                    {editedFields > 0 && !viewOnly && <button role="menuitem" onClick={() => { close(); setFormValues({}); }}>{t('Reset {n} edited field(s)', { n: editedFields })}</button>}</>}
                  </>
                )}
              </Menu>}
              {embed?.onSave && !viewOnly && <button className="primary" disabled={!!busy || !dirty} onClick={() => { if (formAgreed()) saveBack(); }}>{t('Save')}</button>}
              <input ref={compareInput} type="file" accept=".pdf,application/pdf" hidden
                onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) openCompare(f); }} />
              <input ref={annotInput} type="file" accept=".xfdf,.xml,.json,application/json" hidden
                onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) importAnnotations(f); }} />
              <input ref={formInput} type="file" accept=".json,application/json" hidden
                onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ''; if (f) importForm(f); }} />
              <input ref={insertPdfInput} type="file" accept="application/pdf,.pdf" hidden
                onChange={async (e) => {
                  const f = e.target.files?.[0];
                  e.target.value = '';
                  if (f) runPageOp(t('Merging PDF…'), async () => insertPdf(doc.bytes, new Uint8Array(await f.arrayBuffer()), page + 1, store.annotations), page + 1);
                }} />
              <input ref={insertImgInput} type="file" accept="image/*" multiple hidden
                onChange={(e) => {
                  const files = Array.from(e.target.files ?? []);
                  e.target.value = '';
                  if (files.length) runPageOp(t('Adding images…'), () => insertImages(doc.bytes, files, page + 1, store.annotations), page + 1);
                }} />
            </div>
          </>
        )}
        {doc && !embed && (shared || online?.features.share) && (
          <div className="group">
            {shared && <People people={shared.people} me={shared.me} onOpen={(p) => viewerApi.current?.scrollToPage(p)} />}
            {shared && shared.status !== 'live' && <span className="share-state" role="status">{t('Connecting…')}</span>}
            <button className={shared ? 'on' : ''} disabled={!!busy} onClick={openShareDialog}><Icon name="share" /> {shared ? t('Shared') : t('Share')}</button>
          </div>
        )}
        {has('language') && <select className="lang" value={lang.code} onChange={(e) => setLang(e.target.value)} aria-label={t('Language')} title={t('Language')}>
          {LANGUAGES.map((l) => <option key={l.code} value={l.code} lang={l.code}>{l.name}</option>)}
        </select>}
        {has('theme') && <button className="icon" title={t('Toggle theme')} onClick={() => setTheme(theme === 'dark' ? 'light' : 'dark')}>
          <Icon name={theme === 'dark' ? 'sun' : 'moon'} />
        </button>}
      </header>

      <div role="region" aria-label={t('Editing tools')}>
      {doc && viewOnly && !readOnly && <div className="toolbar"><span className="muted">{t('You can look at this shared document. Changing it needs an editing link.')}</span></div>}
      {doc && !viewOnly && tools.length > 1 && (
        <div className="toolbar" role="toolbar" aria-label={t('Annotation tools')}>
          {tools.map((tl, i) => (
            <span key={tl.id} className="tool-slot">
              {i > 0 && toolGroup(tl.id) !== toolGroup(tools[i - 1].id) && <span className="divider" />}
              <button className={`icon tool ${tool === tl.id ? 'on' : ''}`} title={`${t(tl.label)}${tl.key ? ` (${tl.key.toUpperCase()})` : ''}`}
                aria-label={t(tl.label)} aria-pressed={tool === tl.id} onClick={() => chooseTool(tl.id)}>
                <Icon name={tl.id} />
              </button>
            </span>
          ))}
          {(has('annotate') || has('measure')) && <><span className="divider" />
          <div className="swatches" role="group" aria-label={t('Colour')}>
            {(Object.keys(COLORS) as (keyof typeof COLORS)[]).map((name) => [COLORS[name], t(COLOR_LABELS[name])]).map(([c, label]) => (
              <button key={c} className={`swatch ${shown.color === c ? 'on' : ''}`} style={{ background: c }}
                aria-label={label} title={label} aria-pressed={shown.color === c} onClick={() => applyStyle({ color: c })} />
            ))}
            <input type="color" value={shown.color} onChange={(e) => applyStyle({ color: e.target.value })} title={t('Custom colour')} aria-label={t('Custom colour')} />
          </div>
          <label className="slider">{t('Opacity')}
            <input type="range" min={0.1} max={1} step={0.05} value={shown.opacity} onChange={(e) => applyStyle({ opacity: Number(e.target.value) })} />
          </label>
          <label className="slider">{t('Width')}
            <input type="range" min={0.5} max={12} step={0.5} value={shown.strokeWidth} onChange={(e) => applyStyle({ strokeWidth: Number(e.target.value) })} />
          </label></>}
          {(tool === 'freetext' || selected?.kind === 'freetext') && (
            <label className="slider">{t('Size')}
              <input type="number" min={6} max={72} value={shown.fontSize} onChange={(e) => applyStyle({ fontSize: Number(e.target.value) })} />
            </label>
          )}
          {(tool === 'stamp' || selected?.kind === 'stamp') && (
            <select value={selected?.kind === 'stamp' ? selected.text : style.stampText} onChange={(e) => applyStyle({ stampText: e.target.value })} aria-label={t('Stamp')}>
              {STAMPS.map((s) => <option key={s}>{s}</option>)}
            </select>
          )}
          {tool === 'signature' && <button onClick={() => setSigDialog(true)}>{signature ? t('Change signature') : t('Create signature')}</button>}
          {selected && <button className="icon danger" title={t('Delete selected (Del)')} onClick={() => store.remove(selected.id)}><Icon name="trash" /></button>}
          <span className="spacer" />
          {embed?.author === undefined && <label className="author">{t('Author')}
            <input value={author} onChange={(e) => { setAuthor(e.target.value); store$.set('pdfstudio.author', e.target.value); }}
              onKeyDown={(e) => e.stopPropagation()} />
          </label>}
        </div>
      )}

      {doc && tool === 'formedit' && (
        <div className="toolbar buildbar" role="toolbar" aria-label={t('Form fields')}>
          <span className="muted">{t('Add')}</span>
          {NEW_FIELDS.map((f) => (
            <button key={f.type} className={buildKind === f.type ? 'on' : ''} aria-pressed={buildKind === f.type}
              onClick={() => { setBuildKind(buildKind === f.type ? null : f.type); selectField(null); }}>
              <Icon name={f.icon} size={16} /> {t(FIELD_LABELS[f.type])}
            </button>
          ))}
          {buildKind === 'radio' && <span className="muted">{buildField?.radio ? t('The next button joins the group "{name}".', { name: buildField.name }) : t('The next button starts a new group.')}</span>}
          <span className="spacer" />
          <button onClick={() => chooseTool('select')}>{t('Fill in the form')}</button>
        </div>
      )}

      {doc && showMeasure && (
        <div className="toolbar measurebar" aria-label={t('Measurement scale')}>
          <Icon name="ruler" />
          <span className="muted">{selected?.measure ? t('Scale (selected)') : t('Scale')}</span>
          <input type="number" min={0.0001} step="any" value={scaleSetting.paperValue} aria-label={t('Paper length')}
            onChange={(e) => Number(e.target.value) > 0 && updateScale({ paperValue: Number(e.target.value) })} onKeyDown={(e) => e.stopPropagation()} />
          <select value={scaleSetting.paperUnit} onChange={(e) => updateScale({ paperUnit: e.target.value })} aria-label={t('Paper unit')}>
            {Object.keys(PAPER_UNITS).map((u) => <option key={u}>{u}</option>)}
          </select>
          <span>=</span>
          <input type="number" min={0.0001} step="any" value={scaleSetting.worldValue} aria-label={t('Real-world length')}
            onChange={(e) => Number(e.target.value) > 0 && updateScale({ worldValue: Number(e.target.value) })} onKeyDown={(e) => e.stopPropagation()} />
          <select value={scaleSetting.worldUnit} onChange={(e) => updateScale({ worldUnit: e.target.value })} aria-label={t('Real-world unit')}>
            {WORLD_UNITS.map((u) => <option key={u}>{u}</option>)}
          </select>
          <label className="slider">{t('Precision')}
            <select value={scaleSetting.precision} onChange={(e) => updateScale({ precision: Number(e.target.value) })}>
              {[0, 1, 2, 3].map((p) => <option key={p} value={p}>{p}</option>)}
            </select>
          </label>
          <button disabled={selected?.kind !== 'distance'} onClick={doCalibrate}
            title={t('Select a distance measurement drawn over a known length, then calibrate')}>{t('Calibrate…')}</button>
        </div>
      )}

      </div>

      <main className="body" id={embed ? undefined : 'document'}>
        {doc && showThumbs && (
          <aside className="left" aria-label={t('Pages')}>
            <Thumbnails pdf={doc.pdf} sizes={doc.pageSizes} current={page} counts={counts} actions={canPages ? pageActions : undefined} busy={!!busy}
              layerConfig={layers?.config ?? null} layerHash={layerHash}
              onSelect={(i) => viewerApi.current?.scrollToPage(i)} />
          </aside>
        )}
        <section className="center">
          {doc && ctx ? (
            <Viewer doc={doc} ctx={ctx} layout={layout} rtlPages={rtlPages} coverPage={coverPage} currentPage={page} hits={panel === 'search' ? hits : []} activeHit={panel === 'search' ? hits[activeHit] ?? null : null}
              onPageChange={onPageChange} apiRef={viewerApi} />
          ) : !canOpen || (embed && loading) ? null : (
            <div className="welcome">
              <h2>{t('Open a PDF to get started')}</h2>
              {!embed && <p>{t('View, search, annotate, edit text, measure, fill forms, organise pages and sign. Everything runs in your browser. Files never leave your device.')}</p>}
              <div className="welcome-actions">
                <button className="primary" onClick={() => fileInput.current?.click()}>{t('Choose PDF or images')}</button>
                {!embed && <button onClick={async () => openBytes(await createSamplePdf(), 'sample.pdf')}>{t('Try a sample document')}</button>}
                <button onClick={async () => openBytes(await blankPdf(), 'document.pdf')}>{t('Start with a blank page')}</button>
                {!embed && <button onClick={() => {
                  const link = window.prompt(t('Link to a PDF (large files open page by page):'));
                  if (link) openUrl(new URL(link, location.href).href);
                }}>{t('Open from link…')}</button>}
              </div>
              {!embed && <p className="muted">{t('or drop files anywhere on this window')}</p>}
              {!embed && <p className="muted"><a href="THIRD-PARTY-NOTICES.txt" target="_blank" rel="noreferrer">{t('Open-source licences')}</a>{' · '}<a href="https://github.com/nandkishormewara/pdf-studio" target="_blank" rel="noreferrer">GitHub</a></p>}
            </div>
          )}
          {doc?.signed && (
            <div className="signed-banner">
              <Icon name="shield" size={16} /> {t(!doc.signature.signed || !doc.signature.allows.fillForms ? 'This document is digitally signed. Saving changes creates a new, unsigned version.'
                : doc.signature.allows.annotate ? 'This document is digitally signed. Comments and form entries are added after the signature, which stays valid.'
                  : 'This document is certified. Filling in the form keeps the signature valid. Other changes create a new, unsigned version.')}
              {(!embed || serverUrl) && <button disabled={!online} onClick={() => setDialog('verify')}>{t('Verify signatures')}</button>}
            </div>
          )}
          {doc && <div className="hint" aria-live="polite">{hint}</div>}
          {doc && !hint && tool === 'select' && formStarted && problems.length > 0 && (
            <div className="hint form-status">
              <span aria-live="polite">{shownProblem ? problemText(t, shownProblem) : t('{n} field(s) to complete or correct', { n: problems.length })}</span>
              <button onClick={() => showProblem(shownProblem ? problems.indexOf(shownProblem) + 1 : 0)}>{shownProblem && problems.length > 1 ? t('Next field') : t('Show field')}</button>
            </div>
          )}
          {(loading || busy) && <div className="toast">{busy ?? t('Opening document…')}</div>}
          {!loading && !busy && notice && <div className="toast">{notice}<button className="icon" aria-label={t('Close')} onClick={() => setNotice(null)}>✕</button></div>}
          {/* always there, because screen readers miss a status that appears together with its text */}
          <div className="sr-only" role="status">{busy ?? (loading ? t('Opening document…') : notice)}</div>
          <div className="sr-only" role="status">{doc && spokenPage !== null ? t('Page {n} of {total}', { n: spokenPage + 1, total: doc.pdf.numPages }) : ''}</div>
          {error && <div className="toast error" role="alert">{error}<button className="icon" aria-label={t('Close')} onClick={() => setError(null)}>✕</button></div>}
        </section>
        {doc && tool === 'formedit' && (
          <aside className={`right ${buildField ? '' : 'idle'}`} aria-label={t('Field settings')}>
            <FieldPanel pdf={doc.pdf} selected={buildField} signedFields={doc.signedFields} fields={form?.doc === doc ? form.fields : []} onChange={(w, c) => changeFormField(w, c)}
              onCopy={(w) => copyFormField(w, w.page)} onRemove={removeFormField} onNewGroup={() => { setBuildKind('radio'); selectField(null); }} />
          </aside>
        )}
        {doc && panel && tool !== 'formedit' && (
          <aside className="right" aria-label={panel === 'search' ? t('Search') : panel === 'layers' ? t('Layers') : panel === 'outline' ? t('Outline') : t('Annotations & comments')}>
            {panel === 'search'
              ? <SearchPanel doc={doc} hits={hits} active={activeHit} onResults={setHits} onActivate={activateHit} onRedact={has('redact') && !readOnly ? markHitsForRedaction : undefined} />
              : panel === 'layers' && layers
                ? <LayersPanel layers={layers} hash={layerHash} onToggle={toggleLayer} onAll={allLayers} onReset={resetLayers}
                    keepInFile={keepLayers} onKeepInFile={(k) => { setKeepLayers(k); store$.set('pdfstudio.layersKeep', k ? '1' : '0'); }} />
                : panel === 'outline'
                ? <OutlinePanel entries={outline} onOpen={(p, y) => viewerApi.current?.scrollToPage(p, y)} />
                : <CommentsPanel store={store} focusId={focusComment} onJump={jumpTo} />}
          </aside>
        )}
      </main>

      {doc && compareWith && (
        <CompareView first={doc} second={compareWith} onClose={() => { compareWith.pdf.loadingTask.destroy(); setCompareWith(null); }} />
      )}
      {doc && dialog === 'extract' && (
        <ExtractDialog pdf={doc.pdf} bytes={doc.bytes} baseName={baseName} pageCount={doc.pdf.numPages} currentPage={page}
          onClose={() => setDialog(null)} onDone={(msg) => { setDialog(null); setNotice(msg); }} />
      )}
      {dialog === 'server' && <ServerAddressDialog value={serverUrl} onSave={setServerUrl} onClose={() => setDialog(null)} />}
      {doc && online && dialog === 'ocr' && (
        <OcrDialog health={online} pageCount={doc.pdf.numPages} onRun={runOcr} onClose={() => setDialog(null)} />
      )}
      {doc && online && dialog === 'redact' && (
        <RedactDialog health={online} marks={redactMarks.length} pages={[...new Set(redactMarks.map((m) => m.page))].sort((a, b) => a - b)}
          onRun={runRedact} onClose={() => setDialog(null)} />
      )}
      {doc && online && dialog === 'sign' && (
        <SignDialog health={online} author={author} emptyFields={emptySigFields} hasHandwritten={!!signature}
          willInvalidate={doc.signature.signed && !unchanged && !keepsSignatures} currentPage={page} downloads={!embed?.onSave} onRun={runSign} onClose={() => setDialog(null)} />
      )}
      {doc && online && dialog === 'verify' && (
        <VerifyDialog load={verifyLoad} certificateUrl={server.certificateUrl()} development={online.signer.development} onClose={() => setDialog(null)} />
      )}
      {doc && online && dialog === 'share' && !shared && (
        <StartSharingDialog host={new URL(server.base, location.href).host} days={online.shareDays ?? 7} author={author} onShare={share} onClose={() => setDialog(null)} />
      )}
      {shared && dialog === 'share' && (
        <SharingDialog role={shared.role} people={shared.people} me={shared.me}
          editLink={shared.keys.edit && !viewOnly ? linkFor(shared, shared.keys.edit) : undefined} viewLink={shared.keys.view && linkFor(shared, shared.keys.view)}
          onLeave={() => { leaveShared(); setDialog(null); }} onStop={stopSharing} onClose={() => setDialog(null)} />
      )}
      {joining && <JoinDialog author={author} onJoin={(name) => openShared(joining, name)} onClose={() => setJoining(null)} />}
      {sigDialog && (
        <SignatureDialog
          onClose={() => { setSigDialog(false); if (!signature) setTool('select'); }}
          onSave={(png) => {
            setSignature(png);
            store$.set('pdfstudio.signature', png);
            setSigDialog(false);
            setTool('signature');
          }}
        />
      )}
    </div>
  );
}
