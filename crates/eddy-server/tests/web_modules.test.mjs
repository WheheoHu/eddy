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
  AI_LANGUAGE_OTHER,
  AI_LANGUAGE_PRESETS,
  PAGE_MARGIN_META,
  PAGE_MARGIN_PRESETS,
  aiLanguageSelection,
  aiRuleScopes,
  itemReadingState,
  pdfPosition,
  pdfTextPosition,
  readingMarks,
  lightboxSwipe,
  lightboxTransform,
  newArticleCount,
  normalizePageMargin,
  orderedCollection,
  readerAppearance,
  readerNeighbors,
  refreshCollectionOrder,
  resolveAiLanguage,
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
  queryCachedItems,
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

{
  for (const appearance of ["app", "light", "dark", "comfort"]) {
    assertEq(readerAppearance(appearance), appearance, "reader appearance");
  }
  assertEq(readerAppearance("unknown"), "app", "invalid saved appearance follows app");

  const bounds = { width: 400, height: 600, imageWidth: 400, imageHeight: 300 };
  const fit = { scale: 1, x: 0, y: 0 };
  const zoom = lightboxTransform(fit, 2, bounds, { x: 80, y: 30 });
  assertEq(zoom.x, -80, "zoom stays under cursor");
  assertEq(zoom.y, 0, "no vertical pan until taller than viewport");
  const pinch = lightboxTransform(zoom, 4, bounds, { x: 20, y: 0 }, { x: 40, y: 60 });
  assertEq(pinch.x, -160, "pinch follows moving midpoint");
  assertEq(pinch.y, 60, "vertical pinch pan");
  const edge = lightboxTransform({ scale: 3, x: -2000, y: 2000 }, 10, bounds);
  assertEq(edge.scale, 5, "maximum zoom");
  assertEq(edge.x, -800, "pan clamps to right edge");
  assertEq(edge.y, 450, "pan clamps to top edge");
  assertEq(JSON.stringify(lightboxTransform(edge, 0.5, bounds)), JSON.stringify(fit), "reset recenters");
  assertEq(lightboxSwipe(0, 89, 500), null, "short pull springs back");
  assertEq(lightboxSwipe(25, 90, 500), "dismiss", "downward pull");
  assertEq(lightboxSwipe(0, 39, 58), "dismiss", "quick downward flick");
  assertEq(lightboxSwipe(0, -120, 70), null, "upward swipe ignored");
  assertEq(lightboxSwipe(4, 20, 15), null, "small tap drift ignored");
  assertEq(lightboxSwipe(-150, 100, 300), "next", "horizontal dominates downward");
  assertEq(lightboxSwipe(68, 10, 200), "previous", "right swipe");
}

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

// Reading state, including pre-v5 browser caches and book aggregates.
{
  const all = { type: "smart", smart: "all" };
  const continuing = { type: "smart", smart: "continue" };
  const rows = [
    { id: "fresh", reading_state: "unread", read: true, last_read_at: 8 },
    { id: "started", reading_state: "reading", progress: 0.001, last_read_at: 6 },
    { id: "done", reading_state: "read", progress: 1, last_read_at: 9 },
    { id: "old", progress: 0, last_read_at: 5 },
    { id: "partial", progress: 0.5, read: true, starred: true, last_read_at: 7 },
    { id: "finished", progress: 0.6, finished: true },
    { id: "marked", read: true },
  ];
  const ids = list => list.map(i => i.id).join();
  assertEq(ids(queryCachedItems(rows, all, "unread")), "fresh,old", "only unstarted");
  assertEq(ids(queryCachedItems(rows, all, "reading")), "started,partial", "small progress and old cache");
  assertEq(ids(queryCachedItems(rows, all, "starred")), "partial", "stars");
  assertEq(ids(queryCachedItems(rows, all, "all")), ids(rows), "no filter");
  assertEq(ids(queryCachedItems(rows, continuing, "starred")), "partial,started", "continue by recency");
  assertEq(ids(queryCachedItems(rows, continuing, "all", [], new Set(["done"]))),
    "done,partial,started", "keep current finish");
  assertEq(selectionKey(all, "reading"), "smart:all|reading", "reading has a distinct cache");
  assertEq(itemReadingState({ chapters: 3, finished: 1, progress: 1 / 3 }), "reading", "book in progress");
  assertEq(itemReadingState({ chapters: 3, finished: 3 }), "read", "book finished");
  assertEq(readingMarks(rows[0]).join(), "read", "unread menu");
  assertEq(readingMarks(rows[1]).join(), "read,unread", "reading menu and shortcut");
  assertEq(readingMarks(rows[2]).join(), "unread", "read menu overrides legacy flag");
  const mark = mark => ({ type: "mark", itemId: "a", mark });
  const scroll = progression => ({ type: "progress", itemId: "a", payload: { progression, block_id: "x" } });
  const start = { id: "a", reading_state: "unread", progress: 0 };
  const partial = applyOpToItem(start, scroll(0.001));
  assertEq(partial.reading_state, "reading", "any movement");
  assert(!partial.finished && !partial.read, "partial is not read");
  assertEq(applyOpToItem(partial, mark("opened")).reading_state, "reading", "legacy open ignored");
  assertEq(applyOpToItem(partial, scroll(0.979)).reading_state, "reading", "below finish");
  for (const finish of [mark("read"), scroll(0.98), scroll(1)]) {
    const done = applyOpToItem(partial, finish);
    assertEq(done.reading_state, "read", "finish");
    assert(done.finished && done.read && done.progress === 1, "complete projection");
    const review = applyOpToItem(done, scroll(0.2));
    assert(review.progress === 1 && review.finished && review.read, "review preserves completion");
    const reset = applyOpToItem(review, mark("unread"));
    assertEq(reset.reading_state, "unread", "reset");
    assert(!reset.finished && !reset.read && reset.progress === 0 && reset.last_read_at === null, "reset projection");
  }
  assertEq(coalesceQueueOp([scroll(1)], scroll(0.3)).length, 2, "review replays finish first");
  const doc = { pages: ["a", "b", "b"], blocks: [{ id: "a" }, { id: "b" }] };
  assert(pdfPosition({ pages: ["a"] }, 0).at_end, "one-page PDF");
  assertEq(pdfTextPosition(doc, "a", false).page, 0, "PDF first page");
  assertEq(pdfTextPosition(doc, "a", true).page, 2, "PDF end visible");
  assert(pdfTextPosition(doc, "b", false).at_end, "last page after blank page");
  assertEq(pdfPosition(doc, 3), null, "no invalid pages");
}

// 10. Offline helpers, queue coalescing, state restore, series follow & offline search
{
  assertEq(isNetworkError({httpStatus: 503}), true, "a stale tab preserves writes");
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
  assertEq(q.at(-1).payload.block_id, "b4", "latest progress block");
  assertEq(q.at(-1).payload.force, true, "force preserved across coalesced progress");
  q = coalesceQueueOp(q, { type: "mark", itemId: "a", mark: "unread" });
  assertEq(q.length, 2, "reset discards superseded progress");
  assertEq(q[0].mark, "star", "star op retained");
  assertEq(q[1].mark, "unread", "unread supersedes read");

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
    listFilter: "reading",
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
  assertEq(parsed.listFilter, "reading", "restored filter");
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
    { id: "f", kind: { type: "image", src: src + "1", alt: "Photo" } },
    { id: "r", kind: { type: "paragraph", runs: [{ image: src, text: '"><script>' }] } },
    { id: "t", kind: { type: "table", rows: [{ cells: [{ runs: [{ text: "Frame" }], images: [{ src: src + "2", alt: "Bridge" }] }] }] } },
  ];
  const rich = renderBlocksHtml(images, { readingMode: "translation", segments: { "t#r0c0": "画面" }, pageUrl: "https://source.example" });
  assert(rich.includes("inline-image") && rich.includes("cell-image") && rich.includes("画面"), "translated cells keep images");
  assert(!rich.includes("<script>") && rich.includes("&amp;r=https"), "escape alternate text and proxy against the page");
  assertEq((rich.match(/decoding="async"/g) || []).length, 3, "block, inline and table images decode asynchronously");
  assertEq(extractBundleImageUrls({ document: { blocks: images } }).length, 3, "block, inline and table media are cached");
  const local = applyOpToBundle({ item: { id: "a" } }, { itemId: "a", type: "progress", payload: { block_id: "h4", offset: 0 } });
  assertEq(local.browserPosition.block_id, "h4", "browser keeps its last position");
  const reset = applyOpToBundle(local, { itemId: "a", type: "mark", mark: "unread" });
  assert(!reset.browserPosition, "starting over removes local return point");
}

if (typeof print === "function") print("web_modules.test.mjs: all assertions passed");

// The Rust suite also loads these modules in JavaScriptCore. Run the
// transaction, network and browser integration fixtures in Node.
if (typeof process !== "undefined" && process.versions?.node) {
  const { test } = await import("node:test");
  const assert = (await import("node:assert/strict")).default;
  const { readFile } = await import("node:fs/promises");
  const offline = await import("../assets/web/offline.mjs");
  const { LiveSocket, streamItemTranslation } = await import("../assets/web/api.mjs");
  const { externalUrl } = await import("../assets/web/doc-render.mjs");

  test("page margins specify the narrow and wide padding and readable measure", () => {
    assert.deepEqual(PAGE_MARGIN_PRESETS, ["compact", "standard", "wide", "extraWide"]);
    assert.deepEqual(PAGE_MARGIN_META, {
      compact: { label: "Compact", narrowPadding: 12, wideMinPadding: 20, maxWidth: 900 },
      standard: { label: "Standard", narrowPadding: 20, wideMinPadding: 28, maxWidth: 760 },
      wide: { label: "Wide", narrowPadding: 32, wideMinPadding: 40, maxWidth: 660 },
      extraWide: { label: "Extra Wide", narrowPadding: 44, wideMinPadding: 56, maxWidth: 560 },
    });
  });

  test("page margins migrate legacy slider values only if no valid preset exists", () => {
    for (const preset of PAGE_MARGIN_PRESETS) assert.equal(normalizePageMargin(preset, 540), preset);
    for (const width of [null, undefined, NaN, Infinity, "880"]) {
      assert.equal(normalizePageMargin("invalid", width), "standard");
    }
    for (const [start, end, expected] of [
      [540, 609, "extraWide"], [610, 709, "wide"], [710, 829, "standard"], [830, 880, "compact"],
    ]) {
      for (let width = start; width <= end; width++) assert.equal(normalizePageMargin(null, width), expected);
    }
  });

  test("server languages round-trip presets and custom text without sending the Other marker", () => {
    assert.equal(AI_LANGUAGE_OTHER, "__other__");
    assert.deepEqual(AI_LANGUAGE_PRESETS, ["简体中文", "繁體中文", "English", "日本語", "한국어", "Français", "Deutsch", "Español"]);
    for (const language of AI_LANGUAGE_PRESETS) {
      assert.deepEqual(aiLanguageSelection(language), { select: language, custom: "" });
      assert.equal(resolveAiLanguage(language, "ignored"), language);
    }
    assert.deepEqual(aiLanguageSelection("  Português "), { select: AI_LANGUAGE_OTHER, custom: "Português" });
    assert.deepEqual(aiLanguageSelection(""), { select: "简体中文", custom: "" });
    assert.equal(resolveAiLanguage(AI_LANGUAGE_OTHER, "  Português "), "Português");
    assert.equal(resolveAiLanguage(AI_LANGUAGE_OTHER, " ", "Deutsch"), "Deutsch");
    assert.equal(resolveAiLanguage(AI_LANGUAGE_OTHER, ""), "简体中文");
    assert.equal(resolveAiLanguage(AI_LANGUAGE_OTHER, " __other__ ", AI_LANGUAGE_OTHER), "简体中文");
  });

  test("rule scopes combine loaded folders and subscriptions and retain missing scopes", () => {
    const feeds = [{ id: "f/1", title: "Article <1>", folder: "Tech" }, { id: "2", title: "Art", folder: "Art" }];
    const folders = [{ name: "Tech" }, { name: "Other" }];
    const scopes = aiRuleScopes(feeds, folders, { type: "all" });
    assert.deepEqual(scopes.map(choice => choice.scope), [
      { type: "all" }, { type: "category", name: "Tech" }, { type: "category", name: "Other" },
      { type: "category", name: "Art" }, { type: "source", id: "f/1" }, { type: "source", id: "2" },
    ]);
    for (const scope of [{ type: "source", id: "deleted" }, { type: "category", name: "Saved: \"A\"" }]) {
      assert.deepEqual(aiRuleScopes([], [], scope)[1].scope, scope);
    }
  });

  test("only a stale-tab 503 offers refresh and 426 keeps its incompatibility message", async t => {
    const { rpc } = await import("../assets/web/api.mjs");
    const previous = globalThis.window;
    globalThis.window = new EventTarget();
    t.after(() => { globalThis.window = previous; });
    let prompts = 0;
    window.addEventListener("eddy:stale-tab", () => prompts++);
    for (const [status, error] of [[426, "Update this client."], [503, "Offline"], [503, "Upgrade pending. Refresh Eddy."]]) {
      t.mock.method(globalThis, "fetch", async () => Response.json({ error }, { status }));
      await assert.rejects(rpc("feeds"), { httpStatus: status, message: error });
      assert.equal(prompts, error.startsWith("Upgrade pending") ? 1 : 0);
    }
  });

  // Minimal IDB double. Transactions serialize, read cloned values, allow
  // callbacks to issue more requests, and publish writes only on commit.
  function database() {
    const stores = { readers: new Map(), lists: new Map(), kv: new Map(), queue: new Map() };
    const history = [];
    let tail = Promise.resolve();
    let seq = 0;
    const db = {
      history, stores,
      open() {
        const req = { result: db };
        queueMicrotask(() => req.onsuccess());
        return req;
      },
      close() {},
      transaction(names, mode = "readonly") {
        names = [names].flat();
        history.push({ names, mode });
        let active, aborted = false;
        const work = [];
        function request(fn, write = false) {
          if (write) assert.equal(mode, "readwrite");
          const req = { onsuccess: null };
          work.push(() => {
            req.result = structuredClone(fn());
            req.onsuccess?.();
          });
          return req;
        }
        const tx = {
          abort() { aborted = true; },
          objectStore(name) {
            assert(names.includes(name));
            const put = row => request(() => {
              const key = row.id ?? row.key ?? row.seq ?? ++seq;
              if (name === "queue") row.seq = key;
              active[name].set(key, structuredClone(row));
              return key;
            }, true);
            return {
              get: key => request(() => active[name].get(key)),
              getAll: () => request(() => Array.from(active[name].values())),
              add: put, put,
              delete: key => request(() => active[name].delete(key), true),
              clear: () => request(() => active[name].clear(), true),
            };
          },
        };
        tail = tail.then(() => {
          active = structuredClone(stores);
          while (work.length && !aborted) work.shift()();
          if (db.failCommit && mode === "readwrite") {
            tx.error = new DOMException("Storage full", "QuotaExceededError");
            db.failCommit = false;
            aborted = true;
          }
          if (aborted) tx.onabort();
          else {
            Object.assign(stores, active);
            tx.oncomplete?.();
          }
        });
        return tx;
      },
    };
    return db;
  }

  const db = globalThis.indexedDB = database();
  globalThis.localStorage = {
    getItem(key) { return this[key] ?? null; },
    setItem(key, val) { this[key] = val; },
    removeItem(key) { delete this[key]; },
  };
  const nav = { onLine: true, userAgent: "Node" };
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: nav });
  const bundle = (id = "a", version = "v1") => ({
    item: { id, read: true, progress: 0.5, last_read_at: 100 },
    content_hash: version, origin: "feed", document: { blocks: [] },
  });
  const mark = (itemId, mark = "star") => ({ itemId, type: "mark", mark });
  const progress = (offset = 0) => offline.progressOp(bundle(), { block_id: "p", offset }, true, 0.3, 200);
  function deferred() {
    let resolve;
    const promise = new Promise(done => { resolve = done; });
    return { resolve, promise };
  }

  test("enqueue and flush preserve other tabs' edits and same-item replacements", async () => {
    await Promise.all([offline.enqueueOfflineOp(progress()), offline.enqueueOfflineOp(mark("b"))]);
    const [first, second] = await offline.loadOfflineQueue();
    assert.notEqual(first.seq, second.seq);
    const entered = deferred(), release = deferred();
    const flush = offline.flushOfflineQueue(async op => {
      if (op.seq === first.seq) {
        entered.resolve();
        await release.promise;
      }
    });
    await entered.promise;
    await Promise.all([offline.enqueueOfflineOp(progress(42)), offline.enqueueOfflineOp(mark("c"))]);
    release.resolve();
    assert.equal((await flush).synced, 2);
    const remaining = await offline.loadOfflineQueue();
    assert.deepEqual(remaining.map(op => op.itemId), ["a", "c"]);
    assert.notEqual(remaining[0].seq, first.seq);
    assert.equal(remaining[0].payload.offset, 42);
    assert.equal(remaining[0].payload.content_hash, "v1");
    assert.equal(remaining[0].payload.client_timestamp, 200);
    const sent = [];
    const run = () => offline.flushOfflineQueue(op => sent.push(op.seq));
    await Promise.all([run(), run()]);
    assert.deepEqual(sent, remaining.map(op => op.seq));
  });

  test("two independent tabs take the same Web Lock before reading the queue", async () => {
    let tail = Promise.resolve();
    const locks = [];
    nav.locks = { request(name, fn) {
      locks.push(name);
      return tail = tail.then(fn);
    } };
    const other = await import("../assets/web/offline.mjs?tab");
    await offline.enqueueOfflineOp(mark("a"));
    let sent = 0;
    const send = () => ++sent;
    await Promise.all([offline.flushOfflineQueue(send), other.flushOfflineQueue(send)]);
    assert.equal(sent, 1);
    assert.deepEqual(locks, ["eddy.web.flush", "eddy.web.flush"]);
    delete nav.locks;
  });

  test("retryable and unknown failures keep FIFO order and persist exponential backoff", async t => {
    let now = 1000;
    t.mock.method(Date, "now", () => now);
    for (const httpStatus of [0, 408, 429, 500, 502, 503, 504, 409]) {
      if (httpStatus !== 409) assert(isNetworkError({ httpStatus }));
      await offline.enqueueOfflineOp(mark("head"));
      await offline.enqueueOfflineOp(mark("tail"));
      let calls = 0;
      const fail = op => {
        assert.equal(op.itemId, "head");
        calls++;
        throw Object.assign(new Error(), { httpStatus });
      };
      for (const delay of [1000, 2000, 4000]) {
        const result = await offline.flushOfflineQueue(fail);
        assert.equal(result.retryAt, now + delay);
        assert.equal(result.pending, 2);
        await offline.flushOfflineQueue(fail);
        now += delay;
      }
      assert.equal(calls, 3);
      const dropped = [];
      const done = await offline.flushOfflineQueue(op => {
        if (op.itemId === "head") throw Object.assign(new Error(), { httpStatus: 404 });
      }, op => dropped.push(op.itemId));
      assert.deepEqual(dropped, ["head"]);
      assert.equal(done.synced, 1);
      assert.equal(done.pending, 0);
    }
  });

  test("reader mutations touch live records, survive races and reject failed commits", async () => {
    await offline.saveListCache("all", [bundle().item], 1);
    const row = await offline.saveReaderCache("a", bundle(), { pinned: true });
    db.history.length = 0;
    await Promise.all([
      offline.loadReaderCache("a"),
      offline.applyOpAcrossCaches(progress(33)),
      offline.saveReaderCache("a", { ...bundle(), summary: "new" }, { field: "summary" }),
      offline.saveReaderCache("a", bundle(), { metadataOnly: true, pinned: false }),
    ]);
    assert.equal(db.history.length, 4);
    assert(db.history.every(tx => tx.mode === "readwrite" && tx.names.includes("readers")));
    assert(db.history.some(tx => tx.names.includes("lists")));
    const latest = await offline.saveReaderCache("a", bundle(), { expectedRevision: row.revision });
    assert.equal(latest.pinned, false);
    assert.equal(latest.bundle.summary, "new");
    assert.equal(latest.bundle.resume.offset, 33);
    assert.equal((await offline.loadListCache("all")).items[0].progress, 0.3);
    await offline.saveReaderCache("a", bundle("a", "v2"), { pinned: true });
    await offline.applyOpAcrossCaches(progress());
    const changed = await offline.loadReaderCache("a");
    assert.equal(changed.bundle.content_hash, "v2");
    assert.equal(changed.bundle.resume, undefined);
    assert(changed.pinned);
    await Promise.all([offline.loadReaderCache("a"), offline.deleteReaderCache("a"), offline.applyOpAcrossCaches(mark("a"))]);
    await offline.saveReaderCache("a", bundle(), { expectedRevision: changed.revision });
    assert.equal(await offline.loadReaderCache("a"), null);
    db.failCommit = true;
    await assert.rejects(offline.saveReaderCache("a", bundle()), { name: "QuotaExceededError" });
    assert.equal(await offline.loadReaderCache("a"), null);
    db.failCommit = true;
    await assert.rejects(offline.enqueueOfflineOp(mark("a")), { name: "QuotaExceededError" });
    assert.deepEqual(await offline.loadOfflineQueue(), []);
  });

  test("eviction selects victims under the save transaction and skips a concurrent pin", async () => {
    for (let i = 0; i < offline.MAX_UNPINNED_READERS; i++) {
      const id = String(i);
      db.stores.readers.set(id, { id, bundle: bundle(id), lastAccessedAt: i });
    }
    db.history.length = 0;
    await Promise.all([
      offline.saveReaderCache("0", bundle("0"), { pinned: true }),
      offline.saveReaderCache("a", bundle()),
      offline.saveReaderCache("b", bundle("b")),
    ]);
    assert.equal(db.history.length, 3);
    assert.equal(db.stores.readers.size, offline.MAX_UNPINNED_READERS + 1);
    assert(db.stores.readers.get("0").pinned);
    assert(!db.stores.readers.has("1"));
    await offline.clearAllPrivateData();
  });

  test("remote reset removes stale local resume, browser position and last_read_at", () => {
    const stale = applyOpToBundle(bundle(), progress(34));
    const reset = applyOpToBundle(bundle(), mark("a", "unread"));
    const merged = offline.mergeCachedResume(reset, stale);
    assert.equal(merged.resume, null);
    assert.equal(merged.item.last_read_at, null);
    assert(!merged.browserPosition);
  });

  test("translation stream attaches HTTP status and preserves in-stream errors", async t => {
    for (const status of [401, 429, 502]) {
      t.mock.method(globalThis, "fetch", async () => Response.json({ error: "failed" }, { status }));
      await assert.rejects(streamItemTranslation("a"), { httpStatus: status });
    }
    t.mock.method(globalThis, "fetch", async () => new Response('{"type":"error","error":"bad batch"}\n'));
    await assert.rejects(streamItemTranslation("a"), { message: "bad batch" });
  });

  test("Web AI sends the displayed version and scopes even a pre-header stop to the same request", async t => {
    const { translationRun, summarizeItem } = await import("../assets/web/api.mjs");
    const response = deferred();
    const calls = [];
    t.mock.method(globalThis, "fetch", async (url, options) => {
      calls.push([url, JSON.parse(options.body)]);
      if (url.endsWith("/translate")) return response.promise;
      return Response.json({});
    });
    const run = translationRun("article", "edition");
    const stream = streamItemTranslation("article", run);
    run.stop();
    assert.equal(calls.length, 1);
    response.resolve(new Response('{"type":"error","provider_changed":true,"error":"new model"}\n'));
    await assert.rejects(stream, { providerChanged: true });
    assert.equal(calls[0][1].content_hash, "edition");
    assert(calls[0][1].request_id);
    assert.deepEqual(calls[1], ["/api/items/article/translate/cancel", {
      content_hash: "edition", request_id: calls[0][1].request_id,
    }]);
    await summarizeItem("article", "edition");
    assert.equal(calls[2][1].content_hash, "edition");
    assert.notEqual(calls[0][1].request_id, calls[2][1].request_id);
  });

  test("first websocket frame catches writes after the initial session cursor", () => {
    globalThis.location = { protocol: "https:", host: "example.org" };
    globalThis.WebSocket = class {
      addEventListener(type, fn) { this[type] = fn; }
      close() {}
    };
    const seen = [];
    const socket = new LiveSocket({ initialCursor: 5, onCursor: cursor => seen.push(cursor) });
    socket.start();
    for (const cursor of [6, 6, 7]) socket.ws.message({ data: JSON.stringify({ cursor }) });
    socket.stop();
    assert.deepEqual(seen, [6, 7]);
  });

  test("external originals require absolute HTTP(S) URLs", () => {
    for (const value of ["javascript:alert(1)", "data:text/html,x", "file:///x", "mailto:a@b", "//example.org", "#test"]) {
      assert.equal(externalUrl(value), null);
    }
    for (const protocol of ["http", "https"]) {
      const value = protocol + "://example.org/x";
      assert.equal(externalUrl(value), value);
    }
  });

  test("offline translations strip only unambiguous source echoes", () => {
    const render = text => renderBlocksHtml([{ id: "p", kind: { type: "paragraph", runs: [{ text: "Hello" }] } }],
      { readingMode: "bilingual", segments: { p: text } });
    for (const echo of ["Hello\n你好", "Original: Hello\nTranslation: 你好", "译文：你好\n原文：Hello", "Hello\r\n你好"]) {
      assert.equal(render(echo), render("你好"));
    }
    assert(render("Hello is a word").includes("Hello is a word"));
  });

  // Load the production event handlers without booting the whole page.
  const web = new URL("../assets/web/", import.meta.url);
  const source = (await readFile(new URL("app.mjs", web), "utf8"))
    .replaceAll('from "./', 'from "' + web.href)
    .replace(/\nboot\(\);\s*$/, "\nexport { state, markItemState, flushProgress, signOut, restoreSession, retryLogout, loadList, applyReaderAI, prefetchSingleItem, populateAiForm, saveAiModal, applyPrefs, checkInitialProgress, recordProgress, readingMenuItems, markCollectionEntry, refreshUpdatedApp, setRemoteResume, showResumeBanner, dismissResumeBanner };");
  const app = await import("data:text/javascript;base64," + Buffer.from(source).toString("base64"));
  const elements = new Map();
  function element(id) {
    if (!elements.has(id)) elements.set(id, {
      id, style: {}, dataset: {}, children: [], value: "",
      scrollHeight: 100, clientHeight: 50, scrollTop: 50,
      classList: { toggle() {}, add() {}, remove() {}, contains: () => false },
      getBoundingClientRect: () => ({ top: 0, bottom: 100 }),
      focus() {}, removeAttribute() {}, replaceChildren() {}, querySelector: () => null, matches: () => false,
      get lastElementChild() { return { remove: () => this.children.pop() }; },
      querySelectorAll: () => id === "doc-body" ? [element("p")] : [],
      insertAdjacentHTML(_, html) {
        for (const match of html.matchAll(/data-(?:item-id|coll-entry)="([^"]+)"|<div class="list-group-heading/g)) {
          this.children.push(element(match[1] || "heading"));
        }
      },
    });
    return elements.get(id);
  }
  globalThis.document = { getElementById: element };
  element("p").dataset.blockId = "p";
  const session = { device_id: "browser", server_id: "server" };
  const { state } = app;

  test("applying a margin updates both padding variables and the article width", t => {
    const previous = state.prefs.pageMargin;
    const css = new Map();
    element("reader-pane").style.setProperty = () => {};
    element("reader-col").style.setProperty = (key, value) => css.set(key, value);
    t.after(() => {
      state.prefs.pageMargin = previous;
      app.applyPrefs();
    });
    for (const name of PAGE_MARGIN_PRESETS) {
      state.prefs.pageMargin = name;
      app.applyPrefs();
      const meta = PAGE_MARGIN_META[name];
      assert.equal(css.get("--reader-width"), meta.maxWidth + "px");
      assert.equal(css.get("--reader-pad-narrow"), meta.narrowPadding + "px");
      assert.equal(css.get("--reader-pad-wide"), meta.wideMinPadding + "px");
      assert.equal(localStorage.getItem("eddy.web.pageMargin"), name);
    }
  });

  test("AI save submits both roles and explicit nullable caps without local-only fields", async t => {
    const original = state.aiTab;
    t.after(() => { state.aiTab = original; });
    const posts = [];
    t.mock.method(globalThis, "fetch", async (url, options) => {
      posts.push([url, options.method, JSON.parse(options.body)]);
      return Response.json({ error: "Keep draft open" }, { status: 400 });
    });
    state.aiTab = "ai";
    app.populateAiForm({
      settings: {
        target_language: "Norsk", summary_language: "Deutsch",
        local_translation_enabled: true, local_summary_enabled: false,
        translation_daily_limit: 0, summary_daily_limit: null, rules: [],
      },
      translation_usage_today: 7, summary_usage_today: 5,
    });
    assert.equal(element("ai-tr-usage").textContent, "Used today: 7 / 0");
    assert.equal(element("ai-tr-limit-fields").hidden, false);
    assert.equal(element("ai-sum-limit-fields").hidden, true);
    assert.equal(element("ai-sum-limit").value, "100");
    assert.equal(element("ai-tr-custom").hidden, false);
    assert.equal(element("ai-sum-custom").hidden, true);
    element("ai-tr-limit").valueAsNumber = 0;
    await app.saveAiModal({ preventDefault() {} });
    assert.deepEqual(posts, [["/api/ai/settings", "POST", {
      translation_provider: null, target_language: "Norsk", glossary: "", sync_translations: true,
      summary_provider: null, summary_language: "Deutsch", sync_summaries: true,
      translation_key: null, summary_key: null, share_translation_key: false,
      translation_daily_limit: 0, summary_daily_limit: null, rules: [],
    }]]);
  });

  test("matching AI endpoints never imply sharing keys or concurrency", () => {
    const provider = { protocol: "open_ai", base_url: "https://example.org", model: "model" };
    const settings = {
      translation_provider: { ...provider, max_concurrency: 2 },
      summary_provider: { ...provider, max_concurrency: 5 },
    };
    for (const share of [undefined, true, false]) {
      app.populateAiForm({ settings, share_translation_key: share });
      assert.equal(element("ai-share-provider").checked, share === true);
      assert.equal(element("ai-sum-conc").value, "5");
    }
  });

  async function mediaFixture(t) {
    const previous = globalThis.location;
    const saved = new Set();
    globalThis.location = new URL("https://example.org/");
    const cache = {
      match: async url => saved.has(url),
      put: async url => saved.add(url),
    };
    globalThis.caches = { open: async () => cache };
    t.after(() => {
      globalThis.location = previous;
      delete globalThis.caches;
    });
    await offline.saveSessionCache(session);
    return { saved, cache };
  }

  test("a controlled tab offers refresh and preserves queued work through reload", async t => {
    const { createPwaController } = await import("../assets/web/pwa.mjs");
    let changed;
    let updates = 0;
    let reloads = 0;
    const previous = globalThis.location;
    globalThis.window = { addEventListener() {} };
    globalThis.location = { reload() { reloads++; } };
    nav.serviceWorker = {
      controller: null, register: async () => ({ update: async () => {} }),
      addEventListener(type, callback) { if (type === "controllerchange") changed = callback; },
    };
    t.after(() => {
      delete nav.serviceWorker;
      delete globalThis.window;
      globalThis.location = previous;
      state.session = null;
    });
    createPwaController({ onUpdate: () => updates++ }).init();
    nav.serviceWorker.controller = {};
    changed();
    assert.equal(updates, 0);
    state.session = session;
    await offline.enqueueOfflineOp(mark("pending"));
    changed();
    assert.equal(updates, 1);
    assert.equal(reloads, 0);
    await app.refreshUpdatedApp();
    assert.equal(reloads, 1);
    assert.equal((await offline.loadOfflineQueue())[0].itemId, "pending");
    await offline.flushOfflineQueue(() => {});
  });

  test("opening a long article at zero queues nothing, short articles finish without scrolling", async t => {
    const scroller = element("reader-scroll");
    const prevFrame = globalThis.requestAnimationFrame;
    globalThis.requestAnimationFrame = callback => callback();
    t.after(() => {
      globalThis.requestAnimationFrame = prevFrame;
      state.isOffline = false;
      state.pendingOpsCount = 0;
      state.session = null;
      state.reader = null;
      state.items = [];
      scroller.scrollTop = 50;
      element("doc-body").getBoundingClientRect = () => ({ top: 0, bottom: 100 });
      element("doc-body").querySelectorAll = () => [element("p")];
    });
    state.session = session;
    state.activeItemId = "feed";
    state.reader = bundle("feed");
    state.reader.document.blocks = [{ id: "p" }];
    Object.assign(state.reader.item, { kind: "feed", reading_state: "unread", read: false, finished: false, progress: 0 });
    state.items = [{ ...state.reader.item }];
    state.isOffline = true;
    nav.onLine = false;
    t.after(() => { nav.onLine = true; clearTimeout(state.retryTimer); });
    element("doc-body").querySelectorAll = query => query === "img" ? [] : [element("p")];
    scroller.scrollTop = 0;
    element("doc-body").getBoundingClientRect = () => ({ bottom: 800 });
    app.checkInitialProgress();
    await app.flushProgress(true);
    assert.deepEqual(await offline.loadOfflineQueue(), []);
    assert.equal(state.reader.item.reading_state, "unread");
    Object.assign(state.reader.item, { reading_state: "reading", progress: 0.3 });
    await app.flushProgress(true);
    assert.equal(state.reader.item.progress, 0.3, "switching without moving preserves a missing locator");
    assert.deepEqual(await offline.loadOfflineQueue(), []);
    Object.assign(state.reader.item, { reading_state: "unread", progress: 0 });
    element("doc-body").getBoundingClientRect = () => ({ bottom: 90 });
    app.checkInitialProgress();
    const [op] = await offline.loadOfflineQueue();
    assert.equal(op.payload.at_end, true);
    assert.equal(state.reader.item.reading_state, "read");
    assert.equal(state.items[0].progress, 1);
    assert.equal(element("btn-read").title, "Mark as unread (m)");
    await offline.flushOfflineQueue(() => {});
  });

  test("a single-page PDF and the last page report page locators even offline", async t => {
    const before = { ...state };
    const frame = globalThis.requestAnimationFrame;
    globalThis.requestAnimationFrame = callback => callback();
    nav.onLine = false;
    t.after(() => {
      Object.assign(state, before);
      globalThis.requestAnimationFrame = frame;
      nav.onLine = true;
    });
    for (const count of [1, 3]) {
      const item = { id: "paper", format: "pdf", reading_state: "unread", progress: 0 };
      const document = { pages: Array.from({ length: count }, (_, i) => "p" + i) };
      Object.assign(state, { session, reader: { item, document }, items: [{ ...item }],
        activeItemId: "paper", isOffline: true, pdfMode: "pdf" });
      app.checkInitialProgress();
      if (count > 1) {
        assert.deepEqual(await offline.loadOfflineQueue(), []);
        await app.recordProgress(pdfPosition(document, 1), true);
        assert.equal(state.reader.item.reading_state, "reading");
        assert.equal(state.reader.item.progress, 1 / count);
        await app.recordProgress(pdfPosition(document, count - 1), true);
      }
      const [op] = await offline.loadOfflineQueue();
      assert.equal(op.payload.page_count, count);
      assert.equal(op.payload.page, count - 1);
      assert.equal(state.reader.resume.page, count - 1);
      assert.equal(state.reader.item.reading_state, "read");
      assert.equal(state.items[0].progress, 1);
      await offline.flushOfflineQueue(() => {});
    }
  });

  test("the reader, list, counters and cache reconcile optimistic progress with the server locator", async t => {
    const before = { ...state };
    t.after(() => Object.assign(state, before));
    const item = { id: "progress", feed_id: "f", reading_state: "unread", progress: 0 };
    Object.assign(state, { session, activeItemId: item.id, reader: { item }, items: [{ ...item }],
      feeds: [{ id: "f", title: "Feed", unread: 1 }], continueCount: 0, isOffline: false });
    await offline.saveListCache("progress", [item], 1);
    const response = deferred();
    t.mock.method(globalThis, "fetch", () => response.promise);
    const write = app.recordProgress({ block_id: "p", offset: 4, at_end: false }, true);
    assert.equal(state.reader.item.reading_state, "read", "scroll estimate reaches 100%");
    assert.equal(state.items[0].progress, 1);
    assert.equal(state.feeds[0].unread, 0);
    response.resolve(Response.json({ reading_state: "reading", progress: 0.65, read: false, finished: false }));
    await write;
    assert.equal(state.reader.item.reading_state, "reading");
    assert.equal(state.continueCount, 1);
    assert.equal(state.feeds[0].unread, 0);
    assert.equal(state.items[0].progress, 0.65);
    assert.equal((await offline.loadListCache("progress")).items[0].progress, 0.65);
  });

  test("prefetch prepares only missing chapters and never pins an upgrade placeholder", async t => {
    const calls = [];
    let blocked = true;
    t.mock.method(globalThis, "fetch", async (url, options) => {
      calls.push([url, options.method]);
      if (url.endsWith("/prepare")) {
        assert.equal(options.headers["x-eddy-web"], "5");
        if (blocked) return Response.json({}, { status: 503 });
        return Response.json(bundle("chapter"));
      }
      return Response.json({ needs_prepare: true, document: null });
    });
    await assert.rejects(app.prefetchSingleItem("chapter", { pinned: true }), { httpStatus: 503 });
    assert(!state.cachedReaderIds.has("chapter"));
    assert(!(await offline.loadReaderCache("chapter")));
    blocked = false;
    await app.prefetchSingleItem("chapter", { pinned: true });
    assert(state.pinnedReaderIds.has("chapter"));
    assert.deepEqual(calls.slice(2), [["/api/reader/chapter", "GET"], ["/api/reader/chapter/prepare", "POST"]]);
  });

  test("offline chapter and whole-book marks update the reader, TOC, shelf, and cached copies", async t => {
    const before = { ...state };
    t.after(() => {
      Object.assign(state, before);
    });
    const chapters = [
      { id: "one", reading_state: "reading", progress: 0.25 },
      { id: "two", reading_state: "unread", progress: 0 },
    ];
    const series = { id: "book", title: "Book", chapters };
    const entry = { id: "book", series_id: "book", next_item_id: "one", kind: "book",
      title: "Book", chapters: 2, finished: 0, progress: 0.125 };
    for (const item of chapters) await offline.saveReaderCache(item.id, { item, series });
    await offline.saveListCache("chapters", chapters, 2);
    Object.assign(state, {
      isOffline: true, activeItemId: "one", selection: { type: "saved" },
      reader: { item: chapters[0], series }, collection: [entry], continueCount: 1,
    });
    assert.deepEqual(app.readingMenuItems(entry).map(i => i.label), ["Mark as Read", "Mark as Unread"]);
    await app.readingMenuItems(chapters[0])[0].action();
    assert.equal(state.reader.item.progress, 1);
    assert.equal(state.reader.series.chapters[0].reading_state, "read");
    assert.equal(state.continueCount, 0);
    assert.equal(entry.progress, 0.5);
    assert.equal(entry.finished, 1);
    assert.equal(entry.next_item_id, "two");
    assert.equal((await offline.loadReaderCache("two")).bundle.series.chapters[0].progress, 1);
    assert.equal((await offline.loadCachedSeries({ ...entry, next_item_id: "missing" })).chapters[0].progress, 1);
    await app.markCollectionEntry(entry, "read");
    assert.equal(entry.reading_state, "read");
    assert.equal(entry.finished, 2);
    assert.equal(entry.progress, 1);
    assert.equal((await offline.loadReaderCache("one")).bundle.series.chapters[1].reading_state, "read");
    await app.markCollectionEntry(entry, "unread");
    assert.equal(state.reader.item.progress, 0);
    assert.equal(state.reader.resume, null);
    assert.equal(entry.progress, 0);
    assert.equal(entry.finished, 0);
    assert.equal(entry.reading_state, "unread");
    const cached = await offline.loadListCache("chapters");
    assert(cached.items.every(i => i.reading_state === "unread" && !i.finished && !i.read));
    assert.deepEqual((await offline.loadOfflineQueue()).map(op => op.mark), ["unread", "unread"]);
    await offline.flushOfflineQueue(() => {});
  });

  test("continue keeps finished rows only for this visit and pages past matching items", async t => {
    const before = { ...state };
    const started = { id: "resume", reading_state: "reading", progress: 0.01 };
    const done = { id: "kept", reading_state: "reading", progress: 0.5 };
    const selection = { type: "smart", smart: "continue" };
    Object.assign(state, {
      selection, items: [started, done], listFilter: "starred", isOffline: true,
      readHere: new Map(), continueCount: 2, autoPrefetch: false,
    });
    t.after(() => Object.assign(state, before));
    await offline.saveListCache(selectionKey(selection), state.items, 2);
    await app.markItemState(done.id, "read");
    assert.equal(state.continueCount, 1);
    await app.loadList();
    assert.equal(state.items.find(i => i.id === done.id).progress, 1);
    await offline.flushOfflineQueue(() => {});
    const queries = [];
    t.mock.method(globalThis, "fetch", async (_, opts) => {
      const { args } = JSON.parse(opts.body);
      queries.push(args);
      return Response.json({ total: 1, items: args.offset ? [] : [started] });
    });
    state.isOffline = false;
    await app.loadList();
    assert.deepEqual(state.items.map(i => i.id), ["resume", "kept"]);
    await app.loadList(false);
    assert.equal(queries.at(-1).scope, "continue");
    assert.equal(queries.at(-1).reading_state, "reading");
    assert.equal(queries.at(-1).offset, 1);
    state.readHere.clear();
    await app.loadList();
    assert.deepEqual(state.items.map(i => i.id), ["resume"]);
    state.isOffline = true;
    await app.loadList();
    assert(!state.items.some(i => i.id === done.id));
  });

  test("EPUB export posts original mode and returns the named Blob", async t => {
    const { exportEpub } = await import("../assets/web/api.mjs");
    t.mock.method(globalThis, "fetch", async (url, options) => {
      assert.equal(url, "/api/export/chapter/epub");
      assert.equal(options.method, "POST");
      assert.equal(options.headers["x-eddy-web"], "5");
      assert.deepEqual(JSON.parse(options.body), { from_reader: true, mode: "original", include_summary: false });
      return new Response("PK", { headers: { "content-disposition": "attachment; filename*=UTF-8''book%201.epub" } });
    });
    const { blob, filename } = await exportEpub("chapter", true);
    assert.equal(filename, "book 1.epub");
    assert.equal(await blob.text(), "PK");
  });

  test("pinning repeated images saves one copy and still reports missing images", async t => {
    const { saved } = await mediaFixture(t);
    const article = bundle("pin");
    const image = src => ({ kind: { type: "image", src } });
    article.document.blocks = [image("repeat"), image("repeat")];
    const fetch = t.mock.method(globalThis, "fetch", async url => {
      if (url === "/api/reader/pin") return Response.json(article);
      return new Response(null, { status: url.includes("missing") ? 404 : 200 });
    });
    await app.prefetchSingleItem("pin", { pinned: true });
    assert.equal(fetch.mock.callCount(), 2); // Reader and one image.
    assert.equal(saved.size, 1);
    article.document.blocks.push(image("missing"));
    await assert.rejects(app.prefetchSingleItem("pin", { pinned: true }), /Some images could not be saved/);
  });

  test("media prefetch continues after network and HTTP failures, but rejects quota errors and aborts", async t => {
    const { saved, cache } = await mediaFixture(t);
    t.mock.method(globalThis, "fetch", async url => {
      if (url.endsWith("/network")) throw new TypeError("offline");
      if (url.endsWith("/abort")) throw new DOMException("Session changed", "AbortError");
      return new Response(null, { status: url.endsWith("/missing") ? 404 : 200 });
    });
    const result = await offline.cacheMediaUrls(["/network", "/missing", "", "/ok", "/ok"], { concurrency: 1 });
    assert.deepEqual(result, { cached: 1, total: 3 });
    assert.deepEqual([...saved], ["https://example.org/ok"]);
    await assert.rejects(offline.cacheMediaUrls(["/abort"]), { name: "AbortError" });
    cache.put = async () => { throw new DOMException("Full", "QuotaExceededError"); };
    await assert.rejects(offline.cacheMediaUrls(["/full"]), { name: "QuotaExceededError" });
  });

  test("fading or dismissing remote resume leaves the local fallback and progress guard intact", async t => {
    const timers = new Map();
    t.mock.method(globalThis, "setTimeout", (fn, delay) => {
      timers.set(fn, delay);
      return fn;
    });
    t.mock.method(globalThis, "clearTimeout", id => timers.delete(id));
    const fetch = t.mock.method(globalThis, "fetch", () => Response.json({}));
    const previous = { block_id: "local", offset: 11 };
    const remote = { block_id: "p", offset: 7, progression: 0.6, from_other_device: true };
    state.session = session;
    state.activeItemId = "a";
    state.reader = { ...bundle(), resume: remote, browserPosition: previous };
    state.restoredPoint = { block_id: "p", offset: 7 };
    state.lastReaderScrollTop = element("reader-scroll").scrollTop;
    app.setRemoteResume(state.reader);
    app.showResumeBanner();
    const timer = state.resumeTimer;
    assert.equal(timers.get(timer), 6000);
    app.showResumeBanner();
    assert.equal(state.resumeTimer, timer, "re-render does not extend the timer");
    assert.equal(element("resume-banner").hidden, false);
    timer();
    state.resumeTimer(); // fade completed
    app.showResumeBanner();
    assert.equal(element("resume-banner").hidden, true);
    assert.equal(element("more-back-local").hidden, false);
    assert.deepEqual(state.remoteResume.previous, previous);
    await app.flushProgress(true, true);
    app.setRemoteResume(state.reader);
    app.showResumeBanner();
    const manual = state.resumeTimer;
    app.dismissResumeBanner();
    assert.equal(timers.has(manual), false);
    assert.deepEqual(state.remoteResume.previous, previous);
    await app.flushProgress(true);
    assert.equal(fetch.mock.callCount(), 0);
    app.setRemoteResume(state.reader);
    app.showResumeBanner();
    const pending = state.resumeTimer;
    app.setRemoteResume(bundle("b"));
    assert.equal(timers.has(pending), false);
    assert.equal(element("resume-banner").hidden, true);
    assert.equal(element("more-back-local").hidden, true);
  });

  test("failed direct progress writes retain the displayed hash and client timestamp", async t => {
    state.session = session;
    state.activeItemId = "a";
    state.reader = bundle();
    state.restoredPoint = { block_id: "p", offset: 7 };
    state.lastReaderScrollTop = 50;
    nav.onLine = false; // Avoid running background timers in this fixture.
    let status;
    let sent;
    t.mock.method(globalThis, "fetch", async (_, opts) => {
      sent = JSON.parse(opts.body);
      return Response.json({}, { status });
    });
    for (status of [500, 502, 429]) {
      state.pendingOpsCount = 0;
      await app.flushProgress(true);
      const [op] = await offline.loadOfflineQueue();
      assert.deepEqual(op.payload, sent);
      assert.equal(op.payload.content_hash, "v1");
      assert.equal(op.payload.client_timestamp, op.createdAt);
      assert.match(element("sync-label").textContent, /1 unsynced/);
      await offline.flushOfflineQueue(() => {});
    }
  });

  test("mark unread suppresses pagehide and switching, including a late progress failure", async t => {
    state.pendingOpsCount = 0;
    const response = deferred();
    t.mock.method(globalThis, "fetch", () => response.promise);
    const progress = app.flushProgress(true);
    state.isOffline = true;
    await app.markItemState("a", "unread");
    response.resolve(Response.json({}, { status: 502 }));
    await progress;
    await app.flushProgress(true, true);
    await app.flushProgress(true);
    assert.equal(state.reader.item.finished, false);
    assert.equal(state.reader.resume, null);
    assert.deepEqual((await offline.loadOfflineQueue()).map(op => op.mark), ["unread"]);
    await offline.flushOfflineQueue(() => {});
    state.pendingOpsCount = 0;
    state.isOffline = false;
  });

  test("automatic AI checks stale settings once and leaves an unconfigured PDF alone", async t => {
    state.reader = { ...bundle(), auto_translate: true, auto_summarize: true, has_raw_file: true };
    state.reader.item.format = "pdf";
    state.reader.document.blocks = [{}];
    state.pdfMode = "pdf";
    state.ai = { translation_configured: true, summary_configured: true };
    const fetch = t.mock.method(globalThis, "fetch", async () => Response.json({}));
    await app.applyReaderAI(state.reader);
    assert.equal(fetch.mock.callCount(), 1);
    assert.equal(state.pdfMode, "pdf");
    assert.equal(state.readingMode, "original");
    assert.equal(state.showSummary, false);
  });

  test("scoped stars scan beyond 200 and unread pagination excludes retained read rows", async t => {
    state.reader = null;
    state.autoPrefetch = false;
    state.selection = { type: "feed", feed: "target" };
    state.listFilter = "starred";
    const offsets = [];
    const queries = [];
    t.mock.method(globalThis, "fetch", async (_, opts) => {
      const { args } = JSON.parse(opts.body);
      offsets.push(args.offset);
      queries.push(args);
      const items = args.offset === 0
        ? Array.from({ length: 200 }, (_, i) => ({ id: String(i), feed_id: "other" }))
        : [{ id: "match", feed_id: "target" }];
      return Response.json({ total: 201, items });
    });
    await app.loadList();
    assert.deepEqual(offsets, [0, 200]);
    assert.deepEqual(state.items.map(i => i.id), ["match"]);
    state.listFilter = "unread";
    state.items.push({ id: "retained", read: true });
    await app.loadList(false);
    assert.equal(offsets.at(-1), 1);
    assert.equal(queries.at(-1).reading_state, "unread");
    state.listFilter = "reading";
    await app.loadList();
    assert.equal(queries.at(-1).reading_state, "reading");
    state.listFilter = "all";
    await app.loadList();
    assert(!("reading_state" in queries.at(-1)));
  });

  test("a slow search cannot overwrite a newly selected search", async t => {
    const first = deferred();
    t.mock.method(globalThis, "fetch", async (_, opts) => {
      const { query } = JSON.parse(opts.body).args;
      if (query === "first") return first.promise;
      return Response.json({ hits: [{ item: { id: "second" } }] });
    });
    state.searchQuery = "first";
    const slow = app.loadList();
    state.searchQuery = "second";
    await app.loadList();
    first.resolve(Response.json({ hits: [{ item: { id: "first" } }] }));
    await slow;
    assert.equal(state.items[0].id, "second");
    state.searchQuery = "";
  });

  test("offline sign out locks reload, wipes data, rejects old writes and retries server logout", async t => {
    state.reader = bundle();
    state.activeItemId = "a";
    const requests = [];
    nav.onLine = false;
    const late = deferred();
    const generation = offline.sessionGeneration;
    const api = await import("../assets/web/api.mjs");
    t.mock.method(globalThis, "fetch", async url => {
      if (url.includes("/reader/")) return late.promise;
      requests.push(url);
      if (!nav.onLine) throw new TypeError("offline");
      return new Response(null, { status: 204 });
    });
    await offline.saveSessionCache(session);
    await offline.saveReaderCache("a", bundle());
    const request = api.getReader("a").then(b => offline.saveReaderCache("a", b));
    await app.signOut();
    assert(offline.logoutPending());
    assert(!offline.sessionCurrent(generation));
    assert.equal(state.reader, null);
    assert.equal(db.stores.readers.size, 0);
    assert.equal(db.stores.kv.size, 0);
    await app.flushProgress(true, true);
    await app.restoreSession();
    assert(offline.logoutPending());
    assert.equal(state.session, null);
    nav.onLine = true;
    await app.retryLogout();
    assert(!offline.logoutPending());
    assert.deepEqual(requests, ["/api/logout", "/api/logout", "/api/logout"]);
    const next = { ...session, device_id: "new" };
    offline.activateSession(next, true);
    late.resolve(Response.json(bundle()));
    await assert.rejects(request, { name: "AbortError" });
    assert.equal(await offline.loadReaderCache("a"), null);
    assert.notEqual(offline.mediaCacheName(session), offline.mediaCacheName(next));
  });

  test("SW clears all private caches and falls back to network if cached media cannot be revalidated", async () => {
    const { runInNewContext } = await import("node:vm");
    const events = {};
    const names = new Set(["eddy-media-v1", "eddy-media-v2-a", "eddy-media-v2-b", "eddy-shell-test", "other"]);
    const sw = {
      self: {
        location: { origin: "https://example.org" },
        addEventListener: (key, fn) => { events[key] = fn; },
      },
      caches: {
        keys: async () => [...names],
        delete: async name => names.delete(name),
        open: async () => ({ match: async () => new Response("private") }),
      },
      URL, fetch: async () => new Response("network"),
    };
    runInNewContext(await readFile(new URL("sw.js", web), "utf8"), sw);
    let reads = 0, response, cleared;
    sw.mediaCacheName = async () => {
      if (++reads > 1) throw new Error("IndexedDB unavailable");
      return "eddy-media-v2-a";
    };
    events.fetch({
      request: new Request("https://example.org/api/image?u=private"),
      respondWith(p) { response = p; },
    });
    assert.equal(await (await response).text(), "network");
    events.message({ data: { type: "CLEAR_PRIVATE_CACHE" }, waitUntil(p) { cleared = p; } });
    await cleared;
    assert.deepEqual([...names], ["eddy-shell-test", "other"]);
  });

  test("an SW takeover cannot substitute the wrong shell or mix modules", async () => {
    const { runInNewContext } = await import("node:vm");
    const events = {};
    let skipped = false, installed, assets;
    const sw = {
      self: {
        location: { origin: "https://example.org" },
        addEventListener: (key, fn) => { events[key] = fn; },
        skipWaiting: () => { skipped = true; },
      },
      caches: { open: async () => ({
        addAll: async requests => { assets = requests.map(r => r.url); },
        match: async () => new Response("old", { headers: { "x-eddy-shell": "v3" } }),
      }) },
      Request: class { constructor(url) { this.url = url; } }, URL,
    };
    const script = (await readFile(new URL("sw.js", web), "utf8")).replaceAll("__EDDY_SW_VERSION__", "v4");
    runInNewContext(script, sw);
    events.install({ waitUntil(p) { installed = p; } });
    await assert.rejects(installed, /updated during installation/);
    assert(!skipped);
    assert(assets.includes("/assets/v4/app.mjs"));
    for (const path of assets.filter(path => path.endsWith(".mjs"))) assert(path.startsWith("/assets/v4/"));
    for (const path of ["/assets/v3/app.mjs", "/assets/app.mjs"]) {
      events.fetch({ request: new Request("https://example.org" + path), respondWith() { assert.fail("wrong shell"); } });
    }
  });

  test("failed shell install cannot skip waiting, and trimming skips pinned PDF and images", async () => {
    const { runInNewContext } = await import("node:vm");
    const events = {};
    let skipped = false, installed;
    const sw = {
      self: {
        addEventListener: (key, fn) => { events[key] = fn; },
        skipWaiting: () => { skipped = true; },
      },
      caches: { open: async () => ({ addAll: async () => { throw new Error("asset missing"); } }) },
      Request: class {}, URL, indexedDB: db,
    };
    runInNewContext(await readFile(new URL("sw.js", web), "utf8"), sw);
    events.install({ waitUntil(p) { installed = p; } });
    await assert.rejects(installed, /asset missing/);
    assert.equal(skipped, false);
    db.stores.readers.set("pdf", { id: "pdf", pinned: true, mediaUrls: ["/api/image?u=x"] });
    const keys = ["/api/items/pdf/file", "/api/image?u=x", ...Array.from({ length: 450 }, (_, i) => "/api/image?u=" + i)];
    const removed = [];
    await sw.trimMediaCache({
      keys: async () => keys.map(path => new Request(new URL(path, "https://example.org"))),
      delete: key => removed.push(new URL(key.url).search),
    });
    assert.deepEqual(removed, ["?u=0", "?u=1"]);
  });
}
