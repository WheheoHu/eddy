import { imageProxyUrl } from "./doc-render.mjs";
import { itemReadingState } from "./reading.mjs";

export const DB_NAME = "eddy-web-offline";
export const DB_VERSION = 1;
const MEDIA_PREFIX = "eddy-media-v2-";

// Also derived from kv/session by the classic service worker.
export function mediaCacheName(session) {
  if (!session?.server_id || !session?.device_id) return null;
  return MEDIA_PREFIX + session.server_id + ":" + session.device_id;
}
export const LAST_STATE_KEY = "eddy.web.lastState";
export const AUTO_PREFETCH_KEY = "eddy.web.autoPrefetch";
export const MAX_UNPINNED_READERS = 250;

const VALID_SMARTS = new Set(["all", "unread", "starred", "continue"]);
export const LIST_FILTERS = ["starred", "unread", "reading", "all"];
const VALID_FILTERS = new Set(LIST_FILTERS);
const VALID_PLACES = new Set(["sidebar", "list", "reader"]);
const VALID_PDF_MODES = new Set(["pdf", "text"]);

/* ---------- Pure Helpers (Unit-Tested) ---------- */

export function isNetworkError(err) {
  if (!err) return false;
  if (err.name === "UnauthorizedError") return false;
  if (err.name === "AbortError") return false;
  if (err.isNetworkError === true) return true;
  if (typeof err.httpStatus === "number") {
    return [0, 408, 429].includes(err.httpStatus) || err.httpStatus >= 500;
  }
  if (err.name === "TypeError") return true;
  if (typeof navigator !== "undefined" && navigator.onLine === false) return true;
  return false;
}

export function selectionKey(selection, listFilter = "all") {
  if (!selection || typeof selection !== "object") return "smart:all|all";
  let base = "smart:all";
  switch (selection.type) {
    case "smart":
      base = `smart:${selection.smart || "all"}`;
      break;
    case "saved":
      base = "saved";
      break;
    case "kind":
      base = `kind:${selection.kind || ""}`;
      break;
    case "folder":
      base = `folder:${selection.folder || ""}`;
      break;
    case "feed":
      base = `feed:${selection.feed || ""}`;
      break;
    case "tag":
      base = `tag:${selection.tag || ""}`;
      break;
    default:
      base = "smart:all";
  }
  const f = VALID_FILTERS.has(listFilter) ? listFilter : "all";
  return `${base}|${f}`;
}

export function readingFilter(selection, filter) {
  if (selection.type === "smart") {
    if (selection.smart === "continue") return "reading";
    if (selection.smart === "unread") return "unread";
  }
  return filter === "reading" || filter === "unread" ? filter : undefined;
}

// Recheck even exact cache hits. Marks and progress can change membership
// without fetching a new page, and retained rows only live in this visit.
export function queryCachedItems(items, selection, filter, feeds = [], keep = new Map()) {
  const reading = readingFilter(selection, filter);
  const smart = selection.type === "smart" && selection.smart;
  const stars = smart === "starred" || (!["continue", "unread"].includes(smart) && filter === "starred");
  const folder = selection.type === "folder" &&
    new Set(feeds.filter(f => f.folder === selection.folder).map(f => f.id));
  const time = smart === "continue"
    ? item => item.last_read_at || 0
    : item => item.published_at || item.added_at || 0;
  return items.filter(item => {
    if (!item || (stars && !item.starred)) return false;
    if (smart && smart !== "continue" && !stars && item.kind === "chapter") return false;
    if (selection.type === "feed" && item.feed_id !== selection.feed) return false;
    if (folder && !folder.has(item.feed_id)) return false;
    if (selection.type === "tag" && !item.tags?.includes(selection.tag)) return false;
    return !reading || itemReadingState(item) === reading || keep.has(item.id);
  }).sort((a, b) => time(b) - time(a));
}

function finishes(op) {
  return op.payload?.at_end || op.payload?.progression >= 0.98;
}

export function coalesceQueueOp(existingOps, newOp) {
  const ops = Array.isArray(existingOps) ? existingOps.slice() : [];
  if (!newOp || !newOp.itemId || !newOp.type) return ops;

  if (newOp.type === "progress") {
    let prevForce = false;
    const filtered = ops.filter((op) => {
      if (op.type === "progress" && op.itemId === newOp.itemId) {
        // A later review moves the locator, but the finish must replay first.
        if (finishes(op) && !finishes(newOp)) return true;
        if (op.payload?.force) prevForce = true;
        return false;
      }
      return true;
    });
    filtered.push({
      ...newOp,
      payload: {
        ...newOp.payload,
        force: Boolean(newOp.payload?.force || prevForce),
      },
    });
    return filtered;
  }

  if (newOp.type === "mark") {
    const isReadGroup = newOp.mark === "read" || newOp.mark === "unread";
    const isStarGroup = newOp.mark === "star" || newOp.mark === "unstar";
    const filtered = ops.filter((op) => {
      if (op.itemId !== newOp.itemId) return true;
      if (op.type === "progress") return newOp.mark !== "unread";
      if (op.type !== "mark") return true;
      if (op.mark === "opened" && (isReadGroup || newOp.mark === "opened")) return false;
      if (isReadGroup && (op.mark === "read" || op.mark === "unread")) return false;
      if (isStarGroup && (op.mark === "star" || op.mark === "unstar")) return false;
      return true;
    });
    filtered.push({ ...newOp });
    return filtered;
  }

  ops.push({ ...newOp });
  return ops;
}

export function applyOpToItem(item, op) {
  if (!item || !op || item.id !== op.itemId) return item;
  const next = { ...item };
  if (op.type === "mark") {
    if (op.mark === "star" || op.mark === "unstar") return { ...item, starred: op.mark === "star" };
    if (op.mark !== "read" && op.mark !== "unread") return item;
    next.reading_state = op.mark;
  } else if (op.type === "progress") {
    const progression = op.payload?.progression;
    if (finishes(op) || itemReadingState(item) === "read") {
      next.reading_state = "read";
    } else if (progression > 0) {
      next.reading_state = "reading";
      next.progress = progression;
    } else if (progression === 0) {
      next.reading_state = "unread";
    } else {
      return item;
    }
    next.last_read_at = op.createdAt || Date.now();
    // The server measures the actual block locator, not our scroll estimate.
    if (op.result?.reading_state) {
      next.reading_state = op.result.reading_state;
      next.progress = op.result.progress;
    }
  } else return item;
  next.read = next.finished = next.reading_state === "read";
  if (next.read) next.progress = 1;
  if (next.reading_state === "unread") {
    next.progress = 0;
    next.last_read_at = null;
  }
  return next;
}

export function applyOpToBundle(bundle, op) {
  if (!bundle || !op) return bundle;
  return applyOpsToBundle(bundle, new Map([[op.itemId, op]]));
}

// A book-wide mark must update the TOC even when the open chapter is
// unchanged. The reader's own position belongs to its chapter alone.
export function applyOpsToBundle(bundle, byId) {
  const op = byId.get(bundle.item?.id);
  const next = {
    ...bundle,
    item: applyOpToItem(bundle.item, op),
  };
  if (op?.type === "progress" &&
      (op.payload?.block_id || op.payload?.page != null)) {
    const prog = finishes(op) ? 1 : op.payload.progression ?? bundle.resume?.progression ?? 0;
    next.resume = {
      block_id: op.payload.block_id ?? null,
      offset: op.payload.offset || 0,
      page: op.payload.page ?? null,
      progression: next.item.reading_state === "reading" ? next.item.progress : prog,
      updated_at: op.createdAt || Date.now(),
      from_other_device: false,
    };
    next.browserPosition = next.resume;
  } else if (op?.type === "mark" && op.mark === "unread") {
    next.resume = null;
    delete next.browserPosition;
  }
  if (bundle.series?.chapters) {
    const chapters = bundle.series.chapters.map(ch => applyOpToItem(ch, byId.get(ch.id)));
    next.series = { ...bundle.series, chapters };
  }
  return next;
}

// Older offline copies predate content_hash. An excerpt's block IDs do
// not address the extracted article, even when the local position is newer.
// A manual display choice belongs to one browser and content edition.
// A missing hash on a legacy offline entry must never match another edition.
export function translationDisplayKey(bundle) {
  if (!bundle?.item?.id || !bundle.content_hash) return null;
  return "eddy.web.display." + bundle.item.id + "." + bundle.content_hash;
}

export function translationAction(running, mode, complete) {
  if (running) return "stop";
  return complete && mode !== "original" ? "original" : "translate";
}

export function sameReaderVersion(a, b) {
  if (!a || !b || a.item?.id !== b.item?.id || a.origin !== b.origin) return false;
  return !a.content_hash || !b.content_hash || a.content_hash === b.content_hash;
}

export function mergeCachedResume(bundle, cached) {
  if (!sameReaderVersion(bundle, cached)) return bundle;
  // A cleared locator and last_read_at mean "start over" on the server.
  if (!bundle.resume && itemReadingState(bundle.item) === "unread") return bundle;
  return {
    ...bundle,
    resume: mergeResumePoints(bundle.resume, cached.resume),
    browserPosition: cached.browserPosition,
  };
}

export function progressOp(bundle, position, force, progression, now = Date.now()) {
  return {
    type: "progress", itemId: bundle.item.id, createdAt: now,
    payload: {
      ...position, force, progression,
      content_hash: bundle.content_hash ?? null,
      client_timestamp: now,
    },
  };
}

export function mergeResumePoints(serverResume, localResume) {
  if (!serverResume) return localResume || null;
  if (!localResume) return serverResume;
  const sAt = Number(serverResume.updated_at) || 0;
  const lAt = Number(localResume.updated_at) || 0;
  return lAt > sAt ? localResume : serverResume;
}

export function extractBundleImageUrls(bundle) {
  if (!bundle) return [];
  const urls = [];
  const seen = new Set();
  const add = (u) => {
    if (!u || seen.has(u)) return;
    seen.add(u);
    urls.push(u);
  };
  const pageUrl = bundle.item?.url || "";
  if (bundle.item?.kind === "feed" && bundle.item?.feed_id) {
    add("/api/feeds/" + encodeURIComponent(bundle.item.feed_id) + "/icon");
  }
  const blocks = bundle.document?.blocks;
  if (Array.isArray(blocks)) {
    for (const block of blocks) {
      const kind = block?.kind;
      if (!kind) continue;
      const addRuns = runs => {
        for (const run of runs || []) if (run.image) add(imageProxyUrl(run.image, pageUrl));
      };
      addRuns(kind.runs);
      addRuns(kind.caption);
      for (const row of kind.rows || []) {
        for (const cell of row.cells || []) {
          addRuns(cell.runs);
          for (const image of cell.images || []) if (image.src) add(imageProxyUrl(image.src, pageUrl));
        }
      }
      if (kind.type === "image" && kind.src) {
        add(imageProxyUrl(String(kind.src), pageUrl));
      } else if (kind.type === "media" && kind.poster) {
        add(imageProxyUrl(String(kind.poster), pageUrl));
      }
    }
  }
  return urls;
}

function normalizeSelection(sel) {
  if (!sel || typeof sel !== "object") return { type: "smart", smart: "all" };
  if (sel.type === "smart" && VALID_SMARTS.has(sel.smart)) {
    return { type: "smart", smart: sel.smart };
  }
  if (sel.type === "saved") return { type: "saved" };
  if (sel.type === "kind" && typeof sel.kind === "string" && sel.kind) {
    return { type: "kind", kind: sel.kind };
  }
  if (sel.type === "folder" && typeof sel.folder === "string" && sel.folder) {
    return { type: "folder", folder: sel.folder };
  }
  if (sel.type === "feed" && typeof sel.feed === "string" && sel.feed) {
    return sel.title ? { type: "feed", feed: sel.feed, title: String(sel.title) } : { type: "feed", feed: sel.feed };
  }
  if (sel.type === "tag" && typeof sel.tag === "string" && sel.tag) {
    return { type: "tag", tag: sel.tag };
  }
  return { type: "smart", smart: "all" };
}

export function serializeReadingState(snapshot) {
  if (!snapshot || typeof snapshot !== "object") return null;
  const clean = {
    selection: normalizeSelection(snapshot.selection),
    listFilter: VALID_FILTERS.has(snapshot.listFilter) ? snapshot.listFilter : "all",
    activeItemId:
      typeof snapshot.activeItemId === "string" && snapshot.activeItemId
        ? snapshot.activeItemId
        : null,
    activeEntryId:
      typeof snapshot.activeEntryId === "string" && snapshot.activeEntryId
        ? snapshot.activeEntryId
        : null,
    seriesId:
      typeof snapshot.seriesId === "string" && snapshot.seriesId ? snapshot.seriesId : null,
    place: VALID_PLACES.has(snapshot.place) ? snapshot.place : "list",
    pdfMode: VALID_PDF_MODES.has(snapshot.pdfMode) ? snapshot.pdfMode : "pdf",
    savedAt: Number(snapshot.savedAt) || Date.now(),
  };
  return JSON.stringify(clean);
}

export function parseReadingState(raw) {
  if (!raw || typeof raw !== "string") return null;
  try {
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== "object") return null;
    return {
      selection: normalizeSelection(parsed.selection),
      listFilter: VALID_FILTERS.has(parsed.listFilter) ? parsed.listFilter : "all",
      activeItemId:
        typeof parsed.activeItemId === "string" && parsed.activeItemId
          ? parsed.activeItemId
          : null,
      activeEntryId:
        typeof parsed.activeEntryId === "string" && parsed.activeEntryId
          ? parsed.activeEntryId
          : null,
      seriesId:
        typeof parsed.seriesId === "string" && parsed.seriesId ? parsed.seriesId : null,
      place: VALID_PLACES.has(parsed.place) ? parsed.place : "list",
      pdfMode: VALID_PDF_MODES.has(parsed.pdfMode) ? parsed.pdfMode : "pdf",
      savedAt: Number(parsed.savedAt) || 0,
    };
  } catch (_) {
    return null;
  }
}

export function resolveRestoredSeriesChapter({ savedItemId, savedAt = 0, collectionEntry }) {
  if (
    collectionEntry &&
    typeof collectionEntry.next_item_id === "string" &&
    collectionEntry.next_item_id &&
    collectionEntry.next_item_id !== savedItemId &&
    (Number(collectionEntry.last_read_at) || 0) > (Number(savedAt) || 0)
  ) {
    return { itemId: collectionEntry.next_item_id, followedOtherDevice: true };
  }
  return { itemId: savedItemId, followedOtherDevice: false };
}

export function searchCachedItems(query, items, limit = 80) {
  const tokens = String(query || "")
    .trim()
    .toLowerCase()
    .split(/\s+/)
    .filter(Boolean);
  if (tokens.length === 0 || !Array.isArray(items)) return [];

  const matched = [];
  for (const item of items) {
    if (!item || !item.id) continue;
    const hay = [
      item.title || "",
      item.author || "",
      item.feed || "",
      item.excerpt || "",
      item.url || "",
      Array.isArray(item.tags) ? item.tags.join(" ") : "",
    ]
      .join(" ")
      .toLowerCase();
    if (tokens.every((t) => hay.includes(t))) {
      matched.push({
        item,
        snippet: item.excerpt || "",
      });
    }
  }
  matched.sort(
    (a, b) =>
      (b.item.published_at || b.item.added_at || 0) -
      (a.item.published_at || a.item.added_at || 0)
  );
  return matched.slice(0, limit);
}

export function formatBytes(bytes) {
  const n = Number(bytes) || 0;
  if (n <= 0) return "0 B";
  if (n < 1024) return `${Math.round(n)} B`;
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`;
  if (n < 1024 * 1024 * 1024) return `${(n / (1024 * 1024)).toFixed(1)} MB`;
  return `${(n / (1024 * 1024 * 1024)).toFixed(2)} GB`;
}

/* ---------- localStorage Helpers ---------- */

export function saveLastReadingState(snapshot) {
  try {
    const encoded = serializeReadingState(snapshot);
    if (encoded) localStorage.setItem(LAST_STATE_KEY, encoded);
  } catch (_) {}
}

export function loadLastReadingState() {
  try {
    return parseReadingState(localStorage.getItem(LAST_STATE_KEY));
  } catch (_) {
    return null;
  }
}

export function clearLastReadingState() {
  try {
    localStorage.removeItem(LAST_STATE_KEY);
  } catch (_) {}
}

export function getAutoPrefetchEnabled() {
  try {
    return localStorage.getItem(AUTO_PREFETCH_KEY) !== "false";
  } catch (_) {
    return true;
  }
}

export function setAutoPrefetchEnabled(on) {
  try {
    localStorage.setItem(AUTO_PREFETCH_KEY, on ? "true" : "false");
  } catch (_) {}
}

// A tab observes logout synchronously before any further private writes,
// including writes already waiting for the database to open.
export const SESSION_KEY = "eddy.web.sessionState";
export let sessionGeneration = 0;
let sessionMarker = typeof localStorage !== "undefined" ? localStorage.getItem(SESSION_KEY) : null;
let locked = Boolean(sessionMarker?.startsWith("logout:"));

export function logoutPending() {
  return localStorage.getItem(SESSION_KEY)?.startsWith("logout:") || false;
}

export function invalidateSession() {
  sessionGeneration++;
  locked = true;
}

export function beginLogout() {
  localStorage.setItem(SESSION_KEY, "logout:" + Date.now());
  invalidateSession();
}

export function finishLogout(marker) {
  if (logoutPending() && localStorage.getItem(SESSION_KEY) === marker) {
    localStorage.removeItem(SESSION_KEY);
  }
}

export function activateSession(session, paired = false) {
  if (paired) {
    sessionGeneration++;
    localStorage.setItem(SESSION_KEY, "paired:" + session.device_id);
  }
  sessionMarker = localStorage.getItem(SESSION_KEY);
  locked = logoutPending();
  assertSession(sessionGeneration);
}

export function sessionCurrent(generation) {
  return !locked && generation === sessionGeneration &&
    (typeof localStorage === "undefined" || localStorage.getItem(SESSION_KEY) === sessionMarker);
}

function assertSession(generation) {
  if (!sessionCurrent(generation)) throw new DOMException("Session changed.", "AbortError");
}

/* ---------- IndexedDB Layer ---------- */

let dbPromise = null;

function openDb() {
  if (typeof indexedDB === "undefined") return Promise.resolve(null);
  if (dbPromise) return dbPromise;
  dbPromise = new Promise((resolve, reject) => {
    try {
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = () => {
        const db = req.result;
        if (!db.objectStoreNames.contains("kv")) {
          db.createObjectStore("kv", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("lists")) {
          db.createObjectStore("lists", { keyPath: "key" });
        }
        if (!db.objectStoreNames.contains("readers")) {
          db.createObjectStore("readers", { keyPath: "id" });
        }
        if (!db.objectStoreNames.contains("queue")) {
          db.createObjectStore("queue", { keyPath: "seq", autoIncrement: true });
        }
      };
      req.onsuccess = () => {
        const db = req.result;
        db.onversionchange = () => {
          db.close();
          dbPromise = null;
        };
        resolve(db);
      };
      req.onerror = () => reject(req.error);
    } catch (err) {
      reject(err);
    }
  }).catch((err) => {
    dbPromise = null;
    throw err;
  });
  return dbPromise;
}

// All follow-up requests are issued synchronously from IDB request callbacks.
// A successful request is not a durable write until the transaction commits.
async function txRun(names, mode, fn, { wipe = false } = {}) {
  const generation = sessionGeneration;
  const db = await openDb();
  if (!db) {
    if (mode === "readonly" || wipe) return null;
    throw new Error("Offline storage is unavailable.");
  }
  if (!wipe) assertSession(generation);
  return new Promise((resolve, reject) => {
    const tx = db.transaction(names, mode);
    const first = tx.objectStore(Array.isArray(names) ? names[0] : names);
    let result, failure;
    const abort = err => {
      failure = err;
      tx.abort();
    };
    const read = (request, callback) => {
      request.onsuccess = () => {
        try {
          const value = callback(request.result);
          if (value !== undefined) result = value;
        } catch (err) {
          abort(err);
        }
      };
    };
    tx.oncomplete = () => resolve(result);
    tx.onerror = event => { failure ??= event.target.error; };
    tx.onabort = () => reject(failure || tx.error || new Error("Offline storage transaction aborted."));
    try {
      const req = fn(first, tx, read);
      if (req && typeof req === "object" && "onsuccess" in req) read(req, value => value);
    } catch (err) {
      abort(err);
    }
  });
}

/* KV store (session, nav, ai) */

export async function saveKv(key, value) {
  await txRun("kv", "readwrite", (s) => s.put({ key, value, updatedAt: Date.now() }));
}

export async function loadKv(key) {
  const row = await txRun("kv", "readonly", (s) => s.get(key));
  return row ? row.value : null;
}

export function saveSessionCache(session) {
  return saveKv("session", session);
}

export function loadSessionCache() {
  return loadKv("session");
}

export function saveNavCache(nav) {
  return saveKv("nav", { ...nav, updatedAt: Date.now() });
}

export function loadNavCache() {
  return loadKv("nav");
}

export function saveAiCache(ai) {
  return saveKv("ai", ai);
}

export function loadAiCache() {
  return loadKv("ai");
}

/* List store */

export async function saveListCache(key, items, total) {
  if (!key) return;
  await txRun("lists", "readwrite", (s) =>
    s.put({ key, items: Array.isArray(items) ? items : [], total: Number(total) || 0, updatedAt: Date.now() })
  );
}

export async function loadListCache(key) {
  if (!key) return null;
  return txRun("lists", "readonly", (s) => s.get(key));
}

export async function getAllCachedItems() {
  const map = new Map();
  const listRows = (await txRun("lists", "readonly", (s) => s.getAll())) || [];
  for (const row of listRows) {
    if (!Array.isArray(row?.items)) continue;
    for (const it of row.items) {
      if (it?.id && !map.has(it.id)) map.set(it.id, it);
    }
  }
  const readerRows = (await txRun("readers", "readonly", (s) => s.getAll())) || [];
  for (const row of readerRows) {
    const it = row?.bundle?.item;
    if (it?.id) map.set(it.id, it);
  }
  return [...map.values()];
}

// Each cached chapter contains the full TOC. The next chapter to read
// may not itself have been prefetched when the device went offline.
export async function loadCachedSeries(entry) {
  const next = await loadReaderCache(entry.next_item_id);
  if (next?.bundle.series?.id === entry.series_id) return next.bundle.series;
  const rows = await txRun("readers", "readonly", store => store.getAll());
  const sibling = rows?.find(row => row.bundle?.series?.id === entry.series_id);
  return sibling ? (await loadReaderCache(sibling.id))?.bundle.series : null;
}

function patchCaches(tx, read, ops) {
  const readers = tx.objectStore("readers");
  const lists = tx.objectStore("lists");
  const byId = new Map(ops.map(op => [op.itemId, op]));
  for (const op of ops) {
    read(readers.get(op.itemId), row => {
      if (!row?.bundle) return;
      if (op.payload?.content_hash && row.bundle.content_hash !== op.payload.content_hash) return;
      row.bundle = applyOpsToBundle(row.bundle, byId);
      row.updatedAt = Date.now();
      row.revision = (row.revision || 0) + 1;
      readers.put(row);
    });
  }
  read(lists.getAll(), rows => {
    for (const row of rows) {
      let changed = false;
      for (const item of row.items || []) {
        const op = byId.get(item.id);
        if (!op) continue;
        Object.assign(item, applyOpToItem(item, op));
        changed = true;
      }
      if (changed) lists.put(row);
    }
  });
}

export function applyOpAcrossCaches(change) {
  const ops = Array.isArray(change) ? change : [change];
  return txRun(["readers", "lists"], "readwrite", (_, tx, read) => patchCaches(tx, read, ops));
}

/* Reader bundle store */

export async function saveReaderCache(id, bundle, opts = {}) {
  if (!id || !bundle) return;
  // Only server reads may install a whole edition. AI jobs and pinning
  // operate on the current edition and cannot re-create a deleted record.
  return txRun(["readers", "queue"], "readwrite", (store, tx, read) => {
    read(store.get(id), prev => {
      const changed = "expectedRevision" in opts && (prev?.revision ?? null) !== opts.expectedRevision;
      if (changed) return prev ?? null;
      if ((opts.field || opts.metadataOnly) && !prev) return null;
      const row = prev || { id, pinned: false, hasPdf: false };
      if (opts.field) {
        if (!sameReaderVersion(prev.bundle, bundle)) return null;
        row.bundle[opts.field] = bundle[opts.field];
      } else if (!opts.metadataOnly) {
        row.bundle = mergeCachedResume(bundle, prev?.bundle);
      }
      if (opts.pinned !== undefined) row.pinned = Boolean(opts.pinned);
      if (opts.hasPdf !== undefined) row.hasPdf = Boolean(opts.hasPdf);
      row.updatedAt = row.lastAccessedAt = Date.now();
      row.revision = (row.revision || 0) + 1;
      read(tx.objectStore("queue").getAll(), ops => {
        for (const op of ops) {
          if (op.itemId !== id && !row.bundle.series) continue;
          if (op.itemId === id && op.payload?.content_hash && op.payload.content_hash !== row.bundle.content_hash) continue;
          row.bundle = applyOpToBundle(row.bundle, op);
        }
        if (row.pinned) row.mediaUrls = extractBundleImageUrls(row.bundle);
        else delete row.mediaUrls;
        store.put(row);
        if (!prev || opts.pinned === false) evictOldReaders(store, read);
        return row;
      });
    });
  });
}

export async function loadReaderCache(id) {
  if (!id) return null;
  return txRun(["readers", "queue"], "readwrite", (store, tx, read) => {
    read(store.get(id), row => {
      if (!row?.bundle) return null;
      row.lastAccessedAt = Date.now();
      // Older installations predate revisions and pinned media metadata.
      row.revision ??= 0;
      if (row.pinned) row.mediaUrls ??= extractBundleImageUrls(row.bundle);
      store.put(row);
      if (row.bundle.series) {
        // Sibling chapters cache their own copy of the TOC.
        read(tx.objectStore("queue").getAll(), ops => {
          for (const op of ops) {
            if (op.itemId !== id) row.bundle = applyOpToBundle(row.bundle, op);
          }
          return row;
        });
      }
      return row;
    });
  });
}

export async function deleteReaderCache(id) {
  if (!id) return;
  await txRun("readers", "readwrite", (s) => s.delete(id));
}

export async function getCachedReaderIdSet() {
  const rows = (await txRun("readers", "readonly", (s) => s.getAll())) || [];
  const all = new Set();
  const pinned = new Set();
  for (const r of rows) {
    if (!r?.id) continue;
    all.add(r.id);
    if (r.pinned) pinned.add(r.id);
  }
  return { all, pinned };
}

function evictOldReaders(store, read) {
  // The same transaction holds the write lock from selection to deletion.
  read(store.getAll(), rows => {
    const candidates = rows.filter(r => !r.pinned);
    candidates.sort((a, b) => (a.lastAccessedAt || a.updatedAt || 0) - (b.lastAccessedAt || b.updatedAt || 0));
    for (const row of candidates.slice(0, Math.max(0, candidates.length - MAX_UNPINNED_READERS))) {
      store.delete(row.id);
    }
  });
}

/* Offline mutation queue */

export async function loadOfflineQueue() {
  return (await txRun("queue", "readonly", store => store.getAll())) || [];
}

export async function enqueueOfflineOp(change) {
  const changes = Array.isArray(change) ? change : [change];
  const batch = changes.map(op => {
    if (!op?.itemId || !["mark", "progress"].includes(op.type)) throw new Error("Invalid offline change.");
    const next = { ...op, createdAt: op.createdAt || Date.now() };
    // Auto-increment keys are immutable revisions, including replacements.
    delete next.seq;
    return next;
  });
  return txRun(["queue", "readers", "lists"], "readwrite", (store, tx, read) => {
    read(store.getAll(), rows => {
      const ops = batch.reduce(coalesceQueueOp, rows);
      const kept = new Set(ops.map(entry => entry.seq));
      for (const row of rows) if (!kept.has(row.seq)) store.delete(row.seq);
      for (const op of ops) if (op.seq === undefined) store.add(op);
      patchCaches(tx, read, batch);
      return ops.length;
    });
  });
}

let localFlush = Promise.resolve();

export function flushOfflineQueue(send, onDrop = () => {}) {
  const generation = sessionGeneration;
  const run = async () => {
    assertSession(generation);
    let synced = 0;
    const ops = await loadOfflineQueue();
    for (const sent of ops) {
      // Coalescing in another tab may already have superseded this entry.
      const current = await txRun("queue", "readonly", store => store.get(sent.seq));
      if (!current) continue;
      if (current.retryAt > Date.now()) break;
      assertSession(generation);
      let retry = false;
      try {
        await send(current);
        synced++;
      } catch (err) {
        assertSession(generation);
        if (err?.name === "UnauthorizedError") throw err;
        if ([400, 404, 422].includes(err?.httpStatus)) onDrop(current, err);
        else retry = true;
      }
      assertSession(generation);
      await txRun("queue", "readwrite", (store, _, read) => {
        read(store.get(sent.seq), row => {
          if (!row || row.seq !== sent.seq) return;
          if (!retry) {
            store.delete(row.seq);
          } else {
            row.attempts = (row.attempts || 0) + 1;
            row.retryAt = Date.now() + Math.min(1000 * 2 ** (row.attempts - 1), 60000);
            store.put(row);
          }
        });
      });
      if (retry) break;
    }
    const pending = await loadOfflineQueue();
    return { synced, pending: pending.length, retryAt: pending[0]?.retryAt || 0 };
  };
  if (globalThis.navigator?.locks?.request) return navigator.locks.request("eddy.web.flush", run);
  const flush = localFlush.then(run);
  localFlush = flush.catch(() => {});
  return flush;
}

/* Media Cache Storage helpers (shared with Service Worker) */

async function openMediaCache() {
  const name = mediaCacheName(await loadSessionCache());
  if (!name || typeof caches === "undefined") throw new Error("Offline media storage is unavailable.");
  return caches.open(name);
}

export async function cacheMediaUrls(urls, { concurrency = 3, signal } = {}) {
  const unique = Array.isArray(urls) ? [...new Set(urls.filter(Boolean))] : [];
  if (!unique.length) return { cached: 0, total: 0 };
  signal?.throwIfAborted();
  const generation = sessionGeneration;
  const cache = await openMediaCache();
  assertSession(generation);
  let cachedCount = 0;
  let idx = 0;

  async function worker() {
    while (idx < unique.length) {
      signal?.throwIfAborted();
      const url = unique[idx++];
      const absUrl = new URL(url, location.origin).href;
      assertSession(generation);
      if (!(await cache.match(absUrl))) {
        let res;
        try {
          res = await fetch(absUrl, { credentials: "same-origin", signal });
        } catch (err) {
          // A single unreachable image must not strand the rest of this batch.
          if (err?.name === "AbortError" || err?.name === "QuotaExceededError") throw err;
          continue;
        }
        if (res.status !== 200) continue;
        assertSession(generation);
        await cache.put(absUrl, res);
      }
      cachedCount++;
    }
  }

  const workers = [];
  for (let i = 0; i < Math.min(concurrency, unique.length); i++) {
    workers.push(worker());
  }
  await Promise.all(workers);
  assertSession(generation);
  signal?.throwIfAborted();
  return { cached: cachedCount, total: unique.length };
}

export async function cacheItemPdf(id, signal) {
  if (!id) return false;
  const url = "/api/items/" + encodeURIComponent(id) + "/file";
  const { cached } = await cacheMediaUrls([url], { concurrency: 1, signal });
  return cached > 0;
}

export async function isPdfCached(id) {
  if (!id || typeof caches === "undefined") return false;
  try {
    const cache = await openMediaCache();
    const absUrl = new URL("/api/items/" + encodeURIComponent(id) + "/file", location.origin).href;
    const hit = await cache.match(absUrl);
    return Boolean(hit);
  } catch (_) {
    return false;
  }
}

/* Stats & Cleanup */

export async function getOfflineStats() {
  const readerRows = (await txRun("readers", "readonly", (s) => s.getAll())) || [];
  const queueRows = (await txRun("queue", "readonly", (s) => s.getAll())) || [];
  let mediaEntries = 0;
  if (typeof caches !== "undefined") {
    try {
      const cache = await openMediaCache();
      const keys = await cache.keys();
      mediaEntries = keys.length;
    } catch (_) {}
  }
  let usageBytes = 0;
  let quotaBytes = 0;
  if (typeof navigator !== "undefined" && navigator.storage?.estimate) {
    try {
      const est = await navigator.storage.estimate();
      usageBytes = est.usage || 0;
      quotaBytes = est.quota || 0;
    } catch (_) {}
  }
  return {
    cachedArticles: readerRows.length,
    pinnedArticles: readerRows.filter((r) => r.pinned).length,
    queuedOps: queueRows.length,
    mediaEntries,
    usageBytes,
    quotaBytes,
  };
}

async function purgeMedia() {
  if (typeof caches === "undefined") return;
  const names = await caches.keys();
  await Promise.all(names.filter(name => name === "eddy-media-v1" || name.startsWith(MEDIA_PREFIX))
    .map(name => caches.delete(name)));
}

export async function clearOfflineContentCache() {
  await txRun(["lists", "readers"], "readwrite", (lists, tx) => {
    lists.clear();
    tx.objectStore("readers").clear();
  });
  await purgeMedia();
}

export async function clearAllPrivateData() {
  clearLastReadingState();
  if (typeof localStorage !== "undefined") {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith("eddy.web.display.")) localStorage.removeItem(key);
    }
  }
  const names = ["kv", "lists", "readers", "queue"];
  await txRun(names, "readwrite", (_, tx) => {
    for (const name of names) tx.objectStore(name).clear();
  }, { wipe: true });
  await purgeMedia();
}
