import {
  STYLE,
  codeLanguageDisplayName,
  domPointFromUtf16Offset,
  parseTranslatedRuns,
  renderBlocksHtml,
  renderRunsHtml,
  sanitizeHref,
  sliceCodeHighlights,
  utf16OffsetFromDomPoint,
} from "../assets/web/doc-render.mjs";
import {
  ago,
  defaultDeviceName,
  escapeHtml,
  hostOf,
  readingMinutes,
} from "../assets/web/format.mjs";
import {
  computePaneLayout,
  createWheelTracker,
  edgePullTravel,
  firstVisibleBlock,
  fitTier,
  resolveSwipeTarget,
  resolveTouchPull,
  resolveTouchSwipeTarget,
  tierAt,
  touchPullStatus,
  touchReaderEdges,
} from "../assets/web/layout.mjs";
import {
  newArticleCount,
  orderedCollection,
  readerNeighbors,
  refreshCollectionOrder,
} from "../assets/web/reading.mjs";
import { renderMathToHtml } from "../assets/web/math.mjs";

function assert(cond, msg) {
  if (!cond) throw new Error("Assertion failed: " + msg);
}

function assertEq(actual, expected, msg) {
  if (actual !== expected) {
    throw new Error(
      `Assertion failed (${msg}):\n  expected: ${JSON.stringify(expected)}\n  actual:   ${JSON.stringify(actual)}`
    );
  }
}

// 1. Format helpers
assertEq(escapeHtml(`<a href="x">&'`), "&lt;a href=&quot;x&quot;&gt;&amp;&#39;", "escapeHtml");
assertEq(hostOf("https://www.example.com/a/b"), "example.com", "hostOf");
assertEq(readingMinutes(1600), "2 min read", "readingMinutes");
assertEq(ago(1000, 1000 + 120_000), "2m ago", "ago minutes");
assert(defaultDeviceName("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Safari/605").includes("Safari"), "device name");

// 2. UTF-16 code highlight slicing (including surrogate pair emoji and CJK)
{
  // "fn " (3) + "🚀" (2 UTF-16 code units!) + " 你好" (3)
  const code = "fn 🚀 你好";
  const html = sliceCodeHighlights(code, [
    { start: 0, end: 2, class: "keyword" },
    { start: 3, end: 5, class: "string" },
    { start: 6, end: 8, class: "comment" },
  ]);
  assertEq(
    html,
    `<span class="tok-keyword">fn</span> <span class="tok-string">🚀</span> <span class="tok-comment">你好</span>`,
    "UTF-16 code highlight slicing"
  );
  // Escapes HTML and ignores unknown token classes
  const xss = sliceCodeHighlights("<script>", [{ start: 0, end: 8, class: "evil\" onerror=1" }]);
  assertEq(xss, "&lt;script&gt;", "code highlight XSS escape");
}

// 3. Inline runs, bitflags, link sanitization & math UTF-16 atom marker
{
  assertEq(sanitizeHref("javascript:alert(1)"), null, "reject javascript:");
  assertEq(sanitizeHref("data:text/html,<svg>"), null, "reject data:");
  assertEq(sanitizeHref("epub://abc/ch2.xhtml"), "epub://abc/ch2.xhtml", "allow epub://");
  assertEq(sanitizeHref("https://eddy.example/a"), "https://eddy.example/a", "allow https://");

  const runsHtml = renderRunsHtml([
    { text: "Bold", style: STYLE.BOLD | STYLE.ITALIC, link: null, math: false },
    { text: "x^2", style: 0, link: null, math: true },
    { text: "Chapter 2", style: 0, link: "epub://blob/c2.xhtml", math: false },
    { text: "Bad", style: 0, link: "javascript:alert(1)", math: false },
  ]);
  assert(runsHtml.includes("<em><strong>Bold</strong></em>"), "bold+italic flags");
  assert(runsHtml.includes('data-utf16-len="1"'), "inline math carries atomic UTF-16 len=1");
  assert(runsHtml.includes('data-epub-link="epub://blob/c2.xhtml"'), "epub link attribute");
  assert(!runsHtml.includes("javascript:"), "javascript link stripped");
}

// 4. LaTeX -> MathML rendering & safety
{
  const frac = renderMathToHtml("\\frac{\\alpha + 1}{\\sqrt{x_i^2}}", true);
  assert(frac.includes('<math xmlns="http://www.w3.org/1998/Math/MathML" display="block">'), "display math root");
  assert(frac.includes("<mfrac>"), "fraction");
  assert(frac.includes("<msqrt>"), "sqrt");
  assert(frac.includes("<msubsup>"), "sub+sup");
  assert(frac.includes("\u03B1"), "alpha greek symbol");

  const mat = renderMathToHtml("\\begin{pmatrix} a & b \\\\ c & d \\end{pmatrix}", true);
  assert(mat.includes("<mtable>") && mat.includes("<mtr>") && mat.includes("<mtd>"), "matrix table");

  const xssMath = renderMathToHtml("\\text{<img src=x onerror=alert(1)>}", false);
  assert(!xssMath.includes("<img"), "math XSS escaped");
  assert(xssMath.includes("&lt;img"), "math text escaped");
}

// 5. Translated runs & full block rendering (tables, quotes, bilingual)
{
  const parsed = parseTranslatedRuns("能量公式 $E = mc^2$ 和 \\$5");
  assertEq(parsed.length, 3, "translated runs split");
  assertEq(parsed[1].math, true, "middle run is math");
  assertEq(parsed[1].text, "E = mc^2", "math tex extracted");
  assert(parsed[2].text.includes("$5"), "escaped dollar preserved");

  const html = renderBlocksHtml(
    [
      {
        id: "b1",
        quote_depth: 1,
        kind: { type: "paragraph", runs: [{ text: "Hello", style: 0, link: null, math: false }] },
      },
      {
        id: "b2",
        quote_depth: 0,
        kind: {
          type: "table",
          rows: [
            {
              cells: [
                { header: true, colspan: 1, rowspan: 1, runs: [{ text: "Col", style: 0, link: null, math: false }] },
              ],
            },
          ],
        },
      },
      {
        id: "b3",
        quote_depth: 0,
        kind: {
          type: "image",
          src: "https://cdn.example/a.png",
          alt: "Pic",
          width: 400,
          height: 300,
          caption: [{ text: "Figure 1", style: 0, link: null, math: false }],
        },
      },
    ],
    {
      showTranslation: true,
      segments: {
        b1: "你好 $x$",
        "b2#r0c0": "列",
        "b3#caption": "图 1",
      },
    }
  );
  assert(html.includes('data-quote-depth="1"'), "quote depth attr");
  assert(html.includes("block-translation") && html.includes("你好"), "paragraph bilingual translation");
  assert(html.includes("<th>Col<div class=\"block-translation\">列</div></th>"), "table cell bilingual translation");
  assert(html.includes("/api/image?u=https%3A%2F%2Fcdn.example%2Fa.png"), "proxied image url");
  assert(html.includes("图 1"), "caption bilingual translation");
}

// 6. UTF-16 offset round-trip on mock DOM tree with atomic inline math
{
  const textA = { nodeType: 3, nodeValue: "AB" };
  const mathInner = { nodeType: 3, nodeValue: "alpha+beta" };
  const mathSpan = {
    nodeType: 1,
    childNodes: [mathInner],
    getAttribute: (k) => (k === "data-utf16-len" ? "1" : null),
    contains: (n) => n === mathSpan || n === mathInner,
  };
  const textB = { nodeType: 3, nodeValue: "CD" };
  const trNode = { nodeType: 3, nodeValue: "IGNORED" };
  const trEl = {
    nodeType: 1,
    classList: { contains: (c) => c === "block-translation" },
    childNodes: [trNode],
    getAttribute: () => null,
    contains: (n) => n === trEl || n === trNode,
  };
  const blockEl = {
    nodeType: 1,
    childNodes: [textA, mathSpan, textB, trEl],
    querySelector: () => null,
    getAttribute: () => null,
  };

  // Layout text is "AB\uFFFCCD": offset of 'D' in textB (index 1) = 2 + 1 + 1 = 4
  assertEq(utf16OffsetFromDomPoint(blockEl, textB, 1), 4, "UTF-16 offset counts math as 1");
  const pt = domPointFromUtf16Offset(blockEl, 4);
  assertEq(pt.node, textB, "domPointFromUtf16Offset finds textB");
  assertEq(pt.offset, 1, "domPointFromUtf16Offset restores offset 1");
}

// 7. Translation-only readingMode in doc-render.mjs
{
  const html = renderBlocksHtml(
    [
      {
        id: "p1",
        quote_depth: 0,
        kind: { type: "paragraph", runs: [{ text: "Original", style: 0, link: null, math: false }] },
      },
      {
        id: "t1",
        quote_depth: 0,
        kind: {
          type: "table",
          rows: [
            {
              cells: [
                { header: true, colspan: 1, rowspan: 1, runs: [{ text: "Head", style: 0, link: null, math: false }] },
              ],
            },
          ],
        },
      },
    ],
    {
      readingMode: "translation",
      segments: { p1: "译文", "t1#r0c0": "表头" },
    }
  );
  assert(html.includes('class="doc-block doc-paragraph has-translation"'), "paragraph has-translation");
  assert(html.includes('<th class="has-translation"><span class="cell-original">Head</span><div class="block-translation">表头</div></th>'), "table cell translation wrapper");
}

// 8. Four-tier PaneLayout, hysteresis, sinking & sliding geometry
{
  // Tier thresholds + 16px hysteresis slack
  assertEq(tierAt(1180, "medium"), "wide", "enters wide at 1180");
  assertEq(tierAt(1179, "medium"), "medium", "stays medium below 1180 when growing");
  assertEq(tierAt(1164, "wide"), "wide", "keeps wide down to 1164 (16px slack)");
  assertEq(tierAt(1163, "wide"), "medium", "drops to medium at 1163");
  assertEq(tierAt(940, "narrow"), "medium", "enters medium at 940");
  assertEq(tierAt(700, "narrowest"), "narrow", "enters narrow at 700");
  assertEq(tierAt(684, "narrow"), "narrow", "keeps narrow down to 684");
  assertEq(tierAt(683, "narrow"), "narrowest", "drops to narrowest at 683");

  // fitTier rules
  assertEq(fitTier("wide", "narrow", "list", true), "reader", "wide->narrow keeps reader when open");
  assertEq(fitTier("wide", "narrow", "list", false), "list", "wide->narrow shows list when nothing open");
  assertEq(fitTier("narrow", "medium", "sidebar", true), "list", "narrow->medium clears sidebar to list");

  // Wide tier at rest and mid-drag
  const wideOpen = computePaneLayout({ tier: "wide", place: "list", sidebarOpen: true, canRead: true, listWidth: 360, viewportWidth: 1400 });
  assertEq(wideOpen.sidebar.x, 0, "wide open sidebar x");
  assertEq(wideOpen.list.x, 240, "wide open list x");
  assertEq(wideOpen.reader.left, 600, "wide open reader left");
  assertEq(wideOpen.leading, "sidebar", "wide open leading");

  const wideClosed = computePaneLayout({ tier: "wide", place: "list", sidebarOpen: false, canRead: true, listWidth: 360, viewportWidth: 1400 });
  assertEq(wideClosed.sidebar.x, -241, "wide closed sidebar x");
  assertEq(wideClosed.list.x, 0, "wide closed list x");
  assertEq(wideClosed.reader.left, 360, "wide closed reader left");
  assertEq(wideClosed.leading, "list", "wide closed leading");

  const wideMid = computePaneLayout(
    { tier: "wide", place: "list", sidebarOpen: true, canRead: true, listWidth: 360, viewportWidth: 1400 },
    { kind: "wide-sidebar", sidebarOpen: false, distance: 120 }
  );
  assertEq(wideMid.list.x, 120, "wide mid-drag list x");
  assertEq(wideMid.reader.left, 480, "wide mid-drag reader left");

  // Medium tier: sidebar slides over reader while reader sinks (0.94 scale, 8px radius, scrim=1)
  const medList = computePaneLayout({ tier: "medium", place: "list", canRead: true, listWidth: 360, viewportWidth: 1020 });
  assertEq(medList.list.x, 0, "medium list at rest");
  assertEq(medList.reader.scale, 1, "medium reader unsunk at list");
  assertEq(medList.dismissal, null, "medium no dismissal at list");

  const medSide = computePaneLayout({ tier: "medium", place: "sidebar", canRead: true, listWidth: 360, viewportWidth: 1020 });
  assertEq(medSide.sidebar.x, 0, "medium sidebar open x");
  assertEq(medSide.list.x, 240, "medium list pushed by 240");
  assertEq(medSide.reader.scale, 0.94, "medium reader sinks to 0.94");
  assertEq(medSide.reader.radius, 8, "medium reader radius 8");
  assertEq(medSide.reader.scrim, 1, "medium reader scrim 1");
  assertEq(medSide.dismissal, "list", "medium dismissal -> list");

  const medMid = computePaneLayout(
    { tier: "medium", place: "list", canRead: true, listWidth: 360, viewportWidth: 1020 },
    { kind: "place", place: "sidebar", distance: 120 }
  );
  assertEq(medMid.reader.scale, 0.97, "medium mid-drag reader scale 0.97");
  assertEq(medMid.reader.scrim, 0.5, "medium mid-drag reader scrim 0.5");

  // Narrow tier: sidebar + list move together (600px) over sinking reader
  const narList = computePaneLayout({ tier: "narrow", place: "list", canRead: true, listWidth: 420, viewportWidth: 820 });
  assertEq(narList.sidebar.x, 0, "narrow sidebar x");
  assertEq(narList.list.x, 240, "narrow list x beside sidebar");
  assertEq(narList.list.width, 360, "narrow clamps list width to 360");
  assertEq(narList.reader.scale, 0.94, "narrow reader sunk behind sidebar+list");
  assertEq(narList.listLeadsOn, true, "narrow list click leads on to reader");
  assertEq(narList.dismissal, "reader", "narrow dismissal -> reader");

  // Narrowest tier (phone): wider drawer (~82% capped at 320px) pushes & sinks list
  const phoneSide = computePaneLayout({ tier: "narrowest", place: "sidebar", canRead: true, viewportWidth: 390 });
  assertEq(phoneSide.sidebar.x, 0, "narrowest sidebar x");
  assertEq(phoneSide.sidebar.width, 320, "narrowest sidebar widens to 320 on 390px phone");
  assertEq(phoneSide.list.x, 320, "narrowest list pushed by 320");
  assertEq(phoneSide.list.scale, 0.94, "narrowest list sinks to 0.94");
  assertEq(phoneSide.reader.opacity, 0, "narrowest reader hidden behind sunk list");
  assertEq(phoneSide.dismissal, "list", "narrowest sidebar dismissal -> list");

  const phoneReader = computePaneLayout({ tier: "narrowest", place: "reader", canRead: true, viewportWidth: 390 });
  assertEq(phoneReader.list.x, -391, "narrowest list off left edge");
  assertEq(phoneReader.reader.scale, 1, "narrowest reader full scale");
  assertEq(phoneReader.leading, "reader", "narrowest reader leads");

  // Swipe targets across tiers
  assertEq(resolveSwipeTarget({ tier: "medium", place: "list", canRead: true, listWidth: 360 }, "right", 100)?.place, "sidebar", "medium swipe right opens sidebar");
  assertEq(resolveSwipeTarget({ tier: "medium", place: "sidebar", canRead: true, listWidth: 360 }, "left", 100)?.place, "list", "medium swipe left closes sidebar");
  assertEq(resolveSwipeTarget({ tier: "narrow", place: "reader", canRead: true, listWidth: 360 }, "right", 400)?.place, "list", "narrow swipe right pulls sidebar+list");
  assertEq(resolveSwipeTarget({ tier: "narrowest", place: "reader", canRead: true, viewportWidth: 390 }, "right", 100)?.place, "list", "narrowest reader -> list");
  assertEq(resolveSwipeTarget({ tier: "narrowest", place: "list", canRead: true, viewportWidth: 390 }, "right", 100)?.place, "sidebar", "narrowest list -> sidebar");
  assertEq(resolveSwipeTarget({ tier: "narrowest", place: "list", canRead: true, viewportWidth: 390 }, "left", 100)?.place, "reader", "narrowest list -> reader");
  const phone = { tier: "narrowest", place: "list", viewportWidth: 390 };
  for (const start of [0, 2, 21, 22, 195]) {
    const swipe = resolveTouchSwipeTarget(phone, "right", start);
    assertEq(swipe?.place, "sidebar", `list opens sidebar from x=${start}`);
    assertEq(swipe?.commit, 72, "edge and center use the same touch threshold");
  }
  const reading = { ...phone, place: "reader", canRead: true };
  assertEq(resolveTouchSwipeTarget(reading, "right", 2), null, "reader retains browser back edge");
  assertEq(resolveTouchSwipeTarget(reading, "right", 120)?.place, "list", "reader still supports in-app return");
  assertEq(resolveTouchSwipeTarget({ ...phone, canRead: true }, "left", 385), null, "browser forward edge");
  assertEq(resolveTouchSwipeTarget({ ...phone, tier: "medium" }, "right", 2), null, "tablet retains browser gestures");
  assert(edgePullTravel(1) === 116 && edgePullTravel(2) > 116 && edgePullTravel(2) < 164, "edgePullTravel rubber-band");

  const scroller = { scrollTop: 600, clientHeight: 786, scrollHeight: 1786 };
  const scrolling = touchReaderEdges(scroller);
  scroller.scrollTop = 999.5;
  assertEq(resolveTouchPull(scrolling, 0, -180), null, "scroll into the bottom without skipping ahead");
  const atEnd = touchReaderEdges(scroller);
  assertEq(resolveTouchPull(atEnd, 1, -3), "next", "a fresh finger can pull immediately after reaching the end");
  assertEq(resolveTouchPull(atEnd, 0, 80), null, "scroll back up the article");
  assertEq(resolveTouchPull(atEnd, 80, -10), null, "a horizontal swipe still returns to the list");
  scroller.scrollTop = 1016;
  assertEq(resolveTouchPull(touchReaderEdges(scroller), 0, -50), "next", "overscroll at the bottom");
  scroller.scrollTop = -8;
  assertEq(resolveTouchPull(touchReaderEdges(scroller), 0, 50), "previous", "overscroll at the top");
  const short = touchReaderEdges({ scrollTop: 0, clientHeight: 786, scrollHeight: 786 });
  assertEq(resolveTouchPull(short, 0, 50), "previous", "short article allows previous");
  assertEq(resolveTouchPull(short, 0, -50), "next", "short article allows next");
}

{
  let reads = 0;
  const blocks = Array.from({ length: 1024 }, (_, i) => ({
    getBoundingClientRect() {
      reads++;
      return { bottom: 10 * (i + 1) };
    },
  }));
  assertEq(firstVisibleBlock(blocks, 10230), blocks[1023], "page turn locates the final block");
  assert(reads <= 10, "long articles need only logarithmic layout reads");
  assertEq(firstVisibleBlock(blocks, 3), blocks[0], "first block partly visible");
  assertEq(firstVisibleBlock(blocks, 15), blocks[1], "second block partly visible");
  assertEq(firstVisibleBlock(blocks, 10400), blocks[1023], "footer keeps progress at the end");
}

// Touch page turns need a distinct hold, even after a long, fast flick.
{
  const flick = {};
  assert(touchPullStatus(flick, 230, 0).holding, "a flick alone cannot confirm");
  assert(!touchPullStatus(flick, 250, 175).armed, "wait for the full hold");
  assert(touchPullStatus(flick, 265, 180).armed, "continued outward travel does not restart the hold");
  assert(!touchPullStatus(flick, 236, 360).armed, "retracting on release cancels");
  assert(!touchPullStatus(flick, 270, 800).armed, "a canceled drag cannot re-arm");
  const pull = {};
  assert(!touchPullStatus(pull, 110, 0).holding, "short pull");
  assert(!touchPullStatus(pull, 110, 500).armed, "short pull held too long");
  assert(touchPullStatus(pull, 132, 501).holding, "hold starts at threshold");
  assert(touchPullStatus(pull, 132, 681).armed, "hold complete");
  assert(!touchPullStatus(pull, 125, 700).armed, "release below threshold");

  const continuous = {};
  let previous = 0;
  for (let ms = 0; ms <= 360; ms += 20) {
    const status = touchPullStatus(continuous, 130 + ms * 0.3, ms);
    assert(status.fillProgress >= previous, "progress never jumps back while pulling farther");
    assertEq(status.armed, ms >= 180, "confirm once after 180 ms of continuous pulling");
    previous = status.fillProgress;
  }
  assertEq(previous, 1, "confirmed progress stays full");
  const jitter = {};
  touchPullStatus(jitter, 130, 0);
  assert(touchPullStatus(jitter, 128, 90).fillProgress > 0.7, "slight drift does not reset progress");
  assert(touchPullStatus(jitter, 131, 180).armed, "small finger motion keeps the original clock");
  assert(touchPullStatus(jitter, 119, 190).cancelled, "reversing the pull cancels it");
}

// Follow the visible order, including book boundaries and read-date resorting.
{
  const entries = [
    { id: "note", kind: "web_page", title: "B", added_at: 50 },
    { id: "site", kind: "web_page", title: "A", url: "https://example.org/post", added_at: 60 },
    { id: "empty", series_id: "empty", kind: "book", title: "No chapters", added_at: 10 },
    { id: "book", series_id: "book", kind: "book", title: "Vol 1", next_item_id: "c2", added_at: 20 },
    { id: "pdf", kind: "pdf", title: "PDF", added_at: 70 },
  ];
  const collection = orderedCollection(entries, "read", true);
  assertEq(collection.map(row => row.id).join(), "book,empty,pdf,site,note", "group order");
  const pages = orderedCollection(entries.slice(0, 2), "title", false);
  const next = (id, rows = collection, series = null) => readerNeighbors({ item: { id }, series }, { collection: rows });
  assertEq(next("site", pages).prev, null, "category boundary");
  assertEq(next("site", pages).next.id, "note", "next in sorted category");
  assertEq(next("pdf").prev.id, "c2", "resume previous book, skipping an empty series");
  assertEq(next("pdf").prev.entryId, "book", "highlight series in the list");
  assertEq(next("pdf").next.source, "example.org", "source falls back to site");
  const series = { id: "book", title: "Vol 1", chapters: [{ id: "c1" }, { id: "c2" }] };
  assertEq(next("c1", collection, series).next.source, "Vol 1", "chapter source");
  assertEq(next("c2", collection, series).next.id, "pdf", "continue after last chapter");
  assertEq(next("c2", collection, series).prev.id, "c1", "within book");
  const fresh = refreshCollectionOrder(collection, [entries[0], entries[1], { ...entries[3], next_item_id: "c1" }]);
  assertEq(next("site", fresh).prev.id, "c1", "preserve order but update resume ID and skip deletions");
  const list = { items: [{ id: "x" }, { id: "y", feed: "Daily", url: "https://example.org" }], total: 3 };
  assertEq(readerNeighbors({ item: list.items[0] }, list).next.source, "Daily", "source prefers feed");
  assert(readerNeighbors({ item: list.items[1] }, list).hasMore, "page boundary");
}

{
  const first = { id: "feed", total: 3, latest_published_at: 10, unread: 2 };
  const second = { ...first, id: "second" };
  const added = { ...first, total: 5, latest_published_at: 20 };
  assertEq(newArticleCount([], [first]), 0, "no notification on sign-in");
  assertEq(newArticleCount([first], [{ ...first, unread: 3 }]), 0, "read receipts");
  assertEq(newArticleCount([first], [{ ...first, total: 4 }], true), 0, "backfill");
  assertEq(newArticleCount([first], [{ ...first, total: 4 }]), 1, "new article with same publication date");
  assertEq(newArticleCount([first, second], [added, { ...second, total: 4, latest_published_at: 13 }]), 3, "library-wide refresh");
  assertEq(newArticleCount([added], [added]), 0, "no duplicate on socket echo");
}

// 9. Trackpad wheel classifier, momentum absorption & vertical edge pull
{
  let moves = [];
  let ends = [];
  let pulls = [];
  let pullEnds = [];
  const tracker = createWheelTracker({
    getSwipeTarget(fingers) {
      return fingers === "right"
        ? { kind: "place", place: "sidebar", travel: 240, commit: 90 }
        : null;
    },
    onSwipeMove(target, dist) {
      moves.push(dist);
    },
    onSwipeEnd(target, committed) {
      ends.push({ place: target.place, committed });
    },
    onPullMove(info) {
      pulls.push(info);
    },
    onPullEnd(dir, committed) {
      pullEnds.push({ dir, committed });
    },
  });

  // Two-finger swipe right (deltaX < 0) commits past 90px after 4 strictly decaying momentum steps
  assertEq(tracker.onWheel({ deltaX: -35, deltaY: 0, now: 100 }), true, "claims horizontal swipe");
  assertEq(tracker.onWheel({ deltaX: -45, deltaY: 0, now: 116 }), true, "tracks horizontal swipe");
  assertEq(tracker.onWheel({ deltaX: -30, deltaY: 0, now: 132 }), true, "decay 1");
  assertEq(tracker.onWheel({ deltaX: -20, deltaY: 0, now: 148 }), true, "decay 2");
  assertEq(tracker.onWheel({ deltaX: -12, deltaY: 0, now: 164 }), true, "decay 3");
  assertEq(tracker.onWheel({ deltaX: -8, deltaY: 0, now: 180 }), true, "decay 4 commits");
  assertEq(ends.length, 1, "committed once");
  assertEq(ends[0].committed, true, "swipe committed");

  // Trailing momentum events (< 95ms apart, decaying) are absorbed without starting a second swipe
  assertEq(tracker.onWheel({ deltaX: -5, deltaY: 0, now: 196 }), true, "absorbs momentum 1");
  assertEq(tracker.onWheel({ deltaX: -3, deltaY: 0, now: 212 }), true, "absorbs momentum 2");
  assertEq(ends.length, 1, "still only 1 commit during momentum");

  // After > 95ms idle gap, a new vertical scroll inside article passes through untouched
  tracker.onIdle(340);
  assertEq(
    tracker.onWheel({ deltaX: 0, deltaY: 30, now: 370, inReader: true, atBottom: false, canPullNext: true }),
    false,
    "normal middle-of-article scroll passes through"
  );

  // 1. Mid-scroll arrival at bottom (atBottom false -> true) or unsettled at bottom never pulls
  tracker.onIdle(550);
  assertEq(
    tracker.onWheel({ deltaX: 0, deltaY: 5, now: 580, inReader: true, atBottom: false, settledAtEdge: true, canPullNext: true }),
    false,
    "frame 1 before bottom stays unclaimed"
  );
  assertEq(
    tracker.onWheel({ deltaX: 0, deltaY: 90, now: 596, inReader: true, atBottom: true, settledAtEdge: true, canPullNext: true }),
    false,
    "frame 2 arriving at bottom during same burst never starts pull"
  );
  tracker.onIdle(790);
  assertEq(
    tracker.onWheel({ deltaX: 0, deltaY: 90, now: 820, inReader: true, atBottom: true, settledAtEdge: false, canPullNext: true }),
    false,
    "unsettled at bottom (just finished scrolling) never starts pull"
  );

  // 2. Slow wobbling human drag (5-11px/frame with 3-frame downward wobbles) tracks 1:1 and commits!
  tracker.onIdle(1020);
  pulls = [];
  pullEnds = [];
  const slowDrag = [8, 7, 6, 7, 8, 7, 6, 5, 7, 8, 9, 8, 7, 8, 9, 10, 9, 8, 9, 10, 11, 10, 9, 8];
  slowDrag.forEach((dy, i) => {
    const claimed = tracker.onWheel({
      deltaX: 0,
      deltaY: dy,
      now: 1100 + i * 16,
      inReader: true,
      atBottom: true,
      settledAtEdge: true,
      canPullNext: true,
    });
    if (i > 0) assertEq(claimed, true, `slow drag frame ${i} stays claimed`);
  });
  assertEq(pullEnds.length, 0, "slow drag never aborts mid-gesture");
  assertEq(pulls[pulls.length - 1].armed, true, "slow drag reaches armed >= 180px");
  tracker.onIdle(2000);
  assertEq(pullEnds.length, 1, "slow drag finishes on idle");
  assertEq(pullEnds[0].committed, true, "slow drag commits cleanly");

  // 3. Normal steady drag (12-16px/frame) reaches armed >= 180px and commits!
  pulls = [];
  pullEnds = [];
  const normalDrag = [16, 15, 13, 15, 14, 12, 14, 15, 14, 13, 15, 14, 13, 12];
  normalDrag.forEach((dy, i) => {
    assertEq(
      tracker.onWheel({
        deltaX: 0,
        deltaY: dy,
        now: 2200 + i * 16,
        inReader: true,
        atBottom: true,
        settledAtEdge: true,
        canPullNext: true,
      }),
      true,
      `normal drag frame ${i} claimed`
    );
  });
  assertEq(pulls[pulls.length - 1].armed, true, "normal drag armed at >= 180px");
  tracker.onIdle(2950);
  assertEq(pullEnds.length, 1, "normal drag finishes on idle");
  assertEq(pullEnds[0].committed, true, "normal drag commits cleanly");

  // 4. Short fast tap-flick (81px) + long decaying OS momentum tail stays < 180px and cancels!
  pulls = [];
  pullEnds = [];
  const flickFrames = [45, 36, 29, 23, 19, 15, 12, 10, 8, 6, 5];
  flickFrames.forEach((dy, i) => {
    tracker.onWheel({
      deltaX: 0,
      deltaY: dy,
      now: 3100 + i * 16,
      inReader: true,
      atBottom: true,
      settledAtEdge: true,
      canPullNext: true,
    });
  });
  tracker.onIdle(3800);
  assertEq(pullEnds.length, 1, "short flick + momentum ends cleanly once");
  assertEq(pullEnds[0].committed, false, "short flick + damped momentum tail never commits");

  // 5. Drag past 180px, decelerate to stop, then retract -14px -> cancels!
  pulls = [];
  pullEnds = [];
  const pullAndStop = [40, 50, 55, 35, 20, 10, 4];
  pullAndStop.forEach((dy, i) => {
    assertEq(
      tracker.onWheel({
        deltaX: 0,
        deltaY: dy,
        now: 4000 + i * 16,
        inReader: true,
        atBottom: true,
        settledAtEdge: true,
        canPullNext: true,
      }),
      true,
      `pull-and-stop frame ${i} claimed`
    );
  });
  assertEq(pullEnds.length, 0, "decelerating to stop never auto-commits mid-gesture");
  assertEq(pulls[pulls.length - 1].armed, true, "armed after pulling past 180px");
  assertEq(tracker.idleDelayMs(), 480, "pull uses 480ms settle window");
  assertEq(
    tracker.onWheel({
      deltaX: 0,
      deltaY: -14,
      now: 4160,
      inReader: true,
      atBottom: true,
      settledAtEdge: true,
      canPullNext: true,
    }),
    true,
    "retraction tracked"
  );
  assertEq(pulls[pulls.length - 1].armed, false, "retraction disarms pull");
  assertEq(pulls[pulls.length - 1].retracted, true, "retraction flag set");
  tracker.onIdle(4700);
  assertEq(pullEnds.length, 1, "retracted pull ends on idle");
  assertEq(pullEnds[0].committed, false, "retracted pull cancels cleanly");

  // 6. Brisk swipe past 180px + OS lift decay commits immediately and absorbs tail
  pulls = [];
  pullEnds = [];
  [55, 65, 70, 50, 38, 28, 20, 14].forEach((dy, i) => {
    tracker.onWheel({
      deltaX: 0,
      deltaY: dy,
      now: 5000 + i * 16,
      inReader: true,
      atBottom: true,
      settledAtEdge: true,
      canPullNext: true,
    });
  });
  assertEq(pullEnds.length, 1, "brisk swipe commits after lift decay");
  assertEq(pullEnds[0].committed, true, "brisk swipe committed");
  assertEq(pullEnds[0].dir, "next", "brisk swipe direction next");
}

// 6. Code language display names & context-menu metadata attributes
assertEq(codeLanguageDisplayName("cpp"), "C++", "cpp display name");
assertEq(codeLanguageDisplayName("csharp"), "C#", "csharp display name");
assertEq(codeLanguageDisplayName("objc"), "Objective-C", "objc display name");
assertEq(codeLanguageDisplayName("plaintext"), "Text", "plaintext display name");
assertEq(codeLanguageDisplayName(""), "Text", "empty language display name");
assertEq(codeLanguageDisplayName("rust"), "Rust", "rust display name");
{
  const html = renderBlocksHtml(
    [
      {
        id: "b-code",
        kind: { type: "code", language: "cpp", text: "int x = 1;", highlights: [] },
      },
      {
        id: "b-img",
        kind: { type: "image", src: "https://example.com/pic.png", alt: "pic" },
      },
    ],
    { pageUrl: "https://example.com/post" }
  );
  assert(html.includes('data-code-lang="cpp"'), "code block carries data-code-lang");
  assert(
    html.includes('data-pick-code-lang="1"') && html.includes(">C++</button>"),
    "code header renders clickable display language"
  );
  assert(
    html.includes('data-orig-src="https://example.com/pic.png"'),
    "image carries sanitized data-orig-src"
  );
}

if (typeof print === "function") print("web_modules.test.mjs: all assertions passed");
