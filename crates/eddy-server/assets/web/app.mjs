import {
  LiveSocket,
  UnauthorizedError,
  getReader,
  getSession,
  logoutDevice,
  pairDevice,
  refreshServer,
  resolveLink,
  rpc,
  saveProgress,
  setFullText,
} from "./api.mjs";
import {
  domPointFromUtf16Offset,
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
  TOUCH_SWIPE_COMMIT,
  clampListWidth,
  computePaneLayout,
  createWheelTracker,
  edgePullTravel,
  fitTier,
  resolveSwipeTarget,
  tierAt,
} from "./layout.mjs";

const PAGE_SIZE = 80;
const $ = (id) => document.getElementById(id);

const KIND_ORDER = ["book", "web_series", "pdf", "web_page", "media"];
const KIND_META = {
  book: { plural: "Books", singular: "Book" },
  web_series: { plural: "Web Series", singular: "Series" },
  pdf: { plural: "PDFs", singular: "PDF" },
  web_page: { plural: "Web Pages", singular: "Web Page" },
  media: { plural: "Media", singular: "Media" },
};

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

const state = {
  session: null,
  selection: { type: "smart", smart: "all" },
  listFilter: "all", // "starred" | "unread" | "all"
  collectionSort: localStorage.getItem("eddy.web.collSort") || "added", // "added" | "read" | "title"
  feeds: [],
  folders: [],
  tags: [],
  collection: [],
  continueCount: 0,
  collapsedFolders: loadCollapsedFolders(),
  items: [],
  readHere: new Map(), // id -> ItemDto retained during unread filter
  total: 0,
  searchQuery: "",
  searchHits: null,
  activeItemId: null,
  activeEntryId: null,
  reader: null,
  pdfMode: "pdf", // "pdf" | "text"
  showSummary: false,
  readingMode: localStorage.getItem("eddy.web.readingMode") || "bilingual",
  tocOpen: localStorage.getItem("eddy.web.tocOpen") === "true",
  nextArrival: null, // "below" | "above" | null
  landAtEndId: null,
  prevReaderTitle: "",
  edgePullShift: 0,
  springTimer: null,
  pageTurnTimer: null,

  // Four-tier pane layout state
  tier: "wide",
  place: "list",
  sidebarOpen: localStorage.getItem("eddy.web.sidebarOpen") !== "false",
  listWidth: clampListWidth(localStorage.getItem("eddy.web.listWidth") || DEFAULT_LIST_WIDTH),
  drag: null,
  fitted: false,
  layout: null,
  suppressNextPop: false,

  // Preferences
  prefs: {
    font: localStorage.getItem("eddy.web.font") === "serif" ? "serif" : "sans",
    size: Number(localStorage.getItem("eddy.web.size")) || 17,
    width: Number(localStorage.getItem("eddy.web.width")) || 700,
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
  lastSentBlock: null,
  lastSentOffset: 0,
  toastTimer: null,
  syncRefreshTimer: null,
  wheelIdleTimer: null,
  lastScrollTopChangeAt: 0,
  lastReaderScrollTop: 0,
  cancelActiveGesture: null,
};

/* ---------- Preferences & SwitchBar Helpers ---------- */

function clampNum(val, min, max, fallback) {
  const n = Number(val);
  if (!Number.isFinite(n)) return fallback;
  return Math.min(max, Math.max(min, n));
}

function applyPrefs() {
  const p = state.prefs;
  p.size = clampNum(p.size, 14, 24, 17);
  p.width = clampNum(p.width, 540, 880, 700);
  p.lh = Number(clampNum(p.lh, 1.35, 1.95, 1.7).toFixed(2));
  if (!["sans", "serif"].includes(p.font)) p.font = "sans";
  if (!["app", "light", "dark"].includes(p.appearance)) p.appearance = "app";

  const readerCol = $("reader-col");
  const readerPane = $("reader-pane");
  readerCol.dataset.readerFont = p.font;
  readerCol.dataset.readerSize = String(p.size);
  readerPane.dataset.appearance = p.appearance;
  readerPane.style.setProperty("--reader-size", `${p.size}px`);
  readerPane.style.setProperty("--reader-width", `${p.width}px`);
  readerPane.style.setProperty("--reader-lh", String(p.lh));

  $("pref-size-val").textContent = `${p.size}px`;
  $("pref-size-range").value = String(p.size);
  $("pref-width-val").textContent = `${p.width}px`;
  $("pref-width-range").value = String(p.width);
  $("pref-lh-val").textContent = p.lh.toFixed(2);
  $("pref-lh-range").value = String(p.lh);

  for (const btn of $("pref-font").querySelectorAll("button")) {
    btn.classList.toggle("active", btn.dataset.font === p.font);
  }
  for (const btn of $("pref-appearance").querySelectorAll("button")) {
    btn.classList.toggle("active", btn.dataset.appearance === p.appearance);
  }

  localStorage.setItem("eddy.web.font", p.font);
  localStorage.setItem("eddy.web.size", String(p.size));
  localStorage.setItem("eddy.web.width", String(p.width));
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

function toast(msg) {
  const el = $("toast");
  el.textContent = msg;
  el.hidden = false;
  clearTimeout(state.toastTimer);
  state.toastTimer = setTimeout(() => {
    el.hidden = true;
  }, 2600);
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

  // Leading strip buttons (exactly one column leads at a time)
  const sideBtn = $("btn-sidebar-toggle");
  sideBtn.hidden = layout.leading !== "sidebar";
  sideBtn.classList.toggle("on", layout.sidebarShown);
  sideBtn.title = layout.sidebarShown ? "Hide sidebar" : "Show sidebar";
  sideBtn.disabled =
    layout.tier === "narrow" && layout.sidebarShown && !state.activeItemId;

  const listSideBtn = $("btn-list-sidebar");
  listSideBtn.hidden = layout.leading !== "list";
  listSideBtn.classList.toggle("on", layout.sidebarShown);
  listSideBtn.title = layout.sidebarShown ? "Hide sidebar" : "Show sidebar";

  const readerSideBtn = $("btn-reader-sidebar");
  const readerBackBtn = $("btn-reader-back");
  const readerLeads = layout.leading === "reader";
  readerSideBtn.hidden = !(readerLeads && layout.tier === "narrow");
  readerBackBtn.hidden = !(readerLeads && layout.tier === "narrowest");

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

function handleViewportResize() {
  const vw = viewportWidth();
  if (!state.fitted) {
    state.tier = tierAt(vw, "wide");
    if (state.tier !== "wide") {
      state.place = state.activeItemId ? "reader" : "list";
    }
    state.fitted = true;
    applyLayout();
    requestAnimationFrame(() => {
      $("workspace").classList.remove("is-unfitted");
    });
    return;
  }
  const nextTier = tierAt(vw, state.tier);
  if (nextTier !== state.tier) {
    state.place = fitTier(state.tier, nextTier, state.place, Boolean(state.activeItemId));
    state.tier = nextTier;
    state.drag = null;
    if (nextTier === "narrowest") {
      state.tocOpen = false;
    }
  }
  applyLayout();
}

function go(newPlace, opts = {}) {
  if (newPlace === "reader" && !state.activeItemId) return;
  const prevPlace = state.place;
  state.place = newPlace;
  state.drag = null;
  applyLayout();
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

/* ---------- Auth & Lifecycle ---------- */

function showPairView(errorMsg = "") {
  if (state.live) {
    state.live.stop();
    state.live = null;
  }
  state.session = null;
  $("workspace").hidden = true;
  $("pair-view").hidden = false;
  if (!$("pair-name").value) {
    $("pair-name").value = defaultDeviceName(navigator.userAgent);
  }
  $("pair-error").textContent = errorMsg;
  $("pair-code").focus();
}

async function enterApp(session) {
  state.session = session;
  $("pair-view").hidden = true;
  $("workspace").hidden = false;
  state.fitted = false;
  $("workspace").classList.add("is-unfitted");
  if (typeof history !== "undefined" && typeof history.replaceState === "function") {
    history.replaceState({ eddyPlace: "list" }, "");
  }
  handleViewportResize();
  updateSessionInfo();
  startLiveSocket();
  await Promise.all([loadNavigation(), loadList(true)]);
}

function updateSessionInfo() {
  const s = state.session;
  if (!s) return;
  $("pref-device-info").textContent = `${s.device_name} \u00B7 Eddy ${s.version}`;
}

function setSyncFooter(status) {
  const footer = $("status-footer");
  const label = $("sync-label");
  footer.classList.toggle("is-offline", status === "offline");
  if (status === "live") {
    label.textContent = "Syncing with server";
  } else if (status === "refreshing") {
    label.textContent = "Refreshing\u2026";
  } else if (status === "connecting") {
    label.textContent = "Connecting\u2026";
  } else {
    label.textContent = "Sync server offline";
  }
}

function startLiveSocket() {
  if (state.live) state.live.stop();
  state.live = new LiveSocket({
    onStatus(status) {
      setSyncFooter(status === "live" ? "live" : status === "connecting" ? "connecting" : "offline");
    },
    onCursor() {
      clearTimeout(state.syncRefreshTimer);
      state.syncRefreshTimer = setTimeout(() => {
        loadNavigation().catch(() => {});
        if (!state.searchQuery) {
          loadList(true, { keepReader: true }).catch(() => {});
        }
      }, 350);
    },
    onUnauthorized() {
      showPairView("This browser session was unpaired.");
    },
  });
  state.live.start();
}

function handleError(err) {
  if (err instanceof UnauthorizedError) {
    showPairView("Session expired. Sign in again.");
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
  const [feedsRes, foldersRes, tagsRes, collRes, contRes] = await Promise.all([
    rpc("feeds.list"),
    rpc("folders"),
    rpc("tags.list"),
    rpc("collection", {}),
    rpc("items.list", { scope: "continue", unread: false, limit: 1, offset: 0 }),
  ]);
  state.feeds = feedsRes.feeds || [];
  state.folders = foldersRes.folders || [];
  state.tags = tagsRes.tags || [];
  state.collection = collRes.entries || [];
  state.continueCount = contRes.total || 0;
  updateFolderDatalist();
  renderSidebar();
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
        <button type="button" class="row-action" data-delete-tag="${escapeAttr(tag.name)}" title="Delete tag">\u00D7</button>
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
    <button type="button" class="row-action" data-remove-feed="${escapeAttr(feed.id)}" data-remove-feed-title="${escapeAttr(feed.title)}" title="Unsubscribe">\u00D7</button>
  </div>`;
}

function chooseSelection(nextSel) {
  state.searchQuery = "";
  state.searchHits = null;
  state.selection = nextSel;
  state.readHere.clear();
  if (state.tier === "narrowest") {
    go("list");
  }
  renderSidebar();
  loadList(true).catch(handleError);
}

/* ---------- Middle List Column ---------- */

function progressRingSvg(value) {
  const r = 5;
  const circ = 2 * Math.PI * r;
  const frac = Math.max(0.04, Math.min(1, Number(value) || 0));
  const offset = (circ * (1 - frac)).toFixed(2);
  return `<svg class="progress-ring" viewBox="0 0 14 14" aria-hidden="true"><circle class="progress-ring-track" cx="7" cy="7" r="${r}" fill="none" stroke-width="2"/><circle class="progress-ring-fill" cx="7" cy="7" r="${r}" fill="none" stroke-width="2" stroke-linecap="round" stroke-dasharray="${circ.toFixed(2)}" stroke-dashoffset="${offset}"/></svg>`;
}

function sortCollectionEntries(entries) {
  const list = entries.slice();
  if (state.collectionSort === "title") {
    list.sort((a, b) => (a.title || "").localeCompare(b.title || ""));
  } else if (state.collectionSort === "read") {
    list.sort((a, b) => (b.last_read_at || b.added_at || 0) - (a.last_read_at || a.added_at || 0));
  } else {
    list.sort((a, b) => (b.added_at || 0) - (a.added_at || 0));
  }
  return list;
}

function updateListChrome(noteText) {
  const isColl = !state.searchQuery && isCollectionSelection();
  const showFilter = showsBottomFilter();
  $("btn-sort-collection").hidden = !isColl;
  $("btn-mark-all-read").hidden = isColl || Boolean(state.searchQuery);
  $("btn-clear-search").hidden = !state.searchQuery;
  $("list-filter-bar").hidden = !showFilter;
  if (showFilter) {
    const idx = state.listFilter === "starred" ? 0 : state.listFilter === "unread" ? 1 : 2;
    updateSwitchBar($("list-filter-switch"), idx);
  }
  $("list-note").textContent = noteText;
}

async function loadList(reset = true, opts = {}) {
  const footer = $("list-footer");

  if (state.searchQuery) {
    $("list-title").textContent = `Search: ${state.searchQuery}`;
    footer.hidden = true;
    const res = await rpc("search", { query: state.searchQuery, limit: 80, local: true });
    state.searchHits = res.hits || [];
    state.items = state.searchHits.map((h) => h.item);
    state.total = state.items.length;
    updateListChrome(`${state.items.length} ${state.items.length === 1 ? "Result" : "Results"}`);
    renderItemList();
    return;
  }

  state.searchHits = null;

  if (isCollectionSelection()) {
    footer.hidden = true;
    $("list-title").textContent = selectionTitle();
    const kindParam = state.selection.type === "kind" ? { kind: state.selection.kind } : {};
    const res = await rpc("collection", kindParam);
    const entries = res.entries || [];
    if (state.selection.type === "saved") {
      state.collection = entries;
    }
    updateListChrome(`${entries.length} ${entries.length === 1 ? "Item" : "Items"}`);
    renderCollectionList(entries);
    return;
  }

  $("list-title").textContent = selectionTitle();

  const unreadOnly =
    (state.selection.type === "smart" && state.selection.smart === "unread") ||
    (showsBottomFilter() && state.listFilter === "unread");
  const starredFilter = showsBottomFilter() && state.listFilter === "starred";

  let queryScope = selectionRpcScope();
  if (starredFilter && queryScope === "all") {
    queryScope = "starred";
  }

  const offset = reset ? 0 : state.items.length;
  const page = await rpc("items.list", {
    scope: queryScope,
    unread: unreadOnly,
    limit: starredFilter && queryScope !== "starred" ? 200 : PAGE_SIZE,
    offset,
  });

  let fetched = page.items || [];
  if (starredFilter && queryScope !== "starred") {
    fetched = fetched.filter((i) => i.starred);
  }

  if (reset) {
    // Keep articles read during this unread-only session in place (readHere)
    if (unreadOnly && state.readHere.size > 0) {
      const seen = new Set(fetched.map((i) => i.id));
      const extras = [...state.readHere.values()].filter((it) => !seen.has(it.id));
      fetched = fetched.concat(extras).sort((a, b) => (b.published_at || b.added_at) - (a.published_at || a.added_at));
    }
    state.items = fetched;
  } else {
    const existing = new Set(state.items.map((i) => i.id));
    state.items = state.items.concat(fetched.filter((i) => !existing.has(i.id)));
  }

  state.total = starredFilter && queryScope !== "starred" ? state.items.length : page.total || 0;
  footer.hidden = state.items.length >= state.total;

  const unreadCount = state.items.filter((i) => !i.read).length;
  updateListChrome(`${unreadCount} ${unreadCount === 1 ? "Unread Item" : "Unread Items"}`);
  renderItemList();
}

function renderItemList() {
  const listEl = $("item-list");
  if (state.items.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div class="empty-title">${
      state.searchQuery ? "No Matching Articles" : "Nothing Here"
    }</div></div>`;
    return;
  }
  const now = Date.now();
  const marksFinished = state.selection.type === "smart" && state.selection.smart === "continue";
  listEl.innerHTML = state.items
    .map((item, idx) => {
      const active = item.id === state.activeItemId;
      const snippet = state.searchHits ? state.searchHits[idx]?.snippet : item.excerpt;
      const source = item.feed || hostOf(item.url) || (item.format === "pdf" ? "PDF" : "Saved");
      const when = ago(item.published_at || item.added_at, now);
      const inProgress = item.progress > 0.02 && !item.finished;
      const done = marksFinished && item.finished;
      const iconHtml =
        item.kind === "feed" && item.feed_id
          ? `<img class="feed-icon-sm" src="${escapeAttr("/api/feeds/" + encodeURIComponent(item.feed_id) + "/icon")}" alt="" loading="lazy">`
          : "";
      return `<button type="button" class="item-row${active ? " active" : ""}${item.read ? " read" : ""}" data-item-id="${escapeAttr(item.id)}">
        <span class="unread-square" aria-hidden="true"></span>
        <div class="item-row-content">
          <div class="item-row-meta">
            <span class="item-row-source">${iconHtml}<span class="source-name">${escapeHtml(source)}</span></span>
            ${item.starred ? '<span class="star-mark" aria-label="Starred">\u2605</span>' : ""}
            ${done ? '<span class="done-check" aria-label="Finished">\u2713</span>' : inProgress ? progressRingSvg(item.progress) : ""}
            <span class="item-row-when">${escapeHtml(when)}</span>
          </div>
          <div class="item-row-title">${escapeHtml(item.title || "Untitled")}</div>
          ${snippet ? `<div class="item-row-excerpt">${escapeHtml(snippet)}</div>` : ""}
        </div>
      </button>`;
    })
    .join("");
}

function renderCollectionList(entries) {
  const listEl = $("item-list");
  if (entries.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div class="empty-title">Nothing Here</div><div class="small faint">Click + to save a web page, note, or web series.</div></div>`;
    return;
  }
  const sorted = sortCollectionEntries(entries);
  const grouped = state.selection.type === "saved";

  const renderRow = (e) => {
    const openId = e.next_item_id || e.id;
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
    const showRing = e.progress > 0.02 && e.progress < 0.99;
    return `<button type="button" class="item-row coll-row${active ? " active" : ""}" data-coll-open="${escapeAttr(openId)}" data-coll-entry="${escapeAttr(e.id)}">
      <span class="coll-thumb kind-${escapeAttr(e.kind)}">${kindIcon(e.kind)}</span>
      <div class="item-row-content">
        <div class="item-row-meta">
          <span class="item-row-source"><span class="source-name">${escapeHtml(subParts.join(" \u00B7 ") || KIND_META[e.kind]?.singular || e.kind)}</span></span>
          ${showRing ? progressRingSvg(e.progress) : ""}
          <span class="item-row-when">${escapeHtml(ago(e.last_read_at || e.added_at))}</span>
        </div>
        <div class="item-row-title">${escapeHtml(e.title || "Untitled")}</div>
      </div>
    </button>`;
  };

  if (!grouped) {
    listEl.innerHTML = sorted.map(renderRow).join("");
    return;
  }

  let html = "";
  let first = true;
  for (const kind of KIND_ORDER) {
    const group = sorted.filter((e) => e.kind === kind);
    if (group.length === 0) continue;
    html += `<div class="list-group-heading${first ? " first" : ""}">${escapeHtml(KIND_META[kind].plural)}</div>`;
    html += group.map(renderRow).join("");
    first = false;
  }
  listEl.innerHTML = html;
}

/* ---------- Reader & Neighbors ---------- */

function getReaderNeighbors() {
  const b = state.reader;
  if (!b) return null;
  if (b.series && Array.isArray(b.series.chapters) && b.series.chapters.length > 0) {
    const chs = b.series.chapters;
    const idx = chs.findIndex((c) => c.id === b.item.id);
    return {
      prev: idx > 0 ? { id: chs[idx - 1].id, title: chs[idx - 1].title, atEnd: true } : null,
      next: idx >= 0 && idx < chs.length - 1 ? { id: chs[idx + 1].id, title: chs[idx + 1].title, atEnd: false } : null,
      prevEndLabel: "First chapter",
      nextEndLabel: "Last chapter",
    };
  }
  if (!isCollectionSelection() && state.items.length > 0) {
    const idx = state.items.findIndex((i) => i.id === b.item.id);
    if (idx >= 0) {
      return {
        prev: idx > 0 ? { id: state.items[idx - 1].id, title: state.items[idx - 1].title, atEnd: false } : null,
        next: idx < state.items.length - 1 ? { id: state.items[idx + 1].id, title: state.items[idx + 1].title, atEnd: false } : null,
        prevEndLabel: "Start of list",
        nextEndLabel: "End of list",
      };
    }
  }
  return null;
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
  clearTimeout(state.pageTurnTimer);
  state.pageTurnTimer = null;
  clearTimeout(state.springTimer);
  state.springTimer = null;

  const outgoing = $("reader-outgoing");
  const outgoingArticle = $("reader-outgoing-article");
  outgoing.hidden = true;
  outgoing.classList.remove("is-animating");
  outgoing.style.transform = "";
  outgoing.style.opacity = "";
  outgoingArticle.replaceChildren();

  for (const el of [$("reader-scroll"), $("pdf-container")]) {
    el.classList.remove(
      "is-pulling",
      "is-springing",
      "is-committing",
      "is-page-turning",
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

function runIncomingPageTurn(incomingSurface, arrival) {
  const stage = $("reader-stage");
  const outgoing = $("reader-outgoing");
  const inStart = arrival === "above" ? "-100%" : "100%";
  const outEnd = arrival === "above" ? "100%" : "-100%";
  incomingSurface.classList.add(
    arrival === "above" ? "is-page-from-above" : "is-page-from-below"
  );
  incomingSurface.style.transform = `translate3d(0, ${inStart}, 0)`;
  void stage.offsetHeight;
  outgoing.classList.add("is-animating");
  outgoing.style.transform = `translate3d(0, ${outEnd}, 0) scale(0.985)`;
  outgoing.style.opacity = "0.35";
  incomingSurface.classList.add("is-page-turning");
  incomingSurface.style.transform = "translate3d(0, 0, 0)";
  state.pageTurnTimer = setTimeout(cancelPageTurn, 360);
}

function syncReaderStatusButtons() {
  const item = state.reader?.item;
  if (!item) return;
  const starBtn = $("btn-star");
  starBtn.classList.toggle("star-on", Boolean(item.starred));
  starBtn.classList.toggle("is-filled", Boolean(item.starred));
  starBtn.title = item.starred ? "Unstar (s)" : "Star (s)";

  const readBtn = $("btn-read");
  readBtn.classList.toggle("is-filled", Boolean(item.read));
  readBtn.title = item.read ? "Mark as unread (m)" : "Mark as read (m)";
}

function closeActiveItem() {
  flushProgress(true).catch(() => {});
  cancelPageTurn();
  state.nextArrival = null;
  state.activeItemId = null;
  state.activeEntryId = null;
  state.reader = null;
  state.showSummary = false;
  if (state.place === "reader") {
    state.place = "list";
  }
  renderActiveSelection();
  renderReader();
  applyLayout();
}

async function openItem(id, opts = {}) {
  if (!id) return;
  flushProgress(true).catch(() => {});
  const prevId = state.activeItemId;
  const readerWasVisible = state.tier !== "narrowest" || state.place === "reader";
  state.prevReaderTitle = state.reader?.item?.title || "";
  state.nextArrival =
    prevId && prevId !== id && readerWasVisible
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

  try {
    const bundle = await getReader(id);
    if (state.activeItemId !== id) return;
    state.reader = bundle;
    state.pdfMode = bundle.item.format === "pdf" && bundle.has_raw_file ? "pdf" : "text";
    if (!bundle.summary) state.showSummary = false;
    renderReader();
    applyLayout();

    // Auto-mark feed articles read on open (retaining row in unread filter via readHere)
    if (bundle.item.kind === "feed" && !bundle.item.read) {
      const existingRow = state.items.find((i) => i.id === id);
      if (existingRow) {
        state.readHere.set(id, { ...existingRow, read: true });
      }
      await markItemState(id, "read", { silent: true });
    }
  } catch (err) {
    state.nextArrival = null;
    const scroller = $("reader-scroll");
    if (scroller.classList.contains("is-committing") || scroller.style.transform) {
      springBackReaderScroll();
    }
    handleError(err);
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
  const open = Boolean(b && state.showSummary);
  panel.classList.toggle("is-open", open);
  $("btn-summary").classList.toggle("on", open);
  if (!b) {
    body.innerHTML = "";
    return;
  }
  if (b.summary) {
    body.innerHTML = `<p class="summary-tldr">${escapeHtml(b.summary.tldr)}</p>${
      b.summary.points?.length
        ? `<ul class="summary-points">${b.summary.points.map((p) => `<li>${escapeHtml(p)}</li>`).join("")}</ul>`
        : ""
    }`;
  } else {
    body.innerHTML = `<p class="small muted">No synced summary for this item yet. Generate summaries in the macOS Eddy app and they will sync here automatically.</p>`;
  }
}

function updateTranslateMenu() {
  for (const btn of $("translate-popover").querySelectorAll("[data-reading-mode]")) {
    const active = btn.dataset.readingMode === state.readingMode;
    btn.classList.toggle("active", active);
    btn.querySelector(".menu-check").textContent = active ? "\u2713" : "";
  }
}

function updateSortMenu() {
  for (const btn of $("sort-popover").querySelectorAll("[data-sort]")) {
    const active = btn.dataset.sort === state.collectionSort;
    btn.classList.toggle("active", active);
    btn.querySelector(".menu-check").textContent = active ? "\u2713" : "";
  }
}

function renderReader() {
  const b = state.reader;
  if (!b) {
    cancelPageTurn();
    $("reader-empty").hidden = false;
    $("reader-article").hidden = true;
    $("reader-actions").hidden = true;
    $("pdf-container").hidden = true;
    $("pdf-mode-switch").hidden = true;
    $("btn-toc").hidden = true;
    $("sequence-bar").hidden = true;
    renderSummaryPanel(null);
    syncTocClasses();
    return;
  }

  const arrival = state.nextArrival;
  state.nextArrival = null;
  const reduceMotion = Boolean(
    window.matchMedia?.("(prefers-reduced-motion: reduce)").matches
  );
  const scroller = $("reader-scroll");
  const articleEl = $("reader-article");
  const pdfContainer = $("pdf-container");
  const prevWasPdf = !pdfContainer.hidden;
  const hadOutgoingContent =
    prevWasPdf ||
    (!scroller.hidden && !articleEl.hidden && articleEl.childNodes.length > 0);
  const shouldTurnPage = Boolean(
    (arrival === "below" || arrival === "above") &&
      hadOutgoingContent &&
      !reduceMotion
  );

  if (shouldTurnPage) {
    const stage = $("reader-stage");
    const stageRect = stage.getBoundingClientRect();
    const prevSurface = prevWasPdf ? pdfContainer : scroller;
    const liveOffsetY =
      stageRect.height > 0
        ? Math.max(
            -stageRect.height,
            Math.min(
              stageRect.height,
              prevSurface.getBoundingClientRect().top - stageRect.top
            )
          )
        : 0;
    const prevScrollTop = prevWasPdf ? 0 : scroller.scrollTop;
    const prevReadingMode = scroller.dataset.readingMode || "original";

    cancelPageTurn();

    const outgoing = $("reader-outgoing");
    const outgoingArticle = $("reader-outgoing-article");
    if (!prevWasPdf) {
      for (const el of articleEl.querySelectorAll("[id]")) {
        el.removeAttribute("id");
      }
      outgoingArticle.replaceChildren(...articleEl.childNodes);
    } else {
      outgoingArticle.innerHTML = `<header class="article-header"><div class="article-crumb">PDF</div><h1 class="article-title">${escapeHtml(state.prevReaderTitle || "Document")}</h1></header>`;
    }
    outgoing.dataset.readingMode = prevReadingMode;
    outgoing.hidden = false;
    outgoing.scrollTop = prevScrollTop;
    outgoing.style.transform = `translate3d(0, ${liveOffsetY.toFixed(1)}px, 0)`;
    outgoing.style.opacity = "1";
  } else {
    cancelPageTurn();
  }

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
  trBtn.classList.toggle("on", Boolean(b.translation && state.readingMode !== "original"));
  trBtn.disabled = !b.translation;
  trBtn.title = b.translation
    ? `Language (${b.translation.target_language})`
    : "No synced translation for this item";

  renderSummaryPanel(b);

  const canFullText = item.kind === "feed" && Boolean(item.url);
  $("btn-fulltext").hidden = !canFullText;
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

  if (item.url) {
    $("btn-original").hidden = false;
    $("btn-original").href = item.url;
  } else {
    $("btn-original").hidden = true;
  }

  // Beside-reader Contents panel + Bottom SequenceBar
  if (b.series) {
    $("toc-title").textContent = b.series.title;
    $("toc-list").innerHTML = b.series.chapters
      .map(
        (ch) => `<button type="button" class="toc-row${ch.id === item.id ? " active" : ""}" data-toc-item="${escapeAttr(ch.id)}" data-chapter-level="${Math.min(3, ch.chapter_level || 0)}">
          <span class="toc-check">${ch.finished ? "\u2713" : ""}</span>
          <span class="label">${escapeHtml(ch.title)}</span>
        </button>`
      )
      .join("");

    const chIdx = b.series.chapters.findIndex((c) => c.id === item.id);
    $("sequence-bar").hidden = false;
    $("seq-title").textContent = b.series.title;
    $("seq-progress").textContent =
      chIdx >= 0 ? `Chapter ${chIdx + 1} of ${b.series.chapters.length}` : `${b.series.chapters.length} Chapters`;
    $("seq-prev").disabled = !b.series.prev_item_id;
    $("seq-next").disabled = !b.series.next_item_id;
  } else {
    $("sequence-bar").hidden = true;
  }
  syncTocClasses();

  // PDF view vs Reflowed text view
  if (isPdf && state.pdfMode === "pdf") {
    scroller.hidden = true;
    pdfContainer.hidden = false;
    const targetSrc = "/api/items/" + encodeURIComponent(item.id) + "/file";
    if ($("pdf-frame").getAttribute("src") !== targetSrc) {
      $("pdf-frame").setAttribute("src", targetSrc);
    }
    if (shouldTurnPage) {
      runIncomingPageTurn(pdfContainer, arrival);
    }
    return;
  }

  pdfContainer.hidden = true;
  scroller.hidden = false;
  articleEl.hidden = false;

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

  const resumeBanner =
    b.resume && b.resume.from_other_device && b.resume.block_id
      ? `<div class="resume-banner"><span>Continued where you left off on another device (${Math.round((b.resume.progression || 0) * 100)}%)</span></div>`
      : "";

  const bodyHtml = hasBlocks
    ? renderBlocksHtml(b.document.blocks, {
        readingMode: effectiveReadingMode,
        segments: b.translation?.segments || {},
        pageUrl: item.url || "",
      })
    : `<div class="empty-state"><div>No reflowed text available for this item.</div></div>`;

  const seriesFooter = b.series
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
    : "";

  articleEl.innerHTML = `<header class="article-header">
      ${crumb ? `<div class="article-crumb">${escapeHtml(crumb)}</div>` : ""}
      <h1 class="article-title">${escapeHtml(item.title || "Untitled")}</h1>
      <div class="article-meta">${metaParts.map((m) => `<span>${escapeHtml(m)}</span>`).join("")}</div>
      ${tagsHtml}
    </header>
    ${resumeBanner}
    <div id="doc-body" class="doc-body">${bodyHtml}</div>
    ${seriesFooter}`;

  for (const img of articleEl.querySelectorAll("img.reader-img")) {
    img.addEventListener("error", () => img.classList.add("broken"));
  }

  state.lastSentBlock = null;
  state.lastSentOffset = 0;
  if (state.landAtEndId === item.id) {
    state.landAtEndId = null;
    scroller.scrollTop = Math.max(0, scroller.scrollHeight - scroller.clientHeight);
    state.lastReaderScrollTop = scroller.scrollTop;
    state.lastScrollTopChangeAt = 0;
  } else {
    restoreResumePosition(b.resume);
  }

  if (shouldTurnPage) {
    runIncomingPageTurn(scroller, arrival);
  }
}

function restoreResumePosition(resume) {
  const scroller = $("reader-scroll");
  if (!resume || !resume.block_id) {
    scroller.scrollTop = 0;
    state.lastReaderScrollTop = 0;
    state.lastScrollTopChangeAt = 0;
    return;
  }
  const blockEl = $("doc-body")?.querySelector(
    `[data-block-id="${CSS.escape(resume.block_id)}"]`
  );
  if (!blockEl) {
    scroller.scrollTop = 0;
    state.lastReaderScrollTop = 0;
    state.lastScrollTopChangeAt = 0;
    return;
  }
  const point = domPointFromUtf16Offset(blockEl, resume.offset || 0);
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
      const scrollerRect = scroller.getBoundingClientRect();
      if (rect.height > 0 || rect.top !== 0) {
        scroller.scrollTop += rect.top - scrollerRect.top - 24;
        state.lastReaderScrollTop = scroller.scrollTop;
        state.lastScrollTopChangeAt = 0;
        return;
      }
    } catch (_) {}
  }
  blockEl.scrollIntoView({ block: "start" });
  scroller.scrollTop = Math.max(0, scroller.scrollTop - 20);
  state.lastReaderScrollTop = scroller.scrollTop;
  state.lastScrollTopChangeAt = 0;
}

/* ---------- Scroll Progress & Locator Sync ---------- */

function measureCurrentReadingPosition() {
  const b = state.reader;
  if (!b || b.item.format === "pdf") return null;
  const scroller = $("reader-scroll");
  const body = $("doc-body");
  if (!body || scroller.hidden) return null;
  const blocks = body.querySelectorAll(".doc-block[data-block-id]");
  if (blocks.length === 0) return null;

  const sRect = scroller.getBoundingClientRect();
  const atEnd =
    scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= 48;

  let topBlock = blocks[0];
  for (const el of blocks) {
    const r = el.getBoundingClientRect();
    if (r.bottom > sRect.top + 12) {
      topBlock = el;
      break;
    }
  }
  const blockId = topBlock.dataset.blockId;
  let offset = 0;

  const bRect = topBlock.getBoundingClientRect();
  if (bRect.top < sRect.top + 8) {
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
  if (!b || !state.activeItemId) return;
  const pos = measureCurrentReadingPosition();
  if (!pos) return;
  if (
    !force &&
    pos.block_id === state.lastSentBlock &&
    pos.offset === state.lastSentOffset &&
    !pos.at_end
  ) {
    return;
  }
  state.lastSentBlock = pos.block_id;
  state.lastSentOffset = pos.offset;
  try {
    const updated = await saveProgress(
      b.item.id,
      { ...pos, force },
      keepalive
    );
    if (updated && state.reader?.item.id === b.item.id) {
      state.reader.item.progress = updated.progress;
      state.reader.item.finished = updated.finished;
      state.reader.item.read = updated.read;
      const row = state.items.find((i) => i.id === b.item.id);
      if (row) {
        row.progress = updated.progress;
        row.finished = updated.finished;
        row.read = updated.read;
      }
    }
  } catch (_) {}
}

/* ---------- Item Mutations ---------- */

async function markItemState(id, mark, opts = {}) {
  await rpc("items.mark", { ids: [id], mark });
  const apply = (item) => {
    if (!item || item.id !== id) return;
    if (mark === "read") item.read = true;
    if (mark === "unread") {
      item.read = false;
      item.finished = false;
      item.progress = 0;
    }
    if (mark === "star") item.starred = true;
    if (mark === "unstar") item.starred = false;
  };
  apply(state.reader?.item);
  for (const it of state.items) apply(it);
  renderItemList();
  if (state.reader?.item.id === id) syncReaderStatusButtons();
  loadNavigation().catch(() => {});
}

async function toggleFullText() {
  const b = state.reader;
  if (!b) return;
  const btn = $("btn-fulltext");
  const nextOn = b.origin !== "extracted";
  btn.disabled = true;
  try {
    const updated = await setFullText(b.item.id, nextOn);
    if (state.activeItemId === b.item.id) {
      state.reader = updated;
      renderReader();
    }
    toast(nextOn ? "Loaded full text." : "Switched to feed version.");
  } catch (err) {
    handleError(err);
  } finally {
    btn.disabled = false;
  }
}

async function deleteActiveItem() {
  const b = state.reader;
  if (!b || b.item.kind === "feed") return;
  const targetId = b.series ? b.series.id : b.item.id;
  const label = b.series ? `series "${b.series.title}"` : `"${b.item.title}"`;
  if (!confirm(`Delete ${label} from your Collection? This cannot be undone.`)) {
    return;
  }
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
      renderReader();
      renderTagsPopover();
    }
    loadNavigation().catch(() => {});
  } catch (err) {
    handleError(err);
  }
}

/* ---------- Edge Pull Visual Feedback ---------- */

function showEdgePull(direction, progress, armed) {
  const neighbors = getReaderNeighbors();
  if (!neighbors) return;
  if (state.pageTurnTimer || state.springTimer) {
    cancelPageTurn();
  }
  const target = direction === "previous" ? neighbors.prev : neighbors.next;
  const scroller = $("reader-scroll");
  const ind = $("edge-indicator");
  const fill = $("edge-indicator-fill");
  const label = $("edge-indicator-label");

  const travel = edgePullTravel(progress);
  const shift = direction === "next" ? -travel : travel;
  state.edgePullShift = shift;
  scroller.classList.remove("is-springing", "is-committing");
  scroller.classList.add("is-pulling");
  scroller.style.transform = `translate3d(0, ${shift.toFixed(1)}px, 0)`;

  ind.hidden = false;
  ind.classList.toggle("is-top", direction === "previous");
  ind.classList.toggle("is-bottom", direction === "next");
  ind.classList.toggle("is-armed", Boolean(target && armed));
  $("edge-icon-up").hidden = direction !== "previous";
  $("edge-icon-down").hidden = direction !== "next";

  if (target) {
    const pct = Math.min(100, Math.max(0, progress * 100));
    fill.style.width = `${pct.toFixed(1)}%`;
    label.textContent = armed
      ? `Release to open: ${target.title}`
      : `${direction === "previous" ? "Previous" : "Next"}: ${target.title}`;
  } else {
    fill.style.width = "0%";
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

  if (!committed || !target) {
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
    landAtEnd: target.atEnd,
  });
}

/* ---------- Trackpad Wheel & Touch Gestures ---------- */

function hasModalOpen() {
  return (
    !$("add-modal").hidden ||
    !$("search-modal").hidden ||
    !$("lightbox").hidden ||
    !$("popover-backdrop").hidden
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
      showEdgePull(direction, progress, armed);
    },
    onPullEnd(direction, committed) {
      endEdgePull(direction, committed);
    },
  });
  state.cancelActiveGesture = () => {
    clearTimeout(state.wheelIdleTimer);
    wheelTracker.cancel();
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
        Boolean(e.target.closest("#reader-scroll"));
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

  ws.addEventListener(
    "touchstart",
    (e) => {
      if (hasModalOpen() || e.touches.length !== 1) return;
      const t = e.touches[0];
      const now = performance.now();
      const vw = window.innerWidth || 390;
      const scroller = $("reader-scroll");
      const inReader =
        Boolean(state.reader) &&
        !scroller.hidden &&
        Boolean(e.target.closest("#reader-scroll"));
      touch = {
        startX: t.clientX,
        startY: t.clientY,
        startTime: now,
        mode: "undecided", // "undecided" | "swipe" | "pull" | "scroll"
        target: null,
        direction: null,
        distance: 0,
        maxDistance: 0,
        retracted: false,
        canHorizontalTouch: t.clientX >= 22 && t.clientX <= vw - 22,
        canEdgePull: now - state.lastScrollTopChangeAt >= 150,
        inReader,
        atTop: inReader && scroller.scrollTop <= 1,
        atBottom:
          inReader &&
          scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= 2,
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
        if (Math.hypot(dx, dy) < 10) return;
        if (Math.abs(dx) > 1.45 * Math.abs(dy)) {
          if (!touch.canHorizontalTouch || canScrollHorizontallyAt(touch.el, -dx)) {
            touch.mode = "scroll";
            return;
          }
          const fingers = dx > 0 ? "right" : "left";
          const target = resolveSwipeTarget(layoutParams(), fingers, touch.startX);
          if (target) {
            touch.mode = "swipe";
            touch.fingers = fingers;
            touch.target = { ...target, commit: TOUCH_SWIPE_COMMIT };
          } else {
            touch.mode = "scroll";
            return;
          }
        } else {
          const neighbors = touch.inReader ? getReaderNeighbors() : null;
          if (touch.canEdgePull && neighbors && dy > 0 && touch.atTop) {
            touch.mode = "pull";
            touch.direction = "previous";
          } else if (touch.canEdgePull && neighbors && dy < 0 && touch.atBottom) {
            touch.mode = "pull";
            touch.direction = "next";
          } else {
            touch.mode = "scroll";
            return;
          }
        }
      }

      if (touch.mode === "swipe") {
        e.preventDefault();
        const dist = Math.max(0, touch.fingers === "right" ? dx : -dx);
        touch.distance = dist;
        state.drag = { ...touch.target, distance: dist };
        applyLayout();
      } else if (touch.mode === "pull") {
        e.preventDefault();
        const dist = Math.max(0, touch.direction === "previous" ? dy : -dy);
        touch.distance = dist;
        if (dist > touch.maxDistance) {
          touch.maxDistance = dist;
          touch.retracted = false;
        } else if (touch.maxDistance - dist >= 12) {
          touch.retracted = true;
        }
        const progress = dist / TOUCH_PULL_THRESHOLD;
        showEdgePull(touch.direction, progress, progress >= 1 && !touch.retracted);
      }
    },
    { passive: false }
  );

  function finishTouch(cancelled) {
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
      const committed =
        !cancelled &&
        !touch.retracted &&
        touch.distance >= TOUCH_PULL_THRESHOLD;
      endEdgePull(touch.direction, committed);
    }
    touch = null;
  }

  ws.addEventListener("touchend", () => finishTouch(false), { passive: true });
  ws.addEventListener("touchcancel", () => finishTouch(true), { passive: true });
}

/* ---------- List Column Resize Handle ---------- */

function setupResizeHandle() {
  const handle = $("list-resize-handle");
  const ws = $("workspace");
  let dragging = null;

  handle.addEventListener("pointerdown", (e) => {
    e.preventDefault();
    handle.setPointerCapture(e.pointerId);
    dragging = { startX: e.clientX, startWidth: state.listWidth };
    ws.classList.add("is-dragging", "is-resizing");
  });

  handle.addEventListener("pointermove", (e) => {
    if (!dragging) return;
    const next = clampListWidth(dragging.startWidth + (e.clientX - dragging.startX));
    if (next !== state.listWidth) {
      state.listWidth = next;
      applyLayout();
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
  const q = query.trim();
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
    if ((coll.title || "").toLowerCase().includes(lower)) {
      quickMatches.push({
        group: "Collection",
        kind: "item",
        id: coll.next_item_id || coll.id,
        entryId: coll.id,
        title: coll.title,
        sub: KIND_META[coll.kind]?.singular || coll.kind,
      });
    }
  }

  try {
    const res = await rpc("search", { query: q, limit: 30, local: true });
    if ($("palette-input").value.trim() !== q) return;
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
  "device-popover",
];

function closePopovers() {
  for (const id of POPOVER_IDS) {
    $(id).hidden = true;
  }
  $("popover-backdrop").hidden = true;
  $("btn-reader-more").classList.remove("on");
  $("btn-typography").classList.remove("on");
  $("btn-tags").classList.remove("on");
  $("btn-sort-collection").classList.remove("on");
  $("btn-device-menu").classList.remove("on");
}

function positionPopover(pop, anchor) {
  if (window.innerWidth <= 700) {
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
  trGroup.hidden = !b.translation;
  if (b.translation) {
    for (const btn of $("more-reading-mode").querySelectorAll("[data-reading-mode]")) {
      btn.classList.toggle("active", btn.dataset.readingMode === state.readingMode);
    }
  }

  $("more-summary-badge").textContent = state.showSummary
    ? "On"
    : b.summary
      ? "Available"
      : "None";

  const canFullText = item.kind === "feed" && Boolean(item.url);
  $("more-fulltext").hidden = !canFullText;
  if (canFullText) {
    $("more-fulltext-badge").textContent = b.origin === "extracted" ? "Extracted" : "Feed";
  }

  const tagCount = item.tags?.length || 0;
  $("more-tags-badge").textContent = tagCount > 0 ? String(tagCount) : "";

  const dlPdf = $("more-download-pdf");
  dlPdf.hidden = !isPdf;
  if (isPdf) {
    dlPdf.href = "/api/items/" + encodeURIComponent(item.id) + "/file";
  }

  const orig = $("more-original");
  orig.hidden = !item.url;
  if (item.url) {
    orig.href = item.url;
  }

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

/* ---------- Event Wiring ---------- */

function wireEvents() {
  window.addEventListener("resize", handleViewportResize);
  window.addEventListener("popstate", () => {
    if (state.suppressNextPop) {
      state.suppressNextPop = false;
      return;
    }
    if (!$("lightbox").hidden) {
      $("lightbox").hidden = true;
      $("lightbox-img").removeAttribute("src");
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
    if (POPOVER_IDS.some((id) => !$(id).hidden)) {
      closePopovers();
      return;
    }
    if (state.tocOpen && state.tier === "narrowest") {
      state.tocOpen = false;
      syncTocClasses();
      return;
    }
    if (state.tier === "narrowest" && state.place === "reader") {
      flushProgress(true).catch(() => {});
      go("list", { fromPopState: true });
    } else if (state.tier === "narrowest" && state.place === "sidebar") {
      go("list", { fromPopState: true });
    }
  });

  // Pairing form
  $("pair-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const btn = $("pair-submit");
    const errEl = $("pair-error");
    errEl.textContent = "";
    btn.disabled = true;
    try {
      const session = await pairDevice(
        $("pair-code").value.trim(),
        $("pair-name").value.trim()
      );
      $("pair-code").value = "";
      await enterApp(session);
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
  $("btn-reader-back").addEventListener("click", () => {
    flushProgress(true).catch(() => {});
    go("list");
  });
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

    const delFeed = e.target.closest("[data-remove-feed]");
    if (delFeed) {
      e.stopPropagation();
      const id = delFeed.dataset.removeFeed;
      const title = delFeed.dataset.removeFeedTitle || "this feed";
      if (!confirm(`Unsubscribe from "${title}" and remove its articles?`)) return;
      try {
        await rpc("feeds.remove", { id });
        if (state.selection.type === "feed" && state.selection.feed === id) {
          state.selection = { type: "smart", smart: "all" };
        }
        await Promise.all([loadNavigation(), loadList(true)]);
        toast(`Unsubscribed from ${title}.`);
      } catch (err) {
        handleError(err);
      }
      return;
    }

    const delTag = e.target.closest("[data-delete-tag]");
    if (delTag) {
      e.stopPropagation();
      const name = delTag.dataset.deleteTag;
      if (!confirm(`Remove tag "${name}" from your library?`)) return;
      try {
        await rpc("tags.remove", { name });
        if (state.selection.type === "tag" && state.selection.tag === name) {
          state.selection = { type: "smart", smart: "all" };
        }
        await Promise.all([loadNavigation(), loadList(true)]);
      } catch (err) {
        handleError(err);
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
      state.session = await refreshServer();
      updateSessionInfo();
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      setSyncFooter("live");
      toast("Refreshed.");
    } catch (err) {
      setSyncFooter("offline");
      handleError(err);
    } finally {
      btn.disabled = false;
    }
  });

  // Middle list bottom 3-icon filter switch (Starred | Unread | All)
  $("list-filter-switch").addEventListener("click", (e) => {
    const seg = e.target.closest("[data-filter]");
    if (!seg) return;
    const next = seg.dataset.filter;
    if (next === state.listFilter) return;
    state.listFilter = next;
    state.readHere.clear();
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
      if (!confirm(`Mark ${preview.count} unread articles as read?`)) return;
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
    const itemBtn = e.target.closest("[data-item-id]");
    if (itemBtn) {
      openItem(itemBtn.dataset.itemId, { entryId: null });
      return;
    }
    const collBtn = e.target.closest("[data-coll-open]");
    if (collBtn) {
      openItem(collBtn.dataset.collOpen, { entryId: collBtn.dataset.collEntry });
    }
  });
  $("btn-load-more").addEventListener("click", () => {
    loadList(false).catch(handleError);
  });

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
    const row = e.target.closest("[data-toc-item]");
    if (!row) return;
    if (state.tier === "narrowest") {
      state.tocOpen = false;
      syncTocClasses();
    }
    openItem(row.dataset.tocItem);
  });

  $("view-pdf").addEventListener("click", () => {
    if (state.pdfMode === "pdf") return;
    state.pdfMode = "pdf";
    renderReader();
  });
  $("view-text").addEventListener("click", () => {
    if (state.pdfMode === "text") return;
    state.pdfMode = "text";
    renderReader();
  });

  $("btn-translate").addEventListener("click", (e) => {
    e.stopPropagation();
    if (!state.reader?.translation) return;
    const pop = $("translate-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden) {
      updateTranslateMenu();
      positionPopover(pop, $("btn-translate"));
    }
  });
  $("translate-popover").addEventListener("click", (e) => {
    const btn = e.target.closest("[data-reading-mode]");
    if (!btn) return;
    state.readingMode = btn.dataset.readingMode;
    localStorage.setItem("eddy.web.readingMode", state.readingMode);
    closePopovers();
    renderReader();
  });

  $("btn-summary").addEventListener("click", () => {
    if (!state.reader) return;
    state.showSummary = !state.showSummary;
    renderSummaryPanel(state.reader);
  });
  $("summary-close").addEventListener("click", () => {
    state.showSummary = false;
    renderSummaryPanel(state.reader);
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
  $("pref-size-range").addEventListener("input", (e) => {
    state.prefs.size = Number(e.target.value);
    applyPrefs();
  });
  $("pref-width-range").addEventListener("input", (e) => {
    state.prefs.width = Number(e.target.value);
    applyPrefs();
  });
  $("pref-lh-range").addEventListener("input", (e) => {
    state.prefs.lh = Number(e.target.value);
    applyPrefs();
  });
  $("pref-font").addEventListener("click", (e) => {
    const b = e.target.closest("[data-font]");
    if (!b) return;
    state.prefs.font = b.dataset.font;
    applyPrefs();
  });
  $("pref-appearance").addEventListener("click", (e) => {
    const b = e.target.closest("[data-appearance]");
    if (!b) return;
    state.prefs.appearance = b.dataset.appearance;
    applyPrefs();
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
    markItemState(item.id, item.read ? "unread" : "read").catch(handleError);
  });
  $("btn-delete-item").addEventListener("click", deleteActiveItem);

  // SequenceBar prev/next chapter
  $("seq-prev").addEventListener("click", () => {
    const id = state.reader?.series?.prev_item_id;
    if (id) openItem(id, { arrival: "above" });
  });
  $("seq-next").addEventListener("click", () => {
    const id = state.reader?.series?.next_item_id;
    if (id) openItem(id, { arrival: "below" });
  });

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

  // Sidebar Device & Account popover
  $("btn-device-menu").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("device-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden) {
      $("btn-device-menu").classList.add("on");
      positionPopover(pop, $("btn-device-menu"));
    }
  });
  $("btn-sign-out").addEventListener("click", async () => {
    closePopovers();
    try {
      await logoutDevice();
    } catch (_) {}
    showPairView();
  });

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
    state.readingMode = btn.dataset.readingMode;
    localStorage.setItem("eddy.web.readingMode", state.readingMode);
    closePopovers();
    renderReader();
  });
  $("more-summary").addEventListener("click", () => {
    if (!state.reader) return;
    closePopovers();
    state.showSummary = !state.showSummary;
    renderSummaryPanel(state.reader);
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
  $("more-download-pdf").addEventListener("click", closePopovers);
  $("more-original").addEventListener("click", closePopovers);
  $("more-delete").addEventListener("click", () => {
    closePopovers();
    deleteActiveItem();
  });

  document.addEventListener("click", (e) => {
    if (
      !e.target.closest(".popover-menu") &&
      !e.target.closest("#btn-reader-more") &&
      !e.target.closest("#btn-typography") &&
      !e.target.closest("#btn-translate") &&
      !e.target.closest("#btn-sort-collection") &&
      !e.target.closest("#btn-tags") &&
      !e.target.closest("#btn-device-menu")
    ) {
      closePopovers();
    }
  });

  // Reader article interactions
  $("reader-article").addEventListener("click", async (e) => {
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

    const img = e.target.closest("img.reader-img");
    if (img) {
      $("lightbox-img").src = img.src;
      $("lightbox-img").alt = img.alt || "";
      $("lightbox").hidden = false;
    }
  });

  $("lightbox").addEventListener("click", () => {
    $("lightbox").hidden = true;
    $("lightbox-img").removeAttribute("src");
  });

  // Scroll progress tracking & edge-settle timestamp
  $("reader-scroll").addEventListener(
    "scroll",
    () => {
      const top = $("reader-scroll").scrollTop;
      if (Math.abs(top - state.lastReaderScrollTop) > 0.5) {
        state.lastReaderScrollTop = top;
        state.lastScrollTopChangeAt = performance.now();
      }
      scheduleProgressReport();
    },
    { passive: true }
  );
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
      flushProgress(true, true).catch(() => {});
    }
  });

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
      if (!$("lightbox").hidden) {
        $("lightbox").hidden = true;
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
      if (POPOVER_IDS.some((id) => !$(id).hidden)) {
        closePopovers();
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
      markItemState(it.id, it.read ? "unread" : "read").catch(handleError);
    } else if (e.key === "s" && state.reader) {
      const it = state.reader.item;
      markItemState(it.id, it.starred ? "unstar" : "star").catch(handleError);
    } else if (e.key === "f" && state.reader && !$("btn-fulltext").hidden) {
      toggleFullText();
    } else if (e.key === "v" && state.reader?.item.url) {
      window.open(state.reader.item.url, "_blank", "noopener,noreferrer");
    } else if (e.key === "[" && state.reader?.series?.prev_item_id) {
      openItem(state.reader.series.prev_item_id, { arrival: "above" });
    } else if (e.key === "]" && state.reader?.series?.next_item_id) {
      openItem(state.reader.series.next_item_id, { arrival: "below" });
    }
  });
}

/* ---------- Boot ---------- */

async function boot() {
  applyPrefs();
  wireEvents();
  setupGestures();
  setupResizeHandle();
  try {
    const session = await getSession();
    await enterApp(session);
  } catch (_) {
    showPairView();
  }
}

boot();
