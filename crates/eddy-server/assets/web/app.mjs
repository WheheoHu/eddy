import {
  LiveSocket,
  UnauthorizedError,
  getReader,
  getSession,
  logoutDevice,
  pairDevice,
  refreshServer,
  resolveLink,
  rpc,
  saveProgress,
  setFullText,
} from "./api.mjs";
import {
  domPointFromUtf16Offset,
  renderBlocksHtml,
  utf16OffsetFromDomPoint,
} from "./doc-render.mjs";
import {
  ago,
  day,
  defaultDeviceName,
  escapeAttr,
  escapeHtml,
  hostOf,
  readingMinutes,
} from "./format.mjs";

const PAGE_SIZE = 80;
const SIZES = [15, 16, 17, 18, 20, 22];
const $ = (id) => document.getElementById(id);

const state = {
  session: null,
  mode: "feeds", // "feeds" | "collection"
  scope: "all", // string or { feed, folder, tag, series }
  scopeLabel: "All Articles",
  unreadOnly: false,
  collectionKind: "all", // "all" | "book" | "web_series" | "web_page" | "pdf"
  feeds: [],
  folders: [],
  tags: [],
  collection: [],
  collapsedFolders: new Set(),
  items: [],
  total: 0,
  searchQuery: "",
  searchHits: null,
  activeItemId: null,
  reader: null,
  pdfMode: "pdf", // "pdf" | "text"
  showSummary: true,
  showTranslation: true,
  tocOpen: false,
  live: null,
  progressTimer: null,
  lastSentBlock: null,
  lastSentOffset: 0,
  toastTimer: null,
  syncRefreshTimer: null,
};

/* ---------- Preferences ---------- */

function loadPrefs() {
  const font = localStorage.getItem("eddy.web.font") === "serif" ? "serif" : "sans";
  const rawSize = Number(localStorage.getItem("eddy.web.size")) || 17;
  const size = SIZES.includes(rawSize) ? rawSize : 17;
  applyPrefs(font, size);
}

function applyPrefs(font, size) {
  const col = $("reader-col");
  col.dataset.readerFont = font;
  col.dataset.readerSize = String(size);
  localStorage.setItem("eddy.web.font", font);
  localStorage.setItem("eddy.web.size", String(size));
  $("pref-size-val").textContent = `${size}px`;
  for (const btn of $("pref-font").querySelectorAll("button")) {
    btn.classList.toggle("active", btn.dataset.font === font);
  }
}

function toast(msg) {
  const el = $("toast");
  el.textContent = msg;
  el.hidden = false;
  clearTimeout(state.toastTimer);
  state.toastTimer = setTimeout(() => {
    el.hidden = true;
  }, 2600);
}

/* ---------- Auth & Lifecycle ---------- */

function showPairView(errorMsg = "") {
  if (state.live) {
    state.live.stop();
    state.live = null;
  }
  state.session = null;
  $("workspace").hidden = true;
  $("pair-view").hidden = false;
  if (!$("pair-name").value) {
    $("pair-name").value = defaultDeviceName(navigator.userAgent);
  }
  $("pair-error").textContent = errorMsg;
  $("pair-code").focus();
}

async function enterApp(session) {
  state.session = session;
  $("pair-view").hidden = true;
  $("workspace").hidden = false;
  updateSessionInfo();
  startLiveSocket();
  await Promise.all([loadNavigation(), loadList(true)]);
}

function updateSessionInfo() {
  const s = state.session;
  if (!s) return;
  $("pref-device-info").textContent = `${s.device_name} · ${s.version}`;
}

function startLiveSocket() {
  if (state.live) state.live.stop();
  state.live = new LiveSocket({
    onStatus(status) {
      const dot = $("sync-dot");
      const label = $("sync-label");
      dot.className = "dot";
      if (status === "live") {
        dot.classList.add("ok");
        label.textContent = "Synced";
      } else if (status === "connecting") {
        dot.classList.add("warn");
        label.textContent = "Connecting…";
      } else {
        dot.classList.add("danger");
        label.textContent = "Reconnecting…";
      }
    },
    onCursor() {
      clearTimeout(state.syncRefreshTimer);
      state.syncRefreshTimer = setTimeout(() => {
        loadNavigation().catch(() => {});
        if (!state.searchQuery) {
          loadList(true, { keepReader: true }).catch(() => {});
        }
      }, 350);
    },
    onUnauthorized() {
      showPairView("This browser session was unpaired.");
    },
  });
  state.live.start();
}

function handleError(err) {
  if (err instanceof UnauthorizedError) {
    showPairView("Session expired. Sign in again.");
    return;
  }
  toast(err?.message || "Something went wrong.");
}

/* ---------- Sidebar & Navigation ---------- */

async function loadNavigation() {
  const [feedsRes, foldersRes, tagsRes, collRes] = await Promise.all([
    rpc("feeds.list"),
    rpc("folders"),
    rpc("tags.list"),
    rpc("collection", {}),
  ]);
  state.feeds = feedsRes.feeds || [];
  state.folders = foldersRes.folders || [];
  state.tags = tagsRes.tags || [];
  state.collection = collRes.entries || [];
  updateFolderDatalist();
  renderSidebar();
}

function updateFolderDatalist() {
  const dl = $("folder-datalist");
  dl.innerHTML = state.folders
    .map((f) => `<option value="${escapeAttr(f.name)}"></option>`)
    .join("");
}

function isScopeActive(candidate) {
  if (state.mode !== "feeds" || state.searchQuery) return false;
  return JSON.stringify(state.scope) === JSON.stringify(candidate);
}

function renderSidebar() {
  $("mode-feeds").classList.toggle("active", state.mode === "feeds");
  $("mode-feeds").setAttribute("aria-selected", String(state.mode === "feeds"));
  $("mode-collection").classList.toggle("active", state.mode === "collection");
  $("mode-collection").setAttribute("aria-selected", String(state.mode === "collection"));

  const body = $("sidebar-body");
  if (state.mode === "collection") {
    const counts = { all: state.collection.length, book: 0, web_series: 0, web_page: 0, pdf: 0 };
    for (const e of state.collection) {
      if (e.kind in counts) counts[e.kind]++;
    }
    const filters = [
      ["all", "All Collection"],
      ["book", "Books"],
      ["web_series", "Web Series"],
      ["web_page", "Web Pages"],
      ["pdf", "PDFs"],
    ];
    body.innerHTML = `<div class="side-group"><div class="side-heading"><span>Collection</span></div>${filters
      .map(
        ([k, label]) =>
          `<button type="button" class="side-row${state.collectionKind === k ? " active" : ""}" data-coll-kind="${k}"><span class="label">${label}</span><span class="count">${counts[k]}</span></button>`
      )
      .join("")}</div>`;
    return;
  }

  const totalUnread = state.feeds.reduce((acc, f) => acc + (f.unread || 0), 0);
  let html = `<div class="side-group">
    <button type="button" class="side-row${isScopeActive("all") ? " active" : ""}" data-scope="all"><span class="label">All Articles</span><span class="count">${totalUnread || ""}</span></button>
    <button type="button" class="side-row${isScopeActive("continue") ? " active" : ""}" data-scope="continue"><span class="label">Continue Reading</span></button>
    <button type="button" class="side-row${isScopeActive("starred") ? " active" : ""}" data-scope="starred"><span class="label">Starred</span></button>
    <button type="button" class="side-row${isScopeActive("saved") ? " active" : ""}" data-scope="saved"><span class="label">Saved Pages</span></button>
  </div>`;

  // Feeds grouped by folder
  const byFolder = new Map();
  const ungrouped = [];
  for (const feed of state.feeds) {
    if (feed.folder) {
      if (!byFolder.has(feed.folder)) byFolder.set(feed.folder, []);
      byFolder.get(feed.folder).push(feed);
    } else {
      ungrouped.push(feed);
    }
  }

  html += `<div class="side-group"><div class="side-heading"><span>Subscriptions</span></div>`;
  if (state.feeds.length === 0) {
    html += `<div class="small faint side-empty">No feeds yet.</div>`;
  }
  for (const [folderName, list] of [...byFolder.entries()].sort((a, b) => a[0].localeCompare(b[0]))) {
    const collapsed = state.collapsedFolders.has(folderName);
    const unread = list.reduce((acc, f) => acc + (f.unread || 0), 0);
    const folderScope = { folder: folderName };
    html += `<div class="side-folder">
      <button type="button" class="side-row${isScopeActive(folderScope) ? " active" : ""}" data-folder="${escapeAttr(folderName)}">
        <span class="folder-caret" data-toggle-folder="${escapeAttr(folderName)}">${collapsed ? "\u25B6" : "\u25BC"}</span>
        <span class="label">${escapeHtml(folderName)}</span>
        <span class="count">${unread || ""}</span>
      </button>`;
    if (!collapsed) {
      html += `<div class="side-folder-children">${list.map(renderFeedRow).join("")}</div>`;
    }
    html += `</div>`;
  }
  for (const feed of ungrouped) {
    html += renderFeedRow(feed);
  }
  html += `</div>`;

  // Tags
  if (state.tags.length > 0) {
    html += `<div class="side-group"><div class="side-heading"><span>Tags</span></div>`;
    for (const tag of state.tags) {
      const tagScope = { tag: tag.name };
      html += `<div class="side-row${isScopeActive(tagScope) ? " active" : ""}" data-tag="${escapeAttr(tag.name)}" role="button" tabindex="0">
        <span class="label"># ${escapeHtml(tag.name)}</span>
        <span class="count">${tag.count || ""}</span>
        <button type="button" class="row-action" data-delete-tag="${escapeAttr(tag.name)}" title="Delete tag">\u00D7</button>
      </div>`;
    }
    html += `</div>`;
  }

  body.innerHTML = html;
}

function renderFeedRow(feed) {
  const scope = { feed: feed.id };
  const initial = escapeHtml((feed.title || "?").trim().charAt(0).toUpperCase());
  const iconUrl = "/api/feeds/" + encodeURIComponent(feed.id) + "/icon";
  return `<div class="side-row${isScopeActive(scope) ? " active" : ""}" data-feed="${escapeAttr(feed.id)}" data-feed-title="${escapeAttr(feed.title)}" role="button" tabindex="0">
    <img class="feed-icon" src="${escapeAttr(iconUrl)}" alt="" loading="lazy" data-fallback-initial="${initial}">
    <span class="label">${escapeHtml(feed.title)}</span>
    <span class="count">${feed.unread || ""}</span>
    <button type="button" class="row-action" data-remove-feed="${escapeAttr(feed.id)}" data-remove-feed-title="${escapeAttr(feed.title)}" title="Unsubscribe">\u00D7</button>
  </div>`;
}

/* ---------- Middle List Column ---------- */

async function loadList(reset = true, opts = {}) {
  const listEl = $("item-list");
  const footer = $("list-footer");
  const unreadWrap = $("unread-filter-wrap");
  const markAllBtn = $("btn-mark-all-read");

  if (state.searchQuery) {
    $("list-title").textContent = `Search: ${state.searchQuery}`;
    unreadWrap.hidden = true;
    markAllBtn.hidden = true;
    footer.hidden = true;
    const res = await rpc("search", { query: state.searchQuery, limit: 80, local: true });
    state.searchHits = res.hits || [];
    state.items = state.searchHits.map((h) => h.item);
    state.total = state.items.length;
    renderItemList();
    return;
  }

  state.searchHits = null;

  if (state.mode === "collection") {
    unreadWrap.hidden = true;
    markAllBtn.hidden = true;
    footer.hidden = true;
    const labels = {
      all: "Collection",
      book: "Books",
      web_series: "Web Series",
      web_page: "Web Pages",
      pdf: "PDFs",
    };
    $("list-title").textContent = labels[state.collectionKind] || "Collection";
    const res = await rpc(
      "collection",
      state.collectionKind === "all" ? {} : { kind: state.collectionKind }
    );
    const entries = res.entries || [];
    if (state.collectionKind === "all") {
      state.collection = entries;
      renderSidebar();
    }
    renderCollectionList(entries);
    return;
  }

  unreadWrap.hidden = false;
  markAllBtn.hidden = false;
  $("list-title").textContent = state.scopeLabel;
  $("filter-unread").classList.toggle("active", state.unreadOnly);
  $("filter-all").classList.toggle("active", !state.unreadOnly);

  const offset = reset ? 0 : state.items.length;
  const page = await rpc("items.list", {
    scope: state.scope,
    unread: state.unreadOnly,
    limit: PAGE_SIZE,
    offset,
  });
  if (reset) {
    state.items = page.items || [];
  } else {
    state.items = state.items.concat(page.items || []);
  }
  state.total = page.total || 0;
  footer.hidden = state.items.length >= state.total;
  renderItemList();
  if (!opts.keepReader && state.activeItemId && !state.items.some((i) => i.id === state.activeItemId)) {
    // Keep currently open reader intact even if an item left the Unread filter.
  }
}

function renderItemList() {
  const listEl = $("item-list");
  if (state.items.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div>${
      state.searchQuery ? "No matching articles." : "No articles here."
    }</div></div>`;
    return;
  }
  const now = Date.now();
  listEl.innerHTML = state.items
    .map((item, idx) => {
      const active = item.id === state.activeItemId;
      const snippet = state.searchHits ? state.searchHits[idx]?.snippet : item.excerpt;
      const source = item.feed || hostOf(item.url) || (item.format === "pdf" ? "PDF" : "Saved");
      const when = ago(item.published_at || item.added_at, now);
      const showProg = item.progress > 0.02 && !item.finished;
      return `<button type="button" class="item-row${active ? " active" : ""}${item.read ? " read" : ""}" data-item-id="${escapeAttr(item.id)}">
        <div class="item-row-meta">
          ${!item.read ? '<span class="unread-dot" aria-label="Unread"></span>' : ""}
          ${item.starred ? '<span class="star-mark" aria-label="Starred">\u2605</span>' : ""}
          <span class="source-name">${escapeHtml(source)}</span>
          <span>${escapeHtml(when)}</span>
        </div>
        <div class="item-row-title">${escapeHtml(item.title || "Untitled")}</div>
        ${snippet ? `<div class="item-row-excerpt">${escapeHtml(snippet)}</div>` : ""}
        ${showProg ? `<progress class="item-progress" max="1" value="${Math.min(1, item.progress).toFixed(3)}"></progress>` : ""}
      </button>`;
    })
    .join("");
}

function renderCollectionList(entries) {
  const listEl = $("item-list");
  if (entries.length === 0) {
    listEl.innerHTML = `<div class="empty-state"><div>Your Collection is empty.</div><div class="small faint">Click + to save a web page, note, or series.</div></div>`;
    return;
  }
  const kindLabels = {
    book: "Book",
    web_series: "Series",
    web_page: "Page",
    pdf: "PDF",
    media: "Media",
  };
  listEl.innerHTML = entries
    .map((e) => {
      const openId = e.next_item_id || e.id;
      const active = openId === state.activeItemId || (e.series_id && state.reader?.series?.id === e.series_id);
      const subParts = [];
      if (e.author) subParts.push(e.author);
      else if (e.url) {
        const h = hostOf(e.url);
        if (h) subParts.push(h);
      }
      if (e.chapters > 1) subParts.push(`${e.finished}/${e.chapters} chapters`);
      else if (e.text_len > 0) subParts.push(readingMinutes(e.text_len));
      return `<div class="item-row${active ? " active" : ""}" data-coll-open="${escapeAttr(openId)}" data-coll-entry="${escapeAttr(e.id)}" role="button" tabindex="0">
        <div class="item-row-meta">
          <span class="kind-badge">${escapeHtml(kindLabels[e.kind] || e.kind)}</span>
          <span class="source-name">${escapeHtml(subParts.join(" \u00B7 "))}</span>
          <span>${escapeHtml(ago(e.last_read_at || e.added_at))}</span>
        </div>
        <div class="item-row-title">${escapeHtml(e.title || "Untitled")}</div>
        ${e.progress > 0.01 ? `<progress class="item-progress" max="1" value="${Math.min(1, e.progress).toFixed(3)}"></progress>` : ""}
      </div>`;
    })
    .join("");
}

/* ---------- Reader ---------- */

async function openItem(id) {
  if (!id) return;
  await flushProgress(true);
  state.activeItemId = id;
  state.tocOpen = false;
  $("toc-drawer").hidden = true;
  $("workspace").classList.add("mobile-reading");
  renderActiveSelection();

  try {
    const bundle = await getReader(id);
    if (state.activeItemId !== id) return;
    state.reader = bundle;
    state.pdfMode = bundle.item.format === "pdf" && bundle.has_raw_file ? "pdf" : "text";
    renderReader();

    // Auto-mark feed articles read on open (matching reader convention).
    if (bundle.item.kind === "feed" && !bundle.item.read) {
      await markItemState(id, "read", { silent: true });
    }
  } catch (err) {
    handleError(err);
  }
}

function renderActiveSelection() {
  for (const el of $("item-list").querySelectorAll("[data-item-id]")) {
    el.classList.toggle("active", el.dataset.itemId === state.activeItemId);
  }
}

function renderReader() {
  const b = state.reader;
  if (!b) {
    $("reader-empty").hidden = false;
    $("reader-article").hidden = true;
    $("reader-actions").hidden = true;
    $("pdf-container").hidden = true;
    $("pdf-mode-switch").hidden = true;
    $("btn-toc").hidden = true;
    return;
  }

  $("reader-empty").hidden = true;
  $("reader-actions").hidden = false;

  const item = b.item;
  const isPdf = item.format === "pdf" && b.has_raw_file;
  const hasBlocks = Boolean(b.document && Array.isArray(b.document.blocks) && b.document.blocks.length > 0);

  // Toolbar controls
  $("btn-toc").hidden = !b.series;
  $("pdf-mode-switch").hidden = !isPdf;
  if (isPdf) {
    $("view-pdf").classList.toggle("active", state.pdfMode === "pdf");
    $("view-text").classList.toggle("active", state.pdfMode === "text");
    $("view-text").disabled = !hasBlocks;
  }

  $("btn-read").textContent = item.read ? "Unread" : "Read";
  $("btn-read").classList.toggle("on", item.read);
  $("btn-star").classList.toggle("star-on", item.starred);
  $("btn-star").classList.toggle("on", item.starred);

  const canFullText = item.kind === "feed" && Boolean(item.url);
  $("btn-fulltext").hidden = !canFullText;
  $("btn-fulltext").classList.toggle("on", b.origin === "extracted");

  $("btn-summary").hidden = !b.summary;
  $("btn-summary").classList.toggle("on", Boolean(b.summary && state.showSummary));

  $("btn-translate").hidden = !b.translation;
  $("btn-translate").classList.toggle("on", Boolean(b.translation && state.showTranslation));

  if (item.url) {
    $("btn-original").hidden = false;
    $("btn-original").href = item.url;
  } else {
    $("btn-original").hidden = true;
  }

  $("btn-delete-item").hidden = item.kind === "feed";

  // Series TOC drawer
  if (b.series) {
    $("toc-title").textContent = b.series.title;
    $("toc-list").innerHTML = b.series.chapters
      .map(
        (ch) => `<button type="button" class="toc-row${ch.id === item.id ? " active" : ""}" data-toc-item="${escapeAttr(ch.id)}" data-chapter-level="${Math.min(3, ch.chapter_level || 0)}">
          <span class="toc-check">${ch.finished ? "\u2713" : ""}</span>
          <span class="label">${escapeHtml(ch.title)}</span>
        </button>`
      )
      .join("");
  }

  // PDF view vs Reflowed text view
  if (isPdf && state.pdfMode === "pdf") {
    $("reader-scroll").hidden = true;
    $("pdf-container").hidden = false;
    const targetSrc = "/api/items/" + encodeURIComponent(item.id) + "/file";
    if ($("pdf-frame").getAttribute("src") !== targetSrc) {
      $("pdf-frame").setAttribute("src", targetSrc);
    }
    return;
  }

  $("pdf-container").hidden = true;
  $("reader-scroll").hidden = false;
  const articleEl = $("reader-article");
  articleEl.hidden = false;

  const metaParts = [];
  if (item.author) metaParts.push(item.author);
  if (item.published_at) metaParts.push(day(item.published_at));
  else if (item.added_at) metaParts.push(day(item.added_at));
  const mins = readingMinutes(item.text_len);
  if (mins) metaParts.push(mins);

  const crumb = b.series
    ? `${b.series.title}`
    : item.feed || hostOf(item.url) || "";

  const tags = item.tags || [];
  const tagsHtml = tags.length
    ? `<div class="tag-row">${tags
        .map(
          (t) =>
            `<span class="tag-chip"># ${escapeHtml(t)}<button type="button" data-untag="${escapeAttr(t)}" title="Remove tag">\u00D7</button></span>`
        )
        .join("")}</div>`
    : "";

  const resumeBanner =
    b.resume && b.resume.from_other_device && b.resume.block_id
      ? `<div class="resume-banner"><span>Resumed from another device (${Math.round((b.resume.progression || 0) * 100)}%)</span></div>`
      : "";

  const summaryHtml =
    b.summary && state.showSummary
      ? `<section class="summary-card">
          <h3>Summary</h3>
          <p class="summary-tldr">${escapeHtml(b.summary.tldr)}</p>
          ${
            b.summary.points?.length
              ? `<ul class="summary-points">${b.summary.points.map((p) => `<li>${escapeHtml(p)}</li>`).join("")}</ul>`
              : ""
          }
        </section>`
      : "";

  const bodyHtml = hasBlocks
    ? renderBlocksHtml(b.document.blocks, {
        showTranslation: Boolean(b.translation && state.showTranslation),
        segments: b.translation?.segments || {},
        pageUrl: item.url || "",
      })
    : `<div class="empty-state"><div>No reflowed text available for this item.</div></div>`;

  const seriesFooter = b.series
    ? `<nav class="series-footer" aria-label="Chapter navigation">
        ${
          b.series.prev_item_id
            ? `<button type="button" class="btn" data-open-chapter="${escapeAttr(b.series.prev_item_id)}">\u2190 Previous Chapter</button>`
            : `<span></span>`
        }
        ${
          b.series.next_item_id
            ? `<button type="button" class="btn primary" data-open-chapter="${escapeAttr(b.series.next_item_id)}">Next Chapter \u2192</button>`
            : `<span></span>`
        }
      </nav>`
    : "";

  articleEl.innerHTML = `<header class="article-header">
      ${crumb ? `<div class="article-crumb">${escapeHtml(crumb)}</div>` : ""}
      <h1 class="article-title">${escapeHtml(item.title || "Untitled")}</h1>
      <div class="article-meta">${metaParts.map((m) => `<span>${escapeHtml(m)}</span>`).join("")}</div>
      ${tagsHtml}
    </header>
    ${resumeBanner}
    ${summaryHtml}
    <div id="doc-body" class="doc-body">${bodyHtml}</div>
    ${seriesFooter}`;

  // Handle broken/uncached images gracefully
  for (const img of articleEl.querySelectorAll("img.reader-img")) {
    img.addEventListener("error", () => img.classList.add("broken"));
  }

  // Restore reading position
  state.lastSentBlock = null;
  state.lastSentOffset = 0;
  restoreResumePosition(b.resume);
}

function restoreResumePosition(resume) {
  const scroller = $("reader-scroll");
  if (!resume || !resume.block_id) {
    scroller.scrollTop = 0;
    return;
  }
  const blockEl = $("doc-body")?.querySelector(
    `[data-block-id="${CSS.escape(resume.block_id)}"]`
  );
  if (!blockEl) {
    scroller.scrollTop = 0;
    return;
  }
  requestAnimationFrame(() => {
    const point = domPointFromUtf16Offset(blockEl, resume.offset || 0);
    if (point && point.node) {
      try {
        const range = document.createRange();
        if (point.element) {
          range.selectNode(point.element);
        } else {
          const maxOff = (point.node.nodeValue || "").length;
          const off = Math.min(point.offset, maxOff);
          range.setStart(point.node, off);
          range.setEnd(point.node, Math.min(maxOff, off + 1));
        }
        const rect = range.getBoundingClientRect();
        const scrollerRect = scroller.getBoundingClientRect();
        if (rect.height > 0 || rect.top !== 0) {
          scroller.scrollTop += rect.top - scrollerRect.top - 24;
          return;
        }
      } catch (_) {}
    }
    blockEl.scrollIntoView({ block: "start" });
    scroller.scrollTop = Math.max(0, scroller.scrollTop - 20);
  });
}

/* ---------- Scroll Progress & Locator Sync ---------- */

function measureCurrentReadingPosition() {
  const b = state.reader;
  if (!b || b.item.format === "pdf") return null;
  const scroller = $("reader-scroll");
  const body = $("doc-body");
  if (!body || scroller.hidden) return null;
  const blocks = body.querySelectorAll(".doc-block[data-block-id]");
  if (blocks.length === 0) return null;

  const sRect = scroller.getBoundingClientRect();
  const atEnd =
    scroller.scrollHeight - scroller.scrollTop - scroller.clientHeight <= 48;

  let topBlock = blocks[0];
  for (const el of blocks) {
    const r = el.getBoundingClientRect();
    if (r.bottom > sRect.top + 12) {
      topBlock = el;
      break;
    }
  }
  const blockId = topBlock.dataset.blockId;
  let offset = 0;

  // Try caret hit-test near the top of the visible block for accurate UTF-16 offset.
  const bRect = topBlock.getBoundingClientRect();
  if (bRect.top < sRect.top + 8) {
    const x = Math.min(bRect.left + 20, sRect.right - 20);
    const y = sRect.top + 16;
    let node = null;
    let charOff = 0;
    if (document.caretPositionFromPoint) {
      const pos = document.caretPositionFromPoint(x, y);
      if (pos) {
        node = pos.offsetNode;
        charOff = pos.offset;
      }
    } else if (document.caretRangeFromPoint) {
      const range = document.caretRangeFromPoint(x, y);
      if (range) {
        node = range.startContainer;
        charOff = range.startOffset;
      }
    }
    if (node && topBlock.contains(node)) {
      offset = utf16OffsetFromDomPoint(topBlock, node, charOff);
    }
  }

  return { block_id: blockId, offset, at_end: atEnd };
}

function scheduleProgressReport() {
  clearTimeout(state.progressTimer);
  state.progressTimer = setTimeout(() => {
    flushProgress(false).catch(() => {});
  }, 900);
}

async function flushProgress(force = false, keepalive = false) {
  clearTimeout(state.progressTimer);
  const b = state.reader;
  if (!b || !state.activeItemId) return;
  const pos = measureCurrentReadingPosition();
  if (!pos) return;
  if (
    !force &&
    pos.block_id === state.lastSentBlock &&
    pos.offset === state.lastSentOffset &&
    !pos.at_end
  ) {
    return;
  }
  state.lastSentBlock = pos.block_id;
  state.lastSentOffset = pos.offset;
  try {
    const updated = await saveProgress(
      b.item.id,
      { ...pos, force },
      keepalive
    );
    if (updated && state.reader?.item.id === b.item.id) {
      state.reader.item.progress = updated.progress;
      state.reader.item.finished = updated.finished;
      state.reader.item.read = updated.read;
      const row = state.items.find((i) => i.id === b.item.id);
      if (row) {
        row.progress = updated.progress;
        row.finished = updated.finished;
        row.read = updated.read;
      }
    }
  } catch (_) {}
}

/* ---------- Item Mutations ---------- */

async function markItemState(id, mark, opts = {}) {
  await rpc("items.mark", { ids: [id], mark });
  const apply = (item) => {
    if (!item || item.id !== id) return;
    if (mark === "read") item.read = true;
    if (mark === "unread") {
      item.read = false;
      item.finished = false;
      item.progress = 0;
    }
    if (mark === "star") item.starred = true;
    if (mark === "unstar") item.starred = false;
  };
  apply(state.reader?.item);
  for (const it of state.items) apply(it);
  renderItemList();
  if (state.reader?.item.id === id) renderReader();
  if (!opts.silent) {
    loadNavigation().catch(() => {});
  } else {
    loadNavigation().catch(() => {});
  }
}

async function toggleFullText() {
  const b = state.reader;
  if (!b) return;
  const btn = $("btn-fulltext");
  const nextOn = b.origin !== "extracted";
  btn.disabled = true;
  btn.textContent = nextOn ? "Fetching…" : "Switching…";
  try {
    const updated = await setFullText(b.item.id, nextOn);
    if (state.activeItemId === b.item.id) {
      state.reader = updated;
      renderReader();
    }
    toast(nextOn ? "Loaded full text." : "Switched to feed content.");
  } catch (err) {
    handleError(err);
  } finally {
    btn.disabled = false;
    btn.textContent = "Full Text";
  }
}

async function deleteActiveItem() {
  const b = state.reader;
  if (!b || b.item.kind === "feed") return;
  const targetId = b.series ? b.series.id : b.item.id;
  const label = b.series ? `series "${b.series.title}"` : `"${b.item.title}"`;
  if (!confirm(`Delete ${label} from your Collection? This cannot be undone.`)) {
    return;
  }
  try {
    await rpc("items.delete", { ids: [targetId] });
    state.activeItemId = null;
    state.reader = null;
    $("workspace").classList.remove("mobile-reading");
    renderReader();
    await Promise.all([loadNavigation(), loadList(true)]);
    toast("Deleted from Collection.");
  } catch (err) {
    handleError(err);
  }
}

async function setTagOnActive(name, on) {
  const b = state.reader;
  if (!b || !name.trim()) return;
  try {
    const res = await rpc("items.tag", {
      id: b.item.id,
      names: [name.trim()],
      on,
    });
    if (state.reader?.item.id === b.item.id) {
      state.reader.item.tags = res.tags || [];
      renderReader();
      renderTagsPopover();
    }
    loadNavigation().catch(() => {});
  } catch (err) {
    handleError(err);
  }
}

/* ---------- Popovers & Modals ---------- */

function closePopovers() {
  $("prefs-popover").hidden = true;
  $("tags-popover").hidden = true;
}

function positionPopover(pop, anchor) {
  pop.hidden = false;
  const a = anchor.getBoundingClientRect();
  const p = pop.getBoundingClientRect();
  let left = Math.min(window.innerWidth - p.width - 10, Math.max(10, a.right - p.width));
  let top = a.bottom + 6;
  if (top + p.height > window.innerHeight - 10) {
    top = Math.max(10, a.top - p.height - 6);
  }
  pop.style.left = `${left}px`;
  pop.style.top = `${top}px`;
}

function renderTagsPopover() {
  const b = state.reader;
  if (!b) return;
  const activeSet = new Set(b.item.tags || []);
  const allNames = [...new Set([...state.tags.map((t) => t.name), ...activeSet])].sort();
  $("tags-popover-list").innerHTML = allNames.length
    ? allNames
        .map(
          (name) => `<label class="row small">
            <input type="checkbox" data-tag-toggle="${escapeAttr(name)}"${activeSet.has(name) ? " checked" : ""}>
            <span>${escapeHtml(name)}</span>
          </label>`
        )
        .join("")
    : `<div class="small faint">No tags yet.</div>`;
}

function openAddModal(tab = "url") {
  $("add-modal-error").textContent = "";
  $("series-preview").hidden = true;
  $("add-modal").hidden = false;
  switchAddTab(tab);
}

function switchAddTab(tab) {
  for (const b of $("add-tabs").querySelectorAll("button")) {
    b.classList.toggle("active", b.dataset.tab === tab);
  }
  for (const form of $("add-modal").querySelectorAll("form[data-pane]")) {
    form.hidden = form.dataset.pane !== tab;
  }
  $("add-modal-error").textContent = "";
}

/* ---------- Event Wiring ---------- */

function wireEvents() {
  // Pairing form
  $("pair-form").addEventListener("submit", async (e) => {
    e.preventDefault();
    const btn = $("pair-submit");
    const errEl = $("pair-error");
    errEl.textContent = "";
    btn.disabled = true;
    try {
      const session = await pairDevice(
        $("pair-code").value.trim(),
        $("pair-name").value.trim()
      );
      $("pair-code").value = "";
      await enterApp(session);
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
    }
  });

  // Mode toggle
  $("mode-feeds").addEventListener("click", () => {
    state.mode = "feeds";
    state.searchQuery = "";
    $("search-input").value = "";
    $("search-clear").hidden = true;
    renderSidebar();
    loadList(true).catch(handleError);
  });
  $("mode-collection").addEventListener("click", () => {
    state.mode = "collection";
    state.searchQuery = "";
    $("search-input").value = "";
    $("search-clear").hidden = true;
    renderSidebar();
    loadList(true).catch(handleError);
  });

  // Sidebar clicks
  $("sidebar-body").addEventListener("click", async (e) => {
    const caret = e.target.closest("[data-toggle-folder]");
    if (caret) {
      e.stopPropagation();
      const name = caret.dataset.toggleFolder;
      if (state.collapsedFolders.has(name)) state.collapsedFolders.delete(name);
      else state.collapsedFolders.add(name);
      renderSidebar();
      return;
    }

    const delFeed = e.target.closest("[data-remove-feed]");
    if (delFeed) {
      e.stopPropagation();
      const id = delFeed.dataset.removeFeed;
      const title = delFeed.dataset.removeFeedTitle || "this feed";
      if (!confirm(`Unsubscribe from "${title}" and remove its articles?`)) return;
      try {
        await rpc("feeds.remove", { id });
        if (typeof state.scope === "object" && state.scope.feed === id) {
          state.scope = "all";
          state.scopeLabel = "All Articles";
        }
        await Promise.all([loadNavigation(), loadList(true)]);
        toast(`Unsubscribed from ${title}.`);
      } catch (err) {
        handleError(err);
      }
      return;
    }

    const delTag = e.target.closest("[data-delete-tag]");
    if (delTag) {
      e.stopPropagation();
      const name = delTag.dataset.deleteTag;
      if (!confirm(`Remove tag "${name}" from your library?`)) return;
      try {
        await rpc("tags.remove", { name });
        if (typeof state.scope === "object" && state.scope.tag === name) {
          state.scope = "all";
          state.scopeLabel = "All Articles";
        }
        await Promise.all([loadNavigation(), loadList(true)]);
      } catch (err) {
        handleError(err);
      }
      return;
    }

    const collBtn = e.target.closest("[data-coll-kind]");
    if (collBtn) {
      state.collectionKind = collBtn.dataset.collKind;
      $("workspace").classList.remove("mobile-drawer-open");
      renderSidebar();
      loadList(true).catch(handleError);
      return;
    }

    const scopeBtn = e.target.closest("[data-scope]");
    if (scopeBtn) {
      state.searchQuery = "";
      $("search-input").value = "";
      $("search-clear").hidden = true;
      state.scope = scopeBtn.dataset.scope;
      state.scopeLabel = scopeBtn.querySelector(".label")?.textContent || "Articles";
      $("workspace").classList.remove("mobile-drawer-open");
      renderSidebar();
      loadList(true).catch(handleError);
      return;
    }

    const folderBtn = e.target.closest("[data-folder]");
    if (folderBtn) {
      state.searchQuery = "";
      $("search-input").value = "";
      $("search-clear").hidden = true;
      const name = folderBtn.dataset.folder;
      state.scope = { folder: name };
      state.scopeLabel = name;
      $("workspace").classList.remove("mobile-drawer-open");
      renderSidebar();
      loadList(true).catch(handleError);
      return;
    }

    const feedBtn = e.target.closest("[data-feed]");
    if (feedBtn) {
      state.searchQuery = "";
      $("search-input").value = "";
      $("search-clear").hidden = true;
      state.scope = { feed: feedBtn.dataset.feed };
      state.scopeLabel = feedBtn.dataset.feedTitle || "Feed";
      $("workspace").classList.remove("mobile-drawer-open");
      renderSidebar();
      loadList(true).catch(handleError);
      return;
    }

    const tagBtn = e.target.closest("[data-tag]");
    if (tagBtn) {
      state.searchQuery = "";
      $("search-input").value = "";
      $("search-clear").hidden = true;
      const name = tagBtn.dataset.tag;
      state.scope = { tag: name };
      state.scopeLabel = `# ${name}`;
      $("workspace").classList.remove("mobile-drawer-open");
      renderSidebar();
      loadList(true).catch(handleError);
    }
  });

  // Graceful favicon fallback (event capture since error does not bubble)
  $("sidebar-body").addEventListener(
    "error",
    (e) => {
      const img = e.target;
      if (img && img.tagName === "IMG" && img.classList.contains("feed-icon")) {
        const span = document.createElement("span");
        span.className = "feed-fallback";
        span.textContent = img.dataset.fallbackInitial || "?";
        img.replaceWith(span);
      }
    },
    true
  );

  // Refresh button
  $("btn-refresh").addEventListener("click", async () => {
    const btn = $("btn-refresh");
    btn.disabled = true;
    try {
      state.session = await refreshServer();
      updateSessionInfo();
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      toast("Refreshed.");
    } catch (err) {
      handleError(err);
    } finally {
      btn.disabled = false;
    }
  });

  // Sidebar collapse / mobile drawer
  $("btn-toggle-sidebar").addEventListener("click", () => {
    if (window.matchMedia("(max-width: 820px)").matches) {
      $("workspace").classList.toggle("mobile-drawer-open");
    } else {
      $("workspace").classList.toggle("sidebar-collapsed");
    }
  });

  $("btn-mobile-back").addEventListener("click", () => {
    flushProgress(true).catch(() => {});
    $("workspace").classList.remove("mobile-reading");
  });

  // Unread/All filter
  $("filter-unread").addEventListener("click", () => {
    if (state.unreadOnly) return;
    state.unreadOnly = true;
    loadList(true).catch(handleError);
  });
  $("filter-all").addEventListener("click", () => {
    if (!state.unreadOnly) return;
    state.unreadOnly = false;
    loadList(true).catch(handleError);
  });

  // Mark all read
  $("btn-mark-all-read").addEventListener("click", async () => {
    const maxPub = state.items.reduce(
      (max, it) => Math.max(max, Number(it.published_at) || 0),
      0
    );
    const before = maxPub > 0 ? maxPub : Date.now();
    try {
      const preview = await rpc("items.read_all", {
        scope: state.scope,
        before,
        dry_run: true,
      });
      if (!preview.count) {
        toast("Nothing unread to mark.");
        return;
      }
      if (!confirm(`Mark ${preview.count} unread articles as read?`)) return;
      await rpc("items.read_all", {
        scope: state.scope,
        before,
        dry_run: false,
      });
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      toast(`Marked ${preview.count} articles as read.`);
    } catch (err) {
      handleError(err);
    }
  });

  // Search
  $("search-form").addEventListener("submit", (e) => {
    e.preventDefault();
    const q = $("search-input").value.trim();
    state.searchQuery = q;
    $("search-clear").hidden = !q;
    renderSidebar();
    loadList(true).catch(handleError);
  });
  $("search-clear").addEventListener("click", () => {
    state.searchQuery = "";
    $("search-input").value = "";
    $("search-clear").hidden = true;
    renderSidebar();
    loadList(true).catch(handleError);
  });

  // List clicks & pagination
  $("item-list").addEventListener("click", (e) => {
    const itemBtn = e.target.closest("[data-item-id]");
    if (itemBtn) {
      openItem(itemBtn.dataset.itemId);
      return;
    }
    const collBtn = e.target.closest("[data-coll-open]");
    if (collBtn) {
      openItem(collBtn.dataset.collOpen);
    }
  });
  $("btn-load-more").addEventListener("click", () => {
    loadList(false).catch(handleError);
  });

  // Reader toolbar
  $("btn-read").addEventListener("click", () => {
    const item = state.reader?.item;
    if (!item) return;
    markItemState(item.id, item.read ? "unread" : "read").catch(handleError);
  });
  $("btn-star").addEventListener("click", () => {
    const item = state.reader?.item;
    if (!item) return;
    markItemState(item.id, item.starred ? "unstar" : "star").catch(handleError);
  });
  $("btn-fulltext").addEventListener("click", () => toggleFullText());
  $("btn-summary").addEventListener("click", () => {
    state.showSummary = !state.showSummary;
    renderReader();
  });
  $("btn-translate").addEventListener("click", () => {
    state.showTranslation = !state.showTranslation;
    renderReader();
  });
  $("btn-delete-item").addEventListener("click", () => deleteActiveItem());
  $("btn-toc").addEventListener("click", () => {
    state.tocOpen = !state.tocOpen;
    $("toc-drawer").hidden = !state.tocOpen;
  });
  $("toc-close").addEventListener("click", () => {
    state.tocOpen = false;
    $("toc-drawer").hidden = true;
  });
  $("toc-list").addEventListener("click", (e) => {
    const row = e.target.closest("[data-toc-item]");
    if (row) openItem(row.dataset.tocItem);
  });
  $("view-pdf").addEventListener("click", () => {
    state.pdfMode = "pdf";
    renderReader();
  });
  $("view-text").addEventListener("click", () => {
    state.pdfMode = "text";
    renderReader();
  });

  // Reader content interactions (copy code, epub links, chapter nav, untag, lightbox)
  $("reader-article").addEventListener("click", async (e) => {
    const copyBtn = e.target.closest(".code-copy-btn");
    if (copyBtn) {
      const codeEl = copyBtn.closest(".doc-code")?.querySelector("code");
      if (codeEl && navigator.clipboard) {
        try {
          await navigator.clipboard.writeText(codeEl.textContent || "");
          copyBtn.textContent = "Copied";
          setTimeout(() => {
            copyBtn.textContent = "Copy";
          }, 1400);
        } catch (_) {}
      }
      return;
    }

    const epubLink = e.target.closest("[data-epub-link]");
    if (epubLink) {
      e.preventDefault();
      try {
        const res = await resolveLink(epubLink.dataset.epubLink);
        if (res.item_id) openItem(res.item_id);
        else toast("Chapter link not found.");
      } catch (err) {
        handleError(err);
      }
      return;
    }

    const chapterBtn = e.target.closest("[data-open-chapter]");
    if (chapterBtn) {
      openItem(chapterBtn.dataset.openChapter);
      return;
    }

    const untagBtn = e.target.closest("[data-untag]");
    if (untagBtn) {
      setTagOnActive(untagBtn.dataset.untag, false);
      return;
    }

    const img = e.target.closest("img.reader-img");
    if (img) {
      $("lightbox-img").src = img.src;
      $("lightbox-img").alt = img.alt || "";
      $("lightbox").hidden = false;
    }
  });

  $("lightbox").addEventListener("click", () => {
    $("lightbox").hidden = true;
    $("lightbox-img").removeAttribute("src");
  });

  // Scroll progress tracking
  $("reader-scroll").addEventListener("scroll", () => scheduleProgressReport(), {
    passive: true,
  });
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
      flushProgress(true, true).catch(() => {});
    }
  });

  // Tags popover
  $("btn-tags").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("tags-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden && state.reader) {
      renderTagsPopover();
      positionPopover(pop, $("btn-tags"));
    }
  });
  $("tags-popover-list").addEventListener("change", (e) => {
    const box = e.target.closest("[data-tag-toggle]");
    if (box) setTagOnActive(box.dataset.tagToggle, box.checked);
  });
  $("tags-popover-form").addEventListener("submit", (e) => {
    e.preventDefault();
    const input = $("tags-popover-input");
    const name = input.value.trim();
    if (!name) return;
    input.value = "";
    setTagOnActive(name, true);
  });

  // Preferences & Account popover
  $("btn-prefs").addEventListener("click", (e) => {
    e.stopPropagation();
    const pop = $("prefs-popover");
    const wasHidden = pop.hidden;
    closePopovers();
    if (wasHidden) positionPopover(pop, $("btn-prefs"));
  });
  $("pref-font").addEventListener("click", (e) => {
    const b = e.target.closest("[data-font]");
    if (!b) return;
    applyPrefs(b.dataset.font, Number($("reader-col").dataset.readerSize) || 17);
  });
  $("pref-size-dec").addEventListener("click", () => {
    const cur = Number($("reader-col").dataset.readerSize) || 17;
    const idx = Math.max(0, SIZES.indexOf(cur) - 1);
    applyPrefs($("reader-col").dataset.readerFont || "sans", SIZES[idx]);
  });
  $("pref-size-inc").addEventListener("click", () => {
    const cur = Number($("reader-col").dataset.readerSize) || 17;
    const idx = Math.min(SIZES.length - 1, SIZES.indexOf(cur) + 1);
    applyPrefs($("reader-col").dataset.readerFont || "sans", SIZES[idx]);
  });
  $("btn-sign-out").addEventListener("click", async () => {
    closePopovers();
    try {
      await logoutDevice();
    } catch (_) {}
    showPairView();
  });

  document.addEventListener("click", (e) => {
    if (
      !e.target.closest("#prefs-popover") &&
      !e.target.closest("#tags-popover") &&
      !e.target.closest("#btn-prefs") &&
      !e.target.closest("#btn-tags")
    ) {
      closePopovers();
    }
  });

  // Add Modal
  $("btn-add").addEventListener("click", () => openAddModal("url"));
  $("add-modal-close").addEventListener("click", () => {
    $("add-modal").hidden = true;
  });
  $("add-modal").addEventListener("click", (e) => {
    if (e.target === $("add-modal")) $("add-modal").hidden = true;
  });
  $("add-tabs").addEventListener("click", (e) => {
    const b = e.target.closest("[data-tab]");
    if (b) switchAddTab(b.dataset.tab);
  });

  $("form-add-url").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-url-input").value.trim();
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    const btn = e.target.querySelector("button[type=submit]");
    btn.disabled = true;
    btn.textContent = "Saving…";
    try {
      const added = await rpc("add.url", { url });
      $("add-url-input").value = "";
      $("add-modal").hidden = true;
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      openItem(added.id);
      toast(added.existing ? "Already saved." : "Page saved.");
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Save Page";
    }
  });

  $("form-add-note").addEventListener("submit", async (e) => {
    e.preventDefault();
    const title = $("add-note-title").value.trim() || null;
    const body = $("add-note-body").value;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    try {
      const added = await rpc("add.text", { title, body, html: false, url: null });
      $("add-note-title").value = "";
      $("add-note-body").value = "";
      $("add-modal").hidden = true;
      await Promise.all([loadNavigation(), loadList(true, { keepReader: true })]);
      openItem(added.id);
      toast("Note saved.");
    } catch (err) {
      errEl.textContent = err.message;
    }
  });

  $("form-add-feed").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-feed-url").value.trim();
    const folder = $("add-feed-folder").value.trim() || null;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    const btn = e.target.querySelector("button[type=submit]");
    btn.disabled = true;
    btn.textContent = "Subscribing…";
    try {
      const added = await rpc("feeds.add", { url, folder });
      $("add-feed-url").value = "";
      $("add-feed-folder").value = "";
      $("add-modal").hidden = true;
      await loadNavigation();
      state.mode = "feeds";
      state.scope = { feed: added.id };
      state.scopeLabel = added.title;
      renderSidebar();
      await loadList(true);
      toast(`Subscribed to ${added.title}.`);
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Subscribe";
    }
  });

  $("btn-detect-series").addEventListener("click", async () => {
    const url = $("add-series-url").value.trim();
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    if (!url) return;
    const btn = $("btn-detect-series");
    btn.disabled = true;
    btn.textContent = "Detecting…";
    try {
      const res = await rpc("series.detect", { url });
      if (!res.found) {
        errEl.textContent = "No table of contents detected on that page.";
        $("series-preview").hidden = true;
      } else {
        $("add-series-title").value = res.title || "";
        $("series-preview-count").textContent = `${res.chapters.length} chapters found`;
        $("series-preview-list").innerHTML = res.chapters
          .map((ch, idx) => `<div>${idx + 1}. ${escapeHtml(ch.title)}</div>`)
          .join("");
        $("series-preview").hidden = false;
      }
    } catch (err) {
      errEl.textContent = err.message;
    } finally {
      btn.disabled = false;
      btn.textContent = "Detect Chapters";
    }
  });

  $("form-add-series").addEventListener("submit", async (e) => {
    e.preventDefault();
    const url = $("add-series-url").value.trim();
    const title = $("add-series-title").value.trim() || null;
    const errEl = $("add-modal-error");
    errEl.textContent = "";
    try {
      const created = await rpc("series.create", { url, title });
      $("add-series-url").value = "";
      $("series-preview").hidden = true;
      $("add-modal").hidden = true;
      state.mode = "collection";
      state.collectionKind = "web_series";
      await Promise.all([loadNavigation(), loadList(true)]);
      const info = await rpc("series.get", { id: created.id });
      if (info.next_item_id) openItem(info.next_item_id);
      toast(`Created series "${created.title}".`);
    } catch (err) {
      errEl.textContent = err.message;
    }
  });

  // Keyboard shortcuts
  document.addEventListener("keydown", (e) => {
    if ($("pair-view") && !$("pair-view").hidden) return;
    const tag = document.activeElement?.tagName;
    const typing = tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT";

    if (e.key === "Escape") {
      if (!$("lightbox").hidden) {
        $("lightbox").hidden = true;
        return;
      }
      if (!$("add-modal").hidden) {
        $("add-modal").hidden = true;
        return;
      }
      if (state.tocOpen) {
        state.tocOpen = false;
        $("toc-drawer").hidden = true;
        return;
      }
      closePopovers();
      if (typing) document.activeElement.blur();
      return;
    }
    if (typing || e.metaKey || e.ctrlKey || e.altKey) return;

    if (e.key === "/") {
      e.preventDefault();
      $("search-input").focus();
      $("search-input").select();
    } else if (e.key === "j" || e.key === "k") {
      if (state.items.length === 0) return;
      const idx = state.items.findIndex((i) => i.id === state.activeItemId);
      const next =
        e.key === "j"
          ? idx < 0 ? 0 : Math.min(state.items.length - 1, idx + 1)
          : idx < 0 ? 0 : Math.max(0, idx - 1);
      openItem(state.items[next].id);
    } else if (e.key === "m" && state.reader) {
      const it = state.reader.item;
      markItemState(it.id, it.read ? "unread" : "read").catch(handleError);
    } else if (e.key === "s" && state.reader) {
      const it = state.reader.item;
      markItemState(it.id, it.starred ? "unstar" : "star").catch(handleError);
    } else if (e.key === "f" && state.reader && !$("btn-fulltext").hidden) {
      toggleFullText();
    } else if (e.key === "v" && state.reader?.item.url) {
      window.open(state.reader.item.url, "_blank", "noopener,noreferrer");
    } else if (e.key === "[" && state.reader?.series?.prev_item_id) {
      openItem(state.reader.series.prev_item_id);
    } else if (e.key === "]" && state.reader?.series?.next_item_id) {
      openItem(state.reader.series.next_item_id);
    }
  });
}

/* ---------- Boot ---------- */

async function boot() {
  loadPrefs();
  wireEvents();
  try {
    const session = await getSession();
    await enterApp(session);
  } catch (_) {
    showPairView();
  }
}

boot();
