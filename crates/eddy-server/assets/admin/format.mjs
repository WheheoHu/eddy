export function ago(ms, now) {
  if (!ms) return "Never";
  const s = Math.max(0, Math.round((now - ms) / 1000));
  if (s < 5) return "Just now";
  if (s < 60) return s + " seconds ago";
  const m = Math.round(s / 60);
  if (m < 60) return m + (m === 1 ? " minute ago" : " minutes ago");
  const h = Math.round(m / 60);
  if (h < 48) return h + (h === 1 ? " hour ago" : " hours ago");
  return Math.round(h / 24) + " days ago";
}

export function span(seconds) {
  if (seconds < 90) {
    const s = Math.round(seconds);
    return s + (s === 1 ? " second" : " seconds");
  }
  const m = Math.round(seconds / 60);
  if (m < 90) return m + (m === 1 ? " minute" : " minutes");
  const h = Math.round(m / 60);
  if (h < 48) return h + (h === 1 ? " hour" : " hours");
  const d = Math.round(h / 24);
  return d + (d === 1 ? " day" : " days");
}

export function bytes(n) {
  const units = ["B", "KB", "MB", "GB", "TB"];
  let v = Number(n) || 0;
  let i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return (i === 0 ? v : v.toFixed(v < 10 ? 1 : 0)) + " " + units[i];
}

export function day(ms) {
  return new Date(ms).toLocaleDateString(undefined, {
    year: "numeric",
    month: "short",
    day: "numeric",
  });
}
