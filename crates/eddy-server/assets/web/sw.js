/* Eddy Web Reader Service Worker
 * Caches the app shell (versioned by server asset hash) and authenticated
 * same-origin media (article images, feed icons, opened/pinned PDFs) so the
 * installed PWA boots and reads cleanly offline.
 */

const SW_VERSION = "__EDDY_SW_VERSION__";
const SHELL_CACHE = "eddy-shell-" + SW_VERSION;
const MEDIA_PREFIX = "eddy-media-v2-";
const MAX_MEDIA_ENTRIES = 450;

const SHELL_URLS = [
  "/",
  "/manifest.webmanifest",
  "/favicon.ico",
  "/assets/__EDDY_SW_VERSION__/web.css",
  "/assets/__EDDY_SW_VERSION__/format.mjs",
  "/assets/__EDDY_SW_VERSION__/math.mjs",
  "/assets/__EDDY_SW_VERSION__/doc-render.mjs",
  "/assets/__EDDY_SW_VERSION__/layout.mjs",
  "/assets/__EDDY_SW_VERSION__/reading.mjs",
  "/assets/__EDDY_SW_VERSION__/api.mjs",
  "/assets/__EDDY_SW_VERSION__/offline.mjs",
  "/assets/__EDDY_SW_VERSION__/pwa.mjs",
  "/assets/__EDDY_SW_VERSION__/app.mjs",
  "/assets/__EDDY_SW_VERSION__/icon-32.png",
  "/assets/__EDDY_SW_VERSION__/icon-128.png",
  "/assets/__EDDY_SW_VERSION__/icon-180.png",
  "/assets/__EDDY_SW_VERSION__/icon-192.png",
  "/assets/__EDDY_SW_VERSION__/icon-512.png",
  "/assets/__EDDY_SW_VERSION__/icon-maskable-512.png",
];

function isMediaPath(pathname) {
  if (pathname === "/api/image") return true;
  if (pathname.startsWith("/api/feeds/") && pathname.endsWith("/icon")) return true;
  if (pathname.startsWith("/api/items/") && pathname.endsWith("/file")) return true;
  return false;
}

function isShellAssetPath(pathname) {
  return (
    pathname.startsWith("/assets/") ||
    pathname === "/manifest.webmanifest" ||
    pathname === "/favicon.ico"
  );
}

// Read the same paired device and pinned URL metadata as offline.mjs.
// A fresh install may race creation of the DB by the page. Never create a
// schema here, and never serve private cache entries without an identity.
function privateRows(store, key) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open("eddy-web-offline");
    open.onupgradeneeded = () => open.transaction.abort();
    open.onerror = () => reject(open.error);
    open.onsuccess = () => {
      const db = open.result;
      try {
        const rows = db.transaction(store).objectStore(store);
        const request = key ? rows.get(key) : rows.getAll();
        request.onsuccess = () => resolve(request.result);
        request.onerror = () => reject(request.error);
      } catch (err) {
        reject(err);
      } finally {
        db.close();
      }
    };
  });
}

async function mediaCacheName() {
  const session = (await privateRows("kv", "session"))?.value;
  return session?.server_id && session?.device_id
    ? MEDIA_PREFIX + session.server_id + ":" + session.device_id : null;
}

async function trimMediaCache(cache) {
  const keys = await cache.keys();
  let excess = keys.length - MAX_MEDIA_ENTRIES;
  if (excess <= 0) return;
  const pinned = new Set();
  for (const row of await privateRows("readers")) {
    if (!row.pinned) continue;
    pinned.add("/api/items/" + encodeURIComponent(row.id) + "/file");
    for (const path of row.mediaUrls || []) pinned.add(path);
  }
  for (const key of keys) {
    if (excess <= 0) break;
    const url = new URL(key.url);
    if (!pinned.has(url.pathname + url.search) && await cache.delete(key)) excess--;
  }
}

self.addEventListener("install", (event) => {
  event.waitUntil(
    (async () => {
      const cache = await caches.open(SHELL_CACHE);
      await cache.addAll(SHELL_URLS.map(url => new Request(url, { cache: "reload" })));
      const page = await cache.match("/");
      if (page?.headers.get("x-eddy-shell") !== SW_VERSION) {
        throw new Error("Eddy was updated during installation. Retry the update.");
      }
      await self.skipWaiting();
    })()
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    (async () => {
      const names = await caches.keys();
      await Promise.all(
        names
          .filter(name => name === "eddy-media-v1" || (name.startsWith("eddy-shell-") && name !== SHELL_CACHE))
          .map((name) => caches.delete(name))
      );
      await self.clients.claim();
    })()
  );
});

self.addEventListener("message", (event) => {
  const data = event.data;
  if (!data || typeof data !== "object") return;
  if (data.type === "SKIP_WAITING") {
    self.skipWaiting();
  } else if (data.type === "CLEAR_PRIVATE_CACHE") {
    event.waitUntil(caches.keys().then(names => Promise.all(
      names.filter(name => name === "eddy-media-v1" || name.startsWith(MEDIA_PREFIX))
        .map(name => caches.delete(name))
    )));
  }
});

self.addEventListener("fetch", (event) => {
  const { request } = event;
  if (request.method !== "GET") return;

  let url;
  try {
    url = new URL(request.url);
  } catch (_) {
    return;
  }
  if (url.origin !== self.location.origin) return;

  const { pathname } = url;
  // Never intercept admin UI, sync protocol, or WebSocket upgrades.
  if (
    pathname === "/admin" ||
    pathname.startsWith("/admin/") ||
    pathname.startsWith("/v1/") ||
    pathname === "/api/ws"
  ) {
    return;
  }

  // Root navigation: network-first so updates land quickly, cached shell offline.
  if (request.mode === "navigate" && pathname === "/") {
    event.respondWith(
      (async () => {
        const cache = await caches.open(SHELL_CACHE);
        try {
          // Never replace this shell's offline HTML with a different build.
          return await fetch(request);
        } catch (_) {
          const cached = await cache.match("/");
          if (cached) return cached;
          return new Response("Eddy is offline and the app shell is not cached yet.", {
            status: 503,
            headers: { "content-type": "text/plain; charset=utf-8" },
          });
        }
      })()
    );
    return;
  }

  // Static app shell assets: cache-first (invalidated by SW_VERSION).
  if (isShellAssetPath(pathname)) {
    // A still-controlling previous worker must pass new paths through.
    if (pathname.startsWith("/assets/") && !SHELL_URLS.includes(pathname) &&
        !pathname.endsWith(".woff2")) return;
    event.respondWith(
      (async () => {
        const cache = await caches.open(SHELL_CACHE);
        const cached = await cache.match(request);
        if (cached) return cached;
        const fresh = await fetch(request);
        if (fresh && fresh.ok) {
          cache.put(request, fresh.clone()).catch(() => {});
        }
        return fresh;
      })()
    );
    return;
  }

  // Authenticated media (images, feed icons, PDFs): cache-first with LRU cap.
  if (isMediaPath(pathname)) {
    event.respondWith(
      (async () => {
        const name = await mediaCacheName().catch(() => null);
        if (!name) return fetch(request);
        const cache = await caches.open(name).catch(() => null);
        if (!cache) return fetch(request);
        const cacheKey = url.href;
        const cached = await cache.match(cacheKey);
        if (cached && name === await mediaCacheName().catch(() => null)) return cached;
        const fresh = await fetch(request);
        if (fresh && fresh.status === 200 && name === await mediaCacheName().catch(() => null)) {
          event.waitUntil(
            cache
              .put(cacheKey, fresh.clone())
              .then(() => trimMediaCache(cache))
              .catch(() => {})
          );
        }
        return fresh;
      })()
    );
  }
});
