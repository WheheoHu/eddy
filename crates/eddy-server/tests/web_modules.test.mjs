import {
  STYLE,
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

if (typeof print === "function") print("web_modules.test.mjs: all assertions passed");
