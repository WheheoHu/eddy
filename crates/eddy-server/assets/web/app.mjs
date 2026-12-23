import {
  LiveSocket,
  cancelSessionRequests,
  sessionSignal,
  UnauthorizedError,
  applyFullTextRule,
  translationRun,
  convertItemToSeries,
  exportEpub,
  getAiSettings,
  getFeedsFullText,
  getPreparedReader,
  getSession,
  logoutDevice,
  pairDevice,
  refreshServer,
  resolveLink,
  rpc,
  saveAiSettings,
  saveProgress,
  setCodeLanguage,
  setFeedFullText,
  setFullText,
  streamItemTranslation,
  summarizeItem,
  testAiProvider,
} from "./api.mjs";
import {
  codeLanguageDisplayName,
  externalUrl,
  domPointFromUtf16Offset,
  projectThread,
  collapsedReplies,
  renderBlocksHtml,
  utf16OffsetFromDomPoint,
} from "./doc-render.mjs";
import {
  ago,
  day,
  defaultDeviceName,
  escapeAttr,
  escapeHtml,
  hostOf,
  readingMinutes,
} from "./format.mjs";
import {
  DEFAULT_LIST_WIDTH,
  TOUCH_PULL_THRESHOLD,
  clampListWidth,
  computePaneLayout,
  createWheelTracker,
  edgePullTravel,
  firstVisibleBlock,
  holdScroll,
  fitTier,
  resolveSwipeTarget,
  resolveTouchPull,
  resolveTouchSwipeTarget,
  tierAt,
  touchPullStatus,
  touchReaderEdges,
} from "./layout.mjs";
import {
  AI_LANGUAGE_OTHER,
  AI_LANGUAGE_PRESETS,
  KIND_META,
  KIND_ORDER,
  PAGE_MARGIN_META,
  PAGE_MARGIN_PRESETS,
  aiLanguageSelection,
  aiRuleScopes,
  collectionOpenId,
  itemReadingState,
  pdfPosition,
  pdfTextPosition,
  readingMarks,
  lightboxSwipe,
  lightboxTransform,
  newArticleCount,
  normalizePageMargin,
  orderedCollection,
  readerAppearance,
  readerNeighbors,
  refreshCollectionOrder,
  resolveAiLanguage,
} from "./reading.mjs";
import {
  applyOpAcrossCaches,
  applyOpsToBundle,
  applyOpToItem,
  LIST_FILTERS,
  queryCachedItems,
  readingFilter,
  cacheItemPdf,
  cacheMediaUrls,
  clearAllPrivateData,
  clearOfflineContentCache,
  enqueueOfflineOp,
  extractBundleImageUrls,
  formatBytes,
  getAllCachedItems,
  getAutoPrefetchEnabled,
  getCachedReaderIdSet,
  getOfflineStats,
  isNetworkError,
  isPdfCached,
  loadAiCache,
  loadCachedSeries,
  loadLastReadingState,
  loadListCache,
  loadNavCache,
  loadOfflineQueue,
  loadReaderCache,
  loadSessionCache,
  mergeCachedResume,
  progressOp,
  SESSION_KEY,
  activateSession,
  beginLogout,
  finishLogout,
  invalidateSession,
  logoutPending,
  sessionCurrent,
  sessionGeneration,
  sameReaderVersion,
  translationDisplayKey,
  translationAction,
  flushOfflineQueue as drainQueue,
  resolveRestoredSeriesChapter,
  saveAiCache,
  saveLastReadingState,
  saveListCache,
  saveNavCache,
  saveReaderCache,
  saveSessionCache,
  searchCachedItems,
  selectionKey,
  setAutoPrefetchEnabled,
} from "./offline.mjs";
import { createPwaController } from "./pwa.mjs";

const PAGE_SIZE = 80;
const $ = (id) => document.getElementById(id);

const ICON_SVG = {
  tray: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M2.25 9.25l1.4-5.5A1 1 0 0 1 4.62 3h6.76a1 1 0 0 1 .97.75l1.4 5.5v3a1 1 0 0 1-1 1h-9.5a1 1 0 0 1-1-1v-3z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/><path d="M2.25 9.25h3.1l1 1.5h3.3l1-1.5h3.1M4.75 5.6h6.5M4.3 7.4h7.4" stroke="currentColor" stroke-width="1.2" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  unread: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><circle cx="8" cy="8" r="5.6" stroke="currentColor" stroke-width="1.3"/><circle cx="8" cy="8" r="2.7" fill="currentColor"/></svg>',
  star: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M8 2.3l1.72 3.5 3.86.56-2.8 2.72.66 3.84L8 11.1l-3.44 1.82.66-3.84-2.8-2.72 3.86-.56L8 2.3z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/></svg>',
  bookOpen: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M8 4.2c-1.5-1.05-3.4-1.2-5.5-.9v8.8c2.1-.3 4-.15 5.5.9m0-8.8c1.5-1.05 3.4-1.2 5.5-.9v8.8c-2.1-.3-4-.15-5.5.9m0-8.8V13" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  bookmark: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4.25 2.75h7.5a.75.75 0 0 1 .75.75v9.85L8 10.65l-4.5 2.7V3.5a.75.75 0 0 1 .75-.75z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/></svg>',
  bookClosed: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 2.5h7.5a1 1 0 0 1 1 1v10H4.5a1.5 1.5 0 0 1 0-3h8M4 2.5a1.5 1.5 0 0 0-1.5 1.5v8A1.5 1.5 0 0 0 4 13.5" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  series: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><rect x="2.5" y="3" width="2.8" height="10" rx="0.7" stroke="currentColor" stroke-width="1.25"/><rect x="6.6" y="2.25" width="2.8" height="10.75" rx="0.7" stroke="currentColor" stroke-width="1.25"/><path d="M11 3.4l2.4 9.5" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>',
  pdf: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M4 2.25h5.25L12.5 5.5v8.25a1 1 0 0 1-1 1h-7.5a1 1 0 0 1-1-1v-10.5a1 1 0 0 1 1-1z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/><path d="M9 2.25V5.5h3.5M5.25 9h5.5M5.25 11.4h3.5" stroke="currentColor" stroke-width="1.2" stroke-linecap="round"/></svg>',
  globe: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><circle cx="8" cy="8" r="5.6" stroke="currentColor" stroke-width="1.3"/><ellipse cx="8" cy="8" rx="2.6" ry="5.6" stroke="currentColor" stroke-width="1.2"/><path d="M2.6 8h10.8" stroke="currentColor" stroke-width="1.2"/></svg>',
  media: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><rect x="2" y="3.25" width="12" height="9.5" rx="1.6" stroke="currentColor" stroke-width="1.3"/><path d="M6.6 6.1l3.6 1.9-3.6 1.9V6.1z" fill="currentColor"/></svg>',
  folder: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M2.25 4.25a1 1 0 0 1 1-1h3.2l1.25 1.4h5.05a1 1 0 0 1 1 1v6.1a1 1 0 0 1-1 1h-9.5a1 1 0 0 1-1-1v-7.5z" stroke="currentColor" stroke-width="1.3" stroke-linejoin="round"/></svg>',
  chevron: '<svg viewBox="0 0 12 12" fill="none" aria-hidden="true"><path d="M4.25 2.5L7.75 6l-3.5 3.5" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  feed: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><circle cx="4" cy="12" r="1.2" fill="currentColor"/><path d="M3.2 8.2a4.6 4.6 0 0 1 4.6 4.6M3.2 4.4a8.4 8.4 0 0 1 8.4 8.4" stroke="currentColor" stroke-width="1.35" stroke-linecap="round"/></svg>',
  tag: '<svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M6.2 2.75L4.8 13.25M11.2 2.75L9.8 13.25M3 5.8h10.4M2.6 10.2H13" stroke="currentColor" stroke-width="1.3" stroke-linecap="round"/></svg>',
};

function kindIcon(kind) {
  if (kind === "book") return ICON_SVG.bookClosed;
  if (kind === "web_series") return ICON_SVG.series;
  if (kind === "pdf") return ICON_SVG.pdf;
  if (kind === "web_page") return ICON_SVG.globe;
  return ICON_SVG.media;
}

function loadCollapsedFolders() {
  try {
    const raw = JSON.parse(localStorage.getItem("eddy.web.collapsedFolders") || "[]");
    if (Array.isArray(raw)) return new Set(raw.filter((x) => typeof x === "string"));
  } catch (_) {}
  return new Set();
}

function newThread() {
  return { opOnly: false, collapsed: new Set() };
}

const state = {
  thread: newThread(),
  remoteResume: null,
  resumeTimer: null,
  session: null,
  selection: { type: "smart", smart: "all" },
  listFilter: "all", // "starred" | "unread" | "reading" | "all"
  collectionSort: localStorage.getItem("eddy.web.collSort") || "added", // "added" | "read" | "title"
  feeds: [],
  feedFullText: {},
  folders: [],
  tags: [],
  collection: [],
  collectionRows: [],
  readingOrder: null,
  continueCount: 0,
  collapsedFolders: loadCollapsedFolders(),
  items: [],
  readHere: new Map(), // id -> row kept until leaving Unread or Continue Reading
  total: 0,
  searchQuery: "",
  searchHits: null,
  activeItemId: null,
  activeEntryId: null,
  reader: null,
  readerRequest: 0,
  fullTextRequest: null,
  pdfMode: "pdf", // "pdf" | "text"
  showSummary: false,
  readingMode: "original",
  tocOpen: localStorage.getItem("eddy.web.tocOpen") === "true",
  nextArrival: null, // "below" | "above" | null
  landAtEndId: null,
  prevReaderTitle: "",
  edgePullShift: 0,
  springTimer: null,
  pageTurn: null,
  dialogResolve: null,
  ctx: null,
  contextTargetEl: null,
  suppressClickUntil: 0,

  // AI settings & live translation / summary state
  ai: null,
  aiTab: "reading",
  aiTrProto: "auto",
  aiSumProto: "auto",
  aiTrRemoveKey: false,
  aiSumRemoveKey: false,
  translatingItemId: null,
  translationRun: null,
  translationStopped: false,
  translationFlushTimer: null,
  summarizingItemId: null,

  // Four-tier pane layout state
  tier: "wide",
  place: "list",
  sidebarOpen: localStorage.getItem("eddy.web.sidebarOpen") !== "false",
  listWidth: clampListWidth(localStorage.getItem("eddy.web.listWidth") || DEFAULT_LIST_WIDTH),
  drag: null,
  fitted: false,
  viewport: null,
  layout: null,
  suppressNextPop: false,

  // Preferences
  prefs: {
    // The old key also recorded the implicit Sans default on every launch.
    font: localStorage.getItem("eddy.web.font.v2") === "sans" ? "sans" : "serif",
    size: Number(localStorage.getItem("eddy.web.size")) || 17,
    pageMargin: normalizePageMargin(
      localStorage.getItem("eddy.web.pageMargin"),
      Number(localStorage.getItem("eddy.web.width")?.trim() || NaN)
    ),
    lh: Number(localStorage.getItem("eddy.web.lh")) || 1.7,
    appearance: localStorage.getItem("eddy.web.appearance") || "app",
  },

  // Search palette
  paletteOpen: false,
  paletteItems: [],
  paletteSelected: 0,
  paletteTimer: null,

  // Sync & timers
  live: null,
  progressTimer: null,
  restoredPoint: null,
  lastSentBlock: null,
  lastSentOffset: 0,
  toastTimer: null,
  newArticles: 0,
  navigationRequest: 0,
  syncRefreshTimer: null,
  wheelIdleTimer: null,
  lastScrollTopChangeAt: 0,
  lastReaderScrollTop: 0,
  readerAtEnd: null,
  cancelActiveGesture: null,

  // Offline, prefetch & PWA state
  isOffline: typeof navigator !== "undefined" ? navigator.onLine === false : false,
  cachedReaderIds: new Set(),
  pinnedReaderIds: new Set(),
  pendingOpsCount: 0,
  flushingQueue: false,
  retryTimer: null,
  syncStatus: "connecting",
  listRequest: 0,
  starredOffset: 0,
  paletteRequest: 0,
  progressLocked: false,
  scrollIntentUntil: 0,
  progressWrites: new Map(),
  autoPrefetch: getAutoPrefetchEnabled(),
  prefetchTimer: null,
  prefetchRunning: false,
  prefetchAbort: null,
  restoring: false,
  pwa: null,
  pwaState: { installed: false, canInstall: false, showBanner: false },
};

/* ---------- Preferences & SwitchBar Helpers ---------- */

function clampNum(val, min, max, fallback) {
  const n = Number(val);
  if (!Number.isFinite(n)) return fallback;
  return Math.min(max, Math.max(min, n));
}

function setActiveButton(button, active) {
  button.classList.toggle("active", active);
  button.setAttribute("aria-pressed", String(active));
}

const readingSegments = [["font", "font"], ["appearance", "appearance"], ["margin", "pageMargin"]];

function wireReadingPrefs() {
  for (const prefix of ["pref", "settings"]) {
    const margins = $(`${prefix}-margin`);
    for (const name of PAGE_MARGIN_PRESETS) {
      const button = document.createElement("button");
      button.type = "button";
      button.className = "grow";
      button.dataset.pageMargin = name;
      button.textContent = PAGE_MARGIN_META[name].label;
      margins.append(button);
    }
    for (const key of ["size", "lh"]) {
      $(`${prefix}-${key}-range`).addEventListener("input", e => {
        state.prefs[key] = Number(e.target.value);
        applyPrefs();
      });
    }
    for (const [control, key] of readingSegments) {
      $(`${prefix}-${control}`).addEventListener("click", e => {
        const button = e.target.closest("button");
        if (!button) return;
        state.prefs[key] = button.dataset[key];
        applyPrefs();
      });
    }
  }
}

function applyPrefs() {
  const p = state.prefs;
  p.size = clampNum(p.size, 14, 24, 17);
  const margin = PAGE_MARGIN_META[p.pageMargin];
  p.lh = Number(clampNum(p.lh, 1.35, 1.95, 1.7).toFixed(2));
  if (!["sans", "serif"].includes(p.font)) p.font = "serif";
  p.appearance = readerAppearance(p.appearance);

  const readerCol = $("reader-col");
  const readerPane = $("reader-pane");
  readerCol.dataset.readerFont = p.font;
  readerCol.dataset.readerSize = String(p.size);
  readerPane.dataset.appearance = p.appearance;
  readerPane.style.setProperty("--reader-size", `${p.size}px`);
  readerCol.style.setProperty("--reader-width", `${margin.maxWidth}px`);
  readerCol.style.setProperty("--reader-pad-narrow", `${margin.narrowPadding}px`);
  readerCol.style.setProperty("--reader-pad-wide", `${margin.wideMinPadding}px`);
  readerPane.style.setProperty("--reader-lh", String(p.lh));

  for (const prefix of ["pref", "settings"]) {
    $(`${prefix}-size-val`).textContent = `${p.size}px`;
    $(`${prefix}-size-range`).value = String(p.size);
    $(`${prefix}-lh-val`).textContent = p.lh.toFixed(2);
    $(`${prefix}-lh-range`).value = String(p.lh);
    for (const [control, key] of readingSegments) {
      for (const button of $(`${prefix}-${control}`).querySelectorAll("button")) {
        setActiveButton(button, button.dataset[key] === p[key]);
      }
    }
  }

  localStorage.setItem("eddy.web.font.v2", p.font);
  localStorage.setItem("eddy.web.size", String(p.size));
  localStorage.setItem("eddy.web.pageMargin", p.pageMargin);
  localStorage.setItem("eddy.web.lh", String(p.lh));
  localStorage.setItem("eddy.web.appearance", p.appearance);
}

function updateSwitchBar(barEl, activeIndex) {
  if (!barEl) return;
  const knob = barEl.querySelector(".switch-knob");
  const segs = [...barEl.querySelectorAll(".switch-seg")];
  const idx = Math.max(0, Math.min(segs.length - 1, activeIndex));
  segs.forEach((seg, i) => {
    const active = i === idx;
    seg.classList.toggle("active", active);
    seg.setAttribute("aria-checked", String(active));
  });
  if (knob) {
    knob.style.transform = `translate3d(${idx * 100}%, 0, 0)`;
  }
}

function toast(msg, duration = 2600, newArticles = 0) {
  const el = $("toast");
  state.newArticles = newArticles;
  el.textContent = msg;
  el.hidden = false;
  clearTimeout(state.toastTimer);
  state.toastTimer = setTimeout(() => {
    el.hidden = true;
    state.newArticles = 0;
  }, duration);
}

/* ---------- Four-Tier Pane Layout Engine ---------- */

function viewportWidth() {
  return $("workspace").clientWidth || window.innerWidth || 1280;
}

function layoutParams() {
  return {
    tier: state.tier,
    place: state.place,
    sidebarOpen: state.sidebarOpen,
    canRead: Boolean(state.activeItemId),
    listWidth: state.listWidth,
    viewportWidth: viewportWidth(),
  };
}

function applyLayout() {
  const ws = $("workspace");
  const layout = computePaneLayout(layoutParams(), state.drag);
  state.layout = layout;

  ws.dataset.tier = layout.tier;
  ws.classList.toggle("is-dragging", Boolean(state.drag));
  $("reader-col").dataset.tier = layout.tier;
  const compact = layout.tier === "narrowest" || layout.reader.width < 580;
  $("reader-col").dataset.compact = compact ? "true" : "false";

  // Sidebar column
  const sideCol = $("sidebar-col");
  const sideSurf = $("sidebar-surface");
  sideCol.style.width = `${layout.sidebar.width}px`;
  sideCol.style.transform = `translate3d(${layout.sidebar.x}px, 0, 0)`;
  sideCol.style.pointerEvents = layout.sidebar.interactive ? "auto" : "none";
  sideSurf.style.boxShadow =
    layout.sidebar.shadowAlpha > 0.002
      ? `8px 0 18px rgba(0, 0, 0, ${layout.sidebar.shadowAlpha})`
      : "none";

  // Middle list column
  const listCol = $("list-col");
  const listSurf = $("list-surface");
  const listScrim = $("list-scrim");
  const listShield = $("list-dismiss-shield");
  listCol.style.width = `${layout.list.width}px`;
  listCol.style.transform = `translate3d(${layout.list.x}px, 0, 0)`;
  listCol.style.pointerEvents =
    layout.list.interactive || (layout.tier === "narrowest" && layout.dismissal === "list")
      ? "auto"
      : "none";
  listSurf.style.transform = `scale(${layout.list.scale})`;
  listSurf.style.borderRadius = `${layout.list.radius}px`;
  listSurf.style.boxShadow =
    layout.list.shadowAlpha > 0.002
      ? `8px 0 18px rgba(0, 0, 0, ${layout.list.shadowAlpha})`
      : "none";
  listScrim.style.opacity = String(layout.list.scrim);
  listShield.hidden = !(layout.tier === "narrowest" && layout.dismissal === "list");

  // Reader column
  const readerCol = $("reader-col");
  const readerSurf = $("reader-surface");
  const readerScrim = $("reader-scrim");
  const readerShield = $("reader-dismiss-shield");
  readerCol.style.left = `${layout.reader.left}px`;
  readerCol.style.width = `${layout.reader.width}px`;
  readerCol.style.opacity = String(layout.reader.opacity);
  readerCol.style.pointerEvents =
    layout.reader.interactive || (layout.tier !== "narrowest" && layout.dismissal !== null)
      ? "auto"
      : "none";
  readerSurf.style.transform = `scale(${layout.reader.scale})`;
  readerSurf.style.borderRadius = `${layout.reader.radius}px`;
  readerScrim.style.opacity = String(layout.reader.scrim);
  readerShield.hidden = !(layout.tier !== "narrowest" && layout.dismissal !== null);

  // Resize handle between list and reader
  const handle = $("list-resize-handle");
  handle.hidden = !layout.resizeHandle.visible;
  if (layout.resizeHandle.visible) {
    handle.style.left = `${layout.resizeHandle.x}px`;
  }

  // A phone can reveal any strip mid-swipe. Keep its buttons in place
  // before the gesture starts so they don't pop in on release.
  const phone = layout.tier === "narrowest";
  const sideBtn = $("btn-sidebar-toggle");
  sideBtn.hidden = !phone && layout.leading !== "sidebar";
  sideBtn.classList.toggle("on", layout.sidebarShown);
  sideBtn.title = layout.sidebarShown ? "Hide sidebar" : "Show sidebar";
  sideBtn.disabled =
    layout.tier === "narrow" && layout.sidebarShown && !state.activeItemId;

  const listSideBtn = $("btn-list-sidebar");
  listSideBtn.hidden = !phone && layout.leading !== "list";
  listSideBtn.classList.toggle("on", !phone && layout.sidebarShown);
  listSideBtn.title = !phone && layout.sidebarShown ? "Hide sidebar" : "Show sidebar";

  const readerSideBtn = $("btn-reader-sidebar");
  const readerBackBtn = $("btn-reader-back");
  const readerLeads = layout.leading === "reader";
  readerSideBtn.hidden = !(readerLeads && layout.tier === "narrow");
  readerBackBtn.hidden = !phone;

  const closeBtn = $("btn-reader-close");
  closeBtn.hidden = !state.activeItemId;
  closeBtn.title =
    layout.tier === "wide" || layout.tier === "medium"
      ? "Close article"
      : "Back to the list (Esc)";

  syncTocClasses();
}

function syncTocClasses() {
  const hasSeries = Boolean(state.reader?.series);
  const open = hasSeries && state.tocOpen;
  const panel = $("toc-panel");
  const scrim = $("toc-scrim");
  panel.classList.toggle("is-open", open);
  scrim.hidden = !(open && state.tier === "narrowest");
  $("btn-toc").classList.toggle("on", open);
}

function handleViewportResize(cancelGesture) {
  const ws = $("workspace");
  const vw = viewportWidth();
  const nextTier = tierAt(vw, state.fitted ? state.tier : "wide",
    Math.min(window.innerWidth, window.innerHeight), window.matchMedia("(pointer: coarse)").matches);
  // WebKit can change safe areas before reporting the new viewport width.
  // Keep the old text insets until we have measured the reading position.
  const style = getComputedStyle(ws);
  const left = style.paddingLeft;
  const right = style.paddingRight;
  const previous = state.viewport;
  if (state.fitted && vw === previous.width && nextTier === state.tier &&
      left === previous.left && right === previous.right) return;
  if (state.fitted) {
    cancelGesture?.();
    closePopovers();
  }

  const restoreReader = state.fitted && state.reader && holdScroll(
    $("reader-scroll"), $("doc-body")?.querySelectorAll(".doc-block[data-block-id]") ?? [],
    state.readerAtEnd === state.reader.item.id
  );
  const restoreList = state.fitted && holdScroll($("list-scroll"), $("item-list").children);
  // Fit the new viewport in one layout pass. Animating through intermediate
  // widths rewraps the text repeatedly and can leave a pane off screen.
  ws.classList.add("is-unfitted");
  state.drag = null;
  if (!state.fitted) {
    if (nextTier !== "wide") state.place = state.activeItemId ? "reader" : "list";
    state.fitted = true;
  } else if (nextTier !== state.tier) {
    state.place = fitTier(state.tier, nextTier, state.place, Boolean(state.activeItemId));
    if (nextTier === "narrowest") state.tocOpen = false;
  }
  state.viewport = { width: vw, left, right };
  ws.style.setProperty("--content-left", left);
  ws.style.setProperty("--content-right", right);
  state.tier = nextTier;
  arrangeToolbars(nextTier === "narrowest");
  applyLayout();
  if (restoreReader) {
    restoreReader();
    state.lastReaderScrollTop = $("reader-scroll").scrollTop;
  }
  if (restoreList) restoreList();
  requestAnimationFrame(() => requestAnimationFrame(() => ws.classList.remove("is-unfitted")));
}

function go(newPlace, opts = {}) {
  if (newPlace === "reader" && !state.activeItemId) return;
  const prevPlace = state.place;
  if (prevPlace === "reader" && newPlace === "list" && state.tier === "narrowest") {
    flushProgress(true).catch(() => {});
  }
  state.place = newPlace;
  state.drag = null;
  // History navigation can already have displayed the destination snapshot.
  // Settle immediately instead of replaying the slide over it.
  if (opts.fromPopState) $("workspace").classList.add("is-unfitted");
  applyLayout();
  if (opts.fromPopState) {
    requestAnimationFrame(() => requestAnimationFrame(() => {
      $("workspace").classList.remove("is-unfitted");
    }));
  }
  if (
    state.tier === "narrowest" &&
    !opts.fromPopState &&
    typeof history !== "undefined" &&
    typeof history.pushState === "function"
  ) {
    if (newPlace === "reader" && history.state?.eddyPlace !== "reader") {
      history.pushState({ eddyPlace: "reader" }, "");
    } else if (
      prevPlace === "reader" &&
      newPlace === "list" &&
      history.state?.eddyPlace === "reader"
    ) {
      state.suppressNextPop = true;
      history.back();
    }
  }
  persistReadingState();
}

function toggleSidebarAction() {
  const shown = state.layout?.sidebarShown ?? state.sidebarOpen;
  if (state.tier === "wide") {
    state.sidebarOpen = !state.sidebarOpen;
    localStorage.setItem("eddy.web.sidebarOpen", String(state.sidebarOpen));
    state.drag = null;
    applyLayout();
  } else if (state.tier === "medium" || state.tier === "narrowest") {
    go(shown ? "list" : "sidebar");
  } else if (state.tier === "narrow") {
    if (shown && !state.activeItemId) return;
    go(shown ? "reader" : "list");
  }
}

/* ---------- Offline, Restore & PWA Helpers ---------- */

function findSeriesIdForCurrent() {
  if (state.reader?.series?.id) return state.reader.series.id;
  if (state.activeEntryId) {
    const entry = state.collection.find((e) => e.id === state.activeEntryId);
    if (entry?.series_id) return entry.series_id;
  }
  return null;
}

function persistReadingState() {
  if (!state.session || state.restoring || !sessionCurrent(sessionGeneration)) return;
  saveLastReadingState({
    selection: state.selection,
    listFilter: state.listFilter,
    activeItemId: state.activeItemId,
    activeEntryId: state.activeEntryId,
    seriesId: findSeriesIdForCurrent(),
    place: state.place,
    pdfMode: state.pdfMode,
    savedAt: Date.now(),
  });
}

function setOfflineState(offline) {
  const next = Boolean(offline);
  const changed = state.isOffline !== next;
  state.isOffline = next;
  $("workspace")?.classList.toggle("is-offline", next);
  if (next) {
    abortPrefetch();
    setSyncFooter("offline");
  }
  if (changed && state.session) {
    if (isCollectionSelection()) renderCollectionList(currentCollectionView());
    else renderItemList();
  }
}

function storageError(err) {
  if (err?.name === "AbortError") return;
  toast(err?.name === "QuotaExceededError"
    ? "Offline storage is full. Free space and try again."
    : "Could not save offline data. Check browser storage.", 6000);
}

async function refreshCachedReaderSets() {
  const { all, pinned } = await getCachedReaderIdSet();
  state.cachedReaderIds = all;
  state.pinnedReaderIds = pinned;
  const q = await loadOfflineQueue();
  updatePending(q.length, q[0]?.retryAt);
}

function updatePwaUi() {
  const p = state.pwaState;
  const banner = $("install-banner");
  if (banner) {
    banner.hidden = !state.session || !p.showBanner;
  }
  const section = $("settings-install-section");
  const note = $("settings-install-note");
  const btn = $("btn-settings-install");
  if (section && note && btn) {
    if (p.canInstall) {
      section.hidden = false;
      note.textContent = "Install Eddy for full-screen reading and offline access.";
      btn.hidden = false;
    } else if (p.installed) {
      section.hidden = false;
      note.textContent = "Installed as an app on this device.";
      btn.hidden = true;
    } else {
      section.hidden = true;
    }
  }
}

async function refreshOfflineStatsUi() {
  const el = $("settings-offline-stats");
  if (!el) return;
  const stats = await getOfflineStats();
  state.pendingOpsCount = stats.queuedOps;
  setSyncFooter(state.syncStatus);
  const parts = [`${stats.cachedArticles} ${stats.cachedArticles === 1 ? "article" : "articles"} cached`];
  if (stats.pinnedArticles > 0) parts.push(`${stats.pinnedArticles} pinned`);
  if (stats.mediaEntries > 0) parts.push(`${stats.mediaEntries} media files`);
  if (stats.usageBytes > 0) parts.push(formatBytes(stats.usageBytes));
  if (stats.queuedOps > 0) {
    parts.push(`${stats.queuedOps} pending sync`);
  }
  el.textContent = parts.join(" \u00B7 ");
  const chk = $("settings-auto-prefetch");
  if (chk) chk.checked = state.autoPrefetch;
}

function abortPrefetch() {
  clearTimeout(state.prefetchTimer);
  state.prefetchTimer = null;
  if (state.prefetchAbort) {
    try {
      state.prefetchAbort.abort();
    } catch (_) {}
    state.prefetchAbort = null;
  }
  state.prefetchRunning = false;
}

function scheduleAutoPrefetch(delayMs = 2500) {
  if (!state.session || state.isOffline || !state.autoPrefetch) return;
  if (navigator.connection?.saveData) return;
  clearTimeout(state.prefetchTimer);
  state.prefetchTimer = setTimeout(() => {
    runAutoPrefetch({ manual: false }).catch(() => {});
  }, delayMs);
}

async function prefetchSingleItem(id, { pinned = false, includePdf = false, signal } = {}) {
  if (!id || signal?.aborted) return null;
  const generation = sessionGeneration;
  signal = sessionSignal(signal);
  const existing = await loadReaderCache(id);
  if (signal.aborted || !sessionCurrent(generation)) return null;
  let bundle = existing?.bundle || null;
  if (!bundle || bundle.needs_prepare || pinned) {
    bundle = await getPreparedReader(id, { signal });
    if (signal?.aborted) return null;
    if (!sessionCurrent(generation)) return null;
    const opts = { expectedRevision: existing?.revision ?? null };
    if (pinned) opts.pinned = true;
    const row = await saveReaderCache(id, bundle, opts);
    if (!row || !sessionCurrent(generation) || (pinned && !row.pinned)) return null;
    bundle = row.bundle;
    if (includePdf && bundle.item?.format === "pdf" && bundle.has_raw_file) {
      if (!(await cacheItemPdf(id, signal))) throw new Error("Could not save the PDF offline.");
      if (!sessionCurrent(generation)) return null;
      const saved = await saveReaderCache(id, bundle, { hasPdf: true, metadataOnly: true });
      if (!saved?.pinned || !sessionCurrent(generation)) return null;
    }
    state.cachedReaderIds.add(id);
    if (pinned) state.pinnedReaderIds.add(id);
  }
  const imgUrls = extractBundleImageUrls(bundle);
  if (imgUrls.length > 0 && !signal?.aborted) {
    const { cached, total } = await cacheMediaUrls(imgUrls, { concurrency: 2, signal });
    if (pinned && cached < total) throw new Error("Some images could not be saved offline.");
  }
  return bundle;
}

async function runAutoPrefetch({ manual = false } = {}) {
  if (!state.session || state.isOffline) return 0;
  if (!manual && (!state.autoPrefetch || navigator.connection?.saveData)) return 0;
  if (state.prefetchRunning) return 0;

  state.prefetchRunning = true;
  const ac = new AbortController();
  state.prefetchAbort = ac;
  let fetchedCount = 0;

  try {
    const candidates = [];
    const seen = new Set();
    const pushId = (id, format) => {
      if (!id || seen.has(id) || format === "pdf") return;
      seen.add(id);
      if (!state.cachedReaderIds.has(id)) candidates.push(id);
    };

    // 1. Upcoming & previous chapters in active book/series
    if (state.reader?.series?.chapters) {
      const chs = state.reader.series.chapters;
      const idx = chs.findIndex((c) => c.id === state.reader.item?.id);
      if (idx >= 0) {
        for (let step = 1; step <= 3; step++) {
          if (chs[idx + step]) pushId(chs[idx + step].id, "html");
        }
        if (chs[idx - 1]) pushId(chs[idx - 1].id, "html");
      }
    }

    // 2. Continue Reading items (lightweight fetch of top 15)
    try {
      const cont = await rpc("items.list", {
        scope: "continue",
        reading_state: "reading",
        limit: 15,
        offset: 0,
      });
      const contItems = cont.items || [];
      await saveListCache(selectionKey({ type: "smart", smart: "continue" }, "all"), contItems, cont.total || contItems.length);
      for (const it of contItems) pushId(it.id, it.format);
    } catch (_) {}

    // 3. Unread & recent items from current list
    const unreadFirst = state.items.filter(i => itemReadingState(i) === "unread")
      .concat(state.items.filter(i => itemReadingState(i) !== "unread"));
    for (const it of unreadFirst.slice(0, 35)) {
      pushId(it.id, it.format);
    }

    // Also cache feed icons in background
    const iconUrls = state.feeds
      .slice(0, 80)
      .map((f) => "/api/feeds/" + encodeURIComponent(f.id) + "/icon");
    if (iconUrls.length > 0 && !ac.signal.aborted) {
      cacheMediaUrls(iconUrls, { concurrency: 3, signal: ac.signal }).catch(() => {});
    }

    const limit = manual ? 40 : 20;
    for (const id of candidates.slice(0, limit)) {
      if (ac.signal.aborted || state.isOffline) break;
      try {
        if (await prefetchSingleItem(id, { pinned: false, includePdf: false, signal: ac.signal })) fetchedCount++;
      } catch (err) {
        if (manual && !isNetworkError(err)) throw err;
        if (err instanceof UnauthorizedError || isNetworkError(err)) break;
      }
      await new Promise((r) => setTimeout(r, 120));
    }

    if (fetchedCount > 0 && isSettingsOpen()) {
      refreshOfflineStatsUi().catch(() => {});
    }
  } finally {
    if (state.prefetchAbort === ac) state.prefetchAbort = null;
    state.prefetchRunning = false;
  }
  return fetchedCount;
}

async function saveItemOffline(id, label = "Article") {
  if (!id) return;
  if (state.isOffline) {
    toast("Connect to your server to download for offline reading.");
    return;
  }
  toast(`Saving "${label}" offline\u2026`);
  try {
    if (!await prefetchSingleItem(id, { pinned: true, includePdf: true })) return;
    if (isCollectionSelection()) renderCollectionList(currentCollectionView());
    else renderItemList();
    if (isSettingsOpen()) refreshOfflineStatsUi().catch(() => {});
    toast("Saved for offline reading.");
  } catch (err) {
    handleError(err);
  }
}

async function saveSeriesOffline(seriesId, title = "Series") {
  if (!seriesId) return;
  if (state.isOffline) {
    toast("Connect to your server to download chapters offline.");
    return;
  }
  try {
    let chapters =
      state.reader?.series?.id === seriesId ? state.reader.series.chapters : null;
    if (!chapters) {
      const detail = await rpc("series.get", { id: seriesId });
      chapters = detail.chapters || [];
    }
    if (chapters.length === 0) {
      toast("No chapters to cache.");
      return;
    }
    toast(`Caching ${chapters.length} ${chapters.length === 1 ? "chapter" : "chapters"} of "${title}"\u2026`);
    let done = 0;
    for (const ch of chapters) {
      if (state.isOffline) break;
      try {
        if (!await prefetchSingleItem(ch.id, { pinned: true, includePdf: true })) return;
        done++;
      } catch (err) {
        if (isNetworkError(err)) break;
        throw err;
      }
    }
    if (isCollectionSelection()) renderCollectionList(currentCollectionView());
    else renderItemList();
    if (isSettingsOpen()) refreshOfflineStatsUi().catch(() => {});
    toast(`Saved ${done}/${chapters.length} chapters offline.`);
  } catch (err) {
    handleError(err);
  }
}

const QUEUE_KEY = "eddy.web.queueChanged";

function notifyQueueChange() {
  try { localStorage.setItem(QUEUE_KEY, String(Date.now())); } catch (_) {}
}

function updatePending(count, retryAt = 0) {
  state.pendingOpsCount = count;
  setSyncFooter(state.syncStatus);
  clearTimeout(state.retryTimer);
  if (!count || !state.session || navigator.onLine === false) return;
  state.retryTimer = setTimeout(async () => {
    if (state.isOffline) {
      await revalidateOnline();
      if (state.isOffline && state.session) updatePending(state.pendingOpsCount, Date.now() + 30000);
    } else {
      await flushOfflineQueue();
    }
  }, Math.max(1000, retryAt - Date.now()));
}

async function queueChange(op) {
  const generation = sessionGeneration;
  try {
    const count = await enqueueOfflineOp(op);
    if (!sessionCurrent(generation)) return;
    updatePending(count);
    notifyQueueChange();
  } catch (err) {
    storageError(err);
    return false;
  }
}

async function flushOfflineQueue() {
  if (state.flushingQueue || !state.session || state.isOffline) return 0;
  const generation = sessionGeneration;
  state.flushingQueue = true;
  let dropped = 0;
  try {
    const { synced, pending, retryAt } = await drainQueue(op => {
      if (op.type === "mark") return rpc("items.mark", { ids: [op.itemId], mark: op.mark });
      if (op.type === "progress") return saveProgress(op.itemId, op.payload);
      throw new Error("Unknown offline operation.");
    }, (op, err) => {
      dropped++;
      console.warn("Discarded offline change", op.type, err.httpStatus);
    });
    if (!sessionCurrent(generation)) return 0;
    updatePending(pending, retryAt);
    if (synced || dropped) notifyQueueChange();
    if (dropped) toast(`${dropped} offline changes rejected by server. Items may have been deleted.`, 6000);
    else if (synced) toast(`Synced ${synced} offline ${synced === 1 ? "change" : "changes"}.`);
    if (isSettingsOpen()) refreshOfflineStatsUi().catch(storageError);
    return synced;
  } catch (err) {
    if (sessionCurrent(generation)) {
      if (err instanceof UnauthorizedError) handleError(err);
      else storageError(err);
    }
    return 0;
  } finally {
    if (generation === sessionGeneration) state.flushingQueue = false;
  }
}

async function revalidateOnline() {
  if (!state.session) return;
  const generation = sessionGeneration;
  try {
    const session = await getSession();
    if (!sessionCurrent(generation)) return;
    if (session.device_id !== state.session.device_id || session.server_id !== state.session.server_id) {
      showPairView("Session changed. Reload to continue.");
      return;
    }
    state.session = session;
    await saveSessionCache(session).catch(storageError);
    if (!sessionCurrent(generation)) return;
    setOfflineState(false);
    updateSessionInfo();
    await flushOfflineQueue();
    if (!sessionCurrent(generation)) return;
    state.live?.reconnectNow();
    setSyncFooter("live");
    await Promise.all([
      loadNavigation().catch(() => {}),
      loadList(true, { keepReader: true }).catch(() => {}),
    ]);
    scheduleAutoPrefetch(1500);
  } catch (err) {
    if (err instanceof UnauthorizedError) {
      await expireSession("This browser session was unpaired.");
    } else if (isNetworkError(err)) {
      setOfflineState(true);
    }
  }
}

/* ---------- Auth & Lifecycle ---------- */

const LOCKED_MESSAGE = "Signed out locally. Server sign-out pending. Reconnect to finish.";

let authTask = Promise.resolve();
let logoutTimer;
function withAuthLock(run) {
  if (navigator.locks?.request) return navigator.locks.request("eddy.web.auth", run);
  const task = authTask.then(run);
  authTask = task.catch(() => {});
  return task;
}

function retryLogout() {
  clearTimeout(logoutTimer);
  return withAuthLock(async () => {
    if (!logoutPending()) return;
    const marker = localStorage.getItem(SESSION_KEY);
    try {
      const [wipe, logout] = await Promise.allSettled([clearAllPrivateData(), logoutDevice()]);
      if (wipe.status === "rejected") {
        storageError(wipe.reason);
        throw wipe.reason;
      }
      if (logout.status === "rejected") throw logout.reason;
      finishLogout(marker);
      if (!state.session) $("pair-error").textContent = "";
    } catch (err) {
      if (!logoutPending()) return;
      $("pair-error").textContent = err instanceof UnauthorizedError
        ? "Session expired. Pair this browser to continue." : LOCKED_MESSAGE;
      if (!(err instanceof UnauthorizedError) && navigator.onLine !== false) {
        logoutTimer = setTimeout(retryLogout, 30000);
      }
    }
  });
}

async function signOut() {
  const generation = sessionGeneration;
  const pending = await loadOfflineQueue().catch(() => null);
  if (pending?.length || !pending) {
    const result = await showDialog({
      title: "Sign Out",
      message: pending ? `Discard ${pending.length} unsynced changes on this browser?`
        : "Offline storage could not be checked. Sign out and discard unsynced changes?",
      confirmLabel: "Discard and Sign Out", danger: true,
    });
    if (!result.confirmed) return;
  }
  if (!sessionCurrent(generation)) return;
  beginLogout();
  showPairView(LOCKED_MESSAGE);
  await retryLogout();
}

async function expireSession(message = "") {
  if (!sessionCurrent(sessionGeneration)) return;
  localStorage.setItem(SESSION_KEY, "expired:" + Date.now());
  showPairView(message);
  await withAuthLock(() => clearAllPrivateData()).catch(storageError);
}

function showPairView(errorMsg = "") {
  invalidateSession();
  cancelSessionRequests();
  state.readerRequest++;
  state.navigationRequest++;
  state.listRequest++;
  clearTimeout(state.progressTimer);
  clearTimeout(state.retryTimer);
  clearTimeout(state.syncRefreshTimer);
  abortPrefetch();
  cancelActiveTranslation({ quiet: true, leave: true });
  closeSearchPalette();
  closePopovers();
  if (state.dialogResolve) finishDialog(false);
  state.progressWrites.clear();
  state.readHere.clear();
  state.cachedReaderIds.clear();
  state.pinnedReaderIds.clear();
  Object.assign(state, {
    session: null, reader: null, activeItemId: null, activeEntryId: null,
    restoredPoint: null, remoteResume: null, fullTextRequest: null, progressLocked: false,
    flushingQueue: false, pendingOpsCount: 0, ai: null, summarizingItemId: null,
    feeds: [], feedFullText: {}, tags: [], folders: [], collection: [], collectionRows: [], items: [],
    thread: newThread(), showSummary: false, prevReaderTitle: "", total: 0, continueCount: 0,
    paletteItems: [], searchHits: null, searchQuery: "", readingOrder: null,
    selection: { type: "smart", smart: "all" }, listFilter: "all",
  });
  for (const id of ["reader-article", "item-list", "toc-list", "sidebar-body", "palette-results"]) {
    $(id).replaceChildren();
  }
  $("palette-input").value = "";
  $("add-modal").hidden = true;
  $("pdf-frame").removeAttribute("src");
  renderReader();
  if (state.live) {
    state.live.stop();
    state.live = null;
  }
  closeAiModal({ fromPopState: true });
  $("workspace").hidden = true;
  $("pair-view").hidden = false;
  updatePwaUi();
  if (!$("pair-name").value) {
    $("pair-name").value = defaultDeviceName(navigator.userAgent);
  }
  $("pair-error").textContent = errorMsg;
  $("pair-code").focus();
}

function validateRestoredSelection() {
  const sel = state.selection;
  if (!sel) {
    state.selection = { type: "smart", smart: "all" };
    return;
  }
  if (sel.type === "feed" && state.feeds.length > 0 && !state.feeds.some((f) => f.id === sel.feed)) {
    state.selection = { type: "smart", smart: "all" };
  } else if (
    sel.type === "folder" &&
    state.folders.length > 0 &&
    !state.folders.some((f) => f.name === sel.folder)
  ) {
    state.selection = { type: "smart", smart: "all" };
  } else if (
    sel.type === "tag" &&
    state.tags.length > 0 &&
    !state.tags.some((t) => t.name === sel.tag)
  ) {
    state.selection = { type: "smart", smart: "all" };
  }
}

async function enterApp(session, opts = {}) {
  const generation = sessionGeneration;
  const offline = Boolean(opts.offline);
  state.session = session;
  state.feeds = [];
  state.restoring = true;
  setOfflineState(offline);

  await refreshCachedReaderSets().catch(storageError);
  if (!sessionCurrent(generation)) return;
  const saved = loadLastReadingState();
  if (saved) {
    state.selection = saved.selection;
    state.listFilter = saved.listFilter;
    state.pdfMode = saved.pdfMode;
  }
  $("pair-view").hidden = true;
  $("workspace").hidden = false;
  state.fitted = false;
  $("workspace").classList.add("is-unfitted");
  if (typeof history !== "undefined" && typeof history.replaceState === "function") {
    history.replaceState({ eddyPlace: "list" }, "");
  }
  handleViewportResize();
  updateSessionInfo();
  updatePwaUi();
  startLiveSocket();
  if (offline) {
    setSyncFooter("offline");
  } else {
    flushOfflineQueue().catch(() => {});
  }

  await loadNavigation().catch(() => {});
  if (!sessionCurrent(generation)) return;
  validateRestoredSelection();
  renderSidebar();

  await Promise.all([
    loadList(true).catch(() => {}),
    (offline
      ? loadAiCache()
      : getAiSettings()
          .then((ai) => {
            if (sessionCurrent(generation)) saveAiCache(ai).catch(storageError);
            return ai;
          })
          .catch(() => loadAiCache())
    )
      .then((ai) => {
        if (sessionCurrent(generation)) state.ai = ai || null;
      })
      .catch(() => {
        state.ai = null;
      }),
  ]);

  if (!sessionCurrent(generation)) return;
  // Restore last active article / book chapter
  if (saved?.activeItemId) {
    let targetId = saved.activeItemId;
    let followedOtherDevice = false;
    if (saved.seriesId && !state.isOffline) {
      const collEntry = state.collection.find((e) => e.series_id === saved.seriesId);
      const resolved = resolveRestoredSeriesChapter({
        savedItemId: saved.activeItemId,
        savedAt: saved.savedAt,
        collectionEntry: collEntry,
      });
      targetId = resolved.itemId;
      followedOtherDevice = resolved.followedOtherDevice;
    }
    const wantReader = saved.place === "reader" || state.tier !== "narrowest";
    if (wantReader) {
      await openItem(targetId, {
        entryId: saved.activeEntryId,
        goReader: saved.place === "reader",
        restoring: true,
        pdfMode: saved.pdfMode,
      });
      if (followedOtherDevice && state.reader) {
        toast("Continued from latest chapter synced on another device.");
      }
    }
  }

  if (!sessionCurrent(generation)) return;
  state.restoring = false;
  persistReadingState();
  if (!state.isOffline) {
    scheduleAutoPrefetch(2000);
  }
}

function updateSessionInfo() {
  const s = state.session;
  if (!s) return;
  $("pref-device-info").textContent = `${s.device_name} \u00B7 Eddy ${s.version}`;
}

function setSyncFooter(status) {
  state.syncStatus = status;
  const footer = $("status-footer");
  const label = $("sync-label");
  footer.classList.toggle("is-offline", status === "offline");
  let text = "Offline · cached mode";
  if (status === "live") text = "Syncing with server";
  else if (status === "refreshing") text = "Refreshing…";
  else if (status === "connecting") text = "Connecting…";
  // The sidebar truncates long labels. Keep the unsynced count visible.
  if (state.pendingOpsCount) text = `${state.pendingOpsCount} unsynced · ${text}`;
  label.textContent = text;
  label.title = text;
  const settingsStatus = $("settings-sync-status");
  if (settingsStatus) settingsStatus.textContent = text;
}

function startLiveSocket() {
  if (state.live) state.live.stop();
  const generation = sessionGeneration;
  state.live = new LiveSocket({
    initialCursor: state.session.cursor,
    onStatus(status) {
      if (status === "live") {
        const wasOffline = state.isOffline;
        setOfflineState(false);
        setSyncFooter("live");
        if (wasOffline || state.pendingOpsCount > 0) {
          flushOfflineQueue().then(() => {
            if (!sessionCurrent(generation)) return;
            setSyncFooter("live");
            loadNavigation().catch(() => {});
            if (!state.searchQuery) loadList(true, { retainPages: true }).catch(() => {});
          });
        }
      } else if (status === "connecting") {
        setSyncFooter("connecting");
      } else {
        setOfflineState(true);
        setSyncFooter("offline");
      }
    },
    onCursor() {
      clearTimeout(state.syncRefreshTimer);
      state.syncRefreshTimer = setTimeout(() => {
        loadNavigation().catch(() => {});
        if (!state.searchQuery) {
          loadList(true, { retainPages: true }).catch(() => {});
        }
      }, 350);
    },
    async onUnauthorized() {
      await expireSession("This browser session was unpaired.");
    },
  });
  state.live.start();
}

function handleError(err) {
  if (err?.name === "AbortError") return;
  if (err?.name === "QuotaExceededError") return storageError(err);
  if (err?.httpStatus === 503 && err.message?.includes("Upgrade pending")) return;
  if (err instanceof UnauthorizedError) {
    expireSession("Session expired. Sign in again.");
    return;
  }
  if (isNetworkError(err)) {
    setOfflineState(true);
    toast("Offline \u2014 this action requires a connection to your server.");
    return;
  }
  toast(err?.message || "Something went wrong.");
}

/* ---------- Unified Sidebar & Navigation ---------- */

function isCollectionSelection(sel = state.selection) {
  return sel.type === "saved" || sel.type === "kind";
}

function selectionEquals(a, b) {
  if (!a || !b || a.type !== b.type) return false;
  if (a.type === "smart") return a.smart === b.smart;
  if (a.type === "saved") return true;
  if (a.type === "kind") return a.kind === b.kind;
  if (a.type === "folder") return a.folder === b.folder;
  if (a.type === "feed") return a.feed === b.feed;
  if (a.type === "tag") return a.tag === b.tag;
  return false;
}

function selectionTitle(sel = state.selection) {
  if (sel.type === "smart") {
    const names = {
      all: "All Articles",
      unread: "Unread",
      starred: "Starred",
      continue: "Continue Reading",
    };
    return names[sel.smart] || "All Articles";
  }
  if (sel.type === "saved") return "Saved";
  if (sel.type === "kind") return KIND_META[sel.kind]?.plural || "Collection";
  if (sel.type === "folder") return sel.folder;
  if (sel.type === "feed") {
    return state.feeds.find((f) => f.id === sel.feed)?.title || sel.title || "Feed";
  }
  if (sel.type === "tag") return `# ${sel.tag}`;
  return "All Articles";
}

function selectionRpcScope(sel = state.selection) {
  if (sel.type === "smart") {
    if (sel.smart === "all" || sel.smart === "unread") return "all";
    if (sel.smart === "starred") return "starred";
    if (sel.smart === "continue") return "continue";
  }
  if (sel.type === "folder") return { folder: sel.folder };
  if (sel.type === "feed") return { feed: sel.feed };
  if (sel.type === "tag") return { tag: sel.tag };
  return "all";
}

function showsBottomFilter(sel = state.selection) {
  if (state.searchQuery) return false;
  if (isCollectionSelection(sel)) return false;
  if (sel.type === "smart" && (sel.smart === "unread" || sel.smart === "continue")) {
    return false;
  }
  return true;
}

async function loadNavigation() {
  const request = ++state.navigationRequest;
  const applyCachedNav = async () => {
    const cached = await loadNavCache();
    if (!cached || request !== state.navigationRequest) return false;
    state.feeds = cached.feeds || [];
    state.feedFullText = cached.feedFullText || {};
    state.folders = cached.folders || [];
    state.tags = cached.tags || [];
    state.collection = cached.collection || [];
    state.continueCount = cached.continueCount || 0;
    updateFolderDatalist();
    renderSidebar();
    return true;
  };

  if (state.isOffline) {
    await applyCachedNav();
    return;
  }

  try {
    const [feedsRes, foldersRes, tagsRes, collRes, contRes, feedFtRes] = await Promise.all([
      rpc("feeds.list"),
      rpc("folders"),
      rpc("tags.list"),
      rpc("collection", {}),
      rpc("items.list", { scope: "continue", reading_state: "reading", limit: 1, offset: 0 }),
      getFeedsFullText().catch(() => null),
    ]);
    if (request !== state.navigationRequest) return;
    const added = newArticleCount(state.feeds, feedsRes.feeds || [], state.session?.loading_history);
    if (added) {
      const count = state.newArticles + added;
      toast(`${count} new ${count === 1 ? "article" : "articles"}`, 6000, count);
    }
    state.feeds = feedsRes.feeds || [];
    const activeFeed = state.reader?.item.feed_id;
    const priorMode = state.feedFullText[activeFeed]?.effective;
    if (feedFtRes) state.feedFullText = feedFtRes;
    const currentMode = state.feedFullText[activeFeed]?.effective;
    if (activeFeed && priorMode && currentMode && priorMode !== currentMode) {
      applyActiveFeedRule(activeFeed);
    }
    state.folders = foldersRes.folders || [];
    state.tags = tagsRes.tags || [];
    state.collection = collRes.entries || [];
    state.continueCount = contRes.total || 0;
    cacheNavigation();
    updateFolderDatalist();
    renderSidebar();
  } catch (err) {
    if (isNetworkError(err)) {
      setOfflineState(true);
      await applyCachedNav();
      return;
    }
    throw err;
  }
}

function cacheNavigation() {
  saveNavCache({
    feeds: state.feeds,
    feedFullText: state.feedFullText,
    folders: state.folders,
    tags: state.tags,
    collection: state.collection,
    continueCount: state.continueCount,
  }).catch(storageError);
}

function updateFolderDatalist() {
  const dl = $("folder-datalist");
  dl.innerHTML = state.folders
    .map((f) => `<option value="${escapeAttr(f.name)}"></option>`)
    .join("");
}

function formatCount(n) {
  return n > 0 ? Number(n).toLocaleString("en-US") : "";
}

function renderSidebar() {
  const body = $("sidebar-body");
  const totalUnread = state.feeds.reduce((acc, f) => acc + (f.unread || 0), 0);
  const activeCheck = (cand) => !state.searchQuery && selectionEquals(state.selection, cand);

  let html = `<div class="side-heading first">Library</div>`;
  const smartRows = [
    { sel: { type: "smart", smart: "all" }, label: "All Articles", icon: ICON_SVG.tray, count: 0 },
    { sel: { type: "smart", smart: "unread" }, label: "Unread", icon: ICON_SVG.unread, count: totalUnread },
    { sel: { type: "smart", smart: "starred" }, label: "Starred", icon: ICON_SVG.star, count: 0 },
    { sel: { type: "smart", smart: "continue" }, label: "Continue Reading", icon: ICON_SVG.bookOpen, count: state.continueCount },
  ];
  for (const r of smartRows) {
    html += `<button type="button" class="side-row${activeCheck(r.sel) ? " active" : ""}" data-smart="${r.sel.smart}">
      <span class="side-icon">${r.icon}</span>
      <span class="label">${r.label}</span>
      <span class="count">${formatCount(r.count)}</span>
    </button>`;
  }
  html += `<button type="button" class="side-row${activeCheck({ type: "saved" }) ? " active" : ""}" data-saved="1">
    <span class="side-icon">${ICON_SVG.bookmark}</span>
    <span class="label">Saved</span>
    <span class="count">${formatCount(state.collection.length)}</span>
  </button>`;

  // Collection kinds (only non-empty kinds, matching ThreePaneSidebar)
  const kindCounts = new Map();
  for (const e of state.collection) {
    kindCounts.set(e.kind, (kindCounts.get(e.kind) || 0) + 1);
  }
  const presentKinds = KIND_ORDER.filter((k) => (kindCounts.get(k) || 0) > 0);
  if (presentKinds.length > 0) {
    html += `<div class="side-heading">Collection</div>`;
    for (const k of presentKinds) {
      const sel = { type: "kind", kind: k };
      html += `<button type="button" class="side-row${activeCheck(sel) ? " active" : ""}" data-coll-kind="${k}">
        <span class="side-icon">${kindIcon(k)}</span>
        <span class="label">${escapeHtml(KIND_META[k].plural)}</span>
        <span class="count">${formatCount(kindCounts.get(k))}</span>
      </button>`;
    }
  }

  // Subscriptions (folders with animated collapse + ungrouped feeds)
  const byFolder = new Map();
  const ungrouped = [];
  for (const feed of state.feeds) {
    if (feed.folder) {
      if (!byFolder.has(feed.folder)) byFolder.set(feed.folder, []);
      byFolder.get(feed.folder).push(feed);
    } else {
      ungrouped.push(feed);
    }
  }

  if (state.feeds.length > 0) {
    html += `<div class="side-heading">Subscriptions</div>`;
    const sortedFolders = [...byFolder.entries()].sort((a, b) => a[0].localeCompare(b[0]));
    for (const [folderName, list] of sortedFolders) {
      const open = !state.collapsedFolders.has(folderName);
      const unread = list.reduce((acc, f) => acc + (f.unread || 0), 0);
      const sel = { type: "folder", folder: folderName };
      html += `<div class="side-folder${open ? " is-open" : ""}" data-folder-wrap="${escapeAttr(folderName)}">
        <div class="side-row side-folder-row${activeCheck(sel) ? " active" : ""}" data-folder="${escapeAttr(folderName)}" role="button" tabindex="0">
          <span class="folder-caret" data-toggle-folder="${escapeAttr(folderName)}" title="${open ? "Fold folder" : "Unfold folder"}">${ICON_SVG.chevron}</span>
          <span class="side-icon">${ICON_SVG.folder}</span>
          <span class="label">${escapeHtml(folderName)}</span>
          <span class="count">${formatCount(unread)}</span>
        </div>
        <div class="side-folder-collapse">
          <div class="side-folder-children">${list.map((f) => renderFeedRow(f, activeCheck)).join("")}</div>
        </div>
      </div>`;
    }
    for (const feed of ungrouped) {
      html += renderFeedRow(feed, activeCheck);
    }
  }

  // Tags
  if (state.tags.length > 0) {
    html += `<div class="side-heading">Tags</div>`;
    for (const tag of state.tags) {
      const sel = { type: "tag", tag: tag.name };
      html += `<div class="side-row${activeCheck(sel) ? " active" : ""}" data-tag="${escapeAttr(tag.name)}" role="button" tabindex="0">
        <span class="side-icon">${ICON_SVG.tag}</span>
        <span class="label">${escapeHtml(tag.name)}</span>
        <span class="count">${formatCount(tag.count)}</span>
      </div>`;
    }
  }

  body.innerHTML = html;
}

function renderFeedRow(feed, activeCheck) {
  const sel = { type: "feed", feed: feed.id };
  const iconUrl = "/api/feeds/" + encodeURIComponent(feed.id) + "/icon";
  return `<div class="side-row${activeCheck(sel) ? " active" : ""}" data-feed="${escapeAttr(feed.id)}" data-feed-title="${escapeAttr(feed.title)}" role="button" tabindex="0">
    <span class="side-icon">
      <img class="feed-icon" src="${escapeAttr(iconUrl)}" alt="" loading="lazy">
    </span>
    <span class="label">${escapeHtml(feed.title)}</span>
    <span class="count">${formatCount(feed.unread)}</span>
  </div>`;
}

function chooseSelection(nextSel) {
  state.searchQuery = "";
  state.searchHits = null;
  state.selection = nextSel;
  state.readingOrder = null;
  state.readHere.clear();
  if (state.tier === "narrowest") {
    go("list");
  }
  persistReadingState();
  renderSidebar();
  loadList(true).catch(handleError);
}

function currentCollectionView() {
  if (state.selection.type === "kind") {
    return state.collection.filter((e) => e.kind === state.selection.kind);
  }
  return state.collection;
}

function articleListNote() {
  const reading = readingFilter(state.selection, state.listFilter) === "reading";
  const count = state.items.filter(i => itemReadingState(i) === (reading ? "reading" : "unread")).length;
  return reading ? `${count} In Progress` : `${count} Unread ${count === 1 ? "Item" : "Items"}`;
}

// The RPC pages over matching rows only. Put locally finished items back
// where they were without including them in the next page's offset.
function withRetainedRows(items) {
  if (!state.readHere.size) return items;
  const ids = new Set(items.map(item => item.id));
  state.items.forEach(({ id }, index) => {
    if (state.readHere.has(id) && !ids.has(id)) items.splice(index, 0, state.readHere.get(id));
  });
  return items;
}

/* ---------- Middle List Column ---------- */

function progressRingSvg(value) {
  const r = 5;
  const circ = 2 * Math.PI * r;
  const frac = Math.max(0, Math.min(1, Number(value) || 0));
  const label = `${Math.round(frac * 100)}% read`;
  const offset = (circ * (1 - frac)).toFixed(2);
  return `<svg class="progress-ring" viewBox="0 0 14 14" role="img" aria-label="${label}"><title>${label}</title><circle class="progress-ring-track" cx="7" cy="7" r="${r}" fill="none" stroke-width="2"/><circle class="progress-ring-fill" cx="7" cy="7" r="${r}" fill="none" stroke-width="2" stroke-linecap="round" stroke-dasharray="${circ.toFixed(2)}" stroke-dashoffset="${offset}"/></svg>`;
}

function readingIndicator(item, marksFinished = true) {
  const status = itemReadingState(item);
  if (status === "reading") return progressRingSvg(item.progress);
  if (status === "read" && marksFinished) return '<span class="done-check" aria-label="Finished" title="100% read">✓</span>';
  return "";
}

function updateListChrome(noteText) {
  const isColl = !state.searchQuery && isCollectionSelection();
  const showFilter = showsBottomFilter();
  $("btn-sort-collection").hidden = !isColl;
  // items.read_all targets unread subscription articles only.
  $("btn-mark-all-read").hidden = isColl || Boolean(state.searchQuery) ||
    readingFilter(state.selection, state.listFilter) === "reading";
  $("btn-clear-search").hidden = !state.searchQuery;
  $("list-filter-bar").hidden = !showFilter;
  $("list-filter-switch").hidden = !showFilter;
  if (showFilter) {
    updateSwitchBar($("list-filter-switch"), LIST_FILTERS.indexOf(state.listFilter));
  }
  $("list-note").textContent = noteText;
}

async function loadList(reset = true, opts = {}) {
  const request = ++state.listRequest;
  const stale = () => request !== state.listRequest;
  const footer = $("list-footer");

  if (state.searchQuery) {
    state.readHere.clear();
    $("list-title").textContent = `Search: ${state.searchQuery}`;
    footer.hidden = true;
    try {
      if (state.isOffline) throw Object.assign(new Error("Offline"), { isNetworkError: true });
      const res = await rpc("search", { query: state.searchQuery, limit: 80, local: true });
      if (stale()) return;
      state.searchHits = res.hits || [];
      state.items = state.searchHits.map((h) => h.item);
      state.total = state.items.length;
      updateListChrome(`${state.items.length} ${state.items.length === 1 ? "Result" : "Results"}`);
      renderItemList();
    } catch (err) {
      if (stale()) return;
      if (!isNetworkError(err)) throw err;
      setOfflineState(true);
      const cached = await getAllCachedItems();
      if (stale()) return;
      const hits = searchCachedItems(state.searchQuery, cached, 80);
      state.searchHits = hits;
      state.items = hits.map((h) => h.item);
      state.total = state.items.length;
      updateListChrome(
        `${state.items.length} ${state.items.length === 1 ? "Result" : "Results"} (Offline)`
      );
      renderItemList();
    }
    return;
  }

  state.searchHits = null;

  if (isCollectionSelection()) {
    footer.hidden = true;
    $("list-title").textContent = selectionTitle();
    const kindParam = state.selection.type === "kind" ? { kind: state.selection.kind } : {};
    try {
      if (state.isOffline) throw Object.assign(new Error("Offline"), { isNetworkError: true });
      const res = await rpc("collection", kindParam);
      if (stale()) return;
      if (!opts.retainPages && !opts.keepReader) state.readingOrder = null;
      const entries = res.entries || [];
      state.collection = state.selection.type === "saved" ? entries :
        state.collection.filter(e => e.kind !== state.selection.kind).concat(entries);
      updateListChrome(`${entries.length} ${entries.length === 1 ? "Item" : "Items"}`);
      renderCollectionList(entries);
    } catch (err) {
      if (stale()) return;
      if (!isNetworkError(err)) throw err;
      setOfflineState(true);
      if (!opts.retainPages && !opts.keepReader) state.readingOrder = null;
      const entries = currentCollectionView();
      updateListChrome(`${entries.length} ${entries.length === 1 ? "Item" : "Items"} (Offline)`);
      renderCollectionList(entries);
    }
    return;
  }

  $("list-title").textContent = selectionTitle();

  const reading = readingFilter(state.selection, state.listFilter);
  const starredFilter = showsBottomFilter() && state.listFilter === "starred";

  let queryScope = selectionRpcScope();
  if (starredFilter && queryScope === "all") {
    queryScope = "starred";
  }

  const { selection, listFilter } = state;
  const cacheKey = selectionKey(selection, showsBottomFilter() ? listFilter : "all");
  const scopedStars = starredFilter && queryScope !== "starred";
  const feedStars = scopedStars && selection.type === "feed";
  const offset = reset ? 0 : scopedStars ? state.starredOffset :
    reading ? state.items.filter(item => itemReadingState(item) === reading).length : state.items.length;
  const pageSize = opts.retainPages ? Math.max(PAGE_SIZE, state.items.length) : PAGE_SIZE;
  const query = {
    scope: feedStars ? "starred" : queryScope,
    reading_state: reading,
    limit: scopedStars ? 200 : pageSize,
    offset,
  };

  try {
    if (state.isOffline) throw Object.assign(new Error("Offline"), { isNetworkError: true });
    const page = await rpc("items.list", query);
    if (stale()) return;
    let moreStars = false;
    if (scopedStars) {
      // The RPC accepts one scope. Page through the unfiltered source, and
      // retain its offset separately from the matching rows on screen.
      const matches = [];
      let source = page;
      let cursor = offset;
      while (source.items?.length) {
        matches.push(...source.items.filter(item => feedStars ? item.feed_id === selection.feed : item.starred));
        cursor += source.items.length;
        if (cursor >= source.total || matches.length >= pageSize) {
          moreStars = cursor < source.total;
          break;
        }
        source = await rpc("items.list", { ...query, offset: cursor });
        if (stale()) return;
      }
      state.starredOffset = cursor;
      page.items = matches;
    }
    // If a full list grew at the top, keep the old tail (including the
    // article currently being read) within the loaded window as well.
    if (
      opts.retainPages &&
      page.total > state.total &&
      page.items?.length === query.limit &&
      page.items[0].id !== state.items[0]?.id &&
      !scopedStars
    ) {
      const start = page.items.findIndex((item) => item.id === state.items[0]?.id);
      const limit = start > 0 ? start : Math.min(page.total - state.total, PAGE_SIZE);
      const tail = await rpc("items.list", { ...query, offset: page.items.length, limit });
      page.items.push(...tail.items);
    }

    // The reader can request the next page while the user changes lists.
    if (stale()) return;
    const fetched = page.items || [];

    const scroll = $("list-scroll");
    const anchor =
      opts.retainPages && scroll.scrollTop > 0 && state.items[0]?.id !== fetched[0]?.id
        ? firstVisibleBlock($("item-list").children, scroll.getBoundingClientRect().top)
        : null;
    const anchorTop = anchor ? anchor.offsetTop - scroll.scrollTop : 0;

    if (reset) {
      state.items = reading ? withRetainedRows(fetched) : fetched;
    } else {
      const existing = new Set(state.items.map((i) => i.id));
      state.items = state.items.concat(fetched.filter((i) => !existing.has(i.id)));
    }

    const retained = reading ? state.items.filter(item => itemReadingState(item) !== reading).length : 0;
    state.total = scopedStars ? state.items.length + Number(moreStars) : (page.total || 0) + retained;
    footer.hidden = state.items.length >= state.total;

    saveListCache(cacheKey, state.items.slice(0, 200), state.total).catch(storageError);

    updateListChrome(articleListNote());
    renderItemList();
    if (anchor?.dataset.itemId) {
      const row = $("item-list").querySelector(`[data-item-id="${CSS.escape(anchor.dataset.itemId)}"]`);
      if (row) scroll.scrollTop = row.offsetTop - anchorTop;
    }
    if (reset) scheduleAutoPrefetch();
  } catch (err) {
    if (stale()) return;
    if (!isNetworkError(err)) throw err;
    setOfflineState(true);
    const cached = await loadListCache(cacheKey);
    // Include items that entered a filtered list since it was cached. A tag
    // list is itself evidence of membership (list DTOs omit tag names).
    const all = reading || !cached?.items?.length ? await getAllCachedItems() : [];
    if (stale()) return;
    const rows = new Map(all.map(item => [item.id, item]));
    for (const item of cached?.items || []) {
      const row = rows.get(item.id) || item;
      if (selection.type === "tag" && !row.tags) rows.set(item.id, { ...row, tags: [selection.tag] });
      else rows.set(item.id, row);
    }
    const matches = queryCachedItems([...rows.values()], selection, listFilter, state.feeds);
    const items = reading ? withRetainedRows(matches) : matches;
    state.items = items;
    state.total = items.length;
    footer.hidden = true;
    const readyCount = items.filter((i) => state.cachedReaderIds.has(i.id)).length;
    updateListChrome(`${readyCount} Cached Offline`);
    renderItemList();
  }
}

async function loadMoreItems() {
  const button = $("btn-load-more");
  if (button.disabled) return;
  button.disabled = true;
  syncArticleNext();
  try {
    await loadList(false);
  } catch (err) {
    handleError(err);
  } finally {
    button.disabled = false;
    syncArticleNext();
  }
}

// Progress and read receipts also arrive over the live socket. Preserve
// unchanged rows (including their decoded icons) during those refreshes.
const rowMarkup = new WeakMap();

function updateListRows(rows) {
  const list = $("item-list");
  const children = list.children;
  const common = Math.min(children.length, rows.length);
  while (children.length > rows.length) list.lastElementChild.remove();
  for (let i = 0; i < common; i++) {
    if (rowMarkup.get(children[i]) !== rows[i]) {
      children[i].outerHTML = rows[i];
      rowMarkup.set(children[i], rows[i]);
    }
  }
  if (common < rows.length) {
    list.insertAdjacentHTML("beforeend", rows.slice(common).join(""));
    for (let i = common; i < rows.length; i++) rowMarkup.set(children[i], rows[i]);
  }
}

const OFFLINE_PIN_SVG =
  '<span class="offline-pin-mark" title="Saved offline" aria-label="Saved offline"><svg viewBox="0 0 16 16" fill="none" aria-hidden="true"><circle cx="8" cy="8" r="6" stroke="currentColor" stroke-width="1.4"/><path d="M5.4 8.2l1.8 1.8 3.4-3.6" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg></span>';

function renderItemList() {
  syncArticleNext();
  const listEl = $("item-list");
  if (state.items.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div class="empty-title">${
      state.searchQuery
        ? "No Matching Articles"
        : state.isOffline
          ? "No Cached Articles Here"
          : "Nothing Here"
    }</div></div>`;
    return;
  }
  const now = Date.now();
  const marksFinished = state.selection.type === "smart" && state.selection.smart === "continue";
  updateListRows(
    state.items.map((item, idx) => {
      const isPinned = state.pinnedReaderIds.has(item.id);
      const snippet = state.searchHits ? state.searchHits[idx]?.snippet : item.excerpt;
      const source = item.feed || hostOf(item.url) || (item.format === "pdf" ? "PDF" : "Saved");
      const when = ago(item.published_at || item.added_at, now);
      const iconHtml =
        item.kind === "feed" && item.feed_id
          ? `<img class="feed-icon-sm" src="${escapeAttr("/api/feeds/" + encodeURIComponent(item.feed_id) + "/icon")}" alt="" loading="lazy">`
          : "";
      return `<button type="button" class="item-row" data-item-id="${escapeAttr(item.id)}">
        <span class="unread-square" aria-hidden="true"></span>
        <div class="item-row-content">
          <div class="item-row-meta">
            <span class="item-row-source">${iconHtml}<span class="source-name">${escapeHtml(source)}</span></span>
            ${isPinned ? OFFLINE_PIN_SVG : ""}
            ${item.starred ? '<span class="star-mark" aria-label="Starred">\u2605</span>' : ""}
            ${readingIndicator(item, marksFinished)}
            <span class="item-row-when">${escapeHtml(when)}</span>
          </div>
          <div class="item-row-text">
            <div class="item-row-title">${escapeHtml(item.title || "Untitled")}</div>
            ${snippet ? `<div class="item-row-excerpt">${escapeHtml(snippet)}</div>` : ""}
          </div>
        </div>
      </button>`;
    })
  );
  // Active, read, and offline-cached flags can change locally before the server refreshes the list.
  state.items.forEach((item, i) => {
    const row = listEl.children[i];
    row.classList.toggle("active", item.id === state.activeItemId);
    const status = itemReadingState(item);
    row.classList.toggle("unread", status === "unread");
    row.classList.toggle("read", status === "read");
    row.classList.toggle("is-uncached", !state.cachedReaderIds.has(item.id));
  });
}

function renderCollectionList(entries) {
  const grouped = state.selection.type === "saved";
  const sorted = orderedCollection(entries, state.collectionSort, grouped);
  state.collectionRows = sorted;
  if (state.readingOrder) state.readingOrder = refreshCollectionOrder(state.readingOrder, sorted);
  syncArticleNext();
  const listEl = $("item-list");
  if (entries.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div class="empty-title">Nothing Here</div><div class="small faint">Click + to save a web page, note, or web series.</div></div>`;
    return;
  }

  const renderRow = (e) => {
    const openId = collectionOpenId(e);
    const isCached = Boolean(openId) && state.cachedReaderIds.has(openId);
    const isPinned = Boolean(openId) && state.pinnedReaderIds.has(openId);
    const active =
      e.id === state.activeEntryId ||
      openId === state.activeItemId ||
      (e.series_id && state.reader?.series?.id === e.series_id);
    const subParts = [];
    if (e.author) subParts.push(e.author);
    else if (e.url) {
      const h = hostOf(e.url);
      if (h) subParts.push(h);
    }
    if (e.chapters > 1) subParts.push(`${e.finished}/${e.chapters} chapters`);
    else if (e.text_len > 0) subParts.push(readingMinutes(e.text_len));
    const isRead = itemReadingState(e) === "read";
    return `<button type="button" class="item-row coll-row${isRead ? " read" : ""}${active ? " active" : ""}${isCached ? "" : " is-uncached"}" ${openId ? `data-coll-open="${escapeAttr(openId)}"` : "disabled"} data-coll-entry="${escapeAttr(e.id)}">
      <span class="coll-thumb kind-${escapeAttr(e.kind)}">${kindIcon(e.kind)}</span>
      <div class="item-row-content">
        <div class="item-row-meta">
          <span class="item-row-source"><span class="source-name">${escapeHtml(subParts.join(" \u00B7 ") || KIND_META[e.kind]?.singular || e.kind)}</span></span>
          ${isPinned ? OFFLINE_PIN_SVG : ""}
          ${readingIndicator(e)}
          <span class="item-row-when">${escapeHtml(ago(e.last_read_at || e.added_at))}</span>
        </div>
        <div class="item-row-title">${escapeHtml(e.title || "Untitled")}</div>
      </div>
    </button>`;
  };

  if (!grouped) {
    updateListRows(sorted.map(renderRow));
    return;
  }

  const rows = [];
  let lastKind;
  for (const entry of sorted) {
    if (lastKind !== entry.kind) {
      rows.push(`<div class="list-group-heading${lastKind ? "" : " first"}">${escapeHtml(KIND_META[entry.kind]?.plural || entry.kind)}</div>`);
      lastKind = entry.kind;
    }
    rows.push(renderRow(entry));
  }
  updateListRows(rows);
}

/* ---------- Reader & Neighbors ---------- */

function getReaderNeighbors() {
  return readerNeighbors(state.reader, {
    collection: isCollectionSelection() && !state.searchQuery
      ? state.readingOrder || state.collectionRows : null,
    items: state.items,
    total: state.total,
    loadingMore: $("btn-load-more").disabled,
  });
}

function openNeighbor(direction) {
  const neighbors = getReaderNeighbors();
  const target = direction === "next" ? neighbors?.next : neighbors?.prev;
  if (target) {
    openItem(target.id, {
      entryId: target.entryId,
      arrival: direction === "next" ? "below" : "above",
    });
  } else if (direction === "next" && neighbors?.hasMore) {
    loadMoreItems();
  }
}

function syncArticleNext() {
  const reader = state.reader;
  if (!reader) return;
  const neighbors = getReaderNeighbors();
  const pdf = state.pdfMode === "pdf";
  const { prev, next, hasMore, nextEndLabel } = neighbors || {};
  // Native PDF viewers own scrolling inside the iframe. Keep navigation
  // reachable outside it, just like the chapter controls on books.
  $("sequence-bar").hidden = !reader.series && !(pdf && neighbors);
  if (reader.series || pdf) {
    $("seq-prev").disabled = !prev;
    $("seq-next").disabled = !next;
    $("seq-prev").title = prev?.chapter ? "Previous chapter ([)" : "Previous article";
    $("seq-next").title = next?.chapter ? "Next chapter (])" : "Next article";
    if (!reader.series) {
      $("seq-title").textContent = next?.title || reader.item.title;
      $("seq-progress").textContent = next ? `Next article · ${next.source}` : nextEndLabel || "";
    }
  }
  if (pdf) return;
  const nav = $("reader-article").querySelector(".article-links");
  if (!nav) return;
  nav.hidden = !neighbors;
  if (!neighbors) return;
  const collection = isCollectionSelection() && !state.searchQuery;
  nav.classList.toggle("collection-links", collection);
  const previous = nav.querySelector(".article-prev");
  previous.hidden = !collection || !prev;
  previous.title = prev ? `Previous · ${prev.source} · ${prev.title}` : "";
  const button = nav.querySelector(".article-next");
  button.disabled = !next && (!hasMore || $("btn-load-more").disabled);
  button.querySelector(".next-label").textContent = next
    ? `${next.chapter ? "Next chapter" : "Next article"} · ${next.source}`
    : nextEndLabel;
  button.querySelector(".next-title").textContent = next ? next.title || "Untitled" : "";
  button.querySelector(".next-hint").hidden = !next;
}

function inferArrivalSide(oldId, newId) {
  if (!oldId || oldId === newId) return null;
  if (state.reader?.series?.chapters) {
    const chs = state.reader.series.chapters;
    const a = chs.findIndex((c) => c.id === oldId);
    const b = chs.findIndex((c) => c.id === newId);
    if (a >= 0 && b >= 0) return b > a ? "below" : "above";
  }
  const a = state.items.findIndex((i) => i.id === oldId);
  const b = state.items.findIndex((i) => i.id === newId);
  if (a >= 0 && b >= 0) return b > a ? "below" : "above";
  return "below";
}

function cancelPageTurn() {
  if (state.pageTurn) {
    for (const animation of state.pageTurn) animation.cancel();
    state.pageTurn = null;
  }
  clearTimeout(state.springTimer);
  state.springTimer = null;

  $("reader-outgoing").hidden = true;
  $("reader-outgoing-article").replaceChildren();
  for (const el of [$("reader-scroll"), $("pdf-container")]) {
    el.classList.remove(
      "is-pulling",
      "is-springing",
      "is-committing",
      "is-page-from-below",
      "is-page-from-above"
    );
    el.style.transform = "";
  }
}

function springBackReaderScroll() {
  const scroller = $("reader-scroll");
  state.edgePullShift = 0;
  scroller.classList.remove("is-pulling", "is-committing");
  scroller.classList.add("is-springing");
  scroller.style.transform = "translate3d(0, 0, 0)";
  clearTimeout(state.springTimer);
  state.springTimer = setTimeout(() => {
    scroller.classList.remove("is-springing");
    scroller.style.transform = "";
    state.springTimer = null;
  }, 240);
}

// Keep the rendered document, its images and scroll offset in place. Only
// the empty surface needs to lay out a new document during a page turn.
function prepareOutgoingPage(prevWasPdf) {
  const spare = $("reader-outgoing");
  const spareArticle = $("reader-outgoing-article");
  if (prevWasPdf) {
    spareArticle.innerHTML = `<header class="article-header"><div class="article-crumb">PDF</div><h1 class="article-title">${escapeHtml(state.prevReaderTitle || "Document")}</h1></header>`;
    spare.hidden = false;
    spare.scrollTop = 0;
    return;
  }

  const current = $("reader-scroll");
  const article = $("reader-article");
  $("doc-body")?.removeAttribute("id");
  current.inert = true;
  spare.inert = false;
  [current.id, spare.id] = [spare.id, current.id];
  [article.id, spareArticle.id] = [spareArticle.id, article.id];
}

function runIncomingPageTurn(surface, arrival, offset) {
  const phone = state.tier === "narrowest";
  const direction = arrival === "above" ? -1 : 1;
  const timing = {
    duration: phone ? 260 : 340,
    easing: "cubic-bezier(0.22, 1, 0.36, 1)",
    fill: "both",
  };
  // Start the incoming edge exactly where the drag left the outgoing edge.
  // Explicit keyframes avoid a synchronous layout to start a CSS transition.
  const start = `calc(${direction * 100}% + ${offset}px)`;
  const end = `translate3d(0, ${-direction * 100}%, 0)`;
  if (!phone) surface.classList.add(`is-page-from-${arrival}`);
  const outgoing = $("reader-outgoing").animate([
    { transform: `translate3d(0, ${offset}px, 0)` },
    phone ? { transform: end } : { transform: end + " scale(0.985)", opacity: 0.35 },
  ], timing);
  const incoming = surface.animate([
    { transform: `translate3d(0, ${start}, 0)` },
    { transform: "translate3d(0, 0, 0)" },
  ], timing);
  state.pageTurn = [outgoing, incoming];
  incoming.onfinish = () => {
    if (state.pageTurn?.[1] === incoming) cancelPageTurn();
  };
}

function syncReaderStatusButtons() {
  const item = state.reader?.item;
  if (!item) return;
  const starBtn = $("btn-star");
  starBtn.classList.toggle("star-on", Boolean(item.starred));
  starBtn.classList.toggle("is-filled", Boolean(item.starred));
  starBtn.title = item.starred ? "Unstar (s)" : "Star (s)";

  const readBtn = $("btn-read");
  const read = itemReadingState(item) === "read";
  readBtn.classList.toggle("is-filled", read);
  readBtn.title = read ? "Mark as unread (m)" : "Mark as read (m)";
}

function closeActiveItem() {
  state.readerRequest++;
  state.fullTextRequest = null;
  flushProgress(true).catch(() => {});
  cancelActiveTranslation({ quiet: true, leave: true });
  state.translationStopped = false;
  state.summarizingItemId = null;
  cancelPageTurn();
  state.nextArrival = null;
  state.activeItemId = null;
  state.activeEntryId = null;
  state.reader = null;
  state.showSummary = false;
  if (state.place === "reader") {
    state.place = "list";
  }
  persistReadingState();
  renderActiveSelection();
  renderReader();
  applyLayout();
}

async function openItem(id, opts = {}) {
  if (!id) return;
  const request = ++state.readerRequest;
  state.fullTextRequest = null;
  flushProgress(true).catch(() => {});
  const prevId = state.reader?.item.id ?? null;
  if (state.translatingItemId && state.translatingItemId !== id) {
    cancelActiveTranslation({ quiet: true, leave: true });
  }
  if (prevId !== id) {
    state.translationStopped = false;
    state.summarizingItemId = null;
  }
  const cachedRow = await loadReaderCache(id).catch(storageError);
  if (state.readerRequest !== request) return;
  let bundle = null;
  let fromCache = false;

  try {
    if (state.isOffline) {
      throw Object.assign(new Error("Offline"), { isNetworkError: true });
    }
    bundle = await getPreparedReader(id);
    if (state.readerRequest !== request) return;
    const saved = await saveReaderCache(id, bundle, {
      expectedRevision: cachedRow?.revision ?? null,
    }).catch(storageError);
    if (state.readerRequest !== request) return;
    bundle = saved?.bundle || mergeCachedResume(bundle, cachedRow?.bundle);
    if (saved) state.cachedReaderIds.add(id);
    // Warm inline images for offline reading in background
    const imgUrls = extractBundleImageUrls(bundle);
    if (imgUrls.length > 0) {
      cacheMediaUrls(imgUrls, { concurrency: 3, signal: sessionSignal() }).catch(() => {});
    }
  } catch (err) {
    if (state.readerRequest !== request) return;
    if (isNetworkError(err)) {
      setOfflineState(true);
      if (cachedRow?.bundle) {
        bundle = cachedRow.bundle;
        fromCache = true;
      } else {
        if (!prevId && state.place === "reader") go("list");
        toast(opts.restoring ? "Last article isn't cached offline." : "This article isn't cached for offline reading yet.");
        return;
      }
    } else {
      if (!prevId && state.place === "reader") go("list");
      const scroller = $("reader-scroll");
      if (scroller.classList.contains("is-committing") || scroller.style.transform) springBackReaderScroll();
      if (!opts.restoring || err instanceof UnauthorizedError) handleError(err);
      return;
    }
  }

  if (!bundle) return;
  const wantPdf = (opts.pdfMode === undefined || opts.pdfMode === "pdf") &&
    bundle.item.format === "pdf" && bundle.has_raw_file;
  const missingPdf = fromCache && wantPdf && !(await isPdfCached(id));
  if (state.readerRequest !== request) return;
  // Commit the highlight and the reader together, after the last await.
  const readerWasVisible = state.tier !== "narrowest" || state.place === "reader";
  state.prevReaderTitle = state.reader?.item?.title || "";
  state.nextArrival =
    !opts.restoring && prevId && prevId !== id && readerWasVisible
      ? opts.arrival || inferArrivalSide(prevId, id)
      : null;
  state.landAtEndId = opts.landAtEnd ? id : null;
  state.activeItemId = id;
  if (opts.entryId !== undefined) state.activeEntryId = opts.entryId;

  renderActiveSelection();
  if (opts.goReader || state.layout?.listLeadsOn) {
    go("reader");
  } else {
    applyLayout();
  }

  if (prevId !== id) {
    state.progressLocked = false;
    lightbox?.close();
  }
  if (!sameReaderVersion(state.reader, bundle)) {
    if (state.translatingItemId) cancelActiveTranslation({ quiet: true, leave: true });
    state.thread = newThread();
  }
  setRemoteResume(bundle);
  state.reader = bundle;
  restoreTranslation(bundle);
  if (missingPdf) {
    if (bundle.document?.blocks?.length > 0) {
      state.pdfMode = "text";
      toast("PDF file not cached offline \u2014 showing text view.");
    } else {
      state.pdfMode = "pdf";
      toast("PDF file not cached offline.");
    }
  } else {
    state.pdfMode = wantPdf ? "pdf" : "text";
  }
  if (state.readerRequest !== request) return;
  if (!bundle.summary) state.showSummary = false;
  renderReader();
  applyLayout();
  persistReadingState();
  if (!state.isOffline && state.tier === "narrowest" && getReaderNeighbors()?.hasMore) {
    loadMoreItems();
  }

  // Keep the feed text readable while a slow site responds.
  if (!fromCache && bundle.full_text_on_open) await updateFullText(true);
  if (request !== state.readerRequest || state.activeItemId !== id) return;
  if (!fromCache) applyReaderAI(state.reader);
  if (!missingPdf && (fromCache || !bundle.full_text_on_open)) checkInitialProgress();

  if (!fromCache && bundle.series) {
    scheduleAutoPrefetch(1500);
  }
}

function renderActiveSelection() {
  for (const el of $("item-list").querySelectorAll("[data-item-id]")) {
    el.classList.toggle("active", el.dataset.itemId === state.activeItemId);
  }
  for (const el of $("item-list").querySelectorAll("[data-coll-entry]")) {
    const isAct =
      el.dataset.collEntry === state.activeEntryId ||
      el.dataset.collOpen === state.activeItemId;
    el.classList.toggle("active", isAct);
  }
}

function renderSummaryPanel(b) {
  const panel = $("summary-panel");
  const body = $("summary-panel-body");
  const regenBtn = $("summary-regenerate");
  const open = Boolean(b && state.showSummary);
  panel.classList.toggle("is-open", open);
  $("btn-summary").classList.toggle("on", open);
  if (!b) {
    body.innerHTML = "";
    if (regenBtn) regenBtn.hidden = true;
    return;
  }
  const busy = state.summarizingItemId === b.item.id;
  if (regenBtn) {
    regenBtn.hidden = !(b.summary && state.ai?.summary_configured && !busy);
    regenBtn.disabled = busy;
  }
  if (busy) {
    body.innerHTML = `<p class="small muted">Generating summary\u2026</p>`;
  } else if (b.summary) {
    body.innerHTML = `<p class="summary-tldr">${escapeHtml(b.summary.tldr)}</p>${
      b.summary.points?.length
        ? `<ul class="summary-points">${b.summary.points.map((p) => `<li>${escapeHtml(p)}</li>`).join("")}</ul>`
        : ""
    }`;
  } else if (state.ai?.summary_configured) {
    body.innerHTML = `<div class="row"><span class="small muted grow">No summary for this item yet.</span><button type="button" class="btn small primary" data-generate-summary="1">Generate Summary</button></div>`;
  } else {
    body.innerHTML = `<div class="row"><span class="small muted grow">Configure an AI provider to generate summaries here, or sync them from the macOS app.</span><button type="button" class="btn small" data-open-ai-summary="1">Configure AI Summary\u2026</button></div>`;
  }
}

function effectiveReaderMode(b = state.reader) {
  if (!b) return "original";
  const hasOrRunning = Boolean(
    b.translation || state.translatingItemId === b.item?.id
  );
  return hasOrRunning ? state.readingMode : "original";
}

function updateTranslateMenu() {
  const activeMode = effectiveReaderMode();
  for (const btn of $("translate-popover").querySelectorAll("[data-reading-mode]")) {
    const active = btn.dataset.readingMode === activeMode;
    btn.classList.toggle("active", active);
    btn.querySelector(".menu-check").textContent = active ? "\u2713" : "";
  }
  const reBtn = $("btn-retranslate");
  if (reBtn) {
    reBtn.hidden = !(state.reader && state.ai?.translation_configured);
  }
}

function updateTranslationBar() {
  const bar = $("translation-bar");
  if (!bar) return;
  const b = state.reader;
  if (!b) {
    bar.hidden = true;
    return;
  }
  const running = state.translatingItemId === b.item.id;
  const paused =
    !running &&
    state.translationStopped &&
    state.readingMode !== "original" &&
    !b.translation?.complete;
  if (!running && !paused) {
    bar.hidden = true;
    return;
  }
  bar.hidden = false;
  const lang =
    b.translation?.target_language ||
    state.ai?.settings?.target_language ||
    "target language";
  const count = b.translation?.segments
    ? Object.keys(b.translation.segments).length
    : 0;
  if (running) {
    $("translation-bar-text").textContent =
      count > 0
        ? `Translating into ${lang}\u2026 (${count} blocks)`
        : `Translating into ${lang}\u2026`;
    $("translation-bar-cancel").hidden = false;
    $("translation-bar-retry").hidden = true;
  } else {
    $("translation-bar-text").textContent = `Translation paused (${lang})`;
    $("translation-bar-cancel").hidden = true;
    $("translation-bar-retry").hidden = false;
  }
}

function cancelActiveTranslation({ quiet = false, leave = false } = {}) {
  const id = state.translatingItemId;
  clearTimeout(state.translationFlushTimer);
  state.translationFlushTimer = null;
  const run = state.translationRun;
  state.translationRun = null;
  if (leave) run?.leave();
  else run?.stop();
  state.translatingItemId = null;
  if (id) {
    if (!leave) {
      rememberTranslation(state.readingMode);
    }
    if (!quiet) {
      state.translationStopped = true;
      if (state.reader?.translation) saveReaderCache(id, state.reader, { field: "translation" }).catch(storageError);
    }
  }
  updateTranslationBar();
  if (state.reader) {
    const trBtn = $("btn-translate");
    trBtn.classList.toggle(
      "on",
      Boolean(state.reader.translation && state.readingMode !== "original")
    );
  }
}

async function startItemTranslation({ force = false, automatic = false, acceptChange = false } = {}) {
  const b = state.reader;
  if (!b) return;
  const itemId = b.item.id;
  if (!state.ai?.translation_configured) {
    if (automatic) return;
    toast("Configure an API key in Translation Settings first.");
    openAiModal("ai");
    return;
  }
  if (state.translatingItemId === itemId && !force) {
    return;
  }
  if (state.translatingItemId) {
    cancelActiveTranslation({ quiet: true });
  }
  if (b.item.format === "pdf" && b.has_raw_file && state.pdfMode === "pdf") {
    const hasBlocks = Boolean(b.document?.blocks?.length);
    if (hasBlocks) {
      state.pdfMode = "text";
      renderReader();
    }
  }

  $("translation-bar-retry").textContent = "Continue";
  const targetLang = state.ai.settings?.target_language || "简体中文";
  if (force && state.reader?.item?.id === itemId) {
    state.reader.translation = {
      target_language: targetLang,
      complete: false,
      segments: {},
    };
    renderReader({ preserveScroll: true });
  }

  const run = translationRun(itemId, b.content_hash);
  state.translatingItemId = itemId;
  state.translationRun = run;
  state.translationStopped = false;
  updateTranslationBar();
  $("btn-translate").classList.add("on");
  $("btn-translate").title = `Translating into ${targetLang}\u2026`;

  const focusBlockId = measureCurrentReadingPosition()?.block_id || null;
  let renderedFirstBatch = false;
  const scheduleRender = () => {
    if (!renderedFirstBatch) {
      renderedFirstBatch = true;
      if (state.activeItemId === itemId && state.reader) {
        renderReader({ preserveScroll: true });
      }
      return;
    }
    if (state.translationFlushTimer) return;
    state.translationFlushTimer = setTimeout(() => {
      state.translationFlushTimer = null;
      if (state.activeItemId === itemId && state.reader) {
        renderReader({ preserveScroll: true });
      }
    }, 350);
  };

  try {
    const done = await streamItemTranslation(itemId, {
      force, automatic, acceptChange,
      focusBlockId,
      ...run,
      onBatch(msg) {
        if (state.translationRun !== run || state.activeItemId !== itemId || !sameReaderVersion(b, state.reader)) return;
        const lang = msg.target_language || targetLang;
        if (
          !state.reader.translation ||
          state.reader.translation.target_language !== lang
        ) {
          state.reader.translation = {
            target_language: lang,
            complete: false,
            segments: {},
          };
        }
        if (msg.segments && typeof msg.segments === "object") {
          Object.assign(state.reader.translation.segments, msg.segments);
        }
        updateTranslationBar();
        scheduleRender();
      },
    });
    if (state.translationRun !== run) return;
    clearTimeout(state.translationFlushTimer);
    state.translationFlushTimer = null;
    state.translatingItemId = null;
    state.translationRun = null;
    if (done && state.activeItemId === itemId && sameReaderVersion(b, state.reader)) {
      state.reader.translation = {
        target_language: done.target_language || targetLang,
        complete: Boolean(done.complete),
        segments: done.segments || state.reader.translation?.segments || {},
      };
      state.translationStopped = !done.complete;
      saveReaderCache(itemId, state.reader, { field: "translation" }).catch(storageError);
      renderReader({ preserveScroll: true });
    } else {
      updateTranslationBar();
    }
  } catch (err) {
    if (state.translationRun !== run) return;
    clearTimeout(state.translationFlushTimer);
    state.translationFlushTimer = null;
    state.translatingItemId = null;
    state.translationRun = null;
    if (err?.name === "AbortError") {
      state.translationStopped = true;
      updateTranslationBar();
      return;
    }
    state.translationStopped = true;
    if (err.providerChanged) $("translation-bar-retry").textContent = "Continue with New Model";
    updateTranslationBar();
    handleError(err);
  }
}

function preferredTranslation() {
  return localStorage.getItem("eddy.web.readingMode") === "translation" ? "translation" : "bilingual";
}

function rememberedTranslation(b) {
  const key = translationDisplayKey(b);
  return key && localStorage.getItem(key);
}

function rememberTranslation(mode) {
  const key = translationDisplayKey(state.reader);
  if (key) localStorage.setItem(key, mode);
}

function restoreTranslation(b) {
  const saved = rememberedTranslation(b);
  state.readingMode = ["translation", "bilingual"].includes(saved) ? saved : "original";
  state.translationStopped = state.readingMode !== "original" && !b.translation?.complete;
  $("translation-bar-retry").textContent = "Continue";
}

async function applyReaderAI(b) {
  if (!b || b !== state.reader) return;
  const autoTranslate = b.auto_translate && !rememberedTranslation(b) && !state.translatingItemId;
  const autoSummary = b.auto_summarize && !b.summary;
  if (autoTranslate || autoSummary) {
    const request = state.readerRequest;
    const fresh = await getAiSettings().catch(() => null);
    if (request !== state.readerRequest || !sameReaderVersion(state.reader, b)) return;
    if (!fresh) return;
    state.ai = fresh;
  }
  if (autoTranslate && state.ai?.translation_configured && !rememberedTranslation(b) && !state.translatingItemId) {
    setReadingMode(preferredTranslation(), true);
  }
  if (b.auto_summarize) {
    if (b.summary) { state.showSummary = true; renderSummaryPanel(b); }
    else if (state.ai?.summary_configured) triggerSummarize(false, true);
  }
}

function setReadingMode(mode, automatic = false) {
  if (!["original", "bilingual", "translation"].includes(mode)) return;
  const b = state.reader;
  if (!b) return;
  state.readingMode = mode;
  if (!automatic) {
    if (mode !== "original") localStorage.setItem("eddy.web.readingMode", mode);
    rememberTranslation(mode);
  }
  if (mode === "original") {
    if (state.translatingItemId === b.item.id) {
      cancelActiveTranslation({ quiet: true });
    }
    state.translationStopped = false;
    renderReader({ preserveScroll: true });
    return;
  }
  if (b.item.format === "pdf" && b.has_raw_file && state.pdfMode === "pdf") {
    if (b.document?.blocks?.length) {
      state.pdfMode = "text";
    }
  }
  const desiredLang = state.ai?.settings?.target_language;
  const needsTranslate =
    !b.translation ||
    !b.translation.complete ||
    (desiredLang && b.translation.target_language !== desiredLang);
  if (needsTranslate) {
    if (!state.ai?.translation_configured) {
      renderReader({ preserveScroll: true });
      toast("Configure a translation API key to translate articles.");
      openAiModal("ai");
      return;
    }
    renderReader({ preserveScroll: true });
    startItemTranslation({ force: false, automatic });
    return;
  }
  renderReader({ preserveScroll: true });
}

async function triggerSummarize(force = false, automatic = false) {
  const b = state.reader;
  if (!b) return;
  const itemId = b.item.id;
  if (!state.ai?.summary_configured) {
    if (automatic) return;
    toast("Configure an AI provider for Summaries first.");
    openAiModal("ai", "summary");
    return;
  }
  if (state.summarizingItemId === itemId) return;
  state.summarizingItemId = itemId;
  state.showSummary = true;
  renderSummaryPanel(state.reader);
  try {
    const summary = await summarizeItem(itemId, b.content_hash, force, automatic);
    if (state.activeItemId === itemId && sameReaderVersion(b, state.reader)) {
      state.reader.summary = summary;
      saveReaderCache(itemId, state.reader, { field: "summary" }).catch(storageError);
    }
  } catch (err) {
    handleError(err);
  } finally {
    if (state.summarizingItemId === itemId) {
      state.summarizingItemId = null;
    }
    if (state.reader) {
      renderSummaryPanel(state.reader);
    }
  }
}

function updateSortMenu() {
  for (const btn of $("sort-popover").querySelectorAll("[data-sort]")) {
    const active = btn.dataset.sort === state.collectionSort;
    btn.classList.toggle("active", active);
    btn.querySelector(".menu-check").textContent = active ? "\u2713" : "";
  }
}

function setOriginalLink(link, value) {
  const url = externalUrl(value);
  link.hidden = !url;
  if (url) link.href = url;
  else link.removeAttribute("href");
}

function hideResumeBanner() {
  clearTimeout(state.resumeTimer);
  state.resumeTimer = null;
  $("resume-banner").hidden = true;
  $("resume-banner").classList.remove("is-fading");
}

function setRemoteResume(bundle) {
  hideResumeBanner();
  state.scrollIntentUntil = 0;
  state.remoteResume = bundle?.resume?.from_other_device && bundle.resume.block_id
    ? { previous: bundle.browserPosition, progress: bundle.resume.progression, bannerDismissed: false }
    : null;
  // The full-width strip normally hides More. Keep the fallback reachable
  // there too, even after a manual dismissal or a progress report.
  $("btn-reader-more").classList.toggle("compact-only", !state.remoteResume?.previous);
  $("more-back-local").hidden = !state.remoteResume?.previous;
}

function dismissResumeBanner(fade = false) {
  if (state.remoteResume) state.remoteResume.bannerDismissed = true;
  if (!fade) return hideResumeBanner();
  $("resume-banner").classList.add("is-fading");
  state.resumeTimer = setTimeout(hideResumeBanner, 220);
}

function showResumeBanner() {
  const remote = state.remoteResume;
  if (!remote || remote.bannerDismissed || !$("resume-banner").hidden) return;
  $("resume-banner").hidden = false;
  $("resume-message").textContent =
    `Continued from another device · ${Math.round((remote.progress || 0) * 100)}%`;
  $("back-local").hidden = !remote.previous;
  state.resumeTimer = setTimeout(() => dismissResumeBanner(true), 6000);
}

function backToLocalPosition() {
  if (!state.remoteResume?.previous || !state.reader) return;
  closePopovers();
  state.thread = newThread();
  state.pdfMode = "text";
  state.reader.resume = state.remoteResume.previous;
  setRemoteResume(null);
  renderReader();
  flushProgress(true).catch(handleError);
}

function renderReader(opts = {}) {
  const b = state.reader;
  if (!b) {
    setRemoteResume(null);
    lightbox?.close();
    cancelPageTurn();
    $("reader-empty").hidden = false;
    $("reader-scroll").hidden = true;
    $("reader-actions").hidden = true;
    $("pdf-container").hidden = true;
    $("pdf-mode-switch").hidden = true;
    $("btn-toc").hidden = true;
    $("sequence-bar").hidden = true;
    renderSummaryPanel(null);
    updateTranslationBar();
    syncTocClasses();
    return;
  }

  const previous = $("reader-scroll");
  const preserveScrollTop = opts.preserveScroll ? previous.scrollTop : null;
  const savedBlock = preserveScrollTop > 0 ? holdReaderBlock(previous) : null;
  const arrival = state.nextArrival;
  state.nextArrival = null;
  const pdfContainer = $("pdf-container");
  const prevWasPdf = !pdfContainer.hidden;
  const shouldTurnPage =
    (arrival === "below" || arrival === "above") &&
    (prevWasPdf || !previous.hidden) &&
    !window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  let offset = 0;
  if (shouldTurnPage && previous.classList.contains("is-committing")) {
    // The release glide may still be in flight when the request completes.
    offset = previous.getBoundingClientRect().top - $("reader-stage").getBoundingClientRect().top;
  }
  cancelPageTurn();
  if (shouldTurnPage) prepareOutgoingPage(prevWasPdf);
  const scroller = $("reader-scroll");
  const articleEl = $("reader-article");

  $("reader-empty").hidden = true;
  $("reader-actions").hidden = false;

  const item = b.item;
  const isPdf = item.format === "pdf" && b.has_raw_file;
  const hasBlocks = Boolean(b.document && Array.isArray(b.document.blocks) && b.document.blocks.length > 0);
  const effectiveReadingMode = b.translation ? state.readingMode : "original";

  $("reader-col").dataset.readingMode = effectiveReadingMode;
  scroller.dataset.readingMode = effectiveReadingMode;

  // Strip buttons (exact macOS order)
  $("btn-toc").hidden = !b.series;
  $("pdf-mode-switch").hidden = !isPdf;
  if (isPdf) {
    $("view-text").disabled = !hasBlocks;
    updateSwitchBar($("pdf-mode-switch"), state.pdfMode === "pdf" ? 0 : 1);
  }

  const trBtn = $("btn-translate");
  const translatingNow = state.translatingItemId === item.id;
  trBtn.classList.toggle(
    "on",
    Boolean(translatingNow || (b.translation && state.readingMode !== "original"))
  );
  trBtn.disabled = false;
  trBtn.title = translatingNow
    ? "Translating\u2026"
    : b.translation
      ? `Language (${b.translation.target_language})`
      : state.ai?.translation_configured
        ? `Translate into ${state.ai.settings?.target_language || "target language"}`
        : "Translation settings";

  renderSummaryPanel(b);
  updateTranslationBar();

  const canFullText = item.kind === "feed" && Boolean(item.url);
  $("btn-fulltext").hidden = !canFullText;
  $("btn-fulltext").disabled = state.fullTextRequest !== null;
  $("btn-fulltext").classList.toggle("on", b.origin === "extracted");

  syncReaderStatusButtons();

  const dlPdf = $("btn-download-pdf");
  if (isPdf) {
    dlPdf.hidden = false;
    dlPdf.href = "/api/items/" + encodeURIComponent(item.id) + "/file";
  } else {
    dlPdf.hidden = true;
  }

  $("btn-delete-item").hidden = item.kind === "feed";

  setOriginalLink($("btn-original"), item.url);

  // Beside-reader Contents panel + Bottom SequenceBar
  if (b.series) {
    $("toc-title").textContent = b.series.title;
    $("toc-list").innerHTML = b.series.chapters
      .map(
        (ch) => `<button type="button" class="toc-row${ch.id === item.id ? " active" : ""}" data-toc-item="${escapeAttr(ch.id)}" data-chapter-level="${Math.min(3, ch.chapter_level || 0)}">
          <span class="toc-check">${readingIndicator(ch)}</span>
          <span class="label">${escapeHtml(ch.title)}</span>
        </button>`
      )
      .join("");

    const chIdx = b.series.chapters.findIndex((c) => c.id === item.id);
    $("seq-title").textContent = b.series.title;
    $("seq-progress").textContent =
      chIdx >= 0 ? `Chapter ${chIdx + 1} of ${b.series.chapters.length}` : `${b.series.chapters.length} Chapters`;
  }
  syncTocClasses();

  // PDF view vs Reflowed text view
  if (isPdf && state.pdfMode === "pdf") {
    hideResumeBanner();
    scroller.hidden = true;
    pdfContainer.hidden = false;
    syncArticleNext();
    displayPdfPage(b.resume?.page ?? 0);
    if (shouldTurnPage) {
      runIncomingPageTurn(pdfContainer, arrival, offset);
    }
    return;
  }

  pdfContainer.hidden = true;
  scroller.hidden = false;

  const metaParts = [];
  if (item.author) metaParts.push(item.author);
  if (item.published_at) metaParts.push(day(item.published_at));
  else if (item.added_at) metaParts.push(day(item.added_at));
  const mins = readingMinutes(item.text_len);
  if (mins) metaParts.push(mins);

  const crumb = b.series ? b.series.title : item.feed || hostOf(item.url) || "";

  const tags = item.tags || [];
  const tagsHtml = tags.length
    ? `<div class="tag-row">${tags
        .map(
          (t) =>
            `<span class="tag-chip"># ${escapeHtml(t)}<button type="button" data-untag="${escapeAttr(t)}" title="Remove tag">\u00D7</button></span>`
        )
        .join("")}</div>`
    : "";

  if (hasBlocks) showResumeBanner();
  else hideResumeBanner();

  const projection = hasBlocks ? projectThread(b.document.blocks, state.thread) : null;
  const bodyHtml = hasBlocks
    ? renderBlocksHtml(b.document.blocks, {
        projection,
        readingMode: effectiveReadingMode,
        segments: b.translation?.segments || {},
        pageUrl: item.url || "",
      })
    : `<div class="empty-state"><div>No reflowed text available for this item.</div></div>`;

  const navigation = b.series && (!isCollectionSelection() || state.searchQuery)
    ? `<nav class="series-footer" aria-label="Chapter navigation">
        ${
          b.series.prev_item_id
            ? `<button type="button" class="btn" data-open-chapter="${escapeAttr(b.series.prev_item_id)}" data-dir="above">\u2190 Previous Chapter</button>`
            : `<span></span>`
        }
        ${
          b.series.next_item_id
            ? `<button type="button" class="btn primary" data-open-chapter="${escapeAttr(b.series.next_item_id)}" data-dir="below">Next Chapter \u2192</button>`
            : `<span></span>`
        }
      </nav>`
    : `<nav class="article-links" aria-label="Article navigation" hidden>
        <button type="button" class="icon-btn article-prev" aria-label="Previous article" hidden>←</button>
        <button type="button" class="article-next">
          <span class="next-label"></span>
          <span class="next-title"></span>
          <span class="next-hint">Swipe up and hold or tap</span>
        </button>
      </nav>`;

  articleEl.innerHTML = `<header class="article-header">
      ${crumb ? `<div class="article-crumb">${escapeHtml(crumb)}</div>` : ""}
      <h1 class="article-title">${escapeHtml(item.title || "Untitled")}</h1>
      <div class="article-meta">${metaParts.map((m) => `<span>${escapeHtml(m)}</span>`).join("")}</div>
      ${tagsHtml}
    </header>
    <div id="doc-body" class="doc-body">${bodyHtml}</div>
    ${navigation}`;
  syncArticleNext();

  for (const img of articleEl.querySelectorAll("img.reader-img")) {
    img.addEventListener("error", () => {
      img.classList.add("broken");
      if (img.matches(".inline-image, .cell-image")) {
        const missing = document.createElement("span");
        missing.className = "image-missing";
        missing.dataset.utf16Len = "1";
        missing.textContent = img.alt ? `[${img.alt}]` : "[Image unavailable]";
        img.replaceWith(missing);
      }
    }, { once: true });
  }

  if (preserveScrollTop === null) {
    state.lastSentBlock = null;
    state.lastSentOffset = 0;
    state.restoredPoint = null;
  }
  if (preserveScrollTop !== null) {
    scroller.scrollTop = preserveScrollTop;
    if (savedBlock) {
      const fallback = projection?.fallback.get(savedBlock.id);
      const target = readerBlock(fallback || savedBlock.id);
      if (target) {
        const top = relativeReaderTop(scroller, target.getBoundingClientRect());
        scroller.scrollTop += top - (fallback ? 8 : savedBlock.top);
      }
    }
    state.lastReaderScrollTop = scroller.scrollTop;
  } else if (state.landAtEndId === item.id) {
    state.landAtEndId = null;
    scroller.scrollTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    state.lastReaderScrollTop = scroller.scrollTop;
    state.lastScrollTopChangeAt = 0;
  } else {
    const pageBlock = isPdf && b.resume?.page != null && b.document?.pages?.[b.resume.page];
    restoreResumePosition(pageBlock ? { block_id: pageBlock, offset: 0 } : b.resume, projection?.fallback);
  }

  if (shouldTurnPage) {
    runIncomingPageTurn(scroller, arrival, offset);
  }
}

function readerBlock(id) {
  return $("doc-body")?.querySelector(`[data-block-id="${CSS.escape(id)}"]`);
}

function holdReaderBlock(scroller) {
  const blocks = $("doc-body")?.querySelectorAll(".doc-block[data-block-id]");
  if (!blocks?.length) return null;
  const y = scroller.getBoundingClientRect().top;
  const block = firstVisibleBlock(blocks, y + 12);
  return { id: block.dataset.blockId, top: relativeReaderTop(scroller, block.getBoundingClientRect()) };
}

// The pane scales while the list slides away. DOM rects include that
// transform, whereas scrollTop always measures unscaled CSS pixels.
function relativeReaderTop(scroller, targetRect) {
  const rect = scroller.getBoundingClientRect();
  const scale = scroller.offsetHeight ? rect.height / scroller.offsetHeight : 1;
  return (targetRect.top - rect.top) / (scale || 1);
}

function changeThread(control) {
  const { thread, reader } = state;
  const action = control.dataset.threadAction;
  const id = control.closest(".reply-header")?.dataset.blockId;
  if (id) {
    if (!thread.collapsed.delete(id)) thread.collapsed.add(id);
  } else if (action === "op") {
    thread.opOnly = !thread.opOnly;
  } else {
    thread.collapsed.clear();
    if (action !== "expand") {
      thread.collapsed = collapsedReplies(reader.document.blocks, thread.opOnly, action === "nested");
    }
  }
  renderReader({ preserveScroll: true });
  const next = id ? readerBlock(id)?.querySelector(".reply-toggle") :
    $("doc-body").querySelector(`[data-thread-action="${action}"]`);
  next?.focus({ preventScroll: true });
}

function restoreResumePosition(resume, fallback) {
  const scroller = $("reader-scroll");
  if (!resume || !resume.block_id) {
    scroller.scrollTop = 0;
    state.lastReaderScrollTop = 0;
    state.lastScrollTopChangeAt = 0;
    return;
  }
  const parent = fallback?.get(resume.block_id);
  const blockEl = readerBlock(parent || resume.block_id);
  if (!blockEl) {
    scroller.scrollTop = 0;
    state.lastReaderScrollTop = 0;
    state.lastScrollTopChangeAt = 0;
    return;
  }
  // Keep the exact logical target until the reader moves. The preceding
  // line is often still visible in the 20px of context above this one.
  if (!parent) state.restoredPoint = { block_id: resume.block_id, offset: resume.offset || 0 };
  const point = parent || blockEl.matches(".reply-header, .doc-table, .doc-image") ||
    (scroller.dataset.readingMode === "translation" && blockEl.classList.contains("has-translation")) ? null :
    domPointFromUtf16Offset(blockEl, resume.offset || 0);
  if (point && point.node) {
    try {
      const range = document.createRange();
      if (point.element) {
        range.selectNode(point.element);
      } else {
        const maxOff = (point.node.nodeValue || "").length;
        const off = Math.min(point.offset, maxOff);
        range.setStart(point.node, off);
        range.setEnd(point.node, Math.min(maxOff, off + 1));
      }
      const rect = range.getBoundingClientRect();
      if (rect.height > 0 || rect.top !== 0) {
        scroller.scrollTop += relativeReaderTop(scroller, rect) - 24;
        state.lastReaderScrollTop = scroller.scrollTop;
        state.lastScrollTopChangeAt = 0;
        return;
      }
    } catch (_) {}
  }
  scroller.scrollTop += relativeReaderTop(scroller, blockEl.getBoundingClientRect()) - 20;
  state.lastReaderScrollTop = scroller.scrollTop;
  state.lastScrollTopChangeAt = 0;
}

/* ---------- Scroll Progress & Locator Sync ---------- */

// Native PDF plugins own their internal scroll position. Eddy's page
// controls use the PDF page fragment and report the same page in text mode.
function displayPdfPage(page, userAction = false) {
  const b = state.reader;
  const pos = pdfPosition(b.document, page);
  $("pdf-pages").hidden = !pos || pos.page_count === 1;
  if (pos) {
    $("pdf-prev").disabled = page === 0;
    $("pdf-next").disabled = pos.at_end;
    $("pdf-page-label").textContent = `Page ${page + 1} of ${pos.page_count}`;
  }
  const frame = $("pdf-frame");
  const src = "/api/items/" + encodeURIComponent(b.item.id) + "/file" + (pos ? "#page=" + (page + 1) : "");
  if (frame.getAttribute("src") !== src) frame.setAttribute("src", src);
  if (userAction && pos) {
    state.progressLocked = false;
    recordProgress(pos, true).catch(handleError);
  }
}

function checkInitialProgress() {
  const b = state.reader;
  if (!b || itemReadingState(b.item) === "read" || state.progressLocked) return;
  const request = state.readerRequest;
  const body = $("doc-body");
  const check = () => {
    if (state.readerRequest !== request || state.reader !== b ||
        state.progressLocked || state.fullTextRequest !== null || state.activeItemId !== b.item.id ||
        (state.tier === "narrowest" && state.place !== "reader")) return;
    if (b.item.format === "pdf" && state.pdfMode === "pdf") {
      const pos = pdfPosition(b.document, b.resume?.page ?? 0);
      if (pos?.at_end) recordProgress(pos, true).catch(handleError);
      return;
    }
    if ($("doc-body") !== body || !body || $("reader-scroll").scrollTop > 0) return;
    const pos = measureCurrentReadingPosition();
    if (!pos?.at_end) return;
    // A pending image without dimensions can turn a short post into a long one.
    const pending = [...body.querySelectorAll("img")].filter(img => !img.complete);
    if (pending.length) {
      for (const img of pending) {
        img.addEventListener("load", checkOnceReady, { once: true });
        img.addEventListener("error", checkOnceReady, { once: true });
      }
      function checkOnceReady() {
        if (pending.every(img => img.complete)) requestAnimationFrame(check);
      }
      return;
    }
    flushProgress(true).catch(handleError);
  };
  requestAnimationFrame(check);
}

function measureCurrentReadingPosition() {
  const b = state.reader;
  if (!b) return null;
  const scroller = $("reader-scroll");
  const body = $("doc-body");
  if (!body || scroller.hidden || !scroller.clientHeight) return null;
  const blocks = body.querySelectorAll(".doc-block[data-block-id]");
  if (blocks.length === 0) return null;

  const sRect = scroller.getBoundingClientRect();
  // Navigation and bottom padding may scroll even with the whole article visible.
  const atEnd = body.getBoundingClientRect().bottom <= sRect.bottom + 1 ||
    scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= 1;

  const filtered = state.thread.opOnly || state.thread.collapsed.size > 0;
  if (b.item.format === "pdf") {
    const blockId = firstVisibleBlock(blocks, sRect.top + 12).dataset.blockId;
    return pdfTextPosition(b.document, blockId, atEnd);
  }
  if (!filtered && state.restoredPoint && Math.abs(scroller.scrollTop - state.lastReaderScrollTop) <= 0.5) {
    return { ...state.restoredPoint, at_end: atEnd };
  }
  const topBlock = firstVisibleBlock(blocks, sRect.top + 12);
  const blockId = topBlock.dataset.blockId;
  if (filtered && (atEnd || blockId === b.document.blocks.at(-1)?.id)) return null;
  let offset = 0;

  const bRect = topBlock.getBoundingClientRect();
  if (bRect.top < sRect.top + 8 && !topBlock.matches(".reply-header, .doc-table, .doc-image") &&
      !(scroller.dataset.readingMode === "translation" && topBlock.classList.contains("has-translation"))) {
    const x = Math.min(bRect.left + 20, sRect.right - 20);
    const y = sRect.top + 16;
    let node = null;
    let charOff = 0;
    if (document.caretPositionFromPoint) {
      const pos = document.caretPositionFromPoint(x, y);
      if (pos) {
        node = pos.offsetNode;
        charOff = pos.offset;
      }
    } else if (document.caretRangeFromPoint) {
      const range = document.caretRangeFromPoint(x, y);
      if (range) {
        node = range.startContainer;
        charOff = range.startOffset;
      }
    }
    if (node && topBlock.contains(node)) {
      offset = utf16OffsetFromDomPoint(topBlock, node, charOff);
    }
  }

  return { block_id: blockId, offset, at_end: atEnd };
}

function scheduleProgressReport() {
  clearTimeout(state.progressTimer);
  state.progressTimer = setTimeout(() => {
    flushProgress(false).catch(() => {});
  }, 900);
}

async function flushProgress(force = false, keepalive = false) {
  clearTimeout(state.progressTimer);
  const b = state.reader;
  if (!b || state.progressLocked || state.fullTextRequest !== null) return;
  // Merely displaying a remote position must not overwrite the browser's
  // own last stop. Explicitly going back clears the remote prompt first.
  if (state.remoteResume && state.restoredPoint &&
      Math.abs($("reader-scroll").scrollTop - state.lastReaderScrollTop) <= 0.5) return;
  const pos = measureCurrentReadingPosition();
  if (!pos) return;
  const key = pos.block_id ?? `page:${pos.page}`;
  if (!force && key === state.lastSentBlock && pos.offset === state.lastSentOffset && !pos.at_end) return;
  state.lastSentBlock = key;
  state.lastSentOffset = pos.offset;
  return recordProgress(pos, force, keepalive);
}

async function recordProgress(pos, force, keepalive = false) {
  const b = state.reader;
  const generation = sessionGeneration;
  if (!b || !state.session || state.activeItemId !== b.item.id || state.progressLocked ||
      !sessionCurrent(generation)) return;
  const scroller = $("reader-scroll");
  const maxScroll = Math.max(1, scroller.scrollHeight - scroller.clientHeight);
  const progression = pos.at_end ? 1 : pos.page_count ? pos.page / pos.page_count :
    Math.max(0, Math.min(1, scroller.scrollTop / maxScroll));
  // A layout change or closing a reader at the top is not an unread reset.
  // An explicit PDF page turn can still move the locator back to page zero.
  if (!progression && (pos.page == null || itemReadingState(b.item) === "unread")) return;
  const id = b.item.id;
  const op = progressOp(b, pos, force, progression);
  applyLocalChanges([op]);
  state.progressWrites.delete(id);
  if (state.isOffline || state.pendingOpsCount) return queueChange(op);

  // Keep the display responsive. A later unread/reset or progress write
  // invalidates this request even if it returns after a page turn.
  state.progressWrites.set(id, op);
  applyOpAcrossCaches(op).catch(storageError);
  const current = () => sessionCurrent(generation) && state.progressWrites.get(id) === op;
  try {
    const updated = await saveProgress(id, op.payload, keepalive);
    if (!current() || !updated?.reading_state ||
        (state.reader?.item.id === id && !sameReaderVersion(state.reader, b))) return;
    const expected = applyOpToItem(b.item, op);
    if (expected.reading_state === updated.reading_state && expected.progress === updated.progress) return;
    const confirmed = { ...op, result: updated };
    applyLocalChanges([confirmed]);
    applyOpAcrossCaches(confirmed).catch(storageError);
  } catch (err) {
    if (!current()) return;
    if (isNetworkError(err)) return await queueChange(op);
    else handleError(err);
  } finally {
    if (current()) state.progressWrites.delete(id);
  }
}

function lockUnreadProgress(id) {
  state.progressWrites.delete(id);
  if (state.reader?.item.id !== id) return;
  clearTimeout(state.progressTimer);
  state.progressLocked = true;
  state.scrollIntentUntil = 0;
  state.lastSentBlock = null;
  state.lastReaderScrollTop = $("reader-scroll").scrollTop;
}

/* ---------- Item Mutations ---------- */

// CollectionEntryDto aggregates chapter counts and progress. Mirror
// series_info so the shelf also reflects an offline chapter change.
function updateBookProgress(book, chapters, byId) {
  const unfinished = ch => itemReadingState(ch) !== "read";
  book.finished = chapters.filter(ch => !unfinished(ch)).length;
  const partial = chapters.reduce((sum, ch) =>
    itemReadingState(ch) === "reading" ? sum + ch.progress : sum, 0);
  book.progress = (book.finished + partial) / chapters.length;
  book.reading_state = book.finished === chapters.length ? "read" : book.progress > 0 ? "reading" : "unread";
  const index = chapters.findIndex(ch => byId.has(ch.id));
  const change = byId.get(chapters[index].id);
  if (book.reading_state === "unread") book.last_read_at = null;
  else if (change.type === "progress") book.last_read_at = change.createdAt;
  const next = chapters.slice(index).find(unfinished) || chapters.find(unfinished) || chapters[index];
  book.next_item_id = next.id;
}

// Apply each transition once to the counters, even if the same item is
// visible in the list, the open reader, a shelf and a table of contents.
function applyLocalChanges(ops, series = state.reader?.series) {
  const byId = new Map(ops.map(op => [op.itemId, op]));
  const items = new Map(state.items.map(item => [item.id, item]));
  const chapters = new Map(series?.chapters.map(ch => [ch.id, ch]));
  const entries = new Map(state.collection.map(entry => [entry.id, entry]));
  const active = state.reader?.item;
  let badgesChanged = false;
  let collectionChanged = false;
  const filter = !state.searchQuery && !isCollectionSelection() && readingFilter(state.selection, state.listFilter);
  const continuing = !state.searchQuery && state.selection.smart === "continue";
  for (const op of ops) {
    const id = op.itemId;
    const row = items.get(id);
    const chapter = chapters.get(id);
    const entry = entries.get(id);
    const item = (active?.id === id && active) || chapter || row || entry;
    if (!item) continue;
    const before = itemReadingState(item);
    const next = applyOpToItem(item, op);
    const after = itemReadingState(next);
    if (before !== after) {
      const feed = state.feeds.find(f => f.id === item.feed_id);
      if (feed) {
        feed.unread = Math.max(0, (feed.unread || 0) + Number(after === "unread") - Number(before === "unread"));
      }
      state.continueCount = Math.max(0, state.continueCount + Number(after === "reading") - Number(before === "reading"));
      badgesChanged = true;
    }
    if (row) {
      Object.assign(row, applyOpToItem(row, op));
      if ((filter === "unread" && after !== "unread") || (continuing && after === "read")) {
        state.readHere.set(id, row);
      } else {
        state.readHere.delete(id);
      }
    }
    if (op.mark === "star" || op.mark === "unstar") continue;
    if (entry && !entry.series_id) {
      Object.assign(entry, {
        reading_state: after, finished: Number(after === "read"),
        progress: next.progress, last_read_at: next.last_read_at,
      });
      collectionChanged = true;
    }
  }
  const affectsSeries = series && ops.some(op => chapters.has(op.itemId) &&
    op.mark !== "star" && op.mark !== "unstar");
  if (state.reader && (byId.has(active.id) || (affectsSeries && state.reader.series?.id === series.id))) {
    state.reader = applyOpsToBundle(state.reader, byId);
    if (byId.get(active.id)?.mark === "unread") {
      state.restoredPoint = null;
      setRemoteResume(null);
      if (active.format === "pdf" && state.pdfMode === "pdf") displayPdfPage(0);
    }
    syncReaderStatusButtons();
  }
  if (affectsSeries) {
    const shown = state.reader?.series?.id === series.id;
    const updated = shown ? state.reader.series.chapters :
      series.chapters.map(ch => applyOpToItem(ch, byId.get(ch.id)));
    if (shown) {
      const rows = $("toc-list").children;
      updated.forEach((ch, index) => {
        if (!byId.has(ch.id)) return;
        const marker = rows[index]?.querySelector(".toc-check");
        if (marker) marker.innerHTML = readingIndicator(ch);
      });
    }
    const book = entries.get(series.id);
    if (book) {
      updateBookProgress(book, updated, byId);
      collectionChanged = true;
    }
  }
  if (badgesChanged) renderSidebar();
  if (badgesChanged || collectionChanged) cacheNavigation();
  if (state.searchQuery || !isCollectionSelection()) {
    if (filter === "reading") {
      state.items = state.items.filter(item => itemReadingState(item) === "reading" || state.readHere.has(item.id));
      state.total = Math.max(state.items.length, state.total - (items.size - state.items.length));
    }
    if (!state.searchQuery && !state.isOffline) $("list-note").textContent = articleListNote();
    renderItemList();
  } else if (collectionChanged) {
    renderCollectionList(currentCollectionView());
  }
}

async function markItemState(id, mark, series = null) {
  const generation = sessionGeneration;
  const ids = series ? series.chapters.map(ch => ch.id) : [id];
  const ops = ids.map(itemId => ({ type: "mark", itemId, mark, createdAt: Date.now() }));
  const previous = state.reader;
  const wasLocked = state.progressLocked;
  for (const itemId of ids) {
    if (mark === "unread") lockUnreadProgress(itemId);
    if (mark === "read") {
      state.progressWrites.delete(itemId);
      if (previous?.item.id === itemId) state.progressLocked = false;
    }
  }
  applyLocalChanges(ops, series || state.reader?.series);
  const optimistic = state.reader;
  if (state.isOffline || state.pendingOpsCount) return queueChange(ops);
  try {
    await rpc("items.mark", { ids, mark });
    if (!sessionCurrent(generation)) return;
    applyOpAcrossCaches(ops).catch(storageError);
    loadNavigation().catch(() => {});
  } catch (err) {
    if (!sessionCurrent(generation)) return;
    if (isNetworkError(err)) return queueChange(ops);
    if (previous && state.reader === optimistic && previous !== optimistic) {
      state.reader = previous;
      state.progressLocked = wasLocked;
      renderReader({ preserveScroll: true });
    }
    for (const itemId of ids) state.readHere.delete(itemId);
    loadNavigation().catch(() => {});
    loadList(true, { retainPages: true }).catch(() => {});
    throw err;
  }
}

function applyActiveFeedRule(feedId) {
  if (state.reader?.item.feed_id !== feedId || state.feedFullText[feedId]?.effective === "never") return;
  updateFullText(true).catch(handleError);
}

function toggleFullText() {
  return updateFullText(false);
}

async function updateFullText(automatic) {
  const b = state.reader;
  if (!b || state.activeItemId !== b.item.id || state.fullTextRequest !== null) return;
  const request = state.readerRequest;
  state.fullTextRequest = request;
  const btn = $("btn-fulltext");
  const nextOn = b.origin !== "extracted";
  btn.disabled = true;
  const empty = $("doc-body")?.querySelector(".empty-state div");
  if (empty) empty.textContent = "Loading full text…";
  try {
    const cached = await loadReaderCache(b.item.id).catch(storageError);
    if (state.readerRequest !== request) return;
    const updated = automatic
      ? await applyFullTextRule(b.item.id)
      : await setFullText(b.item.id, nextOn);
    if (state.readerRequest !== request || state.activeItemId !== b.item.id) return;
    if (!sameReaderVersion(updated, b) || (!b.document?.blocks?.length && updated.document?.blocks?.length)) {
      if (state.translatingItemId === b.item.id) cancelActiveTranslation({ quiet: true, leave: true });
      state.translationStopped = false;
      if (!updated.summary) state.showSummary = false;
      if (!sameReaderVersion(state.reader, updated)) {
        state.thread = newThread();
        setRemoteResume(null);
      }
      state.reader = updated;
      restoreTranslation(updated);
      saveReaderCache(b.item.id, updated, { expectedRevision: cached?.revision ?? null }).then(row => {
        if (row && state.readerRequest === request) state.cachedReaderIds.add(b.item.id);
      }).catch(storageError);
      const images = extractBundleImageUrls(updated);
      if (images.length) cacheMediaUrls(images, { concurrency: 3, signal: sessionSignal() }).catch(() => {});
      renderReader();
      if (!automatic) applyReaderAI(updated);
    }
    if (!automatic) toast(nextOn ? "Loaded full text." : "Switched to feed version.");
    else if (updated.full_text_failed && state.feedFullText[b.item.feed_id]?.effective === "always") {
      toast("Couldn’t load the full article. Use Full Text to retry.");
    }
  } catch (err) {
    if (state.readerRequest === request) handleError(err);
  } finally {
    if (state.fullTextRequest === request) {
      state.fullTextRequest = null;
      btn.disabled = false;
      checkInitialProgress();
      if (empty?.isConnected) empty.textContent = "No article text available. Use Full Text to retry.";
    }
  }
}

async function deleteActiveItem() {
  const b = state.reader;
  if (!b || b.item.kind === "feed") return;
  const targetId = b.series ? b.series.id : b.item.id;
  const label = b.series ? `series "${b.series.title}"` : `"${b.item.title}"`;
  const res = await showDialog({
    title: "Delete from Collection",
    message: `Delete ${label} from your Collection? This cannot be undone.`,
    confirmLabel: "Delete",
    danger: true,
  });
  if (!res.confirmed) return;
  try {
    await rpc("items.delete", { ids: [targetId] });
    closeActiveItem();
    await Promise.all([loadNavigation(), loadList(true)]);
    toast("Deleted from Collection.");
  } catch (err) {
    handleError(err);
  }
}

async function setTagOnActive(name, on) {
  const b = state.reader;
  if (!b || !name.trim()) return;
  try {
    const res = await rpc("items.tag", {
      id: b.item.id,
      names: [name.trim()],
      on,
    });
    if (state.reader?.item.id === b.item.id) {
      state.reader.item.tags = res.tags || [];
      renderReader({ preserveScroll: true });
      renderTagsPopover();
    }
    loadNavigation().catch(() => {});
  } catch (err) {
    handleError(err);
  }
}

/* ---------- Edge Pull Visual Feedback ---------- */

function vibrateBriefly(milliseconds) {
  try {
    navigator.vibrate?.(milliseconds);
  } catch (_) {
    // A browser or device policy can also disable feedback at runtime.
  }
}

function showEdgePull(direction, progress, { armed, holding = false, cancelled = false, fillProgress = progress }) {
  if (state.pageTurn || state.springTimer) {
    cancelPageTurn();
  }
  const scroller = $("reader-scroll");
  const ind = $("edge-indicator");
  const fill = $("edge-indicator-fill");
  const label = $("edge-indicator-label");

  const travel = edgePullTravel(progress);
  const shift = direction === "next" ? -travel : travel;
  state.edgePullShift = shift;
  scroller.style.transform = `translate3d(0, ${shift.toFixed(1)}px, 0)`;

  // Only the two transforms need to change on every drag frame.
  fill.style.transform = `scaleX(${Math.min(1, fillProgress)})`;
  const phase = cancelled ? "cancelled" : armed ? "armed" : holding ? "holding" : "pulling";
  if (
    !ind.hidden &&
    ind.classList.contains("is-top") === (direction === "previous") &&
    (fill.hidden || ind.dataset.phase === phase)
  ) return;

  const neighbors = getReaderNeighbors();
  if (!neighbors) return;
  const target = direction === "previous" ? neighbors.prev : neighbors.next;
  ind.dataset.target = target?.id || "";
  scroller.classList.remove("is-springing", "is-committing");
  scroller.classList.add("is-pulling");
  ind.hidden = false;
  ind.classList.toggle("is-top", direction === "previous");
  ind.classList.toggle("is-bottom", direction === "next");
  ind.classList.toggle("is-armed", Boolean(target && armed));
  ind.dataset.phase = phase;
  $("edge-icon-up").toggleAttribute("hidden", direction !== "previous");
  $("edge-icon-down").toggleAttribute("hidden", direction !== "next");

  fill.hidden = !target;
  if (target && cancelled) {
    label.textContent = "Cancelled";
  } else if (target) {
    const cue = armed ? "Release to open" : holding ? "Hold to open" : direction === "previous" ? "Previous" : "Next";
    label.textContent = `${cue} · ${target.source} · ${target.title}`;
  } else {
    label.textContent =
      direction === "previous" ? neighbors.prevEndLabel : neighbors.nextEndLabel;
  }
}

function endEdgePull(direction, committed) {
  const scroller = $("reader-scroll");
  const ind = $("edge-indicator");
  ind.hidden = true;

  const neighbors = getReaderNeighbors();
  const target = neighbors
    ? direction === "previous"
      ? neighbors.prev
      : neighbors.next
    : null;

  if (!committed || !target || ind.dataset.target !== target.id) {
    springBackReaderScroll();
    return;
  }

  const glide = state.edgePullShift + (direction === "next" ? -44 : 44);
  state.edgePullShift = 0;
  scroller.classList.remove("is-springing");
  scroller.classList.add("is-committing");
  scroller.style.transform = `translate3d(0, ${glide.toFixed(1)}px, 0)`;

  openItem(target.id, {
    arrival: direction === "next" ? "below" : "above",
    entryId: target.entryId,
    landAtEnd: target.atEnd,
  });
}

/* ---------- Trackpad Wheel & Touch Gestures ---------- */

function hasModalOpen() {
  return (
    !$("add-modal").hidden ||
    isSettingsOpen() ||
    !$("search-modal").hidden ||
    !$("dialog-modal").hidden ||
    !$("lightbox").hidden ||
    !$("popover-backdrop").hidden ||
    !$("context-menu").hidden
  );
}

function canScrollHorizontallyAt(target, deltaX) {
  let el = target;
  while (el && el !== $("workspace")) {
    if (
      el.scrollWidth > el.clientWidth + 2 &&
      (el.tagName === "PRE" ||
        el.classList?.contains("table-wrap") ||
        el.classList?.contains("doc-math"))
    ) {
      if (deltaX > 0 && el.scrollLeft + el.clientWidth < el.scrollWidth - 2) {
        return true;
      }
      if (deltaX < 0 && el.scrollLeft > 2) {
        return true;
      }
    }
    el = el.parentElement;
  }
  return false;
}

function commitSwipeTarget(target) {
  state.drag = null;
  if (target.kind === "wide-sidebar") {
    state.sidebarOpen = target.sidebarOpen;
    localStorage.setItem("eddy.web.sidebarOpen", String(state.sidebarOpen));
    applyLayout();
  } else if (target.kind === "place") {
    go(target.place);
  }
}

function setupGestures() {
  const ws = $("workspace");

  const wheelTracker = createWheelTracker({
    getSwipeTarget(fingers, pointerX) {
      return resolveSwipeTarget(layoutParams(), fingers, pointerX);
    },
    onSwipeMove(target, distance) {
      state.drag = { ...target, distance };
      applyLayout();
    },
    onSwipeEnd(target, committed) {
      if (committed) {
        commitSwipeTarget(target);
      } else {
        state.drag = null;
        applyLayout();
      }
    },
    onPullMove({ direction, progress, armed }) {
      showEdgePull(direction, progress, { armed });
    },
    onPullEnd(direction, committed) {
      endEdgePull(direction, committed);
    },
  });
  state.cancelActiveGesture = () => {
    clearTimeout(state.wheelIdleTimer);
    wheelTracker.cancel();
    finishTouch(true);
  };

  ws.addEventListener(
    "wheel",
    (e) => {
      if (hasModalOpen() || e.ctrlKey) return;
      if (Math.abs(e.deltaX) > Math.abs(e.deltaY) && canScrollHorizontallyAt(e.target, e.deltaX)) {
        return;
      }
      const now = performance.now();
      const scroller = $("reader-scroll");
      const inReader =
        Boolean(state.reader) &&
        !scroller.hidden &&
        scroller.contains(e.target);
      const atTop = inReader && scroller.scrollTop <= 1;
      const atBottom =
        inReader &&
        scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= 2;
      const settledAtEdge = now - state.lastScrollTopChangeAt >= 260;
      const neighbors = inReader ? getReaderNeighbors() : null;

      const claimed = wheelTracker.onWheel({
        deltaX: e.deltaX,
        deltaY: e.deltaY,
        deltaMode: e.deltaMode,
        ctrlKey: e.ctrlKey,
        now,
        pointerX: e.clientX,
        inReader,
        atTop,
        atBottom,
        settledAtEdge,
        canPullPrev: Boolean(neighbors),
        canPullNext: Boolean(neighbors),
      });

      if (claimed) {
        e.preventDefault();
        clearTimeout(state.wheelIdleTimer);
        state.wheelIdleTimer = setTimeout(() => {
          wheelTracker.onIdle(performance.now());
        }, wheelTracker.idleDelayMs());
      }
    },
    { passive: false }
  );

  // Mobile / iPad single-finger touch gestures
  let touch = null;
  let pullFrame = null;

  function paintPull() {
    pullFrame = null;
    const progress = touch.distance / TOUCH_PULL_THRESHOLD;
    const status = touchPullStatus(touch.pull, touch.distance, performance.now());
    showEdgePull(touch.direction, progress, status);
    if (status.holding) pullFrame = requestAnimationFrame(paintPull);
    if (status.armed && !touch.confirmed && $("edge-indicator").classList.contains("is-armed")) {
      touch.confirmed = true;
      vibrateBriefly(12);
    }
  }

  ws.addEventListener(
    "touchstart",
    (e) => {
      if (hasModalOpen() || e.touches.length !== 1) {
        finishTouch(true);
        return;
      }
      const t = e.touches[0];
      const now = performance.now();
      const scroller = $("reader-scroll");
      const inReader =
        Boolean(state.reader) &&
        !scroller.hidden &&
        scroller.contains(e.target);
      touch = {
        startX: t.clientX,
        startY: t.clientY,
        startTime: now,
        mode: "undecided", // "undecided" | "swipe" | "pull" | "scroll"
        target: null,
        direction: null,
        distance: 0,
        pull: {},
        edges: inReader ? touchReaderEdges(scroller) : null,
        el: e.target,
      };
    },
    { passive: true }
  );

  ws.addEventListener(
    "touchmove",
    (e) => {
      if (!touch || e.touches.length !== 1) return;
      const t = e.touches[0];
      const dx = t.clientX - touch.startX;
      const dy = t.clientY - touch.startY;

      if (touch.mode === "undecided") {
        const direction = resolveTouchPull(touch.edges, dx, dy);
        if (direction && getReaderNeighbors()) {
          // Claim an outward move before WebKit starts native overscroll.
          if (Math.abs(dy) < 4) {
            if (e.cancelable) e.preventDefault();
            return;
          }
          touch.mode = "pull";
          touch.direction = direction;
        } else if (Math.hypot(dx, dy) < 10) {
          return;
        } else if (Math.abs(dx) > 1.45 * Math.abs(dy)) {
          if (canScrollHorizontallyAt(touch.el, -dx)) {
            touch.mode = "scroll";
            return;
          }
          const fingers = dx > 0 ? "right" : "left";
          const target = resolveTouchSwipeTarget(layoutParams(), fingers, touch.startX);
          if (target) {
            touch.mode = "swipe";
            touch.fingers = fingers;
            touch.target = target;
          } else {
            touch.mode = "scroll";
            return;
          }
        } else {
          touch.mode = "scroll";
          return;
        }
      }

      if (touch.mode === "swipe") {
        e.preventDefault();
        const dist = Math.max(0, touch.fingers === "right" ? dx : -dx);
        touch.distance = dist;
        state.drag = { ...touch.target, distance: dist };
        applyLayout();
      } else if (touch.mode === "pull") {
        if (e.cancelable) e.preventDefault();
        touch.distance = Math.max(0, touch.direction === "previous" ? dy : -dy);
        touchPullStatus(touch.pull, touch.distance, performance.now());
        if (pullFrame === null) pullFrame = requestAnimationFrame(paintPull);
      }
    },
    { passive: false }
  );

  function finishTouch(cancelled, finger) {
    if (!touch) return;
    const elapsed = Math.max(1, performance.now() - touch.startTime);
    const velocity = touch.distance / elapsed;
    if (touch.mode === "swipe") {
      const committed =
        !cancelled &&
        (touch.distance >= touch.target.commit || (velocity > 0.45 && touch.distance > 32));
      if (committed) {
        commitSwipeTarget(touch.target);
      } else {
        state.drag = null;
        applyLayout();
      }
    } else if (touch.mode === "pull") {
      cancelAnimationFrame(pullFrame);
      pullFrame = null;
      const dy = finger ? finger.clientY - touch.startY : 0;
      const distance = touch.direction === "previous" ? dy : -dy;
      const committed = !cancelled && touch.confirmed &&
        touchPullStatus(touch.pull, distance, performance.now()).armed;
      endEdgePull(touch.direction, committed);
    }
    touch = null;
  }

  // The layout viewport and the workspace can resize in separate frames
  // on iOS. Also observe the final column container after rotation.
  const resize = () => handleViewportResize(() => finishTouch(true));
  window.addEventListener("resize", resize);
  new ResizeObserver(resize).observe(ws);
  ws.addEventListener("touchend", (e) => finishTouch(false, e.changedTouches[0]), { passive: true });
  ws.addEventListener("touchcancel", () => finishTouch(true), { passive: true });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) finishTouch(true);
  });
}

/* ---------- List Column Resize Handle ---------- */

function setupResizeHandle() {
  const handle = $("list-resize-handle");
  const ws = $("workspace");
  let dragging = null;

  handle.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    handle.setPointerCapture(e.pointerId);
    const scroller = $("reader-scroll");
    dragging = {
      startX: e.clientX, startWidth: state.listWidth,
      request: state.readerRequest,
      restore: state.reader && holdScroll(scroller, $("doc-body")?.querySelectorAll(".doc-block[data-block-id]") ?? [],
        state.readerAtEnd === state.reader.item.id),
    };
    ws.classList.add("is-dragging", "is-resizing");
  });

  handle.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    const next = clampListWidth(dragging.startWidth + (e.clientX - dragging.startX));
    if (next !== state.listWidth) {
      state.listWidth = next;
      applyLayout();
      if (dragging.restore && dragging.request === state.readerRequest) {
        dragging.restore();
        state.lastReaderScrollTop = $("reader-scroll").scrollTop;
      }
    }
  });

  function stopResize(e) {
    if (!dragging) return;
    if (e && handle.hasPointerCapture(e.pointerId)) {
      handle.releasePointerCapture(e.pointerId);
    }
    dragging = null;
    ws.classList.remove("is-dragging", "is-resizing");
    localStorage.setItem("eddy.web.listWidth", String(state.listWidth));
    applyLayout();
  }

  handle.addEventListener("pointerup", stopResize);
  handle.addEventListener("pointercancel", stopResize);
}

/* ---------- Command / Search Palette (Cmd+K or /) ---------- */

function openSearchPalette() {
  closePopovers();
  state.paletteOpen = true;
  $("search-modal").hidden = false;
  const input = $("palette-input");
  input.value = state.searchQuery || "";
  $("palette-pin-btn").hidden = !input.value.trim();
  input.focus();
  input.select();
  runPaletteSearch(input.value.trim());
}

function closeSearchPalette() {
  state.paletteRequest++;
  state.paletteOpen = false;
  $("search-modal").hidden = true;
  clearTimeout(state.paletteTimer);
}

function renderPaletteResults() {
  const box = $("palette-results");
  if (state.paletteItems.length === 0) {
    const q = $("palette-input").value.trim();
    box.innerHTML = `<div class="palette-empty small faint">${
      q
        ? "No matching articles, books, or feeds."
        : "Type to search every article, book, and note on your server."
    }</div>`;
    return;
  }
  let html = "";
  let lastGroup = "";
  state.paletteItems.forEach((entry, idx) => {
    if (entry.group !== lastGroup) {
      html += `<div class="palette-section">${escapeHtml(entry.group)}</div>`;
      lastGroup = entry.group;
    }
    html += `<button type="button" class="palette-row${idx === state.paletteSelected ? " selected" : ""}" data-palette-idx="${idx}">
      <div class="palette-row-title">${escapeHtml(entry.title)}</div>
      ${entry.sub ? `<div class="palette-row-sub">${escapeHtml(entry.sub)}</div>` : ""}
    </button>`;
  });
  box.innerHTML = html;
}

async function runPaletteSearch(query) {
  const request = ++state.paletteRequest;
  const q = query.trim();
  const stale = () => request !== state.paletteRequest || !state.paletteOpen || $("palette-input").value.trim() !== q;
  $("palette-pin-btn").hidden = !q;
  if (!q) {
    state.paletteItems = [];
    state.paletteSelected = 0;
    renderPaletteResults();
    return;
  }

  const lower = q.toLowerCase();
  const quickMatches = [];
  for (const feed of state.feeds) {
    if ((feed.title || "").toLowerCase().includes(lower)) {
      quickMatches.push({
        group: "Subscriptions",
        kind: "feed",
        feed,
        title: feed.title,
        sub: feed.folder ? `${feed.folder} \u00B7 ${feed.unread || 0} unread` : `${feed.unread || 0} unread`,
      });
    }
  }
  for (const coll of state.collection) {
    if (collectionOpenId(coll) && (coll.title || "").toLowerCase().includes(lower)) {
      quickMatches.push({
        group: "Collection",
        kind: "item",
        id: collectionOpenId(coll),
        entryId: coll.id,
        title: coll.title,
        sub: KIND_META[coll.kind]?.singular || coll.kind,
      });
    }
  }

  try {
    if (state.isOffline) throw Object.assign(new Error("Offline"), { isNetworkError: true });
    const res = await rpc("search", { query: q, limit: 30, local: true });
    if (stale()) return;
    const hitItems = (res.hits || []).map((h) => ({
      group: "Full-Text Matches",
      kind: "item",
      id: h.item.id,
      title: h.item.title || "Untitled",
      sub: h.snippet || h.item.feed || hostOf(h.item.url) || "",
    }));
    state.paletteItems = quickMatches.slice(0, 6).concat(hitItems);
    state.paletteSelected = 0;
    renderPaletteResults();
  } catch (err) {
    if (stale()) return;
    if (isNetworkError(err)) {
      setOfflineState(true);
      const cached = await getAllCachedItems();
      if (stale()) return;
      const hitItems = searchCachedItems(q, cached, 30).map((h) => ({
        group: "Cached Offline",
        kind: "item",
        id: h.item.id,
        title: h.item.title || "Untitled",
        sub: h.snippet || h.item.feed || hostOf(h.item.url) || "",
      }));
      state.paletteItems = quickMatches.slice(0, 6).concat(hitItems);
      state.paletteSelected = 0;
      renderPaletteResults();
      return;
    }
    handleError(err);
  }
}

function activatePaletteIndex(idx) {
  const entry = state.paletteItems[idx];
  if (!entry) return;
  closeSearchPalette();
  if (entry.kind === "feed") {
    chooseSelection({ type: "feed", feed: entry.feed.id, title: entry.feed.title });
  } else if (entry.kind === "item") {
    openItem(entry.id, { entryId: entry.entryId, goReader: true });
  }
}

/* ---------- Popovers & Modals ---------- */

const POPOVER_IDS = [
  "more-popover",
  "typography-popover",
  "translate-popover",
  "sort-popover",
  "tags-popover",
];

function closePopovers() {
  for (const id of POPOVER_IDS) {
    $(id).hidden = true;
  }
  closeContextMenu(false);
  $("popover-backdrop").hidden = true;
  $("btn-reader-more").classList.remove("on");
  $("btn-typography").classList.remove("on");
  $("btn-tags").classList.remove("on");
  $("btn-sort-collection").classList.remove("on");
}

function positionPopover(pop, anchor) {
  if (state.tier === "narrowest") {
    $("popover-backdrop").hidden = false;
    pop.style.left = "";
    pop.style.top = "";
    pop.hidden = false;
    return;
  }
  $("popover-backdrop").hidden = true;
  pop.hidden = false;
  const a = anchor.getBoundingClientRect();
  const p = pop.getBoundingClientRect();
  let left = Math.min(window.innerWidth - p.width - 10, Math.max(10, a.right - p.width));
  let top = a.bottom + 6;
  if (top + p.height > window.innerHeight - 10) {
    top = Math.max(10, a.top - p.height - 6);
  }
  pop.style.left = `${Math.round(left)}px`;
  pop.style.top = `${Math.round(top)}px`;
}

function renderMorePopover() {
  const b = state.reader;
  if (!b) return;
  const item = b.item;
  const isPdf = item.format === "pdf" && b.has_raw_file;

  const trGroup = $("more-translate-group");
  trGroup.hidden = false;
  const activeMode = effectiveReaderMode(b);
  for (const btn of $("more-reading-mode").querySelectorAll("[data-reading-mode]")) {
    btn.classList.toggle("active", btn.dataset.readingMode === activeMode);
  }

  $("more-summary-badge").textContent =
    state.summarizingItemId === item.id
      ? "Generating\u2026"
      : state.showSummary
        ? "On"
        : b.summary
          ? "Available"
          : state.ai?.summary_configured
            ? "Generate"
            : "Set up";

  const canFullText = item.kind === "feed" && Boolean(item.url);
  $("more-fulltext").hidden = !canFullText;
  if (canFullText) {
    $("more-fulltext-badge").textContent = b.origin === "extracted" ? "Extracted" : "Feed";
  }

  const tagCount = item.tags?.length || 0;
  $("more-tags-badge").textContent = tagCount > 0 ? String(tagCount) : "";

  const offlineLabel = $("more-offline-label");
  const offlineBadge = $("more-offline-badge");
  if (offlineLabel && offlineBadge) {
    if (b.series) {
      const chs = b.series.chapters || [];
      const cachedCount = chs.filter((c) => state.cachedReaderIds.has(c.id)).length;
      offlineLabel.textContent = "Save All Chapters Offline";
      offlineBadge.textContent =
        chs.length > 0 && cachedCount === chs.length
          ? "Saved"
          : cachedCount > 0
            ? `${cachedCount}/${chs.length}`
            : "";
    } else {
      const pinned = state.pinnedReaderIds.has(item.id);
      const cached = state.cachedReaderIds.has(item.id);
      offlineLabel.textContent = pinned ? "Refresh Offline Copy" : "Save Offline";
      offlineBadge.textContent = pinned ? "Saved" : cached ? "Cached" : "";
    }
  }

  const dlPdf = $("more-download-pdf");
  dlPdf.hidden = !isPdf;
  if (isPdf) {
    dlPdf.href = "/api/items/" + encodeURIComponent(item.id) + "/file";
  }

  setOriginalLink($("more-original"), item.url);

  $("more-delete").hidden = item.kind === "feed";
}

function renderTagsPopover() {
  const b = state.reader;
  if (!b) return;
  const activeSet = new Set(b.item.tags || []);
  const allNames = [...new Set([...state.tags.map((t) => t.name), ...activeSet])].sort();
  $("tags-popover-list").innerHTML = allNames.length
    ? allNames
        .map(
          (name) => `<label class="row small">
            <input type="checkbox" data-tag-toggle="${escapeAttr(name)}"${activeSet.has(name) ? " checked" : ""}>
            <span>${escapeHtml(name)}</span>
          </label>`
        )
        .join("")
    : `<div class="small faint">No tags yet.</div>`;
}

function openAddModal(tab = "url") {
  closePopovers();
  $("add-modal-error").textContent = "";
  $("series-preview").hidden = true;
  $("add-modal").hidden = false;
  switchAddTab(tab);
}

function switchAddTab(tab) {
  for (const b of $("add-tabs").querySelectorAll("button")) {
    b.classList.toggle("active", b.dataset.tab === tab);
  }
  for (const form of $("add-modal").querySelectorAll("form[data-pane]")) {
    form.hidden = form.dataset.pane !== tab;
  }
  $("add-modal-error").textContent = "";
}

/* ---------- Settings drawer ---------- */

function switchAiTab(tab) {
  state.aiTab = tab;
  for (const b of $("ai-tabs").querySelectorAll("[data-ai-tab]")) {
    setActiveButton(b, b.dataset.aiTab === tab);
    $(`ai-pane-${b.dataset.aiTab}`).hidden = b.dataset.aiTab !== tab;
  }
  const isAiTab = tab === "ai";
  $("ai-modal-cancel").hidden = !isAiTab;
  $("ai-modal-save").hidden = !isAiTab;
  $("ai-modal-done").hidden = isAiTab;
  $("ai-modal-error").hidden = !isAiTab;
}

function switchAiRole(role) {
  for (const b of $("ai-roles").querySelectorAll("[data-ai-role]")) {
    setActiveButton(b, b.dataset.aiRole === role);
    $(`ai-pane-${b.dataset.aiRole}`).hidden = b.dataset.aiRole !== role;
  }
  $("ai-pane-ai").scrollTop = 0;
}

function setAiProto(role, proto) {
  const valid = ["auto", "open_ai", "gemini"].includes(proto) ? proto : "auto";
  if (role === "summary") state.aiSumProto = valid;
  else state.aiTrProto = valid;
  const bar = $(role === "summary" ? "ai-sum-proto" : "ai-tr-proto");
  for (const button of bar.querySelectorAll("[data-proto]")) {
    setActiveButton(button, button.dataset.proto === valid);
  }
}

function syncAiShareState() {
  const shared = $("ai-share-provider").checked;
  $("ai-sum-shared-note").hidden = !shared;
  $("ai-sum-provider-fields").hidden = shared;
  $("ai-sum-provider-fields").disabled = shared;
}

function setAiLanguage(prefix, value) {
  const { select, custom } = aiLanguageSelection(value);
  $(`ai-${prefix}-lang`).value = select;
  $(`ai-${prefix}-custom`).value = custom;
  $(`ai-${prefix}-custom`).hidden = select !== AI_LANGUAGE_OTHER;
}

function readAiLanguages() {
  const target = resolveAiLanguage($("ai-tr-lang").value, $("ai-tr-custom").value);
  const summary = resolveAiLanguage($("ai-sum-lang").value, $("ai-sum-custom").value, target);
  return { target, summary };
}

function syncAiLimit(prefix) {
  const enabled = $(`ai-${prefix}-limited`).checked;
  const limit = $(`ai-${prefix}-limit`);
  limit.disabled = !enabled;
  $(`ai-${prefix}-limit-fields`).hidden = !enabled;
  const usage = $(`ai-${prefix}-usage`);
  usage.textContent = `Used today: ${usage.dataset.used} / ${limit.value || "…"}`;
}

function setAiLimit(prefix, limit, used) {
  $(`ai-${prefix}-limited`).checked = limit != null;
  $(`ai-${prefix}-limit`).value = String(limit ?? 100);
  $(`ai-${prefix}-usage`).dataset.used = used ?? 0;
  syncAiLimit(prefix);
}

function readAiLimit(prefix) {
  const input = $(`ai-${prefix}-limit`);
  return input.disabled ? null : input.valueAsNumber;
}

// Preserve server order even though the editors group rows by role.
const aiRuleRows = new Set();

function addAiRule({ action, scope = { type: "all" }, min_chars = 2000, only_foreign = false }) {
  const row = $("ai-rule-template").content.firstElementChild.cloneNode(true);
  const translation = action === "translate";
  const select = row.querySelector(".rule-scope");
  for (const { label, scope: value } of aiRuleScopes(state.feeds, state.folders, scope)) {
    const selected = value.type === scope.type && value.name === scope.name && value.id === scope.id;
    select.add(new Option(label, JSON.stringify(value), false, selected));
  }
  row.querySelector(".rule-min").value = String(min_chars);
  row.querySelector(".rule-action").hidden = translation;
  if (!translation) row.querySelector(".rule-action select").value = action;
  row.querySelector(".rule-foreign").hidden = !translation;
  row.querySelector(".rule-foreign input").checked = only_foreign;
  row.querySelector("button").addEventListener("click", () => {
    aiRuleRows.delete(row);
    row.remove();
  });
  aiRuleRows.add(row);
  $(translation ? "ai-tr-rules" : "ai-sum-rules").append(row);
  return row;
}

function readAiRules() {
  return Array.from(aiRuleRows, row => ({
    scope: JSON.parse(row.querySelector(".rule-scope").value),
    action: row.querySelector(".rule-action").hidden ? "translate" : row.querySelector(".rule-action select").value,
    min_chars: row.querySelector(".rule-min").valueAsNumber,
    only_foreign: row.querySelector(".rule-foreign input").checked,
  }));
}

function wireAiFields() {
  for (const prefix of ["tr", "sum"]) {
    const select = $(`ai-${prefix}-lang`);
    for (const language of AI_LANGUAGE_PRESETS) select.add(new Option(language, language));
    select.add(new Option("Other…", AI_LANGUAGE_OTHER));
    select.addEventListener("change", () => {
      $(`ai-${prefix}-custom`).hidden = select.value !== AI_LANGUAGE_OTHER;
    });
    $(`ai-${prefix}-limited`).addEventListener("change", () => syncAiLimit(prefix));
    $(`ai-${prefix}-limit`).addEventListener("input", () => syncAiLimit(prefix));
    $(`ai-${prefix}-add`).addEventListener("click", () => {
      const row = addAiRule({ action: prefix === "tr" ? "translate" : "summarize" });
      row.scrollIntoView({ block: "nearest" });
      row.querySelector(".rule-scope").focus();
    });
  }
}

function populateAiForm(ai) {
  const s = ai?.settings || {};
  const tr = s.translation_provider || null;
  const sum = s.summary_provider || null;

  state.aiTrRemoveKey = false;
  state.aiSumRemoveKey = false;

  setAiProto("translation", tr?.protocol || "auto");
  $("ai-tr-url").value = tr?.base_url || "";
  $("ai-tr-model").value = tr?.model || "";
  $("ai-tr-key").value = "";
  $("ai-tr-key").placeholder = ai?.has_translation_key
    ? "Saved on server (enter new key to replace)"
    : "sk-\u2026";
  $("ai-tr-remove-key").hidden = !ai?.has_translation_key;
  setAiLanguage("tr", s.target_language);
  setAiLimit("tr", s.translation_daily_limit, ai?.translation_usage_today);
  const maxConcurrency = ai?.max_concurrency_limit || 8;
  $("ai-tr-conc").max = $("ai-sum-conc").max = String(maxConcurrency);
  const trConc = clampNum(tr?.max_concurrency || 2, 1, maxConcurrency, 2);
  $("ai-tr-conc").value = String(trConc);
  $("ai-tr-conc-val").textContent = String(trConc);
  $("ai-tr-glossary").value = s.glossary || "";
  $("ai-tr-sync").checked = s.sync_translations !== false;

  setAiProto("summary", sum?.protocol || tr?.protocol || "auto");
  $("ai-sum-url").value = sum?.base_url || "";
  $("ai-sum-model").value = sum?.model || "";
  $("ai-sum-key").value = "";
  $("ai-sum-key").placeholder = ai?.has_summary_key
    ? "Saved on server (enter new key to replace)"
    : "sk-\u2026";
  $("ai-sum-remove-key").hidden = !ai?.has_summary_key;
  const sumConc = clampNum(sum?.max_concurrency || 1, 1, maxConcurrency, 1);
  $("ai-sum-conc").value = String(sumConc);
  $("ai-sum-conc-val").textContent = String(sumConc);
  setAiLanguage("sum", s.summary_language || s.target_language);
  setAiLimit("sum", s.summary_daily_limit, ai?.summary_usage_today);
  $("ai-sum-sync").checked = s.sync_summaries !== false;

  $("ai-tr-rules").replaceChildren();
  $("ai-sum-rules").replaceChildren();
  aiRuleRows.clear();
  for (const rule of s.rules || []) addAiRule(rule);

  $("ai-share-provider").checked = ai?.share_translation_key === true;
  syncAiShareState();

  $("ai-tr-test-note").textContent = "";
  $("ai-sum-test-note").textContent = "";
  $("ai-modal-error").textContent = "";
}

function isSettingsOpen() {
  return Boolean($("ai-modal")?.classList.contains("is-open"));
}

let aiFormRequest = 0;

function closeAiModal(opts = {}) {
  const layer = $("ai-modal");
  if (!layer || !layer.classList.contains("is-open")) return;
  aiFormRequest++;
  $("ai-tr-key").value = "";
  $("ai-sum-key").value = "";
  if (layer.contains(document.activeElement)) document.activeElement.blur();
  layer.classList.remove("is-open");
  layer.setAttribute("aria-hidden", "true");
  $("btn-settings")?.classList.remove("on");
  if (
    !opts.fromPopState &&
    state.tier === "narrowest" &&
    typeof history !== "undefined" &&
    history.state?.eddySettings === true
  ) {
    state.suppressNextPop = true;
    history.back();
  }
}

async function openAiModal(tab = "reading", role = "translation") {
  closePopovers();
  const request = ++aiFormRequest;
  $("preferred-translation").value = preferredTranslation();
  updatePwaUi();
  refreshOfflineStatsUi().catch(() => {});
  switchAiTab(tab);
  switchAiRole(role);
  const wasOpen = isSettingsOpen();
  const layer = $("ai-modal");
  layer.classList.add("is-open");
  layer.setAttribute("aria-hidden", "false");
  $("btn-settings")?.classList.add("on");
  if (
    !wasOpen &&
    state.tier === "narrowest" &&
    typeof history !== "undefined" &&
    typeof history.pushState === "function" &&
    history.state?.eddySettings !== true
  ) {
    history.pushState({ ...(history.state || {}), eddySettings: true }, "");
  }
  // Reading and Device stay available immediately. Only edit a fresh server
  // snapshot so a late response cannot overwrite a draft or clear its rules.
  populateAiForm(null);
  $("ai-pane-ai").inert = true;
  $("ai-modal-save").disabled = true;
  $("ai-modal-save").textContent = "Loading…";
  $("ai-modal-error").textContent = "";
  try {
    const fresh = await getAiSettings();
    if (request !== aiFormRequest) return;
    state.ai = fresh;
    populateAiForm(fresh);
    $("ai-pane-ai").inert = false;
    $("ai-modal-save").disabled = false;
  } catch (err) {
    if (request !== aiFormRequest) return;
    populateAiForm(state.ai);
    $("ai-modal-error").textContent = isNetworkError(err)
      ? "Offline. Reopen settings when connected to edit Server AI."
      : err.message;
  } finally {
    if (request === aiFormRequest) $("ai-modal-save").textContent = "Save";
  }
}

function readAiProviderFields(role) {
  const isSum = role === "summary";
  const url = $(isSum ? "ai-sum-url" : "ai-tr-url").value.trim();
  const model = $(isSum ? "ai-sum-model" : "ai-tr-model").value.trim();
  const conc = $(isSum ? "ai-sum-conc" : "ai-tr-conc").valueAsNumber;
  const protocol = isSum ? state.aiSumProto : state.aiTrProto;
  if (!url && !model) return { provider: null, partial: false };
  if (!url || !model) return { provider: null, partial: true };
  return {
    provider: { protocol, base_url: url, model, max_concurrency: conc },
    partial: false,
  };
}

async function saveAiModal(e) {
  e.preventDefault();
  if (state.aiTab !== "ai" || $("ai-modal-save").disabled) return;
  const errEl = $("ai-modal-error");
  errEl.textContent = "";

  // A native form submission cannot focus an invalid field in the other role.
  const invalid = $("ai-pane-ai").querySelector("input:invalid");
  if (invalid) {
    switchAiRole(invalid.closest("[data-ai-role-pane]").dataset.aiRolePane);
    invalid.reportValidity();
    return;
  }

  const trRead = readAiProviderFields("translation");
  if (trRead.partial) {
    switchAiRole("translation");
    errEl.textContent = "Enter both API URL and Model for Translation, or leave both blank.";
    return;
  }

  const shared = $("ai-share-provider").checked;
  let sumProvider = trRead.provider;
  if (!shared) {
    const sumRead = readAiProviderFields("summary");
    if (sumRead.partial) {
      switchAiRole("summary");
      errEl.textContent = "Enter both API URL and Model for Summaries, or leave both blank.";
      return;
    }
    sumProvider = sumRead.provider;
  }

  const trKeyRaw = $("ai-tr-key").value.trim();
  const trKey = trKeyRaw ? trKeyRaw : state.aiTrRemoveKey ? "" : null;

  let sumKey = null;
  if (!shared) {
    const sumKeyRaw = $("ai-sum-key").value.trim();
    sumKey = sumKeyRaw ? sumKeyRaw : state.aiSumRemoveKey ? "" : null;
  }

  const { target, summary } = readAiLanguages();

  const btn = $("ai-modal-save");
  const request = aiFormRequest;
  btn.disabled = true;
  btn.textContent = "Saving\u2026";
  $("ai-pane-ai").inert = true;
  try {
    const updated = await saveAiSettings({
      translation_provider: trRead.provider,
      target_language: target,
      glossary: $("ai-tr-glossary").value,
      sync_translations: $("ai-tr-sync").checked,
      summary_provider: sumProvider,
      summary_language: summary,
      sync_summaries: $("ai-sum-sync").checked,
      translation_daily_limit: readAiLimit("tr"),
      summary_daily_limit: readAiLimit("sum"),
      rules: readAiRules(),
      translation_key: trKey,
      summary_key: sumKey,
      share_translation_key: shared,
    });
    if (request !== aiFormRequest) return;
    state.ai = updated;
    saveAiCache(updated).catch(storageError);
    closeAiModal();
    if (state.reader) {
      renderReader({ preserveScroll: true });
    }
    toast("AI settings saved.");
  } catch (err) {
    if (request === aiFormRequest) errEl.textContent = err?.message || "Failed to save AI settings.";
  } finally {
    if (request === aiFormRequest) {
      $("ai-pane-ai").inert = false;
      btn.disabled = false;
      btn.textContent = "Save";
    }
  }
}

async function runAiTest(role) {
  const isSum = role === "summary";
  const shared = $("ai-share-provider").checked;
  const noteEl = $(isSum ? "ai-sum-test-note" : "ai-tr-test-note");
  const btn = $(isSum ? "ai-sum-test" : "ai-tr-test");
  const errEl = $("ai-modal-error");
  errEl.textContent = "";

  const srcRole = isSum && shared ? "translation" : role;
  const read = readAiProviderFields(srcRole);
  if (!read.provider) {
    noteEl.textContent = "Enter both API URL and Model first.";
    return;
  }
  const keyInput = $(srcRole === "summary" ? "ai-sum-key" : "ai-tr-key").value.trim();
  const { target, summary } = readAiLanguages();

  btn.disabled = true;
  noteEl.textContent = "Testing\u2026";
  try {
    const res = await testAiProvider({
      role,
      provider: read.provider,
      key: keyInput || null,
      language: isSum ? summary : target,
      share_translation_key: isSum && shared,
    });
    if (!res.error && res.passed >= res.total) {
      noteEl.textContent = `Passed (${res.elapsed_ms} ms)`;
    } else {
      noteEl.textContent = `Failed: ${res.error || `${res.passed}/${res.total} passed`}`;
    }
  } catch (err) {
    noteEl.textContent = `Failed: ${err?.message || "request error"}`;
  } finally {
    btn.disabled = false;
  }
}

/* ---------- Native-Style Dialog, Clipboard & Download Helpers ---------- */

function showDialog({
  title,
  message = "",
  inputValue = null,
  placeholder = "",
  confirmLabel = "OK",
  danger = false,
}) {
  closePopovers();
  if (state.dialogResolve) {
    const prev = state.dialogResolve;
    state.dialogResolve = null;
    prev({ confirmed: false, value: "" });
  }
  $("dialog-title").textContent = title || "";
  const msgEl = $("dialog-message");
  msgEl.textContent = message || "";
  msgEl.hidden = !message;

  const input = $("dialog-input");
  const hasInput = inputValue !== null && inputValue !== undefined;
  input.hidden = !hasInput;
  input.value = hasInput ? String(inputValue) : "";
  input.placeholder = placeholder || "";

  const confirmBtn = $("dialog-confirm");
  confirmBtn.textContent = confirmLabel;
  confirmBtn.classList.toggle("danger", Boolean(danger));
  confirmBtn.classList.toggle("primary", !danger);

  $("dialog-modal").hidden = false;
  requestAnimationFrame(() => {
    if (hasInput) {
      input.focus();
      input.select();
    } else {
      confirmBtn.focus();
    }
  });

  return new Promise((resolve) => {
    state.dialogResolve = resolve;
  });
}

function finishDialog(confirmed) {
  if ($("dialog-modal").hidden) return;
  const value = $("dialog-input").hidden ? "" : $("dialog-input").value.trim();
  $("dialog-modal").hidden = true;
  const resolve = state.dialogResolve;
  state.dialogResolve = null;
  if (resolve) resolve({ confirmed, value });
}

async function copyText(text, successMsg = "Copied.") {
  const val = String(text ?? "");
  if (!val) return;
  try {
    if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
      await navigator.clipboard.writeText(val);
      toast(successMsg);
      return;
    }
  } catch (_) {}
  try {
    const ta = document.createElement("textarea");
    ta.value = val;
    ta.setAttribute("readonly", "");
    ta.style.position = "fixed";
    ta.style.opacity = "0";
    ta.style.pointerEvents = "none";
    document.body.appendChild(ta);
    ta.select();
    document.execCommand("copy");
    document.body.removeChild(ta);
    toast(successMsg);
  } catch (_) {
    toast("Could not copy to clipboard.");
  }
}

async function downloadEpub(id, fromReader) {
  try {
    const { blob, filename } = await exportEpub(id, fromReader);
    const url = URL.createObjectURL(blob);
    try {
      triggerDownload(url, filename);
    } finally {
      setTimeout(() => URL.revokeObjectURL(url), 30000);
    }
  } catch (err) {
    handleError(err);
  }
}

function triggerDownload(url, filename = "") {
  const a = document.createElement("a");
  a.href = url;
  a.setAttribute("download", filename);
  a.rel = "noopener noreferrer";
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
}

function fullTextModeTitle(mode) {
  if (mode === "always") return "Always";
  if (mode === "never") return "Never";
  return "Automatic";
}

async function markScopeAllRead(scope, scopeLabel) {
  try {
    const preview = await rpc("items.read_all", {
      scope,
      before: null,
      dry_run: true,
    });
    if (!preview.count) {
      toast("Nothing unread to mark.");
      return;
    }
    if (preview.count > 1) {
      const res = await showDialog({
        title: "Mark All as Read",
        message: `Mark ${preview.count} unread articles in ${scopeLabel} as read?`,
        confirmLabel: "Mark as Read",
      });
      if (!res.confirmed) return;
    }
    await rpc("items.read_all", { scope, before: null, dry_run: false });
    state.readHere.clear();
    await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
    toast(`Marked ${preview.count} ${preview.count === 1 ? "article" : "articles"} as read.`);
  } catch (err) {
    handleError(err);
  }
}

async function unsubscribeFeed(feed) {
  const res = await showDialog({
    title: "Unsubscribe",
    message: `Unsubscribe from "${feed.title}" and remove its articles?`,
    confirmLabel: "Unsubscribe",
    danger: true,
  });
  if (!res.confirmed) return;
  try {
    await rpc("feeds.remove", { id: feed.id });
    if (state.selection.type === "feed" && state.selection.feed === feed.id) {
      state.selection = { type: "smart", smart: "all" };
    }
    await Promise.all([loadNavigation(), loadList(true)]);
    toast(`Unsubscribed from ${feed.title}.`);
  } catch (err) {
    handleError(err);
  }
}

async function renameTagFlow(oldName) {
  const res = await showDialog({
    title: "Rename Tag",
    message: `Rename tag "#${oldName}" across your library:`,
    inputValue: oldName,
    placeholder: "Tag name",
    confirmLabel: "Rename",
  });
  if (!res.confirmed || !res.value || res.value === oldName) return;
  try {
    await rpc("tags.rename", { name: oldName, to: res.value });
    if (state.selection.type === "tag" && state.selection.tag === oldName) {
      state.selection = { type: "tag", tag: res.value };
    }
    if (state.reader?.item?.tags?.includes(oldName)) {
      state.reader.item.tags = state.reader.item.tags.map((t) =>
        t === oldName ? res.value : t
      );
      renderReader({ preserveScroll: true });
    }
    await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
    toast(`Renamed tag to #${res.value}.`);
  } catch (err) {
    handleError(err);
  }
}

async function deleteTagFlow(name) {
  const res = await showDialog({
    title: "Delete Tag",
    message: `Remove tag "#${name}" from your library?`,
    confirmLabel: "Delete",
    danger: true,
  });
  if (!res.confirmed) return;
  try {
    await rpc("tags.remove", { name });
    if (state.selection.type === "tag" && state.selection.tag === name) {
      state.selection = { type: "smart", smart: "all" };
    }
    if (state.reader?.item?.tags?.includes(name)) {
      state.reader.item.tags = state.reader.item.tags.filter((t) => t !== name);
      renderReader({ preserveScroll: true });
    }
    await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
    toast(`Deleted tag #${name}.`);
  } catch (err) {
    handleError(err);
  }
}

async function renameSeriesFlow(entry) {
  if (!entry.series_id) return;
  const res = await showDialog({
    title: "Rename Series",
    inputValue: entry.title || "",
    placeholder: "Title",
    confirmLabel: "Rename",
  });
  if (!res.confirmed || !res.value || res.value === entry.title) return;
  try {
    await rpc("series.rename", { id: entry.series_id, title: res.value });
    if (state.reader?.series?.id === entry.series_id) {
      state.reader.series.title = res.value;
      renderReader({ preserveScroll: true });
    }
    await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
    toast(`Renamed to "${res.value}".`);
  } catch (err) {
    handleError(err);
  }
}

async function convertEntryToSeriesFlow(entry) {
  toast("Detecting table of contents\u2026");
  try {
    const preview = await convertItemToSeries(entry.id, { confirm: false });
    const res = await showDialog({
      title: "Convert to Web Series",
      message: `Detected ${preview.chapters} chapters on this page. Choose a title for the new Web Series:`,
      inputValue: preview.title || entry.title || "",
      placeholder: "Series title",
      confirmLabel: "Create Series",
    });
    if (!res.confirmed) return;
    const created = await convertItemToSeries(entry.id, {
      confirm: true,
      title: res.value || preview.title,
    });
    await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
    if (created.first_item_id) {
      openItem(created.first_item_id, { entryId: created.series_id, goReader: true });
    }
    toast(`Created series "${created.title}".`);
  } catch (err) {
    handleError(err);
  }
}

async function deleteCollectionEntryFlow(targetId, label) {
  const res = await showDialog({
    title: "Delete from Collection",
    message: `Delete "${label}" from your Collection? This cannot be undone.`,
    confirmLabel: "Delete",
    danger: true,
  });
  if (!res.confirmed) return;
  try {
    await rpc("items.delete", { ids: [targetId] });
    if (
      state.activeItemId === targetId ||
      state.activeEntryId === targetId ||
      state.reader?.series?.id === targetId
    ) {
      closeActiveItem();
    }
    await Promise.all([loadNavigation(), loadList(true)]);
    toast("Deleted from Collection.");
  } catch (err) {
    handleError(err);
  }
}

async function markCollectionEntry(entry, mark) {
  if (!entry.series_id) return markItemState(entry.id, mark);
  let series = state.reader?.series;
  if (series?.id !== entry.series_id) {
    if (!state.isOffline && !state.pendingOpsCount) {
      try {
        const detail = await rpc("series.get", { id: entry.series_id });
        series = { id: entry.series_id, chapters: detail.chapters };
      } catch (err) {
        if (!isNetworkError(err)) throw err;
        setOfflineState(true);
      }
    }
    if (series?.id !== entry.series_id) series = await loadCachedSeries(entry);
  }
  if (series?.id !== entry.series_id || !series.chapters?.length) {
    return toast("Connect to load the chapter list first.");
  }
  return markItemState(entry.id, mark, series);
}

function readingMenuItems(item, action = mark => markItemState(item.id, mark)) {
  return readingMarks(item).map(mark => ({
    label: mark === "read" ? "Mark as Read" : "Mark as Unread",
    action: () => action(mark),
  }));
}

async function toggleItemTag(itemId, tagName, on) {
  const clean = tagName.trim();
  if (!clean) return;
  try {
    const res = await rpc("items.tag", {
      id: itemId,
      names: [clean],
      on,
    });
    const updatedTags = res.tags || [];
    const row = state.items.find((i) => i.id === itemId);
    if (row) row.tags = updatedTags;
    if (state.reader?.item.id === itemId) {
      state.reader.item.tags = updatedTags;
      renderReader({ preserveScroll: true });
      renderTagsPopover();
    }
    loadNavigation().catch(() => {});
    toast(on ? `Tagged #${clean}.` : `Removed tag #${clean}.`);
  } catch (err) {
    handleError(err);
  }
}

async function changeCodeBlockLanguage(itemId, blockId, language) {
  try {
    const updated = await setCodeLanguage(itemId, blockId, language);
    if (state.activeItemId === itemId) {
      state.reader = updated;
      renderReader({ preserveScroll: true });
    }
  } catch (err) {
    handleError(err);
  }
}

function buildCodeLanguageSubmenu(itemId, blockId, currentLang) {
  const cur = String(currentLang || "").trim().toLowerCase();
  const isPlain = ["plaintext", "plain", "text", "txt", "none", "nohighlight"].includes(cur);
  const langs = Array.isArray(state.session?.code_languages)
    ? state.session.code_languages.slice()
    : [];
  if (cur && !isPlain && !langs.includes(cur)) {
    langs.unshift(cur);
  }
  const items = [
    {
      label: "Automatic",
      check: false,
      action: () => changeCodeBlockLanguage(itemId, blockId, null),
    },
    {
      label: "Plain Text",
      check: isPlain,
      action: () => changeCodeBlockLanguage(itemId, blockId, "plaintext"),
    },
    { type: "sep" },
  ];
  for (const token of langs) {
    items.push({
      label: codeLanguageDisplayName(token),
      check: token === cur,
      action: () => changeCodeBlockLanguage(itemId, blockId, token),
    });
  }
  return items;
}

/* ---------- Global Context Menu & Mobile Long-Press Action Sheet ---------- */

function isMobileMenuViewport() {
  return state.tier === "narrowest";
}

function closeContextMenu(hideBackdrop = true) {
  const menu = $("context-menu");
  const sub = $("context-submenu");
  if (menu) {
    menu.hidden = true;
    menu.replaceChildren();
    menu.style.left = "";
    menu.style.top = "";
  }
  if (sub) {
    sub.hidden = true;
    sub.replaceChildren();
    sub.style.left = "";
    sub.style.top = "";
  }
  if (state.contextTargetEl) {
    state.contextTargetEl.classList.remove("is-context-target");
    state.contextTargetEl = null;
  }
  state.ctx = null;
  if (hideBackdrop && POPOVER_IDS.every((id) => $(id).hidden)) {
    $("popover-backdrop").hidden = true;
  }
}

function renderContextMenuList(container, items, { isSub = false, sheetTitle = "", canBack = false } = {}) {
  const hasAnyCheck = items.some((it) => it && it.check !== undefined);
  let html = "";
  if (isMobileMenuViewport() && (sheetTitle || canBack)) {
    html += `<div class="ctx-sheet-head">${
      canBack ? `<button type="button" class="ctx-back-btn" data-ctx-back="1">\u2039 Back</button>` : ""
    }<span class="ctx-sheet-title">${escapeHtml(sheetTitle)}</span></div>`;
  }
  items.forEach((item, idx) => {
    if (!item) return;
    if (item.type === "sep") {
      html += `<div class="ctx-sep" role="separator"></div>`;
      return;
    }
    if (item.type === "note") {
      html += `<div class="ctx-note">${escapeHtml(item.label || "")}</div>`;
      return;
    }
    const isSubTrigger = Boolean(item.submenu || item.loadSubmenu);
    const cls = ["ctx-item"];
    if (item.danger) cls.push("danger");
    const checkHtml = hasAnyCheck
      ? `<span class="ctx-check" aria-hidden="true">${item.check ? "\u2713" : ""}</span>`
      : "";
    const chevHtml = isSubTrigger
      ? `<span class="ctx-right">${
          item.detail ? `<span class="ctx-detail">${escapeHtml(item.detail)}</span>` : ""
        }<svg class="ctx-chevron-svg" viewBox="0 0 16 16" fill="none" aria-hidden="true"><path d="M6 3.5L10.5 8 6 12.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg></span>`
      : "";
    html += `<button type="button" class="${cls.join(" ")}" role="menuitem" data-ctx-idx="${idx}" data-ctx-panel="${isSub ? "sub" : "main"}"${
      item.disabled ? " disabled" : ""
    }${isSubTrigger ? ' aria-haspopup="menu"' : ""}>${checkHtml}<span class="ctx-label">${escapeHtml(
      item.label || ""
    )}</span>${chevHtml}</button>`;
  });
  container.innerHTML = html;
}

function positionFloatingBox(box, x, y) {
  box.hidden = false;
  const rect = box.getBoundingClientRect();
  const vw = window.innerWidth;
  const vh = window.innerHeight;
  let left = x;
  let top = y;
  if (left + rect.width > vw - 8) left = Math.max(8, vw - rect.width - 8);
  if (top + rect.height > vh - 8) top = Math.max(8, y - rect.height);
  if (top + rect.height > vh - 8) top = Math.max(8, vh - rect.height - 8);
  if (left < 8) left = 8;
  box.style.left = `${Math.round(left)}px`;
  box.style.top = `${Math.round(top)}px`;
}

function closeDesktopSubmenu() {
  const sub = $("context-submenu");
  sub.hidden = true;
  sub.replaceChildren();
  for (const el of $("context-menu").querySelectorAll(".is-sub-open")) {
    el.classList.remove("is-sub-open");
  }
  if (state.ctx) {
    state.ctx.subItems = null;
    state.ctx.subParentIdx = -1;
    state.ctx.activePanel = "main";
    state.ctx.subFocusIdx = -1;
  }
}

async function openSubmenuForItem(item, idx, rowEl, focusFirst = false) {
  if (!state.ctx) return;
  const myToken = ++state.ctx.subToken;
  const mobile = isMobileMenuViewport();

  let subItems = item.submenu || null;
  if (!subItems && typeof item.loadSubmenu === "function") {
    if (!mobile) {
      const sub = $("context-submenu");
      renderContextMenuList(sub, [{ type: "note", label: "Loading\u2026" }], { isSub: true });
      positionSubmenuBesideRow(sub, rowEl);
    }
    try {
      subItems = await item.loadSubmenu();
    } catch (err) {
      handleError(err);
      closeDesktopSubmenu();
      return;
    }
    if (!state.ctx || state.ctx.subToken !== myToken) return;
  }
  if (!Array.isArray(subItems) || subItems.length === 0) return;

  if (mobile) {
    state.ctx.stack.push({ title: item.label, items: subItems });
    renderMobileContextTop();
    return;
  }

  for (const el of $("context-menu").querySelectorAll(".is-sub-open")) {
    el.classList.remove("is-sub-open");
  }
  if (rowEl) rowEl.classList.add("is-sub-open");

  state.ctx.subItems = subItems;
  state.ctx.subParentIdx = idx;
  const sub = $("context-submenu");
  renderContextMenuList(sub, subItems, { isSub: true });
  positionSubmenuBesideRow(sub, rowEl);
  if (focusFirst) {
    state.ctx.activePanel = "sub";
    moveContextFocus("sub", 1, true);
  }
}

function positionSubmenuBesideRow(sub, rowEl) {
  sub.hidden = false;
  const r = rowEl.getBoundingClientRect();
  const s = sub.getBoundingClientRect();
  const vw = window.innerWidth;
  const vh = window.innerHeight;
  let left = r.right + 4;
  if (left + s.width > vw - 8) {
    left = Math.max(8, r.left - s.width - 4);
  }
  let top = r.top - 5;
  if (top + s.height > vh - 8) {
    top = Math.max(8, vh - s.height - 8);
  }
  sub.style.left = `${Math.round(left)}px`;
  sub.style.top = `${Math.round(top)}px`;
}

function renderMobileContextTop() {
  if (!state.ctx) return;
  const top = state.ctx.stack[state.ctx.stack.length - 1];
  const menu = $("context-menu");
  renderContextMenuList(menu, top.items, {
    isSub: false,
    sheetTitle: top.title || "",
    canBack: state.ctx.stack.length > 1,
  });
  $("popover-backdrop").hidden = false;
  menu.style.left = "";
  menu.style.top = "";
  menu.hidden = false;
}

function openContextMenu(spec, { x = 0, y = 0, anchorEl = null } = {}) {
  if (!spec || !Array.isArray(spec.items) || spec.items.length === 0) return;
  closePopovers();

  if (spec.targetEl) {
    state.contextTargetEl = spec.targetEl;
    spec.targetEl.classList.add("is-context-target");
  }

  state.ctx = {
    stack: [{ title: spec.title || "", items: spec.items }],
    subItems: null,
    subParentIdx: -1,
    subToken: 0,
    activePanel: "main",
    mainFocusIdx: -1,
    subFocusIdx: -1,
  };

  const menu = $("context-menu");
  if (isMobileMenuViewport()) {
    renderMobileContextTop();
    return;
  }

  renderContextMenuList(menu, spec.items, { isSub: false });
  if (anchorEl) {
    const a = anchorEl.getBoundingClientRect();
    positionFloatingBox(menu, a.left, a.bottom + 4);
  } else {
    positionFloatingBox(menu, x, y);
  }
}

function moveContextFocus(panel, delta, reset = false) {
  if (!state.ctx) return;
  const container = panel === "sub" ? $("context-submenu") : $("context-menu");
  const btns = [...container.querySelectorAll(".ctx-item:not(:disabled)")];
  if (btns.length === 0) return;
  for (const b of btns) b.classList.remove("is-focused");
  const curIdx = panel === "sub" ? state.ctx.subFocusIdx : state.ctx.mainFocusIdx;
  let next;
  if (reset || curIdx < 0) {
    next = delta > 0 ? 0 : btns.length - 1;
  } else {
    next = (curIdx + delta + btns.length) % btns.length;
  }
  if (panel === "sub") state.ctx.subFocusIdx = next;
  else state.ctx.mainFocusIdx = next;
  btns[next].classList.add("is-focused");
  btns[next].scrollIntoView({ block: "nearest" });
}

function activateContextItem(panel, idx, rowEl) {
  if (!state.ctx) return;
  const list =
    panel === "sub"
      ? state.ctx.subItems
      : state.ctx.stack[state.ctx.stack.length - 1]?.items;
  const item = list?.[idx];
  if (!item || item.disabled) return;
  if (item.submenu || item.loadSubmenu) {
    openSubmenuForItem(item, idx, rowEl, false);
    return;
  }
  const fn = item.action;
  closeContextMenu();
  if (typeof fn === "function") {
    Promise.resolve(fn()).catch(handleError);
  }
}

function handleContextMenuKeydown(e) {
  if (!state.ctx || $("context-menu").hidden) return false;
  if (e.key === "Escape") {
    e.preventDefault();
    if (state.ctx.activePanel === "sub" && !$("context-submenu").hidden) {
      closeDesktopSubmenu();
    } else {
      closeContextMenu();
    }
    return true;
  }
  if (e.key === "ArrowDown") {
    e.preventDefault();
    moveContextFocus(state.ctx.activePanel, 1);
    return true;
  }
  if (e.key === "ArrowUp") {
    e.preventDefault();
    moveContextFocus(state.ctx.activePanel, -1);
    return true;
  }
  if (e.key === "ArrowRight" && state.ctx.activePanel === "main") {
    const btns = [...$("context-menu").querySelectorAll(".ctx-item:not(:disabled)")];
    const btn = btns[state.ctx.mainFocusIdx];
    if (btn) {
      const idx = Number(btn.dataset.ctxIdx);
      const item = state.ctx.stack[state.ctx.stack.length - 1]?.items?.[idx];
      if (item && (item.submenu || item.loadSubmenu)) {
        e.preventDefault();
        openSubmenuForItem(item, idx, btn, true);
        return true;
      }
    }
    return true;
  }
  if (e.key === "ArrowLeft") {
    if (state.ctx.activePanel === "sub") {
      e.preventDefault();
      closeDesktopSubmenu();
      return true;
    }
    if (isMobileMenuViewport() && state.ctx.stack.length > 1) {
      e.preventDefault();
      state.ctx.stack.pop();
      renderMobileContextTop();
      return true;
    }
    return true;
  }
  if (e.key === "Enter" || e.key === " ") {
    const panel = state.ctx.activePanel;
    const container = panel === "sub" ? $("context-submenu") : $("context-menu");
    const btns = [...container.querySelectorAll(".ctx-item:not(:disabled)")];
    const focusIdx = panel === "sub" ? state.ctx.subFocusIdx : state.ctx.mainFocusIdx;
    const btn = btns[focusIdx];
    if (btn) {
      e.preventDefault();
      activateContextItem(panel, Number(btn.dataset.ctxIdx), btn);
      return true;
    }
  }
  return false;
}

function buildArticleTagsSubmenuLoader(item) {
  return async () => {
    let currentTags =
      state.reader?.item.id === item.id
        ? state.reader.item.tags || []
        : Array.isArray(item.tags)
          ? item.tags
          : null;
    if (!currentTags) {
      const res = await rpc("items.get", { ids: [item.id] });
      currentTags = res.items?.[0]?.tags || [];
      item.tags = currentTags;
    }
    const activeSet = new Set(currentTags);
    const allNames = [...new Set([...state.tags.map((t) => t.name), ...activeSet])].sort();
    const out = allNames.map((name) => ({
      label: `# ${name}`,
      check: activeSet.has(name),
      action: () => toggleItemTag(item.id, name, !activeSet.has(name)),
    }));
    if (out.length > 0) out.push({ type: "sep" });
    out.push({
      label: "New Tag\u2026",
      action: async () => {
        const res = await showDialog({
          title: "Add Tag",
          inputValue: "",
          placeholder: "Tag name",
          confirmLabel: "Add",
        });
        if (res.confirmed && res.value) {
          await toggleItemTag(item.id, res.value, true);
        }
      },
    });
    return out;
  };
}

function buildFeedFullTextSubmenu(feed) {
  const info = state.feedFullText[feed.id] || { source_rule: null, effective: "auto" };
  const rule = info.source_rule;
  const eff = info.effective || "auto";
  const pick = async (mode) => {
    const updated = await setFeedFullText(feed.id, mode);
    state.feedFullText[feed.id] = updated;
    applyActiveFeedRule(feed.id);
    toast(
      mode
        ? `Full Text for ${feed.title}: ${fullTextModeTitle(mode)}.`
        : `${feed.title} now follows rules (${fullTextModeTitle(updated.effective)}).`
    );
  };
  return [
    { label: "Automatic", check: rule === "auto", action: () => pick("auto") },
    { label: "Always", check: rule === "always", action: () => pick("always") },
    { label: "Never", check: rule === "never", action: () => pick("never") },
    { type: "sep" },
    { label: "Use Rules", disabled: !rule, action: () => pick(null) },
    { type: "note", label: `Now: ${fullTextModeTitle(eff)}` },
  ];
}

function getSelectedTextInReader() {
  const articleEl = $("reader-article");
  if (!articleEl || articleEl.hidden) return "";
  const sel = window.getSelection?.();
  if (!sel || sel.isCollapsed || sel.rangeCount === 0) return "";
  const text = sel.toString().trim();
  if (!text) return "";
  const anchorIn = sel.anchorNode && articleEl.contains(sel.anchorNode);
  const focusIn = sel.focusNode && articleEl.contains(sel.focusNode);
  return anchorIn || focusIn ? text : "";
}

function resolveContextMenu(target) {
  if (!target || !(target instanceof Element)) return null;

  // 1. Sidebar targets
  const sideBody = $("sidebar-body");
  if (sideBody && sideBody.contains(target)) {
    const feedRow = target.closest("[data-feed]");
    if (feedRow) {
      const feed = state.feeds.find((f) => f.id === feedRow.dataset.feed);
      if (!feed) return null;
      const items = [
        {
          label: "Mark All as Read",
          disabled: !(feed.unread > 0),
          action: () => markScopeAllRead({ feed: feed.id }, `"${feed.title}"`),
        },
        {
          label: "Full Text",
          detail: fullTextModeTitle(state.feedFullText[feed.id]?.effective || "auto"),
          submenu: buildFeedFullTextSubmenu(feed),
        },
      ];
      if (externalUrl(feed.site_url)) {
        items.push({ type: "sep" });
        items.push({
          label: "Open Site in Browser",
          action: () => window.open(externalUrl(feed.site_url), "_blank", "noopener,noreferrer"),
        });
        items.push({
          label: "Copy Site Link",
          action: () => copyText(feed.site_url, "Site link copied."),
        });
      }
      items.push({ type: "sep" });
      items.push({
        label: "Unsubscribe\u2026",
        danger: true,
        action: () => unsubscribeFeed(feed),
      });
      return { title: feed.title, targetEl: feedRow, items };
    }

    const folderRow = target.closest("[data-folder]");
    if (folderRow) {
      const folderName = folderRow.dataset.folder;
      const collapsed = state.collapsedFolders.has(folderName);
      const unread = state.feeds
        .filter((f) => f.folder === folderName)
        .reduce((acc, f) => acc + (f.unread || 0), 0);
      return {
        title: folderName,
        targetEl: folderRow,
        items: [
          {
            label: collapsed ? "Expand Folder" : "Collapse Folder",
            action: () => {
              const nowOpen = state.collapsedFolders.has(folderName);
              if (nowOpen) state.collapsedFolders.delete(folderName);
              else state.collapsedFolders.add(folderName);
              localStorage.setItem(
                "eddy.web.collapsedFolders",
                JSON.stringify([...state.collapsedFolders].sort())
              );
              renderSidebar();
            },
          },
          {
            label: "Mark All as Read",
            disabled: unread === 0,
            action: () => markScopeAllRead({ folder: folderName }, `"${folderName}"`),
          },
        ],
      };
    }

    const tagRow = target.closest("[data-tag]");
    if (tagRow) {
      const tagName = tagRow.dataset.tag;
      return {
        title: `# ${tagName}`,
        targetEl: tagRow,
        items: [
          {
            label: "Mark All as Read",
            action: () => markScopeAllRead({ tag: tagName }, `#${tagName}`),
          },
          {
            label: "Rename Tag\u2026",
            action: () => renameTagFlow(tagName),
          },
          { type: "sep" },
          {
            label: "Delete Tag\u2026",
            danger: true,
            action: () => deleteTagFlow(tagName),
          },
        ],
      };
    }

    const smartRow = target.closest("[data-smart]");
    if (smartRow) {
      const smart = smartRow.dataset.smart;
      if (smart === "all" || smart === "unread") {
        const totalUnread = state.feeds.reduce((acc, f) => acc + (f.unread || 0), 0);
        return {
          title: smart === "unread" ? "Unread" : "All Articles",
          targetEl: smartRow,
          items: [
            {
              label: "Mark All as Read",
              disabled: totalUnread === 0,
              action: () => markScopeAllRead("all", "All Articles"),
            },
          ],
        };
      }
      return null;
    }

    const collKindRow = target.closest("[data-saved], [data-coll-kind]");
    if (collKindRow) {
      const sortSub = [
        {
          label: "Date Added",
          check: state.collectionSort === "added",
          action: () => {
            state.collectionSort = "added";
            localStorage.setItem("eddy.web.collSort", "added");
            loadList(true).catch(handleError);
          },
        },
        {
          label: "Last Read",
          check: state.collectionSort === "read",
          action: () => {
            state.collectionSort = "read";
            localStorage.setItem("eddy.web.collSort", "read");
            loadList(true).catch(handleError);
          },
        },
        {
          label: "Title",
          check: state.collectionSort === "title",
          action: () => {
            state.collectionSort = "title";
            localStorage.setItem("eddy.web.collSort", "title");
            loadList(true).catch(handleError);
          },
        },
      ];
      const title = collKindRow.dataset.collKind
        ? KIND_META[collKindRow.dataset.collKind]?.plural || "Collection"
        : "Saved";
      const sortDetail =
        state.collectionSort === "read"
          ? "Last Read"
          : state.collectionSort === "title"
            ? "Title"
            : "Date Added";
      return {
        title,
        targetEl: collKindRow,
        items: [{ label: "Sort By", detail: sortDetail, submenu: sortSub }],
      };
    }
    return null;
  }

  // 2. Middle list targets (Article rows & Collection entry rows)
  const listEl = $("item-list");
  if (listEl && listEl.contains(target)) {
    const itemRow = target.closest("[data-item-id]");
    if (itemRow) {
      const item = state.items.find((i) => i.id === itemRow.dataset.itemId);
      if (!item) return null;
      const isActive = state.reader?.item.id === item.id;
      const items = [
        {
          label: item.starred ? "Unstar" : "Star",
          action: () => markItemState(item.id, item.starred ? "unstar" : "star"),
        },
        ...readingMenuItems(item),
      ];
      if (item.kind === "feed" && item.url) {
        const extractedNow = isActive && state.reader.origin === "extracted";
        items.push({
          label: extractedNow ? "Show Feed Content" : "Load Full Text",
          action: async () => {
            if (isActive) {
              await toggleFullText();
            } else {
              const generation = sessionGeneration;
              const cached = await loadReaderCache(item.id);
              if (!sessionCurrent(generation)) return;
              const updated = await setFullText(item.id, true);
              if (!sessionCurrent(generation)) return;
              const row = await saveReaderCache(item.id, updated, { expectedRevision: cached?.revision ?? null });
              if (row && sessionCurrent(generation)) state.cachedReaderIds.add(item.id);
              toast("Loaded full text.");
            }
          },
        });
      }
      if (isActive && state.reader?.translation && state.readingMode !== "original") {
        items.push({
          label: "Show Original",
          action: () => setReadingMode("original"),
        });
      } else if (state.ai?.translation_configured) {
        items.push({
          label: "Translate",
          action: async () => {
            if (!isActive) {
              await openItem(item.id, { goReader: true });
            }
            setReadingMode(state.readingMode === "translation" ? "translation" : "bilingual");
          },
        });
      } else {
        items.push({
          label: "Translate\u2026",
          action: () => openAiModal("ai"),
        });
      }
      items.push({
        label: "Tags",
        detail: Array.isArray(item.tags) && item.tags.length ? String(item.tags.length) : "",
        loadSubmenu: buildArticleTagsSubmenuLoader(item),
      });
      items.push({
        label: state.pinnedReaderIds.has(item.id) ? "Refresh Offline Copy" : "Save Offline",
        action: () => saveItemOffline(item.id, item.title || "Article"),
      });
      items.push({ type: "sep" });
      if (item.format === "pdf") {
        items.push({
          label: "Download PDF",
          action: () => triggerDownload("/api/items/" + encodeURIComponent(item.id) + "/file"),
        });
      } else {
        items.push({
          label: "Export as EPUB",
          action: () => downloadEpub(item.id, false),
        });
      }
      if (externalUrl(item.url)) {
        items.push({
          label: "Open in Browser",
          action: () => window.open(externalUrl(item.url), "_blank", "noopener,noreferrer"),
        });
        items.push({
          label: "Copy Link",
          action: () => copyText(item.url, "Link copied."),
        });
      }
      if (item.kind !== "feed") {
        items.push({ type: "sep" });
        items.push({
          label: "Delete from Collection\u2026",
          danger: true,
          action: () =>
            deleteCollectionEntryFlow(item.series_id || item.id, item.title || "Untitled"),
        });
      }
      return { title: item.title || "Article", targetEl: itemRow, items };
    }

    const collRow = target.closest("[data-coll-entry]");
    if (collRow) {
      const entry = state.collectionRows.find(e => e.id === collRow.dataset.collEntry);
      if (!entry) return null;
      const items = [
        ...readingMenuItems(entry, mark => markCollectionEntry(entry, mark)),
        {
          label: entry.series_id ? "Save All Chapters Offline" : "Save Offline",
          action: () =>
            entry.series_id
              ? saveSeriesOffline(entry.series_id, entry.title || "Series")
              : saveItemOffline(entry.next_item_id || entry.id, entry.title || "Item"),
        },
      ];
      if (entry.series_id) {
        items.push({
          label: "Rename\u2026",
          action: () => renameSeriesFlow(entry),
        });
      }
      if (entry.kind === "web_page" && entry.url) {
        items.push({
          label: "Convert to Web Series\u2026",
          action: () => convertEntryToSeriesFlow(entry),
        });
      }
      if (entry.kind === "pdf") {
        items.push({
          label: "Download PDF",
          action: () => triggerDownload("/api/items/" + encodeURIComponent(entry.id) + "/file"),
        });
      } else if (entry.kind !== "media") {
        items.push({
          label: "Export as EPUB",
          action: () => downloadEpub(entry.id, false),
        });
      }
      if (externalUrl(entry.url)) {
        items.push({ type: "sep" });
        items.push({
          label: "Open in Browser",
          action: () => window.open(externalUrl(entry.url), "_blank", "noopener,noreferrer"),
        });
        items.push({
          label: "Copy Link",
          action: () => copyText(entry.url, "Link copied."),
        });
      }
      items.push({ type: "sep" });
      items.push({
        label: "Delete\u2026",
        danger: true,
        action: () => deleteCollectionEntryFlow(entry.id, entry.title || "Untitled"),
      });
      return { title: entry.title || "Item", targetEl: collRow, items };
    }
    return null;
  }

  // 3. Reader TOC chapter rows
  const tocList = $("toc-list");
  if (tocList && tocList.contains(target)) {
    const chRow = target.closest("[data-toc-item]");
    if (!chRow || !state.reader?.series) return null;
    const ch = state.reader.series.chapters.find((c) => c.id === chRow.dataset.tocItem);
    if (!ch) return null;
    return {
      title: ch.title || "Chapter",
      targetEl: chRow,
      items: [
        ...readingMenuItems(ch),
        {
          label: "Export Chapter as EPUB",
          action: () => downloadEpub(ch.id, true),
        },
      ],
    };
  }

  // 4. Reader Body concrete elements (selection, links, images, code blocks, tag chips)
  const articleEl = $("reader-article");
  if (articleEl && !articleEl.hidden && articleEl.contains(target)) {
    const items = [];
    let targetEl = null;
    let title = "";

    const selectedText = getSelectedTextInReader();
    if (selectedText) {
      items.push({
        label: "Copy",
        action: () => copyText(selectedText, "Selection copied."),
      });
      items.push({
        label: "Save Selection as Note",
        action: async () => {
          const added = await rpc("add.text", {
            title: null,
            body: selectedText,
            html: false,
            url: state.reader?.item?.url || null,
          });
          await loadNavigation();
          toast(added.existing ? "Already saved." : "Selection saved as note.");
        },
      });
    }

    const epubLink = target.closest("[data-epub-link]");
    const anchor = !epubLink ? target.closest("a[href]") : null;
    const img = target.closest("img.reader-img");
    const codeBlock = target.closest(".doc-code");
    const tagChip = target.closest(".tag-chip");

    if (epubLink) {
      if (items.length > 0) items.push({ type: "sep" });
      items.push({
        label: "Go to Chapter",
        action: async () => {
          const res = await resolveLink(epubLink.dataset.epubLink);
          if (res.item_id) openItem(res.item_id);
          else toast("Chapter link not found.");
        },
      });
    } else if (anchor) {
      const rawHref = anchor.getAttribute("href") || "";
      if (externalUrl(rawHref)) {
        const href = externalUrl(rawHref);
        if (items.length > 0) items.push({ type: "sep" });
        items.push({
          label: "Open Link in New Tab",
          action: () => window.open(href, "_blank", "noopener,noreferrer"),
        });
        items.push({
          label: "Copy Link",
          action: () => copyText(href, "Link copied."),
        });
        if (href.startsWith("http://") || href.startsWith("https://")) {
          items.push({
            label: "Save Link to Eddy",
            action: async () => {
              const added = await rpc("add.url", { url: href });
              await loadNavigation();
              toast(added.existing ? "Already saved in Eddy." : "Saved link to Eddy.");
            },
          });
        }
      }
    }

    if (img) {
      if (items.length > 0) items.push({ type: "sep" });
      const copyUrl = img.dataset.origSrc || img.src;
      items.push({
        label: "View Image",
        action: () => lightbox.open(img),
      });
      items.push({
        label: "Open Image in New Tab",
        action: () => window.open(img.src, "_blank", "noopener,noreferrer"),
      });
      items.push({
        label: "Copy Image Link",
        action: () => copyText(copyUrl, "Image link copied."),
      });
    }

    if (codeBlock && state.reader?.item?.id) {
      const blockId = codeBlock.dataset.blockId || "";
      const codeLang = codeBlock.dataset.codeLang || "";
      const codeEl = codeBlock.querySelector("code");
      if (items.length > 0) items.push({ type: "sep" });
      targetEl = codeBlock;
      title = "Code Block";
      items.push({
        label: "Copy Code",
        action: () => copyText(codeEl?.textContent || "", "Code copied."),
      });
      if (blockId) {
        items.push({
          label: "Language",
          detail: codeLanguageDisplayName(codeLang),
          submenu: buildCodeLanguageSubmenu(state.reader.item.id, blockId, codeLang),
        });
      }
    }

    if (tagChip) {
      const untagBtn = tagChip.querySelector("[data-untag]");
      const tagName = untagBtn?.dataset.untag || "";
      if (tagName) {
        if (items.length > 0) items.push({ type: "sep" });
        targetEl = tagChip;
        title = `# ${tagName}`;
        items.push({
          label: `Show Tag "#${tagName}"`,
          action: () => chooseSelection({ type: "tag", tag: tagName }),
        });
        items.push({
          label: `Remove Tag "#${tagName}"`,
          danger: true,
          action: () => setTagOnActive(tagName, false),
        });
      }
    }

    if (items.length === 0) return null;
    return { title, targetEl, items };
  }

  return null;
}

function setupLongPressContextMenus() {
  const containers = [$("sidebar-body"), $("item-list"), $("toc-list")];
  let lpTimer = null;
  let lpStart = null;

  function clearLongPress() {
    if (lpTimer) {
      clearTimeout(lpTimer);
      lpTimer = null;
    }
    lpStart = null;
  }

  for (const container of containers) {
    container.addEventListener(
      "touchstart",
      (e) => {
        clearLongPress();
        if (hasModalOpen() || e.touches.length !== 1) return;
        const t = e.touches[0];
        const row = e.target.closest(".side-row, .item-row, .toc-row");
        if (!row) return;
        lpStart = { x: t.clientX, y: t.clientY, target: e.target };
        lpTimer = setTimeout(() => {
          const info = lpStart;
          clearLongPress();
          if (!info) return;
          const resolved = resolveContextMenu(info.target);
          if (!resolved || resolved.items.length === 0) return;
          state.suppressClickUntil = performance.now() + 550;
          vibrateBriefly(10);
          openContextMenu(resolved, { x: info.x, y: info.y });
        }, 480);
      },
      { passive: true }
    );
    container.addEventListener(
      "touchmove",
      (e) => {
        if (!lpStart || e.touches.length !== 1) {
          clearLongPress();
          return;
        }
        const t = e.touches[0];
        if (Math.hypot(t.clientX - lpStart.x, t.clientY - lpStart.y) > 10) {
          clearLongPress();
        }
      },
      { passive: true }
    );
    container.addEventListener("touchend", clearLongPress, { passive: true });
    container.addEventListener("touchcancel", clearLongPress, { passive: true });
  }
}

/* ---------- Article image viewer ---------- */

const ARTICLE_IMAGES = ":is(.doc-image img.reader-img, img.cell-image):not(.inline-image, .broken)";
let lightbox;

function setupLightbox() {
  const box = $("lightbox");
  const stage = $("lightbox-stage");
  const image = $("lightbox-img");
  const pointers = new Map();
  let images = [];
  let index = 0;
  let view = { scale: 1, x: 0, y: 0 };
  let gesture = null;
  let lastTap = null;
  let dragged = false;
  let touchInput = false;

  function point(event) {
    const rect = stage.getBoundingClientRect();
    return {
      x: event.clientX - rect.left - rect.width / 2,
      y: event.clientY - rect.top - rect.height / 2,
    };
  }

  function transform(scale, anchor, target, start = view) {
    view = lightboxTransform(start, scale, {
      width: stage.clientWidth, height: stage.clientHeight,
      imageWidth: image.offsetWidth, imageHeight: image.offsetHeight,
    }, anchor, target);
    image.style.transform = `translate3d(${view.x}px, ${view.y}px, 0) scale(${view.scale})`;
    box.style.removeProperty("--shade");
    box.classList.toggle("zoomed", view.scale > 1);
    $("lightbox-minus").disabled = view.scale === 1;
    $("lightbox-plus").disabled = view.scale === 5;
    $("lightbox-reset").textContent = `${Math.round(view.scale * 100)}%`;
  }

  function reset() {
    pointers.clear();
    gesture = lastTap = null;
    box.classList.remove("is-springing");
    transform(1);
  }

  function show(at) {
    if (at < 0 || at >= images.length) return;
    index = at;
    const source = images[index];
    const caption = source.closest("figure")?.querySelector("figcaption")?.innerText.trim();
    image.alt = source.alt;
    image.src = source.currentSrc || source.src;
    $("lightbox-caption").textContent = caption || source.alt;
    $("lightbox-count").textContent = `${index + 1} / ${images.length}`;
    $("lightbox-prev").disabled = index === 0;
    $("lightbox-next").disabled = index === images.length - 1;
    reset();
    // Keep a single history entry for the viewer. Forward returns to the
    // last image viewed without adding a Back step for each change.
    if (box.open && history.state?.eddyLightbox) {
      const entry = { ...history.state.eddyLightbox, index };
      history.replaceState({ ...history.state, eddyLightbox: entry }, "");
    }
  }

  function open(source, fromHistory = false) {
    const article = $("reader-article");
    images = [...article.querySelectorAll(ARTICLE_IMAGES)];
    // An explicit View Image on an inline icon opens just that icon.
    const standalone = !images.includes(source);
    if (standalone) images = [source];
    box.hidden = false;
    show(images.indexOf(source));
    box.showModal();
    if (!fromHistory) {
      const entry = { item: state.activeItemId, index };
      if (standalone) entry.inline = [...article.querySelectorAll("img.inline-image")].indexOf(source);
      history.pushState({ ...history.state, eddyLightbox: entry }, "");
    }
  }

  function close(fromHistory = false) {
    if (box.hidden) return;
    box.close();
    box.hidden = true;
    reset();
    images = [];
    image.removeAttribute("src");
    image.alt = $("lightbox-caption").textContent = $("lightbox-count").textContent = "";
    if (!fromHistory && history.state?.eddyLightbox) {
      state.suppressNextPop = true;
      history.back();
    }
  }

  function keydown(event) {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    switch (event.key) {
      case "Escape": close(); break;
      case "ArrowLeft": show(index - 1); break;
      case "ArrowRight": show(index + 1); break;
      case "+": case "=": transform(view.scale + 0.5); break;
      case "-": transform(view.scale - 0.5); break;
      case "0": transform(1); break;
      default: return;
    }
    event.preventDefault();
  }

  $("lightbox-prev").addEventListener("click", () => show(index - 1));
  $("lightbox-next").addEventListener("click", () => show(index + 1));
  $("lightbox-minus").addEventListener("click", () => transform(view.scale - 0.5));
  $("lightbox-plus").addEventListener("click", () => transform(view.scale + 0.5));
  $("lightbox-reset").addEventListener("click", () => transform(1));
  $("lightbox-close").addEventListener("click", () => close());
  box.addEventListener("cancel", event => {
    event.preventDefault();
    close();
  });
  box.addEventListener("click", event => {
    if (event.target === box || (event.target === stage && !dragged)) close();
  });
  box.addEventListener("wheel", event => {
    event.preventDefault();
    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? stage.clientHeight : 1;
    const delta = -event.deltaY * unit * (event.ctrlKey ? 0.01 : 0.002);
    transform(view.scale * Math.exp(delta), point(event));
  }, { passive: false });
  image.addEventListener("dblclick", event => {
    // Some browsers also synthesize a mouse dblclick after two taps.
    if (!touchInput) transform(view.scale === 1 ? 2.5 : 1, point(event));
  });
  const resize = new ResizeObserver(() => {
    if (!box.hidden && view.scale > 1) transform(view.scale);
  });
  resize.observe(stage);
  resize.observe(image);

  function pinch() {
    const [a, b] = pointers.values();
    return {
      center: { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2 },
      distance: Math.max(1, Math.hypot(a.x - b.x, a.y - b.y)),
    };
  }

  stage.addEventListener("pointerdown", event => {
    if (event.button !== 0 || pointers.size >= 2) return;
    // Capture on the original target so dragging off an image cannot turn
    // the subsequent click into a backdrop click.
    event.target.setPointerCapture(event.pointerId);
    touchInput = event.pointerType === "touch";
    box.classList.remove("is-springing");
    const start = point(event);
    pointers.set(event.pointerId, start);
    dragged = pointers.size > 1;
    if (dragged) {
      lastTap = null;
      transform(view.scale);
      gesture = { view, pinch: pinch() };
    } else {
      gesture = { view, start, time: event.timeStamp };
    }
  });

  stage.addEventListener("pointermove", event => {
    if (!pointers.has(event.pointerId)) return;
    const current = point(event);
    pointers.set(event.pointerId, current);
    if (pointers.size === 2) {
      const { center, distance } = pinch();
      const start = gesture.pinch;
      transform(gesture.view.scale * distance / start.distance, start.center, center, gesture.view);
      return;
    }
    const dx = current.x - gesture.start.x;
    const dy = current.y - gesture.start.y;
    if (Math.hypot(dx, dy) > 6) dragged = true;
    if (gesture.view.scale > 1) {
      transform(gesture.view.scale, gesture.start, current, gesture.view);
    } else if (event.pointerType === "touch" && !gesture.afterPinch && dragged) {
      const across = Math.abs(dx) > Math.abs(dy);
      const down = across ? 0 : Math.max(0, dy);
      const progress = Math.min(1, down / 240);
      image.style.transform = `translate3d(${across ? dx * 0.5 : 0}px, ${down}px, 0) scale(${1 - 0.12 * progress})`;
      box.style.setProperty("--shade", String(0.9 - progress * 0.65));
    }
  });

  function finishPointer(event) {
    if (!pointers.delete(event.pointerId)) return;
    if (pointers.size) {
      // Rebase on the remaining finger, allowing a pan but never a swipe.
      gesture = { view, start: pointers.values().next().value, afterPinch: true };
      return;
    }
    const { start, time, afterPinch } = gesture;
    gesture = null;
    if (afterPinch || event.pointerType !== "touch") return;
    const end = point(event);
    const dx = end.x - start.x;
    const dy = end.y - start.y;
    const elapsed = event.timeStamp - time;
    const released = event.type === "pointerup";
    if (released && !dragged && event.target === image && elapsed < 300) {
      if (lastTap && event.timeStamp - lastTap.time < 320 &&
          Math.hypot(end.x - lastTap.x, end.y - lastTap.y) < 28) {
        transform(view.scale === 1 ? 2.5 : 1, end);
        lastTap = null;
      } else {
        lastTap = { ...end, time: event.timeStamp };
      }
      return;
    }
    lastTap = null;
    if (view.scale > 1) return;
    const action = released && lightboxSwipe(dx, dy, elapsed);
    if (action === "dismiss") return close();
    if (action === "next" && index < images.length - 1) return show(index + 1);
    if (action === "previous" && index > 0) return show(index - 1);
    box.classList.add("is-springing");
    transform(1);
  }
  stage.addEventListener("pointerup", finishPointer);
  stage.addEventListener("pointercancel", finishPointer);
  stage.addEventListener("lostpointercapture", finishPointer);
  return { open, close, keydown };
}

/* ---------- Event Wiring ---------- */

// Reuse the same controls and listeners when crossing the mobile breakpoint.
function arrangeToolbars(phone) {
  const root = document.documentElement;
  if (root.classList.contains("is-phone") === phone) return;
  root.classList.toggle("is-phone", phone);
  const settings = $("btn-settings");
  const filter = $("list-filter-switch");
  const clear = $("btn-clear-search");
  if (phone) {
    document.querySelector(".sidebar-strip").append(settings);
    document.querySelector(".list-strip .strip-right").before(filter, clear);
  } else {
    $("sidebar-mode-bar").append(settings);
    $("list-filter-bar").append(filter);
    $("list-title").after(clear);
  }
}

function wireEvents() {
  lightbox = setupLightbox();
  window.addEventListener("popstate", () => {
    if (state.suppressNextPop) {
      state.suppressNextPop = false;
      return;
    }
    if (!$("dialog-modal").hidden) {
      finishDialog(false);
      return;
    }
    if (!$("lightbox").hidden) {
      lightbox.close(true);
      return;
    }
    const entry = history.state?.eddyLightbox;
    if (entry) {
      const article = $("reader-article");
      const source = entry.inline == null ? article.querySelectorAll(ARTICLE_IMAGES)[entry.index]
        : article.querySelectorAll("img.inline-image")[entry.inline];
      if (source && entry.item === state.activeItemId) lightbox.open(source, true);
      return;
    }
    if (state.paletteOpen) {
      closeSearchPalette();
      return;
    }
    if (!$("add-modal").hidden) {
      $("add-modal").hidden = true;
      return;
    }
    if (isSettingsOpen()) {
      closeAiModal({ fromPopState: true });
      return;
    }
    if (!$("context-menu").hidden || POPOVER_IDS.some((id) => !$(id).hidden)) {
      closePopovers();
      return;
    }
    if (state.tocOpen && state.tier === "narrowest") {
      state.tocOpen = false;
      syncTocClasses();
      return;
    }
    if (state.tier === "narrowest" && state.place === "reader") {
      go("list", { fromPopState: true });
    } else if (state.tier === "narrowest" && state.place === "sidebar") {
      go("list", { fromPopState: true });
    }
  });

  // Native-style modal dialog events
  $("dialog-form").addEventListener("submit", (e) => {
    e.preventDefault();
    finishDialog(true);
  });
  $("dialog-cancel").addEventListener("click", () => finishDialog(false));
  $("dialog-modal").addEventListener("click", (e) => {
    if (e.target === $("dialog-modal")) finishDialog(false);
  });

  // Global custom context menu (Shift+Right-Click & text inputs pass through to browser)
  document.addEventListener("contextmenu", (e) => {
    if (e.shiftKey) return;
    if (
      e.target instanceof Element &&
      e.target.closest("input, textarea, select, [contenteditable='true']")
    ) {
      return;
    }
    e.preventDefault();
    if (
      ($("pair-view") && !$("pair-view").hidden) ||
      !$("dialog-modal").hidden ||
      !$("add-modal").hidden ||
      isSettingsOpen() ||
      !$("search-modal").hidden ||
      !$("lightbox").hidden
    ) {
      closePopovers();
      return;
    }
    const resolved = resolveContextMenu(e.target);
    if (!resolved || resolved.items.length === 0) {
      closePopovers();
      return;
    }
    openContextMenu(resolved, { x: e.clientX, y: e.clientY });
  });

  $("context-menu").addEventListener("click", (e) => {
    e.stopPropagation();
    const backBtn = e.target.closest("[data-ctx-back]");
    if (backBtn && state.ctx && state.ctx.stack.length > 1) {
      state.ctx.stack.pop();
      renderMobileContextTop();
      return;
    }
    const btn = e.target.closest(".ctx-item");
    if (!btn) return;
    activateContextItem("main", Number(btn.dataset.ctxIdx), btn);
  });
  $("context-menu").addEventListener("mouseover", (e) => {
    if (isMobileMenuViewport() || !state.ctx) return;
    const btn = e.target.closest(".ctx-item");
    if (!btn || btn.disabled) return;
    const idx = Number(btn.dataset.ctxIdx);
    const item = state.ctx.stack[state.ctx.stack.length - 1]?.items?.[idx];
    if (!item) return;
    if (item.submenu || item.loadSubmenu) {
      if (state.ctx.subParentIdx !== idx) {
        openSubmenuForItem(item, idx, btn, false);
      }
    } else if (state.ctx.subParentIdx >= 0) {
      closeDesktopSubmenu();
    }
  });
  $("context-submenu").addEventListener("click", (e) => {
    e.stopPropagation();
    const btn = e.target.closest(".ctx-item");
    if (!btn) return;
    activateContextItem("sub", Number(btn.dataset.ctxIdx), btn);
  });

  for (const scrollerId of ["sidebar-scroll", "list-scroll", "reader-scroll", "reader-outgoing", "toc-list"]) {
    $(scrollerId).addEventListener(
      "scroll",
      () => {
        if (!$("context-menu").hidden) closeContextMenu();
      },
      { passive: true }
    );
  }

  // Pairing form
  $("pair-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const btn = $("pair-submit");
    const errEl = $("pair-error");
    errEl.textContent = "";
    btn.disabled = true;
    try {
      const session = await withAuthLock(async () => {
        const paired = await pairDevice($("pair-code").value.trim(), $("pair-name").value.trim());
        clearTimeout(logoutTimer);
        await clearAllPrivateData();
        activateSession(paired, true);
        await saveSessionCache(paired).catch(storageError);
        return paired;
      });
      $("pair-code").value = "";
      if (sessionCurrent(sessionGeneration)) await enterApp(session, { offline: false });
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
    }
  });

  // Lead sidebar toggle / back / close buttons
  $("btn-sidebar-toggle").addEventListener("click", toggleSidebarAction);
  $("btn-list-sidebar").addEventListener("click", toggleSidebarAction);
  $("btn-reader-sidebar").addEventListener("click", toggleSidebarAction);
  $("btn-reader-back").addEventListener("click", () => go("list"));
  $("btn-reader-close").addEventListener("click", () => {
    if (state.tier === "wide" || state.tier === "medium") {
      closeActiveItem();
    } else {
      flushProgress(true).catch(() => {});
      go("list");
    }
  });

  // Dismissal shields on sunken columns
  $("reader-dismiss-shield").addEventListener("click", () => {
    if (state.layout?.dismissal) go(state.layout.dismissal);
  });
  $("list-dismiss-shield").addEventListener("click", () => {
    if (state.layout?.dismissal) go(state.layout.dismissal);
  });

  // Sidebar interactions (including smooth in-place folder collapse)
  $("sidebar-body").addEventListener("click", async (e) => {
    if (performance.now() < state.suppressClickUntil) return;
    const caret = e.target.closest("[data-toggle-folder]");
    if (caret) {
      e.stopPropagation();
      const name = caret.dataset.toggleFolder;
      const wrap = caret.closest(".side-folder");
      const nowOpen = state.collapsedFolders.has(name);
      if (nowOpen) state.collapsedFolders.delete(name);
      else state.collapsedFolders.add(name);
      localStorage.setItem(
        "eddy.web.collapsedFolders",
        JSON.stringify([...state.collapsedFolders].sort())
      );
      if (wrap) {
        wrap.classList.toggle("is-open", nowOpen);
        caret.title = nowOpen ? "Fold folder" : "Unfold folder";
      } else {
        renderSidebar();
      }
      return;
    }

    const smartBtn = e.target.closest("[data-smart]");
    if (smartBtn) {
      chooseSelection({ type: "smart", smart: smartBtn.dataset.smart });
      return;
    }

    if (e.target.closest("[data-saved]")) {
      chooseSelection({ type: "saved" });
      return;
    }

    const collBtn = e.target.closest("[data-coll-kind]");
    if (collBtn) {
      chooseSelection({ type: "kind", kind: collBtn.dataset.collKind });
      return;
    }

    const folderBtn = e.target.closest("[data-folder]");
    if (folderBtn) {
      chooseSelection({ type: "folder", folder: folderBtn.dataset.folder });
      return;
    }

    const feedBtn = e.target.closest("[data-feed]");
    if (feedBtn) {
      chooseSelection({
        type: "feed",
        feed: feedBtn.dataset.feed,
        title: feedBtn.dataset.feedTitle,
      });
      return;
    }

    const tagBtn = e.target.closest("[data-tag]");
    if (tagBtn) {
      chooseSelection({ type: "tag", tag: tagBtn.dataset.tag });
    }
  });

  // Graceful favicon fallbacks in Sidebar and Middle List
  $("sidebar-body").addEventListener(
    "error",
    (e) => {
      const img = e.target;
      if (img && img.tagName === "IMG" && img.classList.contains("feed-icon")) {
        const iconSlot = img.parentElement;
        if (iconSlot) iconSlot.innerHTML = ICON_SVG.feed;
      }
    },
    true
  );
  $("item-list").addEventListener(
    "error",
    (e) => {
      const img = e.target;
      if (img && img.tagName === "IMG" && img.classList.contains("feed-icon-sm")) {
        img.classList.add("feed-icon-broken");
      }
    },
    true
  );

  // Refresh button
  $("btn-refresh").addEventListener("click", async () => {
    const btn = $("btn-refresh");
    btn.disabled = true;
    setSyncFooter("refreshing");
    try {
      const generation = sessionGeneration;
      const session = await refreshServer();
      if (!sessionCurrent(generation)) return;
      if (session.device_id !== state.session.device_id || session.server_id !== state.session.server_id) {
        showPairView("Session changed. Reload to continue.");
        return;
      }
      state.session = session;
      setOfflineState(false);
      saveSessionCache(state.session).catch(storageError);
      updateSessionInfo();
      await flushOfflineQueue();
      await Promise.all([loadNavigation(), loadList(true, { retainPages: true })]);
      setSyncFooter("live");
      if (!state.newArticles) toast("Refreshed.");
    } catch (err) {
      setSyncFooter("offline");
      handleError(err);
    } finally {
      btn.disabled = false;
    }
  });

  // Middle list filter switch (Starred | Unread | Reading | All)
  $("list-filter-switch").addEventListener("click", (e) => {
    const seg = e.target.closest("[data-filter]");
    if (!seg) return;
    const next = seg.dataset.filter;
    if (next === state.listFilter) return;
    state.listFilter = next;
    state.readHere.clear();
    persistReadingState();
    loadList(true).catch(handleError);
  });

  // Mark all read
  $("btn-mark-all-read").addEventListener("click", async () => {
    const scope = selectionRpcScope();
    const maxPub = state.items.reduce(
      (max, it) => Math.max(max, Number(it.published_at) || 0),
      0
    );
    const before = maxPub > 0 ? maxPub : Date.now();
    try {
      const preview = await rpc("items.read_all", {
        scope,
        before,
        dry_run: true,
      });
      if (!preview.count) {
        toast("Nothing unread to mark.");
        return;
      }
      const res = await showDialog({
        title: "Mark All as Read",
        message: `Mark ${preview.count} unread ${preview.count === 1 ? "article" : "articles"} as read?`,
        confirmLabel: "Mark as Read",
      });
      if (!res.confirmed) return;
      await rpc("items.read_all", { scope, before, dry_run: false });
      state.readHere.clear();
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      toast(`Marked ${preview.count} articles as read.`);
    } catch (err) {
      handleError(err);
    }
  });

  // Search button & clear search chip
  $("btn-search").addEventListener("click", openSearchPalette);
  $("btn-clear-search").addEventListener("click", () => {
    state.searchQuery = "";
    state.searchHits = null;
    state.readHere.clear();
    renderSidebar();
    loadList(true).catch(handleError);
  });

  // Search Palette modal events
  $("search-modal").addEventListener("click", (e) => {
    if (e.target === $("search-modal")) closeSearchPalette();
  });
  $("palette-input").addEventListener("input", () => {
    clearTimeout(state.paletteTimer);
    const q = $("palette-input").value.trim();
    $("palette-pin-btn").hidden = !q;
    state.paletteTimer = setTimeout(() => runPaletteSearch(q), 150);
  });
  $("palette-input").addEventListener("keydown", (e) => {
    if (e.key === "ArrowDown") {
      e.preventDefault();
      if (state.paletteItems.length > 0) {
        state.paletteSelected = Math.min(state.paletteItems.length - 1, state.paletteSelected + 1);
        renderPaletteResults();
      }
    } else if (e.key === "ArrowUp") {
      e.preventDefault();
      if (state.paletteItems.length > 0) {
        state.paletteSelected = Math.max(0, state.paletteSelected - 1);
        renderPaletteResults();
      }
    } else if (e.key === "Enter") {
      e.preventDefault();
      if (state.paletteItems.length > 0) {
        activatePaletteIndex(state.paletteSelected);
      } else {
        const q = $("palette-input").value.trim();
        if (q) {
          closeSearchPalette();
          state.searchQuery = q;
          renderSidebar();
          loadList(true).catch(handleError);
        }
      }
    }
  });
  $("palette-pin-btn").addEventListener("click", () => {
    const q = $("palette-input").value.trim();
    if (!q) return;
    closeSearchPalette();
    state.searchQuery = q;
    if (state.tier === "narrowest") go("list");
    renderSidebar();
    loadList(true).catch(handleError);
  });
  $("palette-results").addEventListener("click", (e) => {
    const row = e.target.closest("[data-palette-idx]");
    if (row) activatePaletteIndex(Number(row.dataset.paletteIdx));
  });

  // Collection Sort popover
  $("btn-sort-collection").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("sort-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden) {
      updateSortMenu();
      $("btn-sort-collection").classList.add("on");
      positionPopover(pop, $("btn-sort-collection"));
    }
  });
  $("sort-popover").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-sort]");
    if (!btn) return;
    state.collectionSort = btn.dataset.sort;
    localStorage.setItem("eddy.web.collSort", state.collectionSort);
    closePopovers();
    loadList(true).catch(handleError);
  });

  // List clicks & pagination
  $("item-list").addEventListener("click", (e) => {
    if (performance.now() < state.suppressClickUntil) return;
    const itemBtn = e.target.closest("[data-item-id]");
    if (itemBtn) {
      openItem(itemBtn.dataset.itemId, { entryId: null });
      return;
    }
    const collBtn = e.target.closest("[data-coll-open]");
    if (collBtn) {
      state.readingOrder = state.collectionRows;
      openItem(collBtn.dataset.collOpen, { entryId: collBtn.dataset.collEntry });
    }
  });
  $("btn-load-more").addEventListener("click", loadMoreItems);

  // Reader toolbar actions
  $("btn-toc").addEventListener("click", () => {
    state.tocOpen = !state.tocOpen;
    if (state.tier !== "narrowest") {
      localStorage.setItem("eddy.web.tocOpen", String(state.tocOpen));
    }
    syncTocClasses();
  });
  $("toc-close").addEventListener("click", () => {
    state.tocOpen = false;
    if (state.tier !== "narrowest") localStorage.setItem("eddy.web.tocOpen", "false");
    syncTocClasses();
  });
  $("toc-scrim").addEventListener("click", () => {
    state.tocOpen = false;
    syncTocClasses();
  });
  $("toc-list").addEventListener("click", (e) => {
    if (performance.now() < state.suppressClickUntil) return;
    const row = e.target.closest("[data-toc-item]");
    if (!row) return;
    if (state.tier === "narrowest") {
      state.tocOpen = false;
      syncTocClasses();
    }
    openItem(row.dataset.tocItem);
  });

  $("pdf-prev").addEventListener("click", () => displayPdfPage((state.reader.resume?.page ?? 0) - 1, true));
  $("pdf-next").addEventListener("click", () => displayPdfPage((state.reader.resume?.page ?? 0) + 1, true));
  $("view-pdf").addEventListener("click", () => {
    if (state.pdfMode === "pdf") return;
    flushProgress(true).catch(handleError);
    state.pdfMode = "pdf";
    persistReadingState();
    renderReader();
  });
  $("view-text").addEventListener("click", () => {
    if (state.pdfMode === "text") return;
    state.pdfMode = "text";
    persistReadingState();
    renderReader();
  });

  const preference = $("preferred-translation");
  preference.value = preferredTranslation();
  preference.addEventListener("change", () => localStorage.setItem("eddy.web.readingMode", preference.value));
  const translateButton = $("btn-translate");
  let holdTimer;
  let held = false;
  const showLayout = (e) => {
    e.preventDefault();
    e.stopPropagation();
    if (!state.reader) return;
    closePopovers();
    updateTranslateMenu();
    positionPopover($("translate-popover"), translateButton);
  };
  translateButton.addEventListener("contextmenu", showLayout);
  translateButton.addEventListener("pointerdown", (e) => {
    held = false;
    if (e.pointerType === "touch") holdTimer = setTimeout(() => { held = true; showLayout(e); }, 500);
  });
  for (const type of ["pointercancel", "pointerup", "pointerleave"]) {
    translateButton.addEventListener(type, () => clearTimeout(holdTimer));
  }
  translateButton.addEventListener("click", (e) => {
    e.stopPropagation();
    if (!state.reader) return;
    if (held) { held = false; return; }
    closePopovers();
    const action = translationAction(state.translatingItemId, state.readingMode, state.reader.translation?.complete);
    if (action === "stop") {
      cancelActiveTranslation();
      renderReader({ preserveScroll: true });
    } else if (action === "original") {
      setReadingMode("original");
    } else {
      setReadingMode(preferredTranslation());
    }
  });
  $("translate-popover").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-reading-mode]");
    if (!btn) return;
    closePopovers();
    setReadingMode(btn.dataset.readingMode);
  });
  $("btn-retranslate").addEventListener("click", () => {
    closePopovers();
    if (!state.reader) return;
    if (state.readingMode === "original") {
      state.readingMode = preferredTranslation();
    }
    rememberTranslation(state.readingMode);
    startItemTranslation({ force: true });
  });
  $("btn-open-ai-settings-tr").addEventListener("click", () => {
    openAiModal("ai");
  });
  $("translation-bar-cancel").addEventListener("click", () => {
    cancelActiveTranslation();
  });
  $("translation-bar-retry").addEventListener("click", () => {
    rememberTranslation(state.readingMode);
    startItemTranslation({ acceptChange: $("translation-bar-retry").textContent === "Continue with New Model" });
  });

  $("btn-summary").addEventListener("click", () => {
    if (!state.reader) return;
    state.showSummary = !state.showSummary;
    renderSummaryPanel(state.reader);
    if (state.showSummary && !state.reader.summary && state.ai?.summary_configured) {
      triggerSummarize(false);
    }
  });
  $("summary-close").addEventListener("click", () => {
    state.showSummary = false;
    renderSummaryPanel(state.reader);
  });
  $("summary-regenerate").addEventListener("click", () => {
    triggerSummarize(true);
  });
  $("summary-panel-body").addEventListener("click", (e) => {
    if (e.target.closest("[data-open-ai-summary]")) {
      openAiModal("ai", "summary");
      return;
    }
    if (e.target.closest("[data-generate-summary]")) {
      triggerSummarize(false);
    }
  });

  // Typography popover (AA)
  $("btn-typography").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("typography-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden) {
      $("btn-typography").classList.add("on");
      positionPopover(pop, $("btn-typography"));
    }
  });

  $("btn-fulltext").addEventListener("click", toggleFullText);
  $("btn-star").addEventListener("click", () => {
    const item = state.reader?.item;
    if (!item) return;
    markItemState(item.id, item.starred ? "unstar" : "star").catch(handleError);
  });
  $("btn-read").addEventListener("click", () => {
    const item = state.reader?.item;
    if (!item) return;
    markItemState(item.id, readingMarks(item)[0]).catch(handleError);
  });
  $("btn-delete-item").addEventListener("click", deleteActiveItem);

  $("seq-prev").addEventListener("click", () => openNeighbor("previous"));
  $("seq-next").addEventListener("click", () => openNeighbor("next"));

  // Tags popover
  $("btn-tags").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("tags-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden && state.reader) {
      renderTagsPopover();
      $("btn-tags").classList.add("on");
      positionPopover(pop, $("btn-tags"));
    }
  });
  $("tags-popover-list").addEventListener("change", (e) => {
    const box = e.target.closest("[data-tag-toggle]");
    if (box) setTagOnActive(box.dataset.tagToggle, box.checked);
  });
  $("tags-popover-form").addEventListener("submit", (e) => {
    e.preventDefault();
    const input = $("tags-popover-input");
    const name = input.value.trim();
    if (!name) return;
    input.value = "";
    setTagOnActive(name, true);
  });

  // Sidebar bottom Settings entry & Sign Out
  $("btn-settings").addEventListener("click", () => {
    openAiModal();
  });
  $("btn-sign-out").addEventListener("click", async () => {
    closeAiModal({ fromPopState: true });
    signOut().catch(handleError);
  });

  // PWA Install actions (Sidebar dismissible banner & Settings)
  const triggerInstall = async () => {
    if (!state.pwa) return;
    const outcome = await state.pwa.promptInstall();
    if (outcome === "accepted") {
      toast("Installing Eddy\u2026");
    }
  };
  $("btn-install-banner")?.addEventListener("click", triggerInstall);
  $("btn-settings-install")?.addEventListener("click", triggerInstall);
  $("btn-install-dismiss")?.addEventListener("click", () => {
    state.pwa?.dismissBanner();
  });

  // Offline storage controls in Settings -> Device
  $("settings-auto-prefetch")?.addEventListener("change", (e) => {
    state.autoPrefetch = Boolean(e.target.checked);
    setAutoPrefetchEnabled(state.autoPrefetch);
    if (state.autoPrefetch) {
      scheduleAutoPrefetch(500);
    } else {
      abortPrefetch();
    }
  });
  $("btn-offline-sync-now")?.addEventListener("click", async () => {
    if (state.isOffline) {
      toast("Connect to your server to cache articles.");
      return;
    }
    const btn = $("btn-offline-sync-now");
    btn.disabled = true;
    toast("Caching recent articles offline\u2026");
    try {
      const count = await runAutoPrefetch({ manual: true });
      await refreshOfflineStatsUi();
      toast(
        count > 0
          ? `Cached ${count} ${count === 1 ? "article" : "articles"} offline.`
          : "Recent articles are already cached."
      );
    } catch (err) {
      handleError(err);
    } finally {
      btn.disabled = false;
    }
  });
  $("btn-offline-clear")?.addEventListener("click", async () => {
    const res = await showDialog({
      title: "Clear Offline Cache",
      message: "Remove cached articles, lists, images, and PDFs from this browser? Unsynced reading progress will be kept.",
      confirmLabel: "Clear Cache",
      danger: true,
    });
    if (!res.confirmed) return;
    abortPrefetch();
    await clearOfflineContentCache();
    await refreshCachedReaderSets();
    await refreshOfflineStatsUi();
    if (isCollectionSelection()) renderCollectionList(currentCollectionView());
    else renderItemList();
    toast("Offline cache cleared.");
  });

  $("dismiss-resume").addEventListener("click", () => dismissResumeBanner());
  $("back-local").addEventListener("click", backToLocalPosition);
  $("more-back-local").addEventListener("click", backToLocalPosition);

  // Compact reader More actions sheet
  $("popover-backdrop").addEventListener("click", closePopovers);
  $("btn-reader-more").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("more-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden && state.reader) {
      renderMorePopover();
      $("btn-reader-more").classList.add("on");
      positionPopover(pop, $("btn-reader-more"));
    }
  });
  $("more-reading-mode").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-reading-mode]");
    if (!btn) return;
    closePopovers();
    setReadingMode(btn.dataset.readingMode);
  });
  $("more-summary").addEventListener("click", () => {
    if (!state.reader) return;
    closePopovers();
    state.showSummary = !state.showSummary;
    renderSummaryPanel(state.reader);
    if (state.showSummary && !state.reader.summary && state.ai?.summary_configured) {
      triggerSummarize(false);
    }
  });
  $("more-fulltext").addEventListener("click", () => {
    closePopovers();
    toggleFullText();
  });
  $("more-tags").addEventListener("click", (e) => {
    e.stopPropagation();
    if (!state.reader) return;
    closePopovers();
    renderTagsPopover();
    $("btn-reader-more").classList.add("on");
    positionPopover($("tags-popover"), $("btn-reader-more"));
  });
  $("more-offline")?.addEventListener("click", () => {
    const b = state.reader;
    if (!b) return;
    closePopovers();
    if (b.series) {
      saveSeriesOffline(b.series.id, b.series.title || "Series");
    } else {
      saveItemOffline(b.item.id, b.item.title || "Article");
    }
  });
  $("more-download-pdf").addEventListener("click", closePopovers);
  $("more-original").addEventListener("click", closePopovers);
  $("more-ai-settings").addEventListener("click", () => {
    openAiModal("ai");
  });
  $("more-delete").addEventListener("click", () => {
    closePopovers();
    deleteActiveItem();
  });

  document.addEventListener("click", (e) => {
    if (
      !e.target.closest(".popover-menu") &&
      !e.target.closest("[data-pick-code-lang]") &&
      !e.target.closest("#btn-reader-more") &&
      !e.target.closest("#btn-typography") &&
      !e.target.closest("#btn-translate") &&
      !e.target.closest("#btn-sort-collection") &&
      !e.target.closest("#btn-tags")
    ) {
      closePopovers();
    }
  });

  // Reader article interactions
  $("reader-stage").addEventListener("click", async (e) => {
    if (!e.target.closest("#reader-article")) return;
    const threadAction = e.target.closest(".reply-toggle, [data-thread-action]");
    if (threadAction) {
      changeThread(threadAction);
      return;
    }
    const langBtn = e.target.closest("[data-pick-code-lang]");
    if (langBtn && state.reader?.item?.id) {
      e.stopPropagation();
      const codeBlock = langBtn.closest(".doc-code");
      const blockId = codeBlock?.dataset.blockId || "";
      if (blockId) {
        const items = buildCodeLanguageSubmenu(
          state.reader.item.id,
          blockId,
          codeBlock.dataset.codeLang || ""
        );
        openContextMenu(
          { title: "Syntax Language", targetEl: codeBlock, items },
          { anchorEl: langBtn }
        );
      }
      return;
    }

    const copyBtn = e.target.closest(".code-copy-btn");
    if (copyBtn) {
      const codeEl = copyBtn.closest(".doc-code")?.querySelector("code");
      if (codeEl && navigator.clipboard) {
        try {
          await navigator.clipboard.writeText(codeEl.textContent || "");
          copyBtn.textContent = "Copied";
          setTimeout(() => {
            copyBtn.textContent = "Copy";
          }, 1400);
        } catch (_) {}
      }
      return;
    }

    const epubLink = e.target.closest("[data-epub-link]");
    if (epubLink) {
      e.preventDefault();
      try {
        const res = await resolveLink(epubLink.dataset.epubLink);
        if (res.item_id) openItem(res.item_id);
        else toast("Chapter link not found.");
      } catch (err) {
        handleError(err);
      }
      return;
    }

    if (e.target.closest(".article-next, .article-prev")) {
      openNeighbor(e.target.closest(".article-next") ? "next" : "previous");
      return;
    }

    const chapterBtn = e.target.closest("[data-open-chapter]");
    if (chapterBtn) {
      openItem(chapterBtn.dataset.openChapter, { arrival: chapterBtn.dataset.dir });
      return;
    }

    const untagBtn = e.target.closest("[data-untag]");
    if (untagBtn) {
      setTagOnActive(untagBtn.dataset.untag, false);
      return;
    }

    const img = e.target.closest(ARTICLE_IMAGES);
    if (img && !img.closest("a[href]")) lightbox.open(img);
  });

  // A resize, image decode or translation reflow can fire scroll events.
  // Unlock an unread article only on movement following user input.
  const scrollIntent = (event) => {
    // Only a pointer on the scroller itself can be a scrollbar drag.
    // A tap on an article image may be followed by an unrelated reflow.
    if (event?.type === "pointerdown" && event.target !== event.currentTarget) return;
    if (state.progressLocked || state.remoteResume) state.scrollIntentUntil = performance.now() + 1000;
  };
  for (const type of ["wheel", "touchmove", "pointerdown"]) {
    $("reader-scroll").addEventListener(type, scrollIntent, { passive: true });
  }
  document.addEventListener("keydown", e => {
    if (hasModalOpen()) return;
    if (["ArrowDown", "ArrowUp", "PageDown", "PageUp", "Home", "End", " "].includes(e.key)) scrollIntent();
  });

  // Scroll progress tracking & edge-settle timestamp
  $("reader-stage").addEventListener(
    "scroll",
    (e) => {
      if (e.target.id !== "reader-scroll") return;
      const top = e.target.scrollTop;
      // Height can change before the resize event. Remember whether this
      // particular article was pinned to the bottom in the old viewport.
      state.readerAtEnd = e.target.scrollHeight - top - e.target.clientHeight < 1 ? state.reader?.item.id : null;
      if (Math.abs(top - state.lastReaderScrollTop) > 0.5) {
        const active = performance.now() < state.scrollIntentUntil;
        if (active) {
          state.progressLocked = false;
          if (!$("resume-banner").hidden) dismissResumeBanner();
        }
        // Hiding the banner can increase the viewport and clamp scrollTop
        // near the end. That reflow alone must not accept a remote position.
        if (active || !state.remoteResume) state.restoredPoint = null;
        state.lastReaderScrollTop = top;
        state.lastScrollTopChangeAt = performance.now();
      }
      if (!state.progressLocked) scheduleProgressReport();
    },
    { passive: true, capture: true }
  );
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
      persistReadingState();
      flushProgress(true, true).catch(() => {});
    }
  });
  window.addEventListener("pagehide", () => {
    persistReadingState();
    flushProgress(true, true).catch(() => {});
  });
  window.addEventListener("offline", () => {
    setOfflineState(true);
  });
  window.addEventListener("storage", event => {
    if (event.key === SESSION_KEY && !sessionCurrent(sessionGeneration)) {
      showPairView(logoutPending() ? LOCKED_MESSAGE : "Session changed. Reload to continue.");
    } else if (event.key === QUEUE_KEY && state.session) {
      loadOfflineQueue().then(q => updatePending(q.length, q[0]?.retryAt)).catch(storageError);
    }
  });
  window.addEventListener("pageshow", () => {
    if (state.session && !sessionCurrent(sessionGeneration)) showPairView();
  });
  window.addEventListener("online", () => {
    if (logoutPending()) retryLogout();
    else if (state.session) {
      revalidateOnline().catch(() => {});
    }
  });

  // Settings Drawer (Reading, Server AI, Offline & Device)
  $("ai-modal-close").addEventListener("click", () => closeAiModal());
  $("ai-modal-cancel").addEventListener("click", () => closeAiModal());
  $("ai-modal-done").addEventListener("click", () => closeAiModal());
  $("settings-scrim").addEventListener("click", () => closeAiModal());
  $("ai-tabs").addEventListener("click", (e) => {
    const b = e.target.closest("[data-ai-tab]");
    if (b) switchAiTab(b.dataset.aiTab);
  });
  wireAiFields();
  $("ai-roles").addEventListener("click", e => {
    const button = e.target.closest("[data-ai-role]");
    if (button) switchAiRole(button.dataset.aiRole);
  });
  $("ai-tr-proto").addEventListener("click", (e) => {
    const b = e.target.closest("[data-proto]");
    if (b) setAiProto("translation", b.dataset.proto);
  });
  $("ai-sum-proto").addEventListener("click", (e) => {
    const b = e.target.closest("[data-proto]");
    if (b) setAiProto("summary", b.dataset.proto);
  });
  $("ai-share-provider").addEventListener("change", syncAiShareState);
  $("ai-tr-conc").addEventListener("input", (e) => {
    $("ai-tr-conc-val").textContent = String(e.target.value);
  });
  $("ai-sum-conc").addEventListener("input", (e) => {
    $("ai-sum-conc-val").textContent = String(e.target.value);
  });
  $("ai-tr-key").addEventListener("input", () => {
    state.aiTrRemoveKey = false;
  });
  $("ai-sum-key").addEventListener("input", () => {
    state.aiSumRemoveKey = false;
  });
  $("ai-tr-remove-key").addEventListener("click", () => {
    state.aiTrRemoveKey = true;
    $("ai-tr-key").value = "";
    $("ai-tr-key").placeholder = "Will be removed on Save";
    $("ai-tr-remove-key").hidden = true;
  });
  $("ai-sum-remove-key").addEventListener("click", () => {
    state.aiSumRemoveKey = true;
    $("ai-sum-key").value = "";
    $("ai-sum-key").placeholder = "Will be removed on Save";
    $("ai-sum-remove-key").hidden = true;
  });
  $("ai-tr-test").addEventListener("click", () => runAiTest("translation"));
  $("ai-sum-test").addEventListener("click", () => runAiTest("summary"));
  $("ai-form").addEventListener("submit", saveAiModal);

  // Add Modal
  $("btn-add").addEventListener("click", () => openAddModal("url"));
  $("add-modal-close").addEventListener("click", () => {
    $("add-modal").hidden = true;
  });
  $("add-modal").addEventListener("click", (e) => {
    if (e.target === $("add-modal")) $("add-modal").hidden = true;
  });
  $("add-tabs").addEventListener("click", (e) => {
    const b = e.target.closest("[data-tab]");
    if (b) switchAddTab(b.dataset.tab);
  });

  $("form-add-url").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-url-input").value.trim();
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    const btn = e.target.querySelector("button[type=submit]");
    btn.disabled = true;
    btn.textContent = "Saving\u2026";
    try {
      const added = await rpc("add.url", { url });
      $("add-url-input").value = "";
      $("add-modal").hidden = true;
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      openItem(added.id, { goReader: true });
      toast(added.existing ? "Already saved." : "Page saved.");
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Save Page";
    }
  });

  $("form-add-note").addEventListener("submit", async (e) => {
    e.preventDefault();
    const title = $("add-note-title").value.trim() || null;
    const body = $("add-note-body").value;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    try {
      const added = await rpc("add.text", { title, body, html: false, url: null });
      $("add-note-title").value = "";
      $("add-note-body").value = "";
      $("add-modal").hidden = true;
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      openItem(added.id, { goReader: true });
      toast("Note saved.");
    } catch (err) {
      errEl.textContent = err.message;
    }
  });

  $("form-add-feed").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-feed-url").value.trim();
    const folder = $("add-feed-folder").value.trim() || null;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    const btn = e.target.querySelector("button[type=submit]");
    btn.disabled = true;
    btn.textContent = "Subscribing\u2026";
    try {
      const added = await rpc("feeds.add", { url, folder });
      $("add-feed-url").value = "";
      $("add-feed-folder").value = "";
      $("add-modal").hidden = true;
      await loadNavigation();
      chooseSelection({ type: "feed", feed: added.id, title: added.title });
      toast(`Subscribed to ${added.title}.`);
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Subscribe";
    }
  });

  $("btn-detect-series").addEventListener("click", async () => {
    const url = $("add-series-url").value.trim();
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    if (!url) return;
    const btn = $("btn-detect-series");
    btn.disabled = true;
    btn.textContent = "Detecting\u2026";
    try {
      const res = await rpc("series.detect", { url });
      if (!res.found) {
        errEl.textContent = "No table of contents detected on that page.";
        $("series-preview").hidden = true;
      } else {
        $("add-series-title").value = res.title || "";
        $("series-preview-count").textContent = `${res.chapters.length} chapters found`;
        $("series-preview-list").innerHTML = res.chapters
          .map((ch, idx) => `<div>${idx + 1}. ${escapeHtml(ch.title)}</div>`)
          .join("");
        $("series-preview").hidden = false;
      }
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Detect Chapters";
    }
  });

  $("form-add-series").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-series-url").value.trim();
    const title = $("add-series-title").value.trim() || null;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    try {
      const created = await rpc("series.create", { url, title });
      $("add-series-url").value = "";
      $("series-preview").hidden = true;
      $("add-modal").hidden = true;
      await loadNavigation();
      chooseSelection({ type: "kind", kind: "web_series" });
      const info = await rpc("series.get", { id: created.id });
      if (info.next_item_id) openItem(info.next_item_id, { goReader: true });
      toast(`Created series "${created.title}".`);
    } catch (err) {
      errEl.textContent = err.message;
    }
  });

  // Keyboard shortcuts (matching macOS Eddy)
  document.addEventListener("keydown", (e) => {
    if ($("pair-view") && !$("pair-view").hidden) return;
    if (!$("lightbox").hidden) return lightbox.keydown(e);

    if (!$("dialog-modal").hidden) {
      if (e.key === "Escape") {
        e.preventDefault();
        finishDialog(false);
      }
      return;
    }

    if (handleContextMenuKeydown(e)) return;

    if ((e.metaKey || e.ctrlKey) && e.key === ",") {
      e.preventDefault();
      if (isSettingsOpen()) closeAiModal();
      else openAiModal();
      return;
    }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "k") {
      e.preventDefault();
      if (state.paletteOpen) closeSearchPalette();
      else openSearchPalette();
      return;
    }
    if ((e.metaKey || e.ctrlKey) && e.key.toLowerCase() === "b" && state.reader?.series) {
      e.preventDefault();
      state.tocOpen = !state.tocOpen;
      if (state.tier !== "narrowest") localStorage.setItem("eddy.web.tocOpen", String(state.tocOpen));
      syncTocClasses();
      return;
    }

    const tag = document.activeElement?.tagName;
    const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";

    if (e.key === "Escape") {
      if (!$("edge-indicator").hidden && state.cancelActiveGesture) {
        state.cancelActiveGesture();
        return;
      }
      if (state.paletteOpen) {
        closeSearchPalette();
        return;
      }
      if (!$("add-modal").hidden) {
        $("add-modal").hidden = true;
        return;
      }
      if (isSettingsOpen()) {
        closeAiModal();
        return;
      }
      if (POPOVER_IDS.some((id) => !$(id).hidden)) {
        closePopovers();
        return;
      }
      if (state.translatingItemId) {
        cancelActiveTranslation();
        return;
      }
      if (state.tocOpen && state.tier === "narrowest") {
        state.tocOpen = false;
        syncTocClasses();
        return;
      }
      if (typing) {
        document.activeElement.blur();
        return;
      }
      if (state.layout?.dismissal) {
        go(state.layout.dismissal);
      } else if (state.tier === "narrowest" && state.place === "reader") {
        go("list");
      }
      return;
    }

    if (typing || e.metaKey || e.ctrlKey || e.altKey) return;

    if (e.key === "/") {
      e.preventDefault();
      openSearchPalette();
    } else if (e.key === "j" || e.key === "k") {
      if (isCollectionSelection() && !state.searchQuery) {
        if (getReaderNeighbors()) openNeighbor(e.key === "j" ? "next" : "previous");
        else {
          const first = state.collectionRows.find(collectionOpenId);
          if (first) openItem(collectionOpenId(first), { entryId: first.id });
        }
        return;
      }
      if (state.items.length === 0) return;
      const idx = state.items.findIndex((i) => i.id === state.activeItemId);
      const next =
        e.key === "j"
          ? idx < 0
            ? 0
            : Math.min(state.items.length - 1, idx + 1)
          : idx < 0
            ? 0
            : Math.max(0, idx - 1);
      openItem(state.items[next].id, {
        arrival: e.key === "j" ? "below" : "above",
      });
    } else if (e.key === "m" && state.reader) {
      const it = state.reader.item;
      markItemState(it.id, readingMarks(it)[0]).catch(handleError);
    } else if (e.key === "s" && state.reader) {
      const it = state.reader.item;
      markItemState(it.id, it.starred ? "unstar" : "star").catch(handleError);
    } else if (e.key === "f" && state.reader && !$("btn-fulltext").hidden) {
      toggleFullText();
    } else if (e.key === "v" && externalUrl(state.reader?.item.url)) {
      window.open(externalUrl(state.reader.item.url), "_blank", "noopener,noreferrer");
    } else if (e.key === "[" && state.reader?.series?.prev_item_id) {
      openItem(state.reader.series.prev_item_id, { arrival: "above" });
    } else if (e.key === "]" && state.reader?.series?.next_item_id) {
      openItem(state.reader.series.next_item_id, { arrival: "below" });
    }
  });
}

/* ---------- Boot ---------- */

async function refreshUpdatedApp() {
  try {
    if (state.session) {
      persistReadingState();
      if (await flushProgress(true) === false) return;
      // Wait for earlier IndexedDB writes to commit. The next shell will
      // drain this same queue after a stale-tab refresh.
      await loadOfflineQueue();
    }
    location.reload();
  } catch (err) {
    storageError(err);
  }
}

async function boot() {
  wireReadingPrefs();
  applyPrefs();
  wireEvents();
  setupGestures();
  handleViewportResize();
  setupLongPressContextMenus();
  setupResizeHandle();

  state.pwa = createPwaController({
    onStateChange(next) {
      state.pwaState = next;
      updatePwaUi();
    },
    onInstalled() {
      toast("Eddy installed.");
    },
    onUpdate() {
      $("update-banner").hidden = false;
    },
  });
  window.addEventListener("eddy:stale-tab", () => { $("update-banner").hidden = false; });
  $("update-banner").addEventListener("click", refreshUpdatedApp);
  state.pwa.init();

  await restoreSession();
}

async function restoreSession() {
  if (logoutPending()) {
    showPairView(LOCKED_MESSAGE);
    await retryLogout();
    return;
  }
  const generation = sessionGeneration;
  try {
    const session = await getSession();
    if (!sessionCurrent(generation)) return;
    const prev = await loadSessionCache().catch(() => null);
    if (!sessionCurrent(generation)) return;
    if (prev && (prev.device_id !== session.device_id || prev.server_id !== session.server_id)) {
      await clearAllPrivateData();
    }
    await saveSessionCache(session).catch(storageError);
    if (sessionCurrent(generation)) await enterApp(session, { offline: false });
  } catch (err) {
    if (err instanceof UnauthorizedError) {
      await expireSession();
      return;
    }
    if (isNetworkError(err)) {
      const cachedSession = await loadSessionCache().catch(() => null);
      if (cachedSession && sessionCurrent(generation)) {
        await enterApp(cachedSession, { offline: true });
        return;
      }
      showPairView("Offline \u2014 connect to your server to pair this browser.");
      return;
    }
    showPairView(err?.httpStatus === 426 ? err.message : "");
  }
}

boot();
