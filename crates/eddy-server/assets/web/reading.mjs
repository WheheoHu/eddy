import { hostOf } from "./format.mjs";

export const KIND_ORDER = ["book", "web_series", "pdf", "web_page", "media"];
export const KIND_META = {
  book: { plural: "Books", singular: "Book" },
  web_series: { plural: "Web Series", singular: "Series" },
  pdf: { plural: "PDFs", singular: "PDF" },
  web_page: { plural: "Web Pages", singular: "Web Page" },
  media: { plural: "Media", singular: "Media" },
};

export function readerAppearance(value) {
  return ["app", "light", "dark", "comfort"].includes(value) ? value : "app";
}

// Coordinates are relative to the center of the fitted image. Keep the point
// under the cursor (or moving pinch midpoint) fixed until an edge is reached.
export function lightboxTransform(view, requestedScale, bounds, anchor = { x: 0, y: 0 }, target = anchor) {
  const scale = Math.max(1, Math.min(5, requestedScale));
  const ratio = scale / view.scale;
  function offset(axis, size, viewport) {
    const limit = Math.max(0, (size * scale - viewport) / 2);
    const value = target[axis] + (view[axis] - anchor[axis]) * ratio;
    return limit ? Math.max(-limit, Math.min(limit, value)) : 0;
  }
  return {
    scale,
    x: offset("x", bounds.imageWidth, bounds.width),
    y: offset("y", bounds.imageHeight, bounds.height),
  };
}

// At fit scale only. Ignore upward pulls and require a minimum travel even
// for quick flicks so a slightly unsteady double tap never changes images.
export function lightboxSwipe(dx, dy, elapsed) {
  const horizontal = Math.abs(dx) > Math.abs(dy);
  const distance = horizontal ? Math.abs(dx) : dy;
  const flick = distance >= 32 && distance / Math.max(1, elapsed) > 0.55;
  if (!flick && distance < (horizontal ? 64 : 90)) return null;
  return horizontal ? (dx < 0 ? "next" : "previous") : "dismiss";
}

// Cursor updates include read receipts, stars, progress, and history pages.
// Subscription totals cover the whole library across all filters.
export function newArticleCount(previous, feeds, loadingHistory = false) {
  const before = new Map(previous.map(feed => [feed.id, feed]));
  let count = 0;
  for (const feed of feeds) {
    const old = before.get(feed.id);
    if (!old || !(feed.total > old.total)) continue;
    if (loadingHistory && old.latest_published_at && feed.latest_published_at <= old.latest_published_at) continue;
    count += feed.total - old.total;
  }
  return count;
}

// The visual list and the reader must use exactly the same group and row order.
export function orderedCollection(entries, sort, grouped) {
  return entries.slice().sort((a, b) => {
    if (grouped && a.kind !== b.kind) return KIND_ORDER.indexOf(a.kind) - KIND_ORDER.indexOf(b.kind);
    if (sort === "title") return (a.title || "").localeCompare(b.title || "");
    if (sort === "read") return (b.last_read_at || b.added_at || 0) - (a.last_read_at || a.added_at || 0);
    return (b.added_at || 0) - (a.added_at || 0);
  });
}

// A progress report can move the current book to the top of Recently Read.
// Keep the order from when the user opened the row, but refresh resume IDs
// and exclude entries that have since been deleted.
export function refreshCollectionOrder(order, rows) {
  const byId = new Map(rows.map(row => [row.id, row]));
  return order.map(row => byId.get(row.id)).filter(Boolean);
}

export function collectionOpenId(entry) {
  return entry.next_item_id || (entry.series_id ? null : entry.id);
}

function collectionTarget(rows, index, step) {
  for (let i = index + step; i >= 0 && i < rows.length; i += step) {
    const row = rows[i];
    const id = collectionOpenId(row);
    if (id) return {
      id,
      entryId: row.id,
      title: row.title,
      source: hostOf(row.url) || KIND_META[row.kind]?.singular || "Saved",
    };
  }
  return null;
}

function articleTarget(row) {
  if (!row) return null;
  return {
    id: row.id,
    title: row.title,
    source: row.feed || hostOf(row.url) || (row.format === "pdf" ? "PDF" : "Saved"),
    entryId: null,
  };
}

export function readerNeighbors(reader, { collection, items, total, loadingMore }) {
  if (!reader) return null;
  const { item, series } = reader;
  let result = null;
  if (collection) {
    const index = collection.findIndex(row => row.id === (series?.id || item.id));
    if (index >= 0) {
      result = {
        prev: collectionTarget(collection, index, -1),
        next: collectionTarget(collection, index, 1),
        prevEndLabel: "Start of list",
        nextEndLabel: "End of list",
      };
    }
  } else if (!series) {
    const index = items.findIndex(row => row.id === item.id);
    if (index < 0) return null;
    const hasMore = index === items.length - 1 && items.length < total;
    result = {
      prev: articleTarget(items[index - 1]),
      next: articleTarget(items[index + 1]),
      prevEndLabel: "Start of list",
      hasMore,
      nextEndLabel: hasMore ? (loadingMore ? "Loading more articles…" : "Load more articles") : "End of list",
    };
  }
  if (!series?.chapters?.length) return result;
  const index = series.chapters.findIndex(ch => ch.id === item.id);
  if (index < 0) return result;
  const chapter = (ch, atEnd) => ({
    id: ch.id, title: ch.title, source: series.title, chapter: true, atEnd,
  });
  return {
    prev: index > 0 ? chapter(series.chapters[index - 1], true) : result?.prev,
    next: index + 1 < series.chapters.length ? chapter(series.chapters[index + 1], false) : result?.next,
    prevEndLabel: result?.prevEndLabel || "First chapter",
    nextEndLabel: result?.nextEndLabel || "Last chapter",
  };
}
