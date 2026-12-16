export function escapeHtml(value) {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function escapeAttr(value) {
  return escapeHtml(value);
}

export function ago(ms, now = Date.now()) {
  if (!ms) return "";
  const s = Math.max(0, Math.round((now - ms) / 1000));
  if (s < 45) return "Just now";
  const m = Math.round(s / 60);
  if (m < 60) return `${m}m ago`;
  const h = Math.round(m / 60);
  if (h < 24) return `${h}h ago`;
  const d = Math.round(h / 24);
  if (d < 30) return `${d}d ago`;
  return day(ms);
}

export function day(ms) {
  if (!ms) return "";
  try {
    return new Date(ms).toLocaleDateString(undefined, {
      year: "numeric",
      month: "short",
      day: "numeric",
    });
  } catch (_) {
    return "";
  }
}

export function readingMinutes(textLen) {
  const n = Number(textLen) || 0;
  if (n <= 0) return "";
  // Works reasonably for both English (~1100 chars/min) and CJK (~500 chars/min).
  const mins = Math.max(1, Math.round(n / 800));
  return `${mins} min read`;
}

export function hostOf(url) {
  if (!url) return "";
  if (typeof URL === "function") {
    try {
      return new URL(url).hostname.replace(/^www\./, "");
    } catch (_) {}
  }
  const m = String(url).match(/^[a-zA-Z][a-zA-Z0-9+.-]*:\/\/([^/?#:]+)/);
  return m ? m[1].replace(/^www\./, "") : "";
}

export function defaultDeviceName(ua = "") {
  const s = String(ua);
  let browser = "Browser";
  if (/Edg\//.test(s)) browser = "Edge";
  else if (/Firefox\//.test(s)) browser = "Firefox";
  else if (/Chrome\//.test(s) && !/Chromium\//.test(s)) browser = "Chrome";
  else if (/Safari\//.test(s)) browser = "Safari";

  let os = "";
  if (/iPad/.test(s)) os = "iPad";
  else if (/iPhone/.test(s)) os = "iPhone";
  else if (/Mac OS X|Macintosh/.test(s)) os = "macOS";
  else if (/Windows/.test(s)) os = "Windows";
  else if (/Android/.test(s)) os = "Android";
  else if (/Linux/.test(s)) os = "Linux";

  return os ? `Web (${browser} on ${os})` : `Web (${browser})`;
}
