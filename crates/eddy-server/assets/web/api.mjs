export class UnauthorizedError extends Error {
  constructor(message = "Signed out.") {
    super(message);
    this.name = "UnauthorizedError";
    this.httpStatus = 401;
  }
}

let sessionRequests = new AbortController();

export function cancelSessionRequests() {
  sessionRequests.abort();
  sessionRequests = new AbortController();
}

export function sessionSignal(signal) {
  if (!signal) return sessionRequests.signal;
  if (AbortSignal.any) return AbortSignal.any([signal, sessionRequests.signal]);
  // Older WebKit: caller signals are also aborted by the owning reader.
  return signal;
}

async function checkHttp(res, pairing = false) {
  if (res.ok) return;
  if (res.status === 401 && !pairing) throw new UnauthorizedError();
  let message = res.statusText || "HTTP " + res.status;
  try {
    const data = await res.json();
    if (data?.error) message = data.error;
  } catch (_) {}
  // Queue retries may handle a 503 without passing it to the UI error handler.
  if (res.status === 503 && message.includes("Upgrade pending")) {
    globalThis.window?.dispatchEvent?.(new Event("eddy:stale-tab"));
  }
  const err = new Error(message);
  err.httpStatus = res.status;
  throw err;
}

async function request(method, path, body, options = {}) {
  const headers = { "x-eddy-web": "5" };
  if (body !== undefined) {
    headers["content-type"] = "application/json";
  }
  const session = sessionRequests.signal;
  let res;
  try {
    res = await fetch("/api/" + path, {
      method,
      credentials: "same-origin",
      headers,
      keepalive: Boolean(options.keepalive),
      signal: sessionSignal(options.signal),
      body: body !== undefined ? JSON.stringify(body) : undefined,
    });
  } catch (err) {
    if (err && err.name !== "AbortError") {
      err.isNetworkError = true;
    }
    throw err;
  }
  session.throwIfAborted();
  await checkHttp(res, path === "pair");
  const result = res.status === 204 || res.status === 202 ? null : await res.json();
  session.throwIfAborted();
  return result;
}

export function getSession() {
  return request("GET", "session");
}

export function pairDevice(code, deviceName) {
  return request("POST", "pair", { code, device_name: deviceName });
}

export function logoutDevice() {
  return request("POST", "logout");
}

export function refreshServer() {
  return request("POST", "refresh");
}

export function rpc(cmd, args) {
  const payload = args === undefined ? { cmd } : { cmd, args };
  return request("POST", "rpc", payload);
}

export function getReader(id, options = {}) {
  return request("GET", "reader/" + encodeURIComponent(id), undefined, options);
}

// Cache only the prepared document. A stale-tab 503 must propagate to the
// caller instead of saving or counting the URL placeholder.
export async function getPreparedReader(id, options = {}) {
  const snapshot = await getReader(id, options);
  if (!snapshot.needs_prepare) return snapshot;
  const bundle = await request("POST", "reader/" + encodeURIComponent(id) + "/prepare", undefined, options);
  if (bundle.needs_prepare || !bundle.document) throw new Error("Chapter is not available yet.");
  return bundle;
}

export function applyFullTextRule(id) {
  return request("POST", "reader/" + encodeURIComponent(id) + "/open");
}

export function setFullText(id, on) {
  return request("POST", "items/" + encodeURIComponent(id) + "/full-text", { on });
}

export function getFeedsFullText() {
  return request("GET", "feeds/full-text");
}

export function setFeedFullText(id, mode) {
  return request("POST", "feeds/" + encodeURIComponent(id) + "/full-text", {
    mode: mode ?? null,
  });
}

export function setCodeLanguage(id, blockId, language) {
  return request(
    "POST",
    "items/" + encodeURIComponent(id) + "/code-language",
    { block_id: blockId, language: language ?? null }
  );
}

export function convertItemToSeries(id, { confirm = false, title = null } = {}) {
  return request(
    "POST",
    "items/" + encodeURIComponent(id) + "/convert-series",
    { confirm: Boolean(confirm), title: title ?? null }
  );
}

export async function exportEpub(id, fromReader = false) {
  const signal = sessionSignal();
  const response = await fetch("/api/export/" + encodeURIComponent(id) + "/epub", {
    method: "POST",
    credentials: "same-origin",
    headers: { "x-eddy-web": "5", "content-type": "application/json" },
    body: JSON.stringify({ from_reader: fromReader, mode: "original", include_summary: false }),
    signal,
  });
  await checkHttp(response);
  const disposition = response.headers.get("content-disposition") || "";
  const encoded = /filename\*=UTF-8''([^;]+)/i.exec(disposition)?.[1];
  const filename = encoded ? decodeURIComponent(encoded) : "export.epub";
  const blob = await response.blob();
  signal.throwIfAborted();
  return { blob, filename };
}

export function getAiSettings() {
  return request("GET", "ai/settings");
}

export function saveAiSettings(payload) {
  return request("POST", "ai/settings", payload);
}

export function testAiProvider(payload) {
  return request("POST", "ai/test", payload);
}

function aiRequest(contentHash) {
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  const request_id = Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");
  return { content_hash: contentHash, request_id };
}

export function summarizeItem(id, contentHash, force = false, automatic = false) {
  return request("POST", "items/" + encodeURIComponent(id) + "/summarize", {
    ...aiRequest(contentHash), force: Boolean(force), automatic,
  });
}

// Stop may be clicked before response headers arrive. Wait until Start is
// registered, then send Stop before dropping the participating stream.
export function translationRun(id, contentHash) {
  const identity = aiRequest(contentHash);
  const controller = new AbortController();
  let registered = false;
  let stopping = false;
  function cancel() {
    request("POST", "items/" + encodeURIComponent(id) + "/translate/cancel", identity)
      .catch(() => {}).finally(() => controller.abort());
  }
  return {
    identity, signal: controller.signal,
    onStarted() {
      registered = true;
      if (stopping) cancel();
    },
    stop() {
      if (stopping) return;
      stopping = true;
      if (registered) cancel();
    },
    leave() { controller.abort(); },
  };
}

export async function streamItemTranslation(
  id,
  { force = false, automatic = false, acceptChange = false, focusBlockId = null, signal, identity, onStarted, onBatch } = {}
) {
  const res = await fetch(
    "/api/items/" + encodeURIComponent(id) + "/translate",
    {
      method: "POST",
      credentials: "same-origin",
      headers: {
        "x-eddy-web": "5",
        "content-type": "application/json",
      },
      body: JSON.stringify({
        ...identity,
        force: Boolean(force),
        automatic,
        accept_change: acceptChange,
        focus_block_id: focusBlockId || null,
      }),
      signal: sessionSignal(signal),
    }
  );
  await checkHttp(res);
  onStarted?.();

  let doneFrame = null;
  const handleLine = (line) => {
    const trimmed = line.trim();
    if (!trimmed) return;
    const msg = JSON.parse(trimmed);
    if (msg.type === "batch") {
      onBatch?.(msg);
    } else if (msg.type === "done") {
      doneFrame = msg;
    } else if (msg.type === "error") {
      throw Object.assign(new Error(msg.error || "Translation failed."), { providerChanged: msg.provider_changed === true });
    }
  };

  if (res.body && typeof res.body.getReader === "function") {
    const reader = res.body.getReader();
    const decoder = new TextDecoder();
    let buffer = "";
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      buffer += decoder.decode(value, { stream: true });
      let nl = buffer.indexOf("\n");
      while (nl >= 0) {
        const line = buffer.slice(0, nl);
        buffer = buffer.slice(nl + 1);
        handleLine(line);
        nl = buffer.indexOf("\n");
      }
    }
    buffer += decoder.decode();
    if (buffer.trim()) handleLine(buffer);
  } else {
    const text = await res.text();
    for (const line of text.split("\n")) {
      handleLine(line);
    }
  }
  return doneFrame;
}

export function saveProgress(id, payload, keepalive = false) {
  return request(
    "POST",
    "items/" + encodeURIComponent(id) + "/progress",
    payload,
    { keepalive }
  );
}

export function resolveLink(url) {
  return request("GET", "link?u=" + encodeURIComponent(url));
}

export class LiveSocket {
  constructor({ onCursor, onStatus, onUnauthorized, initialCursor = null }) {
    this.onCursor = onCursor;
    this.onStatus = onStatus;
    this.onUnauthorized = onUnauthorized;
    this.ws = null;
    this.closed = false;
    this.delay = 1000;
    this.timer = null;
    this.lastCursor = initialCursor;
  }

  start() {
    this.closed = false;
    this.connect();
  }

  stop() {
    this.closed = true;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    if (this.ws) {
      try {
        this.ws.close();
      } catch (_) {}
      this.ws = null;
    }
  }

  reconnectNow() {
    if (this.closed) return;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    if (this.ws && (this.ws.readyState === WebSocket.OPEN || this.ws.readyState === WebSocket.CONNECTING)) {
      return;
    }
    this.delay = 1000;
    this.connect();
  }

  connect() {
    if (this.closed) return;
    if (typeof navigator !== "undefined" && navigator.onLine === false) {
      this.onStatus?.("offline");
      return;
    }
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const ws = new WebSocket(`${proto}//${location.host}/api/ws`);
    this.ws = ws;
    this.onStatus?.("connecting");

    ws.addEventListener("open", () => {
      if (this.closed || ws !== this.ws) return;
      this.delay = 1000;
      this.onStatus?.("live");
    });

    ws.addEventListener("message", (ev) => {
      if (this.closed || ws !== this.ws) return;
      try {
        const msg = JSON.parse(ev.data);
        if (typeof msg.cursor === "number") {
          const prev = this.lastCursor;
          this.lastCursor = msg.cursor;
          if (prev !== null && msg.cursor > prev) {
            this.onCursor?.(msg.cursor);
          }
        }
      } catch (_) {}
    });

    ws.addEventListener("close", async () => {
      if (this.closed || ws !== this.ws) return;
      this.ws = null;
      this.onStatus?.("offline");
      // Check if we were revoked so we drop back to pairing instead of looping.
      if (typeof navigator === "undefined" || navigator.onLine !== false) {
        try {
          await getSession();
        } catch (err) {
          if (!this.closed && err instanceof UnauthorizedError) {
            this.stop();
            this.onUnauthorized?.();
            return;
          }
        }
      }
      if (this.closed || this.ws) return;
      const wait = this.delay;
      this.delay = Math.min(this.delay * 2, 30_000);
      this.timer = setTimeout(() => this.connect(), wait);
    });
  }
}
