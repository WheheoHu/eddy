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

export function renderRunsHtml(runs) {
  if (!Array.isArray(runs) || runs.length === 0) return "";
  let out = "";
  for (const run of runs) {
    if (!run) continue;
    let piece;
    if (run.math) {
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

function renderTranslationHtml(text) {
  if (!text) return "";
  const runs = parseTranslatedRuns(text);
  return `<div class="block-translation">${renderRunsHtml(runs)}</div>`;
}

export function renderBlocksHtml(blocks, options = {}) {
  if (!Array.isArray(blocks) || blocks.length === 0) return "";
  const readingMode =
    options.readingMode || (options.showTranslation ? "bilingual" : "original");
  const showTr = readingMode !== "original";
  const segs = options.segments || {};
  let out = "";

  for (const block of blocks) {
    if (!block || !block.kind) continue;
    const idAttr = escapeAttr(block.id || "");
    const quoteDepth = Math.min(4, Number(block.quote_depth) || 0);
    const qAttr = quoteDepth > 0 ? ` data-quote-depth="${quoteDepth}"` : "";
    const kind = block.kind;
    const tr = showTr && segs[block.id] ? renderTranslationHtml(segs[block.id]) : "";
    const trCls = tr ? " has-translation" : "";

    switch (kind.type) {
      case "heading": {
        const lvl = Math.min(6, Math.max(2, (Number(kind.level) || 2) + 1));
        out += `<div class="doc-block doc-heading${trCls}" data-block-id="${idAttr}"${qAttr}><h${lvl} class="block-content">${renderRunsHtml(kind.runs)}</h${lvl}>${tr}</div>`;
        break;
      }
      case "paragraph": {
        out += `<div class="doc-block doc-paragraph${trCls}" data-block-id="${idAttr}"${qAttr}><p class="block-content">${renderRunsHtml(kind.runs)}</p>${tr}</div>`;
        break;
      }
      case "list_item": {
        const depth = Math.min(6, Number(kind.depth) || 0);
        const marker = kind.marker
          ? kind.ordered
            ? `${Number(kind.index) || 1}.`
            : "\u2022"
          : "";
        out += `<div class="doc-block doc-list-item${trCls}" data-block-id="${idAttr}" data-list-depth="${depth}"${qAttr}><span class="list-marker" aria-hidden="true">${escapeHtml(marker)}</span><div class="list-body"><div class="block-content">${renderRunsHtml(kind.runs)}</div>${tr}</div></div>`;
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
        const capRuns = renderRunsHtml(kind.caption);
        const capTr = showTr && segs[`${block.id}#caption`]
          ? renderTranslationHtml(segs[`${block.id}#caption`])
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
        out += `<figure class="doc-block doc-image" data-block-id="${idAttr}"${qAttr}><img src="${escapeAttr(proxy)}" data-orig-src="${escapeAttr(origSrc)}" alt="${alt}" loading="lazy" class="reader-img"${dimAttrs}>${capHtml}</figure>`;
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
            const cellTr = showTr && segs[`${block.id}#r${r}c${c}`]
              ? renderTranslationHtml(segs[`${block.id}#r${r}c${c}`])
              : "";
            const cellRuns = renderRunsHtml(cell.runs);
            if (cellTr && readingMode === "translation") {
              cellsHtml += `<${tag}${cs}${rs} class="has-translation"><span class="cell-original">${cellRuns}</span>${cellTr}</${tag}>`;
            } else {
              cellsHtml += `<${tag}${cs}${rs}>${cellRuns}${cellTr}</${tag}>`;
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

  function walk(node) {
    if (match) return;
    if (node.nodeType === 1) {
      if (node.classList?.contains("block-translation")) return;
      const atomicLen = node.getAttribute?.("data-utf16-len");
      if (atomicLen !== null && atomicLen !== undefined) {
        const n = Number(atomicLen) || 1;
        if (remaining <= n) {
          match = { node, offset: 0, element: node };
          return;
        }
        remaining -= n;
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
      if (remaining <= len) {
        match = { node, offset: remaining, element: null };
        return;
      }
      remaining -= len;
    }
  }

  walk(root);
  return match;
}
