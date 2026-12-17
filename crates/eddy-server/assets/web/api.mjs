export class UnauthorizedError extends Error {
  constructor(message = "Signed out.") {
    super(message);
    this.name = "UnauthorizedError";
  }
}

async function request(method, path, body, options = {}) {
  const headers = { "x-eddy-web": "1" };
  if (body !== undefined) {
    headers["content-type"] = "application/json";
  }
  const res = await fetch("/api/" + path, {
    method,
    credentials: "same-origin",
    headers,
    keepalive: Boolean(options.keepalive),
    body: body !== undefined ? JSON.stringify(body) : undefined,
  });
  if (res.status === 401 && path !== "pair") {
    throw new UnauthorizedError();
  }
  if (!res.ok) {
    let message = res.statusText || "HTTP " + res.status;
    try {
      const data = await res.json();
      if (data && data.error) message = data.error;
    } catch (_) {}
    throw new Error(message);
  }
  if (res.status === 204 || res.status === 202) return null;
  return res.json();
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

export function getReader(id) {
  return request("GET", "reader/" + encodeURIComponent(id));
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

export function epubExportUrl(id, fromReader = false) {
  return (
    "/api/export/" +
    encodeURIComponent(id) +
    "/epub" +
    (fromReader ? "?from_reader=true" : "")
  );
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
  constructor({ onCursor, onStatus, onUnauthorized }) {
    this.onCursor = onCursor;
    this.onStatus = onStatus;
    this.onUnauthorized = onUnauthorized;
    this.ws = null;
    this.closed = false;
    this.delay = 1000;
    this.timer = null;
    this.lastCursor = null;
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

  connect() {
    if (this.closed) return;
    const proto = location.protocol === "https:" ? "wss:" : "ws:";
    const ws = new WebSocket(`${proto}//${location.host}/api/ws`);
    this.ws = ws;
    this.onStatus?.("connecting");

    ws.addEventListener("open", () => {
      this.delay = 1000;
      this.onStatus?.("live");
    });

    ws.addEventListener("message", (ev) => {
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
      this.ws = null;
      if (this.closed) return;
      this.onStatus?.("offline");
      // Check if we were revoked so we drop back to pairing instead of looping.
      try {
        await getSession();
      } catch (err) {
        if (err instanceof UnauthorizedError) {
          this.stop();
          this.onUnauthorized?.();
          return;
        }
      }
      const wait = this.delay;
      this.delay = Math.min(this.delay * 2, 30_000);
      this.timer = setTimeout(() => this.connect(), wait);
    });
  }
}
