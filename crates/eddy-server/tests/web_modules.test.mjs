import {
  STYLE,
  codeLanguageDisplayName,
  domPointFromUtf16Offset,
  parseTranslatedRuns,
  projectThread,
  collapsedReplies,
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
  holdScroll,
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
import {
  applyOpToBundle,
  applyOpToItem,
  coalesceQueueOp,
  extractBundleImageUrls,
  formatBytes,
  isNetworkError,
  mergeResumePoints,
  sameReaderVersion,
  translationDisplayKey,
  translationAction,
  parseReadingState,
  resolveRestoredSeriesChapter,
  searchCachedItems,
  selectionKey,
  serializeReadingState,
} from "../assets/web/offline.mjs";
import { isStandalonePwa } from "../assets/web/pwa.mjs";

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

// Unchanged translations keep the original formatting and appear only once.
{
  const runs = [{ text: " Eddy", style: 1 }, { text: " 中文 " }];
  const blocks = [
    { id: "p", kind: { type: "paragraph", runs } },
    { id: "h", kind: { type: "heading", runs: [{ text: "公式 " }, { text: "x", math: true }] } },
    { id: "l", kind: { type: "list_item", runs: [{ text: "图", image: "https://example.org/a" }] } },
    { id: "i", kind: { type: "image", caption: runs } },
    { id: "t", kind: { type: "table", rows: [{ cells: [{ runs }] }] } },
  ];
  const segments = { p: " Eddy 中文 ", h: "公式 $x$", l: "[图]", "i#caption": "Eddy 中文", "t#r0c0": "Eddy 中文" };
  for (const readingMode of ["bilingual", "translation"]) {
    assertEq(renderBlocksHtml(blocks, { readingMode, segments }), renderBlocksHtml(blocks),
      "identical segments preserve the original once in " + readingMode);
  }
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
  assertEq(domPointFromUtf16Offset(blockEl, 2).element, mathSpan, "formula begins after AB");
  assertEq(domPointFromUtf16Offset(blockEl, 3).node, textB, "caret after object reaches next run");
  assertEq(domPointFromUtf16Offset(blockEl, 5).node, textB, "end of text before a translation");
  trNode.parentElement = { closest: () => trEl };
  assertEq(utf16OffsetFromDomPoint(blockEl, trNode, 1), 0, "translated text has no source character offset");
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
  for (const from of ["wide", "narrow", "narrowest"]) {
    assertEq(tierAt(700, from), "narrowest", "phone controls at the boundary");
    assertEq(tierAt(701, from), "narrow", "desktop controls above the boundary");
    assertEq(tierAt(844, from, 390, true), "narrowest", "landscape phone keeps its track");
    assertEq(tierAt(956, from, 440, true), "narrowest", "large landscape phone");
    assertEq(tierAt(844, from, 390, false), "narrow", "short desktop window");
    assertEq(tierAt(820, from, 820, true), "narrow", "tablet portrait");
  }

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

// Rotation reflows rows even when both orientations use the phone tier.
{
  let height = 100;
  const scroll = {
    scrollTop: 4028, clientHeight: 750, offsetHeight: 750,
    get scrollHeight() { return height * 100; },
    getBoundingClientRect() { return { top: 60, height: this.offsetHeight }; },
  };
  const blocks = Array.from({ length: 100 }, (_, i) => ({
    getBoundingClientRect() {
      const top = 60 + i * height - scroll.scrollTop;
      return { top, bottom: top + height, height };
    },
  }));
  for (const next of [50, 100, 50, 100]) {
    const restore = holdScroll(scroll, blocks);
    height = next;
    restore();
    assertEq(scroll.scrollTop, height * 40 + height * 0.4 - 12, "keeps position within block");
  }
  scroll.scrollTop = 0;
  assertEq(holdScroll(scroll, blocks), null, "leave the title at the top");
  scroll.scrollTop = scroll.scrollHeight - scroll.clientHeight;
  scroll.clientHeight = 320; // The height changed before the resize event.
  const restoreEnd = holdScroll(scroll, blocks, true);
  height = 50;
  restoreEnd();
  assert(scroll.scrollTop >= scroll.scrollHeight - scroll.clientHeight, "stay at the end after reflow");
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

// 10. Offline helpers, queue coalescing, state restore, series follow & offline search
{
  assertEq(isNetworkError({httpStatus: 503}), true, "a pending upgrade preserves writes");
  assertEq(translationAction(true, "translation", false), "stop", "stop an active translation");
  assertEq(translationAction(false, "translation", false), "translate", "continue a partial translation");
  assertEq(translationAction(false, "original", true), "translate", "show a cached translation");
  assertEq(translationAction(false, "bilingual", true), "original", "return to original");
  const edition = {item: {id: "article"}, content_hash: "v1"};
  assert(translationDisplayKey(edition) !== translationDisplayKey({...edition, content_hash: "v2"}), "manual choice ends on a new version");
  assertEq(translationDisplayKey({item: edition.item}), null, "legacy cache has no durable display choice");

  // isNetworkError classification
  assertEq(isNetworkError(new TypeError("Failed to fetch")), true, "TypeError is network error");
  assertEq(
    isNetworkError(Object.assign(new Error("Offline"), { isNetworkError: true })),
    true,
    "tagged network error"
  );
  assertEq(
    isNetworkError(Object.assign(new Error("Unauthorized"), { name: "UnauthorizedError" })),
    false,
    "UnauthorizedError is not network error"
  );
  assertEq(
    isNetworkError(Object.assign(new Error("Aborted"), { name: "AbortError" })),
    false,
    "AbortError is not network error"
  );
  assertEq(
    isNetworkError(Object.assign(new Error("Not found"), { httpStatus: 404 })),
    false,
    "HTTP 404 is not network error"
  );

  // selectionKey stability
  assertEq(selectionKey({ type: "smart", smart: "unread" }, "all"), "smart:unread|all", "smart key");
  assertEq(selectionKey({ type: "feed", feed: "f-42", title: "Blog" }, "unread"), "feed:f-42|unread", "feed key");
  assertEq(selectionKey({ type: "saved" }, "all"), "saved|all", "saved key");
  assertEq(selectionKey({ type: "kind", kind: "book" }, "all"), "kind:book|all", "kind key");

  // Queue coalescing: progress supersedes progress (preserving force), read/unread & star/unstar independent
  let q = [];
  q = coalesceQueueOp(q, { type: "progress", itemId: "a", payload: { block_id: "b1", offset: 5, force: true } });
  q = coalesceQueueOp(q, { type: "mark", itemId: "a", mark: "read" });
  q = coalesceQueueOp(q, { type: "mark", itemId: "a", mark: "star" });
  q = coalesceQueueOp(q, { type: "progress", itemId: "a", payload: { block_id: "b4", offset: 12, force: false } });
  q = coalesceQueueOp(q, { type: "mark", itemId: "a", mark: "unread" });
  assertEq(q.length, 3, "coalesced queue keeps 1 star, 1 progress, 1 unread");
  assertEq(q[0].mark, "star", "star op retained");
  assertEq(q[1].type, "progress", "latest progress retained");
  assertEq(q[1].payload.block_id, "b4", "latest progress block");
  assertEq(q[1].payload.force, true, "force flag preserved across coalesced progress");
  assertEq(q[2].mark, "unread", "unread supersedes read");

  // Optimistic item & bundle updates
  const item = { id: "a", read: false, starred: false, finished: false, progress: 0 };
  const starred = applyOpToItem(item, { type: "mark", itemId: "a", mark: "star" });
  assertEq(starred.starred, true, "applyOpToItem star");
  const doneItem = applyOpToItem(starred, {
    type: "progress",
    itemId: "a",
    payload: { block_id: "b9", offset: 0, at_end: true },
    createdAt: 5000,
  });
  assertEq(doneItem.finished, true, "at_end marks finished");
  assertEq(doneItem.read, true, "at_end marks read");
  assertEq(doneItem.progress, 1, "at_end sets progress 1");

  const bundle = {
    item: { id: "c1", read: false, progress: 0, url: "https://example.com/ch1", kind: "feed", feed_id: "f1" },
    resume: null,
    series: { id: "s1", chapters: [{ id: "c1", finished: false, progress: 0 }] },
    document: {
      blocks: [
        { id: "i1", kind: { type: "image", src: "https://cdn.example/1.png" } },
        { id: "i2", kind: { type: "image", src: "https://cdn.example/1.png" } },
        { id: "m1", kind: { type: "media", src: "https://cdn.example/v.mp4", poster: "https://cdn.example/p.jpg" } },
      ],
    },
  };
  const updatedBundle = applyOpToBundle(bundle, {
    type: "progress",
    itemId: "c1",
    payload: { block_id: "p3", offset: 42, at_end: false, progression: 0.4 },
    createdAt: 9000,
  });
  assertEq(updatedBundle.resume.block_id, "p3", "bundle resume block updated");
  assertEq(updatedBundle.resume.offset, 42, "bundle resume offset updated");
  assertEq(updatedBundle.resume.updated_at, 9000, "bundle resume timestamp updated");

  const feed = { item: { id: "article" }, origin: "feed", content_hash: "version-1" };
  assert(sameReaderVersion(feed, { ...feed }), "same article version keeps its local position");
  assert(!sameReaderVersion(feed, { ...feed, origin: "extracted", content_hash: undefined }),
    "an older offline excerpt cannot move the extracted article");
  assert(!sameReaderVersion(feed, { ...feed, content_hash: "version-2" }),
    "a new version of the same article has its own position");

  // mergeResumePoints prefers newer timestamp
  assertEq(
    mergeResumePoints({ block_id: "s", updated_at: 2000 }, { block_id: "l", updated_at: 3000 }).block_id,
    "l",
    "local newer resume wins"
  );
  assertEq(
    mergeResumePoints({ block_id: "s", updated_at: 4000 }, { block_id: "l", updated_at: 3000 }).block_id,
    "s",
    "server newer resume wins"
  );

  // extractBundleImageUrls deduplicates images, posters & feed icon
  const mediaUrls = extractBundleImageUrls(bundle);
  assertEq(mediaUrls.length, 3, "extracts feed icon + unique image + media poster");
  assertEq(mediaUrls[0], "/api/feeds/f1/icon", "includes feed icon");
  assert(mediaUrls[1].includes("/api/image?u=https%3A%2F%2Fcdn.example%2F1.png"), "includes proxied image");
  assert(mediaUrls[2].includes("/api/image?u=https%3A%2F%2Fcdn.example%2Fp.jpg"), "includes proxied poster");

  // Last reading state round-trip & sanitization
  const encoded = serializeReadingState({
    selection: { type: "feed", feed: "f-9", title: "Rust Blog" },
    listFilter: "unread",
    activeItemId: "item-123",
    activeEntryId: "entry-9",
    seriesId: "series-7",
    place: "reader",
    pdfMode: "text",
    savedAt: 123456,
  });
  const parsed = parseReadingState(encoded);
  assertEq(parsed.selection.type, "feed", "restored selection type");
  assertEq(parsed.selection.feed, "f-9", "restored feed id");
  assertEq(parsed.listFilter, "unread", "restored filter");
  assertEq(parsed.activeItemId, "item-123", "restored activeItemId");
  assertEq(parsed.seriesId, "series-7", "restored seriesId");
  assertEq(parsed.place, "reader", "restored mobile place");
  assertEq(parsed.pdfMode, "text", "restored pdfMode");
  assertEq(parseReadingState("{bad json"), null, "corrupt reading state returns null");
  assertEq(
    parseReadingState(JSON.stringify({ selection: { type: "bogus" }, listFilter: "x", place: "z" })).selection.smart,
    "all",
    "invalid selection falls back to smart:all"
  );

  // Series chapter follow from another device
  const followed = resolveRestoredSeriesChapter({
    savedItemId: "ch3",
    savedAt: 1000,
    collectionEntry: { next_item_id: "ch5", last_read_at: 2000 },
  });
  assertEq(followed.itemId, "ch5", "follows newer chapter from another device");
  assertEq(followed.followedOtherDevice, true, "flags followedOtherDevice");
  const kept = resolveRestoredSeriesChapter({
    savedItemId: "ch3",
    savedAt: 3000,
    collectionEntry: { next_item_id: "ch5", last_read_at: 2000 },
  });
  assertEq(kept.itemId, "ch3", "keeps local chapter when local save is newer");
  assertEq(kept.followedOtherDevice, false, "not followed when local is newer");

  // Offline search across cached items
  const hits = searchCachedItems("rust async", [
    { id: "1", title: "Async Rust in Depth", author: "Alice", published_at: 100 },
    { id: "2", title: "Cooking Pasta", author: "Bob", published_at: 500 },
    { id: "3", title: "Rust Book", excerpt: "Covers async IO", published_at: 300 },
  ]);
  assertEq(hits.length, 2, "offline search matches multi-token");
  assertEq(hits[0].item.id, "3", "offline search sorted by recency");
  assertEq(hits[1].item.id, "1", "second hit");

  // formatBytes & isStandalonePwa
  assertEq(formatBytes(0), "0 B", "format 0 B");
  assertEq(formatBytes(2048), "2.0 KB", "format KB");
  assertEq(formatBytes(5 * 1024 * 1024), "5.0 MB", "format MB");
  assertEq(isStandalonePwa(), false, "non-browser standalone check returns false");
}

{
  const header = (n, depth, op) => ({
    id: "h" + n, comment_depth: depth,
    kind: { type: "comment_header", floor: "#" + n, is_op: op, author: op ? "A & B" : "", score: "+8", time: "18:00" },
  });
  const body = (n, depth) => ({
    id: "p" + n, comment_depth: depth, quote_depth: n === 2 ? 1 : 0,
    kind: { type: "paragraph", runs: [{ text: "Body " + n }] },
  });
  const blocks = [body(0, 0), header(1, 1, true), body(1, 1), header(2, 2, false), body(2, 2),
    header(3, 1, false), body(3, 1), header(4, 2, true), body(4, 2)];
  const html = renderBlocksHtml(blocks);
  assertEq((html.match(/class="doc-block /g) || []).length, 9, "every reply header is addressable");
  assert(html.includes('data-block-id="h3"') && html.includes("Anonymous") && html.includes("A &amp; B"), "author and anonymous fallback");
  assert(html.includes('data-quote-depth="1" data-comment-depth="2"'), "quotes and nesting are independent");
  assertEq([...collapsedReplies(blocks, false, false)].join(), "h1,h3", "expand a parent to see its whole subtree");
  assertEq([...collapsedReplies(blocks, true, false)].join(), "h1,h4", "OP reply under hidden parent is a root");
  assertEq([...collapsedReplies(blocks, false, true)].join(), "h2,h4", "collapse nested replies only");
  const folded = projectThread(blocks, { collapsed: new Set(["h1"]) });
  assertEq(folded.hidden.get("h1"), 1, "only nested replies count");
  assertEq(folded.fallback.get("p2"), "h1", "hidden body returns to parent");
  const filtered = projectThread(blocks, { opOnly: true, collapsed: new Set(["h1"]) });
  assertEq(filtered.visible.map(b => b.id).join(), "p0,h1,h4,p4", "filtered sibling still ends a branch");
  assertEq(filtered.hidden.get("h1"), 0, "do not count invisible non-OP replies");
  assert(!renderBlocksHtml([blocks[0]]).includes("thread-controls"), "ordinary articles have no thread UI");
  const src = "https://example.invalid/image?a=1&b=2";
  const images = [
    { id: "r", kind: { type: "paragraph", runs: [{ image: src, text: '"><script>' }] } },
    { id: "t", kind: { type: "table", rows: [{ cells: [{ runs: [{ text: "Frame" }], images: [{ src: src + "2", alt: "Bridge" }] }] }] } },
  ];
  const rich = renderBlocksHtml(images, { readingMode: "translation", segments: { "t#r0c0": "画面" }, pageUrl: "https://source.example" });
  assert(rich.includes("inline-image") && rich.includes("cell-image") && rich.includes("画面"), "translated cells keep images");
  assert(!rich.includes("<script>") && rich.includes("&amp;r=https"), "escape alternate text and proxy against the page");
  assertEq(extractBundleImageUrls({ document: { blocks: images } }).length, 2, "inline and table media are cached");
  const local = applyOpToBundle({ item: { id: "a" } }, { itemId: "a", type: "progress", payload: { block_id: "h4", offset: 0 } });
  assertEq(local.browserPosition.block_id, "h4", "browser keeps its last position");
  const reset = applyOpToBundle(local, { itemId: "a", type: "mark", mark: "unread" });
  assert(!reset.browserPosition, "starting over removes local return point");
}

if (typeof print === "function") print("web_modules.test.mjs: all assertions passed");
