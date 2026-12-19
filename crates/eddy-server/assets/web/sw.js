/* Eddy Web Reader Service Worker
 * Caches the app shell (versioned by server asset hash) and authenticated
 * same-origin media (article images, feed icons, opened/pinned PDFs) so the
 * installed PWA boots and reads cleanly offline.
 */

const SW_VERSION = "__EDDY_SW_VERSION__";
const SHELL_CACHE = "eddy-shell-" + SW_VERSION;
const MEDIA_CACHE = "eddy-media-v1";
const MAX_MEDIA_ENTRIES = 450;

const SHELL_URLS = [
  "/",
  "/manifest.webmanifest",
  "/favicon.ico",
  "/assets/web.css",
  "/assets/format.mjs",
  "/assets/math.mjs",
  "/assets/doc-render.mjs",
  "/assets/layout.mjs",
  "/assets/reading.mjs",
  "/assets/api.mjs",
  "/assets/offline.mjs",
  "/assets/pwa.mjs",
  "/assets/app.mjs",
  "/assets/icon-32.png",
  "/assets/icon-128.png",
  "/assets/icon-180.png",
  "/assets/icon-192.png",
  "/assets/icon-512.png",
  "/assets/icon-maskable-512.png",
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

async function trimMediaCache() {
  try {
    const cache = await caches.open(MEDIA_CACHE);
    const keys = await cache.keys();
    if (keys.length <= MAX_MEDIA_ENTRIES) return;
    const excess = keys.length - MAX_MEDIA_ENTRIES;
    for (let i = 0; i < excess; i++) {
      await cache.delete(keys[i]);
    }
  } catch (_) {}
}

self.addEventListener("install", (event) => {
  event.waitUntil(
    (async () => {
      const cache = await caches.open(SHELL_CACHE);
      await Promise.all(
        SHELL_URLS.map(async (url) => {
          try {
            const res = await fetch(new Request(url, { cache: "reload" }));
            if (res.ok) {
              await cache.put(url, res);
            }
          } catch (_) {}
        })
      );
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
          .filter((name) => name.startsWith("eddy-shell-") && name !== SHELL_CACHE)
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
    event.waitUntil(caches.delete(MEDIA_CACHE).catch(() => {}));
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
          const fresh = await fetch(request);
          if (fresh && fresh.ok) {
            cache.put("/", fresh.clone()).catch(() => {});
          }
          return fresh;
        } catch (_) {
          const cached = (await cache.match("/")) || (await caches.match("/"));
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
    event.respondWith(
      (async () => {
        const cache = await caches.open(SHELL_CACHE);
        const cached = await cache.match(url.pathname);
        if (cached) return cached;
        const fresh = await fetch(request);
        if (fresh && fresh.ok) {
          cache.put(url.pathname, fresh.clone()).catch(() => {});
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
        const cache = await caches.open(MEDIA_CACHE);
        const cacheKey = url.href;
        const cached = await cache.match(cacheKey);
        if (cached) return cached;
        const fresh = await fetch(request);
        if (fresh && fresh.status === 200) {
          event.waitUntil(
            cache
              .put(cacheKey, fresh.clone())
              .then(() => trimMediaCache())
              .catch(() => {})
          );
        }
        return fresh;
      })()
    );
  }
});
