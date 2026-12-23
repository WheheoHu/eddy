import { escapeAttr, escapeHtml } from "./format.mjs";
import { renderMathToHtml } from "./math.mjs";

export const STYLE = {
  BOLD: 1,
  ITALIC: 1 << 1,
  CODE: 1 << 2,
  STRIKE: 1 << 3,
  UNDERLINE: 1 << 4,
  SUPERSCRIPT: 1 << 5,
  SUBSCRIPT: 1 << 6,
  SMALL: 1 << 7,
  MARK: 1 << 8,
};

const VALID_TOKEN_CLASSES = new Set([
  "keyword",
  "string",
  "comment",
  "number",
  "constant",
  "function",
  "type",
  "variable",
  "operator",
  "punctuation",
  "tag",
  "attribute",
]);

const CODE_LANG_NAMES = {
  plaintext: "Text",
  plain: "Text",
  text: "Text",
  txt: "Text",
  none: "Text",
  nohighlight: "Text",
  c: "C",
  cpp: "C++",
  "c++": "C++",
  cc: "C++",
  cxx: "C++",
  h: "C",
  hpp: "C++",
  csharp: "C#",
  cs: "C#",
  "c#": "C#",
  objc: "Objective-C",
  m: "Objective-C",
  js: "JavaScript",
  javascript: "JavaScript",
  jsx: "JSX",
  mjs: "JavaScript",
  ts: "TypeScript",
  typescript: "TypeScript",
  tsx: "TSX",
  py: "Python",
  python: "Python",
  python3: "Python",
  rb: "Ruby",
  ruby: "Ruby",
  rs: "Rust",
  rust: "Rust",
  go: "Go",
  golang: "Go",
  java: "Java",
  kt: "Kotlin",
  kotlin: "Kotlin",
  swift: "Swift",
  php: "PHP",
  lua: "Lua",
  scala: "Scala",
  dart: "Dart",
  zig: "Zig",
  sh: "Shell",
  shell: "Shell",
  bash: "Bash",
  zsh: "Zsh",
  console: "Console",
  fish: "Fish",
  powershell: "PowerShell",
  sql: "SQL",
  html: "HTML",
  xml: "XML",
  svg: "SVG",
  css: "CSS",
  scss: "SCSS",
  json: "JSON",
  yaml: "YAML",
  yml: "YAML",
  toml: "TOML",
  ini: "INI",
  md: "Markdown",
  markdown: "Markdown",
  tex: "TeX",
  latex: "LaTeX",
  diff: "Diff",
  patch: "Diff",
  makefile: "Makefile",
  make: "Makefile",
  dockerfile: "Dockerfile",
  glsl: "GLSL",
  hlsl: "HLSL",
  wgsl: "WGSL",
  metal: "Metal",
  cuda: "CUDA",
};

export function codeLanguageDisplayName(language) {
  const token = String(language || "").trim().toLowerCase();
  if (!token) return "Text";
  if (CODE_LANG_NAMES[token]) return CODE_LANG_NAMES[token];
  return token.charAt(0).toUpperCase() + token.slice(1);
}

export function externalUrl(value) {
  if (typeof value !== "string" || !/^https?:\/\//i.test(value.trim())) return null;
  try {
    const url = new URL(value);
    return ["http:", "https:"].includes(url.protocol) ? url.href : null;
  } catch (_) {
    return null;
  }
}

export function sanitizeHref(href) {
  if (!href || typeof href !== "string") return null;
  const trimmed = href.trim();
  if (!trimmed) return null;
  if (trimmed.startsWith("#")) return trimmed;
  const lower = trimmed.toLowerCase();
  if (
    lower.startsWith("http://") ||
    lower.startsWith("https://") ||
    lower.startsWith("mailto:") ||
    lower.startsWith("epub://")
  ) {
    return trimmed;
  }
  return null;
}

export function sliceCodeHighlights(text, highlights) {
  const src = String(text ?? "");
  if (!Array.isArray(highlights) || highlights.length === 0) {
    return escapeHtml(src);
  }
  const sorted = highlights
    .filter((s) => s && Number.isFinite(s.start) && Number.isFinite(s.end))
    .slice()
    .sort((a, b) => a.start - b.start || a.end - b.end);
  const len = src.length;
  let cursor = 0;
  let out = "";
  for (const span of sorted) {
    const start = Math.max(cursor, Math.min(len, span.start));
    const end = Math.max(start, Math.min(len, span.end));
    if (start > cursor) {
      out += escapeHtml(src.slice(cursor, start));
    }
    if (end > start) {
      const cls = VALID_TOKEN_CLASSES.has(span.class) ? span.class : "";
      const piece = escapeHtml(src.slice(start, end));
      out += cls ? `<span class="tok-${cls}">${piece}</span>` : piece;
    }
    cursor = end;
  }
  if (cursor < len) {
    out += escapeHtml(src.slice(cursor));
  }
  return out;
}

export function parseTranslatedRuns(text) {
  const src = String(text ?? "");
  const runs = [];
  let buf = "";
  let i = 0;
  while (i < src.length) {
    if (src[i] === "\\" && src[i + 1] === "$") {
      buf += "$";
      i += 2;
      continue;
    }
    if (src[i] === "$") {
      const double = src[i + 1] === "$";
      const delim = double ? "$$" : "$";
      const start = i + delim.length;
      let end = -1;
      for (let j = start; j < src.length; j++) {
        if (src[j] === "\\" && src[j + 1] === "$") {
          j++;
          continue;
        }
        if (double ? src[j] === "$" && src[j + 1] === "$" : src[j] === "$") {
          end = j;
          break;
        }
      }
      if (end > start) {
        const inner = src.slice(start, end).trim();
        if (inner) {
          if (buf) {
            runs.push({ text: buf, style: 0, link: null, math: false });
            buf = "";
          }
          runs.push({ text: inner, style: 0, link: null, math: true });
          i = end + delim.length;
          continue;
        }
      }
    }
    buf += src[i];
    i++;
  }
  if (buf) {
    runs.push({ text: buf, style: 0, link: null, math: false });
  }
  return runs;
}

function readerImage(src, alt, pageUrl, cls) {
  const proxy = escapeAttr(imageProxyUrl(String(src), pageUrl));
  const original = escapeAttr(sanitizeHref(String(src)) || "");
  return `<img class="reader-img ${cls}" src="${proxy}" data-orig-src="${original}" alt="${escapeAttr(alt || "")}" loading="lazy" decoding="async" data-utf16-len="1">`;
}

export function renderRunsHtml(runs, pageUrl = "") {
  if (!Array.isArray(runs) || runs.length === 0) return "";
  let out = "";
  for (const run of runs) {
    if (!run) continue;
    let piece;
    if (run.image) {
      piece = readerImage(run.image, run.text, pageUrl, "inline-image");
    } else if (run.math) {
      piece = `<span class="math-inline" data-utf16-len="1">${renderMathToHtml(run.text, false)}</span>`;
    } else {
      piece = escapeHtml(run.text);
      const st = run.style || 0;
      if (st & STYLE.CODE) piece = `<code>${piece}</code>`;
      if (st & STYLE.BOLD) piece = `<strong>${piece}</strong>`;
      if (st & STYLE.ITALIC) piece = `<em>${piece}</em>`;
      if (st & STYLE.STRIKE) piece = `<del>${piece}</del>`;
      if (st & STYLE.UNDERLINE) piece = `<u>${piece}</u>`;
      if (st & STYLE.SUPERSCRIPT) piece = `<sup>${piece}</sup>`;
      if (st & STYLE.SUBSCRIPT) piece = `<sub>${piece}</sub>`;
      if (st & STYLE.SMALL) piece = `<small>${piece}</small>`;
      if (st & STYLE.MARK) piece = `<mark>${piece}</mark>`;
    }
    const href = sanitizeHref(run.link);
    if (href) {
      if (href.toLowerCase().startsWith("epub://")) {
        piece = `<a href="#" class="epub-link" data-epub-link="${escapeAttr(href)}">${piece}</a>`;
      } else if (href.startsWith("#")) {
        piece = `<a href="${escapeAttr(href)}">${piece}</a>`;
      } else {
        piece = `<a href="${escapeAttr(href)}" target="_blank" rel="noopener noreferrer">${piece}</a>`;
      }
    }
    out += piece;
  }
  return out;
}

export function imageProxyUrl(src, pageUrl) {
  let url = "/api/image?u=" + encodeURIComponent(src);
  if (pageUrl) url += "&r=" + encodeURIComponent(pageUrl);
  return url;
}

// Keep legacy offline copies consistent with eddy-ai's without_source_echo.
// Only trim an entire source at an edge, never an inline quote.
function stripSourceEcho(source, text) {
  const body = text.trim();
  if (!source || body.length <= source.length) return text;
  const sourceLabel = /^(?:original|source|原文)\s*[:：]\s*/i;
  const translatedLabel = /^(?:translation|译文|譯文|翻译|翻譯)\s*[:：]\s*/i;
  const start = body.replace(sourceLabel, "");
  const rest = start.slice(source.length).replace(/^[ \t\r]+/, "");
  let other;
  if (start.startsWith(source) && (rest.startsWith("\n") ||
      (sourceLabel.test(body) && translatedLabel.test(rest)))) {
    other = rest.trim();
  } else if (body.endsWith(source)) {
    const before = body.slice(0, -source.length).replace(/[ \t\r]+$/, "");
    const split = before.lastIndexOf("\n");
    if (split < 0 || before.slice(split + 1).trim().replace(sourceLabel, "")) return text;
    other = before.slice(0, split).trim();
  } else return text;
  const translation = other.replace(translatedLabel, "");
  return /\p{Alphabetic}/u.test(translation) ? translation : text;
}

function renderTranslationHtml(text, original = []) {
  if (!text?.trim()) return "";
  // Match runs_plain_text in eddy-model. Unchanged segments keep their
  // original links, emphasis, images and formulas in either reading mode.
  const source = original.map((run) => {
    if (run.math) return `$${run.text}$`;
    if (run.image) {
      const alt = run.text.trim().replace(/^[\[\]]+|[\[\]]+$/g, "");
      return alt ? `[${alt}]` : "";
    }
    return run.text;
  }).join("").trim();
  text = stripSourceEcho(source, text);
  if (text.trim() === source) return "";
  const runs = parseTranslatedRuns(text);
  return `<div class="block-translation">${renderRunsHtml(runs)}</div>`;
}

// Determine subtree boundaries on the source sequence. Filtering before
// folding would attach an OP reply to the wrong, still-visible parent.
export function projectThread(blocks, { opOnly = false, collapsed = new Set() } = {}) {
  const visible = [];
  const hidden = new Map();
  const fallback = new Map();
  let folded = null;
  let include = true;
  let replies = 0;
  let opReplies = 0;
  let nested = false;
  for (const block of blocks) {
    if (!block?.kind) continue;
    const depth = block.comment_depth || 0;
    let fold = false;
    if (!depth) {
      folded = null;
      include = true;
    } else if (block.kind.type === "comment_header") {
      replies++;
      if (block.kind.is_op) opReplies++;
      if (depth > 1) nested = true;
      if (folded && depth <= folded.comment_depth) folded = null;
      include = !opOnly || block.kind.is_op;
      if (folded) {
        if (include) hidden.set(folded.id, hidden.get(folded.id) + 1);
        include = false;
      } else if (include && collapsed.has(block.id)) {
        folded = block;
        hidden.set(block.id, 0);
        fold = true;
      }
    }
    if (include) visible.push(block);
    else if (visible.length) fallback.set(block.id, visible.at(-1).id);
    if (fold) include = false;
  }
  return { visible, hidden, fallback, replies, opReplies, nested, opOnly };
}

// Folding a whole thread should leave descendants expanded when a
// branch is reopened. A filtered parent still ends the previous subtree.
export function collapsedReplies(blocks, opOnly, nestedOnly) {
  const result = new Set();
  let depth = 0;
  for (const block of blocks) {
    if (!block?.comment_depth) depth = 0;
    if (block?.kind?.type !== "comment_header") continue;
    if (depth && block.comment_depth > depth) continue;
    depth = 0;
    if ((opOnly && !block.kind.is_op) || block.comment_depth < (nestedOnly ? 2 : 1)) continue;
    depth = block.comment_depth;
    result.add(block.id);
  }
  return result;
}

function threadControls(thread) {
  const { replies, opReplies, nested, opOnly } = thread;
  const count = opOnly ? opReplies : replies;
  return `<div class="thread-controls" role="group" aria-label="Thread">
    <strong>${count} ${opOnly ? "OP " : ""}${count === 1 ? "reply" : "replies"}</strong>
    ${opReplies ? `<button type="button" data-thread-action="op" aria-pressed="${opOnly}">OP Only (${opReplies})</button>` : ""}
    <button type="button" data-thread-action="collapse">Collapse All</button>
    ${nested ? '<button type="button" data-thread-action="nested">Collapse Nested</button>' : ""}
    <button type="button" data-thread-action="expand">Expand All</button>
  </div>`;
}

export function renderBlocksHtml(blocks, options = {}) {
  if (!Array.isArray(blocks) || blocks.length === 0) return "";
  const readingMode =
    options.readingMode || (options.showTranslation ? "bilingual" : "original");
  const showTr = readingMode !== "original";
  const segs = options.segments || {};
  let out = "";

  const thread = options.projection || projectThread(blocks, options.thread);
  let started = false;
  for (const block of thread.visible) {
    if (!started && block.comment_depth > 0) {
      out += threadControls(thread);
      started = true;
    }
    const idAttr = escapeAttr(block.id || "");
    const quoteDepth = Math.min(4, Number(block.quote_depth) || 0);
    const depth = Math.max(0, Math.min(6, Number(block.comment_depth) || 0));
    const qAttr = (quoteDepth > 0 ? ` data-quote-depth="${quoteDepth}"` : "") +
      (depth ? ` data-comment-depth="${depth}"` : "");
    const kind = block.kind;
    const tr = showTr ? renderTranslationHtml(segs[block.id], kind.runs) : "";
    const trCls = tr ? " has-translation" : "";

    switch (kind.type) {
      case "comment_header": {
        const count = thread.hidden.get(block.id);
        const expanded = count === undefined;
        const meta = [kind.time, kind.score].filter(Boolean).map(escapeHtml).join(" · ");
        const hidden = count ? `<span>${count} ${count === 1 ? "reply" : "replies"} hidden</span>` : "";
        out += `<div class="doc-block reply-header" data-block-id="${idAttr}"${qAttr}>
          <button type="button" class="reply-toggle block-content" aria-expanded="${expanded}">
            <span aria-hidden="true">${expanded ? "▾" : "▸"}</span>
            ${kind.floor ? `<span>${escapeHtml(kind.floor)}</span>` : ""}
            <strong>${escapeHtml(kind.author || "Anonymous")}</strong>
            ${kind.is_op ? '<span class="op-badge">OP</span>' : ""}
            ${meta ? `<span>${meta}</span>` : ""}${hidden}
          </button></div>`;
        break;
      }
      case "heading": {
        const lvl = Math.min(6, Math.max(2, (Number(kind.level) || 2) + 1));
        out += `<div class="doc-block doc-heading${trCls}" data-block-id="${idAttr}"${qAttr}><h${lvl} class="block-content">${renderRunsHtml(kind.runs, options.pageUrl)}</h${lvl}>${tr}</div>`;
        break;
      }
      case "paragraph": {
        out += `<div class="doc-block doc-paragraph${trCls}" data-block-id="${idAttr}"${qAttr}><p class="block-content">${renderRunsHtml(kind.runs, options.pageUrl)}</p>${tr}</div>`;
        break;
      }
      case "list_item": {
        const depth = Math.min(6, Number(kind.depth) || 0);
        const marker = kind.marker
          ? kind.ordered
            ? `${Number(kind.index) || 1}.`
            : "\u2022"
          : "";
        out += `<div class="doc-block doc-list-item${trCls}" data-block-id="${idAttr}" data-list-depth="${depth}"${qAttr}><span class="list-marker" aria-hidden="true">${escapeHtml(marker)}</span><div class="list-body"><div class="block-content">${renderRunsHtml(kind.runs, options.pageUrl)}</div>${tr}</div></div>`;
        break;
      }
      case "code": {
        const rawLang = String(kind.language || "");
        const lang = escapeHtml(codeLanguageDisplayName(rawLang));
        const highlighted = sliceCodeHighlights(kind.text, kind.highlights);
        out += `<div class="doc-block doc-code" data-block-id="${idAttr}" data-code-lang="${escapeAttr(rawLang)}"${qAttr}><div class="code-head"><button type="button" class="code-lang" data-pick-code-lang="1" title="Syntax highlighting language">${lang}</button><button type="button" class="btn small code-copy-btn">Copy</button></div><pre><code class="block-content">${highlighted}</code></pre></div>`;
        break;
      }
      case "math": {
        out += `<div class="doc-block doc-math" data-block-id="${idAttr}"${qAttr}><div class="block-content math-block" data-utf16-len="1">${renderMathToHtml(kind.tex, true)}</div></div>`;
        break;
      }
      case "image": {
        const src = String(kind.src || "");
        const proxy = imageProxyUrl(src, options.pageUrl);
        const alt = escapeAttr(kind.alt || "");
        const dimAttrs =
          kind.width && kind.height
            ? ` width="${Number(kind.width)}" height="${Number(kind.height)}"`
            : "";
        const capRuns = renderRunsHtml(kind.caption, options.pageUrl);
        const capTr = showTr
          ? renderTranslationHtml(segs[`${block.id}#caption`], kind.caption)
          : "";
        let capHtml = "";
        if (capRuns || capTr) {
          if (capTr) {
            capHtml = `<figcaption class="block-content has-translation"><span class="caption-original">${capRuns}</span>${capTr}</figcaption>`;
          } else {
            capHtml = `<figcaption class="block-content">${capRuns}</figcaption>`;
          }
        }
        const origSrc = sanitizeHref(src) || "";
        out += `<figure class="doc-block doc-image" data-block-id="${idAttr}"${qAttr}><img src="${escapeAttr(proxy)}" data-orig-src="${escapeAttr(origSrc)}" alt="${alt}" loading="lazy" decoding="async" class="reader-img"${dimAttrs}>${capHtml}</figure>`;
        break;
      }
      case "table": {
        const rows = Array.isArray(kind.rows) ? kind.rows : [];
        let rowsHtml = "";
        for (let r = 0; r < rows.length; r++) {
          const cells = Array.isArray(rows[r]?.cells) ? rows[r].cells : [];
          let cellsHtml = "";
          for (let c = 0; c < cells.length; c++) {
            const cell = cells[c];
            const tag = cell.header ? "th" : "td";
            const cs = cell.colspan > 1 ? ` colspan="${Number(cell.colspan)}"` : "";
            const rs = cell.rowspan > 1 ? ` rowspan="${Number(cell.rowspan)}"` : "";
            const cellTr = showTr
              ? renderTranslationHtml(segs[`${block.id}#r${r}c${c}`], cell.runs)
              : "";
            const images = (cell.images || []).filter(img => img.src)
              .map(img => readerImage(img.src, img.alt, options.pageUrl, "cell-image")).join("");
            const cellRuns = renderRunsHtml(cell.runs, options.pageUrl);
            if (cellTr && readingMode === "translation") {
              cellsHtml += `<${tag}${cs}${rs} class="has-translation">${images}<span class="cell-original">${cellRuns}</span>${cellTr}</${tag}>`;
            } else {
              cellsHtml += `<${tag}${cs}${rs}>${images}${cellRuns}${cellTr}</${tag}>`;
            }
          }
          rowsHtml += `<tr>${cellsHtml}</tr>`;
        }
        out += `<div class="doc-block doc-table" data-block-id="${idAttr}"${qAttr}><div class="table-wrap"><table class="block-content"><tbody>${rowsHtml}</tbody></table></div></div>`;
        break;
      }
      case "media": {
        const src = sanitizeHref(kind.src);
        const poster = kind.poster ? imageProxyUrl(kind.poster, options.pageUrl) : "";
        const title = escapeHtml(kind.title || kind.src || "Media");
        let mediaBody = "";
        if (kind.media === "video" && src) {
          const pAttr = poster ? ` poster="${escapeAttr(poster)}"` : "";
          mediaBody = `<video controls preload="none" src="${escapeAttr(src)}"${pAttr}></video>`;
        } else if (kind.media === "audio" && src) {
          mediaBody = `<audio controls preload="none" src="${escapeAttr(src)}"></audio>`;
        } else if (src) {
          mediaBody = `<a class="media-link" href="${escapeAttr(src)}" target="_blank" rel="noopener noreferrer">${title}</a>`;
        } else {
          mediaBody = `<div class="muted small">${title}</div>`;
        }
        out += `<div class="doc-block doc-media" data-block-id="${idAttr}"${qAttr}><div class="block-content">${mediaBody}</div></div>`;
        break;
      }
      case "rule": {
        out += `<div class="doc-block doc-rule" data-block-id="${idAttr}"${qAttr}><hr></div>`;
        break;
      }
      default:
        break;
    }
  }

  return out;
}

/**
 * Computes the UTF-16 code unit offset of `(targetNode, targetOffset)` inside
 * a rendered `.doc-block`, matching `eddy_model::Block::layout_text()`.
 */
export function utf16OffsetFromDomPoint(blockEl, targetNode, targetOffset) {
  if ((targetNode?.nodeType === 1 ? targetNode : targetNode?.parentElement)?.closest?.(".block-translation")) return 0;
  const root = blockEl.querySelector(".block-content") || blockEl;
  let acc = 0;
  let found = false;

  function walk(node) {
    if (found) return;
    if (node.nodeType === 1) {
      if (node.classList?.contains("block-translation")) return;
      const atomicLen = node.getAttribute?.("data-utf16-len");
      if (atomicLen !== null && atomicLen !== undefined) {
        if (node === targetNode || node.contains(targetNode)) {
          found = true;
          return;
        }
        acc += Number(atomicLen) || 1;
        return;
      }
      if (node === targetNode) {
        for (let i = 0; i < Math.min(targetOffset, node.childNodes.length); i++) {
          walk(node.childNodes[i]);
        }
        found = true;
        return;
      }
      for (let i = 0; i < node.childNodes.length; i++) {
        walk(node.childNodes[i]);
        if (found) return;
      }
      return;
    }
    if (node.nodeType === 3) {
      const len = (node.nodeValue || "").length;
      if (node === targetNode) {
        acc += Math.max(0, Math.min(len, targetOffset));
        found = true;
        return;
      }
      acc += len;
    }
  }

  walk(root);
  return acc;
}

/**
 * Finds the DOM node (or text node + UTF-16 offset) inside a `.doc-block`
 * corresponding to `targetUtf16` code units in `Block::layout_text()`.
 */
export function domPointFromUtf16Offset(blockEl, targetUtf16) {
  const root = blockEl.querySelector(".block-content") || blockEl;
  let remaining = Math.max(0, Number(targetUtf16) || 0);
  let match = null;
  let tail = null;

  function walk(node) {
    if (match) return;
    if (node.nodeType === 1) {
      if (node.classList?.contains("block-translation")) return;
      const atomicLen = node.getAttribute?.("data-utf16-len");
      if (atomicLen !== null && atomicLen !== undefined) {
        const n = Number(atomicLen) || 1;
        if (remaining < n) {
          match = { node, offset: 0, element: node };
          return;
        }
        remaining -= n;
        tail = { node, offset: 0, element: node };
        return;
      }
      for (let i = 0; i < node.childNodes.length; i++) {
        walk(node.childNodes[i]);
        if (match) return;
      }
      return;
    }
    if (node.nodeType === 3) {
      const len = (node.nodeValue || "").length;
      if (remaining < len) {
        match = { node, offset: remaining, element: null };
        return;
      }
      remaining -= len;
      tail = { node, offset: len, element: null };
    }
  }

  walk(root);
  // At a boundary prefer the following run, but the end of the last
  // text node still has a valid caret position.
  return match || (remaining === 0 ? tail : null);
}
