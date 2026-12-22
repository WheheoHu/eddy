import { imageProxyUrl } from "./doc-render.mjs";

export const DB_NAME = "eddy-web-offline";
export const DB_VERSION = 1;
export const MEDIA_CACHE = "eddy-media-v1";
export const LAST_STATE_KEY = "eddy.web.lastState";
export const AUTO_PREFETCH_KEY = "eddy.web.autoPrefetch";
export const MAX_UNPINNED_READERS = 250;

const VALID_SMARTS = new Set(["all", "unread", "starred", "continue"]);
const VALID_FILTERS = new Set(["starred", "unread", "all"]);
const VALID_PLACES = new Set(["sidebar", "list", "reader"]);
const VALID_PDF_MODES = new Set(["pdf", "text"]);

/* ---------- Pure Helpers (Unit-Tested) ---------- */

export function isNetworkError(err) {
  if (!err) return false;
  if (err.name === "UnauthorizedError") return false;
  if (err.name === "AbortError") return false;
  if (err.isNetworkError === true) return true;
  if (typeof err.httpStatus === "number") {
    return err.httpStatus === 0 || err.httpStatus === 503 || err.httpStatus === 504;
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

export function coalesceQueueOp(existingOps, newOp) {
  const ops = Array.isArray(existingOps) ? existingOps.slice() : [];
  if (!newOp || !newOp.itemId || !newOp.type) return ops;

  if (newOp.type === "progress") {
    let prevForce = false;
    const filtered = ops.filter((op) => {
      if (op.type === "progress" && op.itemId === newOp.itemId) {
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
      if (op.type !== "mark" || op.itemId !== newOp.itemId) return true;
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
    if (op.mark === "read") {
      next.read = true;
    } else if (op.mark === "unread") {
      next.read = false;
      next.finished = false;
      next.progress = 0;
    } else if (op.mark === "star") {
      next.starred = true;
    } else if (op.mark === "unstar") {
      next.starred = false;
    }
  } else if (op.type === "progress") {
    next.last_read_at = op.createdAt || Date.now();
    if (op.payload?.at_end) {
      next.finished = true;
      next.read = true;
      next.progress = 1;
    } else if (typeof op.payload?.progression === "number") {
      next.progress = Math.max(0, Math.min(1, op.payload.progression));
    }
  }
  return next;
}

export function applyOpToBundle(bundle, op) {
  if (!bundle || !op) return bundle;
  const next = {
    ...bundle,
    item: applyOpToItem(bundle.item, op),
  };
  if (bundle.item?.id === op.itemId && op.type === "progress" && op.payload?.block_id) {
    const prevProg = bundle.resume?.progression ?? bundle.item?.progress ?? 0;
    const prog = op.payload.at_end
      ? 1
      : typeof op.payload.progression === "number"
        ? op.payload.progression
        : prevProg;
    next.resume = {
      block_id: op.payload.block_id,
      offset: op.payload.offset || 0,
      page: null,
      progression: prog,
      updated_at: op.createdAt || Date.now(),
      from_other_device: false,
    };
    next.browserPosition = next.resume;
  } else if (bundle.item?.id === op.itemId && op.type === "mark" && op.mark === "unread") {
    next.resume = null;
    delete next.browserPosition;
  }
  if (bundle.series && Array.isArray(bundle.series.chapters)) {
    const idx = bundle.series.chapters.findIndex((c) => c.id === op.itemId);
    if (idx >= 0) {
      const chapters = bundle.series.chapters.slice();
      const ch = { ...chapters[idx] };
      if (op.type === "mark" && op.mark === "unread") {
        ch.finished = false;
        ch.progress = 0;
      } else if (op.type === "progress" && op.payload?.at_end) {
        ch.finished = true;
        ch.progress = 1;
      }
      chapters[idx] = ch;
      next.series = { ...bundle.series, chapters };
    }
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

/* ---------- IndexedDB Layer ---------- */

let dbPromise = null;

function openDb() {
  if (typeof indexedDB === "undefined") return Promise.resolve(null);
  if (dbPromise) return dbPromise;
  dbPromise = new Promise((resolve) => {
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
      req.onerror = () => {
        dbPromise = null;
        resolve(null);
      };
    } catch (_) {
      dbPromise = null;
      resolve(null);
    }
  });
  return dbPromise;
}

function txRun(storeName, mode, fn) {
  return openDb().then((db) => {
    if (!db) return null;
    return new Promise((resolve) => {
      try {
        const tx = db.transaction(storeName, mode);
        const store = tx.objectStore(storeName);
        let result;
        const req = fn(store, tx);
        if (req && typeof req === "object" && "onsuccess" in req) {
          req.onsuccess = () => {
            result = req.result;
          };
        } else {
          result = req;
        }
        tx.oncomplete = () => resolve(result);
        tx.onerror = () => resolve(null);
        tx.onabort = () => resolve(null);
      } catch (_) {
        resolve(null);
      }
    });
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

export async function applyOpAcrossCaches(op) {
  if (!op || !op.itemId) return;
  // Update cached reader bundle if present
  const existing = await txRun("readers", "readonly", (s) => s.get(op.itemId));
  if (existing?.bundle) {
    const updatedBundle = applyOpToBundle(existing.bundle, op);
    await txRun("readers", "readwrite", (s) =>
      s.put({ ...existing, bundle: updatedBundle, updatedAt: Date.now() })
    );
  }
  // Update any cached list containing this item
  const lists = (await txRun("lists", "readonly", (s) => s.getAll())) || [];
  for (const row of lists) {
    if (!Array.isArray(row?.items)) continue;
    let changed = false;
    const nextItems = row.items.map((it) => {
      if (it?.id === op.itemId) {
        changed = true;
        return applyOpToItem(it, op);
      }
      return it;
    });
    if (changed) {
      await txRun("lists", "readwrite", (s) => s.put({ ...row, items: nextItems }));
    }
  }
}

/* Reader bundle store */

export async function saveReaderCache(id, bundle, opts = {}) {
  if (!id || !bundle) return;
  const now = Date.now();
  const prev = await txRun("readers", "readonly", (s) => s.get(id));
  const pinned = opts.pinned !== undefined ? Boolean(opts.pinned) : Boolean(prev?.pinned);
  const hasPdf = opts.hasPdf !== undefined ? Boolean(opts.hasPdf) : Boolean(prev?.hasPdf);
  await txRun("readers", "readwrite", (s) =>
    s.put({
      id,
      bundle,
      pinned,
      hasPdf,
      updatedAt: now,
      lastAccessedAt: now,
    })
  );
  evictOldReaders().catch(() => {});
}

export async function loadReaderCache(id) {
  if (!id) return null;
  const row = await txRun("readers", "readonly", (s) => s.get(id));
  if (!row?.bundle) return null;
  // Touch lastAccessedAt asynchronously
  txRun("readers", "readwrite", (s) => s.put({ ...row, lastAccessedAt: Date.now() })).catch(
    () => {}
  );
  return row;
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

async function evictOldReaders() {
  const rows = (await txRun("readers", "readonly", (s) => s.getAll())) || [];
  const unpinned = rows.filter((r) => !r.pinned);
  if (unpinned.length <= MAX_UNPINNED_READERS) return;
  unpinned.sort((a, b) => (a.lastAccessedAt || a.updatedAt || 0) - (b.lastAccessedAt || b.updatedAt || 0));
  const toDrop = unpinned.slice(0, unpinned.length - MAX_UNPINNED_READERS);
  await txRun("readers", "readwrite", (s) => {
    for (const r of toDrop) s.delete(r.id);
  });
}

/* Offline mutation queue */

export async function loadOfflineQueue() {
  const rows = (await txRun("queue", "readonly", (s) => s.getAll())) || [];
  rows.sort((a, b) => (a.seq || 0) - (b.seq || 0));
  return rows;
}

export async function enqueueOfflineOp(op) {
  const current = await loadOfflineQueue();
  const next = coalesceQueueOp(current, { ...op, createdAt: op.createdAt || Date.now() });
  await replaceOfflineQueue(next);
  await applyOpAcrossCaches(op);
  return next.length;
}

export async function replaceOfflineQueue(ops) {
  const db = await openDb();
  if (!db) return;
  return new Promise((resolve) => {
    try {
      const tx = db.transaction("queue", "readwrite");
      const store = tx.objectStore("queue");
      store.clear();
      for (const op of ops) {
        const clean = { ...op };
        delete clean.seq;
        store.add(clean);
      }
      tx.oncomplete = () => resolve();
      tx.onerror = () => resolve();
      tx.onabort = () => resolve();
    } catch (_) {
      resolve();
    }
  });
}

/* Media Cache Storage helpers (shared with Service Worker) */

export async function cacheMediaUrls(urls, { concurrency = 3, signal } = {}) {
  if (typeof caches === "undefined" || !Array.isArray(urls) || urls.length === 0) return 0;
  let cache;
  try {
    cache = await caches.open(MEDIA_CACHE);
  } catch (_) {
    return 0;
  }
  const unique = [...new Set(urls.filter(Boolean))];
  let cachedCount = 0;
  let idx = 0;

  async function worker() {
    while (idx < unique.length) {
      if (signal?.aborted) return;
      const url = unique[idx++];
      try {
        const absUrl = new URL(url, location.origin).href;
        const existing = await cache.match(absUrl);
        if (existing) {
          cachedCount++;
          continue;
        }
        const res = await fetch(absUrl, { credentials: "same-origin", signal });
        if (res && res.status === 200) {
          await cache.put(absUrl, res);
          cachedCount++;
        }
      } catch (_) {}
    }
  }

  const workers = [];
  for (let i = 0; i < Math.min(concurrency, unique.length); i++) {
    workers.push(worker());
  }
  await Promise.all(workers);
  return cachedCount;
}

export async function cacheItemPdf(id, signal) {
  if (!id) return false;
  const url = "/api/items/" + encodeURIComponent(id) + "/file";
  const count = await cacheMediaUrls([url], { concurrency: 1, signal });
  return count > 0;
}

export async function isPdfCached(id) {
  if (!id || typeof caches === "undefined") return false;
  try {
    const cache = await caches.open(MEDIA_CACHE);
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
      const cache = await caches.open(MEDIA_CACHE);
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

export async function clearOfflineContentCache() {
  await txRun("lists", "readwrite", (s) => s.clear());
  await txRun("readers", "readwrite", (s) => s.clear());
  if (typeof caches !== "undefined") {
    await caches.delete(MEDIA_CACHE).catch(() => {});
  }
  if (typeof navigator !== "undefined" && navigator.serviceWorker?.controller) {
    navigator.serviceWorker.controller.postMessage({ type: "CLEAR_PRIVATE_CACHE" });
  }
}

export async function clearAllPrivateData() {
  clearLastReadingState();
  if (typeof localStorage !== "undefined") {
    for (const key of Object.keys(localStorage)) {
      if (key.startsWith("eddy.web.display.")) localStorage.removeItem(key);
    }
  }
  await txRun("kv", "readwrite", (s) => s.clear());
  await txRun("lists", "readwrite", (s) => s.clear());
  await txRun("readers", "readwrite", (s) => s.clear());
  await txRun("queue", "readwrite", (s) => s.clear());
  if (typeof caches !== "undefined") {
    await caches.delete(MEDIA_CACHE).catch(() => {});
  }
  if (typeof navigator !== "undefined" && navigator.serviceWorker?.controller) {
    navigator.serviceWorker.controller.postMessage({ type: "CLEAR_PRIVATE_CACHE" });
  }
}
