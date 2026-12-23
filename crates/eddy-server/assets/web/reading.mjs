import { hostOf } from "./format.mjs";

// Collection entries have a count of finished chapters. Older cached items
// used "read" for opening a feed, even with a partial locator (migration 12).
export function itemReadingState(item) {
  if (["unread", "reading", "read"].includes(item.reading_state)) return item.reading_state;
  if (item.finished === true || (item.chapters > 0 && item.finished === item.chapters) ||
      item.progress >= 1) return "read";
  if (item.progress > 0 || item.finished > 0) return "reading";
  return item.read ? "read" : "unread";
}

// The first action is also the toolbar and keyboard shortcut.
export function readingMarks(item) {
  switch (itemReadingState(item)) {
    case "read": return ["unread"];
    case "reading": return ["read", "unread"];
    default: return ["read"];
  }
}

// A PDF locator uses a zero-based page, including in reflowed text.
export function pdfPosition(document, page) {
  const page_count = document?.pages?.length;
  if (!page_count || !Number.isInteger(page) || page < 0 || page >= page_count) return null;
  return { page, page_count, at_end: page === page_count - 1 };
}

export function pdfTextPosition(document, blockId, atEnd) {
  const pages = document?.pages;
  if (!pages?.length) return null;
  if (atEnd) return pdfPosition(document, pages.length - 1);
  // Empty pages share the next non-empty page's first block.
  const starts = new Map(pages.map((id, index) => [id, index]));
  let page = 0;
  for (const block of document.blocks) {
    page = starts.get(block.id) ?? page;
    if (block.id === blockId) return pdfPosition(document, page);
  }
  return null;
}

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

export const PAGE_MARGIN_PRESETS = ["compact", "standard", "wide", "extraWide"];
export const PAGE_MARGIN_META = {
  compact: { label: "Compact", narrowPadding: 12, wideMinPadding: 20, maxWidth: 900 },
  standard: { label: "Standard", narrowPadding: 20, wideMinPadding: 28, maxWidth: 760 },
  wide: { label: "Wide", narrowPadding: 32, wideMinPadding: 40, maxWidth: 660 },
  extraWide: { label: "Extra Wide", narrowPadding: 44, wideMinPadding: 56, maxWidth: 560 },
};

export function normalizePageMargin(value, legacyWidth) {
  if (PAGE_MARGIN_PRESETS.includes(value)) return value;
  if (!Number.isFinite(legacyWidth)) return "standard";
  if (legacyWidth >= 830) return "compact";
  if (legacyWidth >= 710) return "standard";
  if (legacyWidth >= 610) return "wide";
  return "extraWide";
}

export const AI_LANGUAGE_OTHER = "__other__";
export const AI_LANGUAGE_PRESETS = ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"];

export function resolveAiLanguage(select, custom, fallback = "简体中文") {
  const value = select === AI_LANGUAGE_OTHER ? custom : select;
  return [value, fallback].map(v => v?.trim()).find(v => v && v !== AI_LANGUAGE_OTHER) || "简体中文";
}

export function aiLanguageSelection(value) {
  const language = resolveAiLanguage(value);
  return AI_LANGUAGE_PRESETS.includes(language)
    ? { select: language, custom: "" }
    : { select: AI_LANGUAGE_OTHER, custom: language };
}

// Keep scopes missing from this browser's navigation intact on a round trip.
export function aiRuleScopes(feeds, folders, current) {
  const names = new Set([...folders.map(f => f.name), ...feeds.map(f => f.folder)]);
  const sources = new Map(feeds.map(f => [f.id, f.title || f.id]));
  if (current.type === "category") names.add(current.name);
  if (current.type === "source" && !sources.has(current.id)) sources.set(current.id, current.id);
  const choices = [{ label: "All articles", scope: { type: "all" } }];
  for (const name of names) {
    if (name?.trim()) choices.push({ label: `Folder · ${name}`, scope: { type: "category", name } });
  }
  for (const [id, title] of sources) {
    choices.push({ label: `Subscription · ${title}`, scope: { type: "source", id } });
  }
  return choices;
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
