use std::collections::HashMap;
use std::sync::LazyLock;

use eddy_model::{
    Block, BlockKind, Document, EPUB_SCHEME, HighlightSpan, MediaKind, PDF_SCHEME, Run, TableCell,
    TableImage, TableRow, ids::sha256_hex, style,
};
use regex::Regex;
use scraper::{ElementRef, Html, Node};
use url::Url;

use crate::highlight::highlight;
use crate::math;

#[derive(Clone, Debug, Default)]
pub struct ConvertOptions<'a> {
    /// URL the HTML came from; relative links and images resolve against it.
    pub base_url: Option<&'a str>,
    /// Item title. A leading heading repeating it is dropped.
    pub title: Option<&'a str>,
}

/// Converts untrusted HTML into a document. Only semantic structure survives:
/// scripts, styles, forms and presentational markup are dropped.
pub fn html_to_document(html: &str, opts: &ConvertOptions) -> Document {
    let parsed = Html::parse_document(html);
    let base = opts.base_url.and_then(|b| Url::parse(b).ok());
    let mut c = Converter::new(base);
    let root = parsed.root_element();
    let body = root
        .children()
        .filter_map(ElementRef::wrap)
        .find(|e| e.value().name() == "body")
        .unwrap_or(root);
    c.walk_children(body);
    c.flush();

    let mut blocks = math::split_raw_tex(c.blocks);
    drop_title_heading(&mut blocks, opts.title);
    Document {
        schema_version: crate::SCHEMA_VERSION,
        blocks: assign_ids(blocks),
        pages: Vec::new(),
    }
}

struct ListCtx {
    ordered: bool,
    next_index: u32,
}

struct ItemCtx {
    ordered: bool,
    depth: u8,
    index: u32,
    marker_used: bool,
}

struct Converter {
    base: Option<Url>,
    blocks: Vec<(u8, u8, BlockKind)>,
    runs: Vec<Run>,
    style: u16,
    link: Option<String>,
    quote_depth: u8,
    comment_depth: u8,
    lists: Vec<ListCtx>,
    item: Option<ItemCtx>,
    in_pre: bool,
    in_captioned_figure: bool,
    /// Inside a table used for layout: its cells are blocks of their own.
    in_layout_table: u8,
}

const DISCARD: &[&str] = &[
    "head", "title", "style", "noscript", "template", "form", "input", "button", "select",
    "textarea", "canvas", "object", "embed", "link", "meta", "base", "map", "dialog", "nav",
    "menu",
];

const BLOCK_CONTAINERS: &[&str] = &[
    "p", "div", "section", "article", "main", "header", "footer", "aside", "address", "center",
    "details", "dl", "dd", "fieldset", "hgroup", "body", "html",
];

impl Converter {
    fn new(base: Option<Url>) -> Self {
        Converter {
            base,
            blocks: Vec::new(),
            runs: Vec::new(),
            style: 0,
            link: None,
            quote_depth: 0,
            comment_depth: 0,
            lists: Vec::new(),
            item: None,
            in_pre: false,
            in_captioned_figure: false,
            in_layout_table: 0,
        }
    }

    fn walk_children(&mut self, el: ElementRef) {
        for child in el.children() {
            match child.value() {
                Node::Text(text) => self.push_text(text),
                Node::Element(_) => {
                    if let Some(e) = ElementRef::wrap(child) {
                        self.element(e);
                    }
                }
                _ => {}
            }
        }
    }

    fn element(&mut self, el: ElementRef) {
        let name = el.value().name();
        if el.value().attr("hidden").is_some() {
            return;
        }
        if let Some(handled) = self.math_element(el)
            && handled
        {
            return;
        }
        if DISCARD.contains(&name) {
            return;
        }
        if el.value().attr("data-eddy-comment").is_some() {
            self.comment_section(el);
            return;
        }
        match name {
            "script" => {}
            "br" => {
                if self
                    .runs
                    .last()
                    .is_some_and(|r| !r.math && r.image.is_none() && r.text.ends_with('\n'))
                {
                    self.flush();
                } else {
                    self.push_raw("\n");
                }
            }
            "hr" => {
                self.flush();
                self.emit(BlockKind::Rule);
            }
            "img" => self.image(el),
            "svg" => self.svg(el),
            "picture" => {
                if let Some(img) = first_descendant(el, "img") {
                    self.image(img);
                }
            }
            "figure" => self.figure(el),
            "pre" => self.pre(el),
            "blockquote" => {
                self.flush();
                self.quote_depth = self.quote_depth.saturating_add(1);
                self.walk_children(el);
                self.flush();
                self.quote_depth -= 1;
            }
            "ul" | "ol" | "dir" => {
                self.flush();
                let start = el
                    .value()
                    .attr("start")
                    .and_then(|s| s.trim().parse().ok())
                    .unwrap_or(1);
                self.lists.push(ListCtx {
                    ordered: name == "ol",
                    next_index: start,
                });
                let saved = self.item.take();
                self.walk_children(el);
                self.flush();
                self.item = saved;
                self.lists.pop();
            }
            "li" => self.list_item(el),
            "table" => self.table(el),
            "video" | "audio" => self.media(
                el,
                if name == "video" {
                    MediaKind::Video
                } else {
                    MediaKind::Audio
                },
            ),
            "iframe" => {
                if let Some(src) = el.value().attr("src").and_then(|s| self.resolve(s)) {
                    self.flush();
                    self.emit(BlockKind::Media {
                        media: MediaKind::Embed,
                        src,
                        poster: None,
                        title: el.value().attr("title").map(str::to_string),
                    });
                }
            }
            "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => {
                self.flush();
                let level = name[1..].parse().unwrap_or(2);
                self.walk_children(el);
                let runs = self.take_runs();
                if !runs.is_empty() {
                    self.emit(BlockKind::Heading { level, runs });
                }
            }
            "dt" | "summary" => {
                self.flush();
                self.with_style(style::BOLD, |c| c.walk_children(el));
                self.flush();
            }
            // Cells of a layout table don't run into each other. (A data
            // table's cells never get here: `table` collects their runs.)
            "td" | "th" | "caption" if self.in_layout_table > 0 => {
                self.flush();
                self.walk_children(el);
                self.flush();
            }
            "a" if is_permalink(el) => {}
            "a" => {
                let href = el
                    .value()
                    .attr("href")
                    .and_then(|h| self.resolve_link(h))
                    .or_else(|| self.link.clone());
                let saved = std::mem::replace(&mut self.link, href);
                self.walk_children(el);
                self.link = saved;
            }
            "q" => {
                self.push_text("“");
                self.walk_children(el);
                self.push_text("”");
            }
            _ => {
                if let Some(flag) = inline_style(name) {
                    self.with_style(flag, |c| c.walk_children(el));
                } else if BLOCK_CONTAINERS.contains(&name) {
                    self.flush();
                    self.walk_children(el);
                    self.flush();
                } else {
                    self.walk_children(el);
                }
            }
        }
    }

    /// Returns `Some(true)` when the element was consumed as a formula.
    fn math_element(&mut self, el: ElementRef) -> Option<bool> {
        let name = el.value().name();
        let classes: Vec<&str> = el.value().classes().collect();
        if classes.iter().any(|c| {
            *c == "MathJax_Preview"
                || *c == "MathJax"
                || *c == "MathJax_Display"
                || *c == "MathJax_SVG"
        }) {
            return Some(true);
        }
        let (tex, display) = if classes.contains(&"katex-display") {
            (math::tex_in(el)?, true)
        } else if classes.contains(&"katex") {
            (math::tex_in(el)?, false)
        } else if name == "mjx-container" {
            let display = el.value().attr("display") == Some("true");
            (math::tex_in(el)?, display)
        } else if name == "math" {
            let display = el.value().attr("display") == Some("block");
            (math::tex_in(el)?, display)
        } else if name == "script" {
            let ty = el.value().attr("type")?;
            if !ty.starts_with("math/tex") {
                return None;
            }
            let tex = el.text().collect::<String>().trim().to_string();
            (tex, ty.contains("mode=display"))
        } else {
            return None;
        };
        if tex.is_empty() {
            return Some(true);
        }
        if display {
            self.flush();
            self.emit(BlockKind::Math { tex });
        } else {
            let mut run = Run::math(tex);
            run.link = self.link.clone();
            self.runs.push(run);
        }
        Some(true)
    }

    fn with_style(&mut self, flag: u16, f: impl FnOnce(&mut Self)) {
        let saved = self.style;
        self.style |= flag;
        f(self);
        self.style = saved;
    }

    fn push_text(&mut self, text: &str) {
        if self.in_pre {
            self.push_raw(text);
            return;
        }
        let mut normalized = String::with_capacity(text.len());
        let mut last_space = self.ends_with_space();
        let mut chars = text.chars().peekable();
        while let Some(ch) = chars.next() {
            if ch == SOFT_BREAK {
                continue;
            }
            if ch.is_whitespace() && ch != '\u{a0}' {
                let mut wrapped = ch == '\n' || ch == '\r';
                while let Some(&next) = chars.peek() {
                    if !next.is_whitespace() || next == '\u{a0}' {
                        break;
                    }
                    wrapped |= next == '\n' || next == '\r';
                    chars.next();
                }
                if !last_space {
                    normalized.push(if wrapped { SOFT_BREAK } else { ' ' });
                    last_space = true;
                }
            } else {
                normalized.push(ch);
                last_space = false;
            }
        }
        if !normalized.is_empty() {
            self.push_raw(&normalized);
        }
    }

    fn ends_with_space(&self) -> bool {
        match self.runs.last() {
            None => true,
            Some(r) => !r.math && r.image.is_none() && r.text.ends_with([' ', '\n', SOFT_BREAK]),
        }
    }

    fn push_raw(&mut self, text: &str) {
        if let Some(last) = self.runs.last_mut()
            && !last.math
            && last.image.is_none()
            && last.style == self.style
            && last.link == self.link
        {
            last.text.push_str(text);
            return;
        }
        self.runs.push(Run {
            text: text.to_string(),
            style: self.style,
            link: self.link.clone(),
            math: false,
            image: None,
        });
    }

    fn take_runs(&mut self) -> Vec<Run> {
        let mut runs = std::mem::take(&mut self.runs);
        resolve_soft_breaks(&mut runs);
        if let Some(first) = runs.iter_mut().find(|r| !r.math && r.image.is_none()) {
            let trimmed = first.text.trim_start_matches([' ', '\n']).to_string();
            first.text = trimmed;
        }
        if let Some(last) = runs.iter_mut().rev().find(|r| !r.math && r.image.is_none()) {
            let trimmed = last.text.trim_end_matches([' ', '\n']).to_string();
            last.text = trimmed;
        }
        runs.retain(|r| r.math || r.image.is_some() || !r.text.is_empty());
        if runs
            .iter()
            .all(|r| !r.math && r.image.is_none() && r.text.trim().is_empty())
        {
            return Vec::new();
        }
        runs
    }

    fn flush(&mut self) {
        let runs = self.take_runs();
        if runs.is_empty() {
            return;
        }
        let kind = match self.item.as_mut() {
            Some(item) => {
                let marker = !item.marker_used;
                item.marker_used = true;
                BlockKind::ListItem {
                    ordered: item.ordered,
                    depth: item.depth,
                    index: item.index,
                    marker,
                    runs,
                }
            }
            None => BlockKind::Paragraph { runs },
        };
        self.emit(kind);
    }

    fn emit(&mut self, kind: BlockKind) {
        self.blocks
            .push((self.quote_depth, self.comment_depth, kind));
    }

    fn comment_section(&mut self, el: ElementRef) {
        self.flush();
        let attrs = el.value();
        let depth = attrs
            .attr("data-depth")
            .and_then(|s| s.trim().parse::<u8>().ok())
            .unwrap_or_else(|| self.comment_depth.saturating_add(1))
            .max(1);
        let opt = |name: &str| {
            attrs
                .attr(name)
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string)
        };
        let author = opt("data-author").unwrap_or_default();
        let is_op = matches!(attrs.attr("data-op"), Some("1" | "true"));
        let floor = opt("data-floor");
        let time = opt("data-time");
        let score = opt("data-score");

        let saved_comment = self.comment_depth;
        let saved_quote = self.quote_depth;
        self.comment_depth = depth;
        self.quote_depth = 0;

        self.emit(BlockKind::CommentHeader {
            author,
            is_op,
            floor,
            time,
            score,
        });
        self.walk_children(el);
        self.flush();

        self.comment_depth = saved_comment;
        self.quote_depth = saved_quote;
    }

    fn list_item(&mut self, el: ElementRef) {
        self.flush();
        let depth = self.lists.len().saturating_sub(1) as u8;
        let (ordered, index) = match self.lists.last_mut() {
            Some(list) => {
                let index = el
                    .value()
                    .attr("value")
                    .and_then(|v| v.parse().ok())
                    .unwrap_or(list.next_index);
                list.next_index = index + 1;
                (list.ordered, index)
            }
            None => (false, 1),
        };
        let saved = self.item.replace(ItemCtx {
            ordered,
            depth,
            index,
            marker_used: false,
        });
        self.walk_children(el);
        self.flush();
        self.item = saved;
    }

    fn image(&mut self, el: ElementRef) {
        let Some(src) = image_source(el).and_then(|s| self.resolve(&s)) else {
            return;
        };
        let width = dimension(el, "width");
        let height = dimension(el, "height");
        if width.is_some_and(|w| w <= 2) || height.is_some_and(|h| h <= 2) {
            return;
        }
        let alt: String = el
            .value()
            .attr("alt")
            .unwrap_or("")
            .trim()
            .chars()
            .take(500)
            .collect();
        if !self.in_captioned_figure
            && is_inline_emoji(el, &src, &alt, width, height, !self.runs.is_empty())
        {
            let mut run = Run::inline_image(src, alt);
            run.link = self.link.clone();
            self.runs.push(run);
            return;
        }
        self.flush();
        self.emit(BlockKind::Image {
            src,
            alt,
            width,
            height,
            caption: Vec::new(),
        });
    }

    /// Inline `<svg>`: LaTeXML wraps raster figures inside `<svg><foreignObject><img>`,
    /// so any embedded `<img>` is emitted directly; otherwise a large vector
    /// diagram/plot becomes a self-contained SVG data-URI image.
    fn svg(&mut self, el: ElementRef) {
        let imgs: Vec<ElementRef> = el
            .descendants()
            .skip(1)
            .filter_map(ElementRef::wrap)
            .filter(|e| e.value().name() == "img")
            .collect();
        if !imgs.is_empty() {
            for img in imgs {
                self.image(img);
            }
            return;
        }
        if crate::svg::is_figure_svg(el)
            && let Some((src, width, height)) = crate::svg::svg_to_data_uri(el)
        {
            self.flush();
            self.emit(BlockKind::Image {
                src,
                alt: String::new(),
                width: Some(width),
                height: Some(height),
                caption: Vec::new(),
            });
            return;
        }
        // Small LaTeXML label/colorbar SVGs (e.g. "FOV", "0.24 px", "OpenCV-14",
        // rotated row labels) hold their readable text inside `<foreignObject>`.
        if el.value().classes().any(|c| c == "ltx_picture")
            && let Some(label) = crate::svg::svg_label_text(el)
        {
            if !self.ends_with_space() {
                self.push_raw(" · ");
            }
            self.push_text(&label);
        }
    }

    fn figure(&mut self, el: ElementRef) {
        self.flush();
        let caption = el
            .children()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().name() == "figcaption")
            .map(|cap| self.collect_runs(cap))
            .unwrap_or_default();
        let before = self.blocks.len();
        // The caption is attached after walking the figure. Keep its image
        // available as a block even when its dimensions suggest an icon.
        let was_captioned = std::mem::replace(&mut self.in_captioned_figure, !caption.is_empty());
        for child in el.children() {
            match child.value() {
                Node::Element(e) if e.name() == "figcaption" => {}
                Node::Element(_) => {
                    if let Some(e) = ElementRef::wrap(child) {
                        self.element(e);
                    }
                }
                Node::Text(t) => self.push_text(t),
                _ => {}
            }
        }
        self.in_captioned_figure = was_captioned;
        self.flush();
        if caption.is_empty() {
            return;
        }
        let attached = self.blocks[before..]
            .iter_mut()
            .rev()
            .find_map(|(_, _, kind)| match kind {
                BlockKind::Image { caption: c, .. } if c.is_empty() => Some(c),
                _ => None,
            });
        match attached {
            Some(slot) => *slot = caption,
            None => {
                let runs = caption.into_iter().map(|mut r| {
                    r.style |= style::SMALL;
                    r
                });
                self.emit(BlockKind::Paragraph {
                    runs: runs.collect(),
                });
            }
        }
    }

    fn pre(&mut self, el: ElementRef) {
        self.flush();
        let language = code_language(el);
        let mut text = String::new();
        collect_pre_text(el, &mut text);
        let text = text
            .trim_end_matches('\n')
            .trim_start_matches('\n')
            .to_string();
        if text.trim().is_empty() {
            return;
        }
        let (language, highlights) = highlight_code(language, &text);
        self.emit(BlockKind::Code {
            language,
            text,
            highlights,
        });
    }

    fn table(&mut self, el: ElementRef) {
        self.flush();
        if is_equation_table(el) && self.equation_table(el) {
            return;
        }
        let rows: Vec<ElementRef> = table_rows(el);
        if !is_data_table(el, &rows) {
            // Layout table: keep its content as ordinary blocks, each
            // cell's apart from the next.
            self.in_layout_table = self.in_layout_table.saturating_add(1);
            self.walk_children(el);
            self.flush();
            self.in_layout_table -= 1;
            return;
        }
        let mut out = Vec::new();
        for row in rows {
            let cells = cells(row)
                .into_iter()
                .map(|cell| {
                    let (runs, images) = self.collect_cell(cell);
                    TableCell {
                        header: cell.value().name() == "th",
                        colspan: span(cell, "colspan"),
                        rowspan: span(cell, "rowspan"),
                        runs,
                        images,
                    }
                })
                .collect::<Vec<_>>();
            if !cells.is_empty() {
                out.push(TableRow { cells });
            }
        }
        if !out.is_empty() {
            self.emit(BlockKind::Table { rows: out });
        }
    }

    /// LaTeXML lays out displayed equations and `align` groups as tables
    /// (`ltx_eqn_table`) with padding and equation-number cells. Converts them
    /// into `BlockKind::Math`, keeping alignment and equation tags instead of
    /// turning them into data tables or orphaned `(1)` paragraphs.
    fn equation_table(&mut self, el: ElementRef) -> bool {
        let mut parsed_rows: Vec<(Vec<String>, Option<String>)> = Vec::new();
        for row in table_rows(el) {
            let mut cols: Vec<String> = Vec::new();
            let mut eqno: Option<String> = None;
            for cell in cells(row) {
                let classes: Vec<&str> = cell.value().classes().collect();
                if classes
                    .iter()
                    .any(|c| *c == "ltx_eqn_center_padleft" || *c == "ltx_eqn_center_padright")
                {
                    continue;
                }
                if classes.contains(&"ltx_eqn_eqno") {
                    let num = cell
                        .text()
                        .collect::<String>()
                        .split_whitespace()
                        .collect::<Vec<_>>()
                        .join(" ");
                    let num = num.replace(['{', '}'], "");
                    if !num.is_empty() {
                        eqno = Some(num);
                    }
                    continue;
                }
                if let Some(tex) = equation_cell_tex(cell) {
                    cols.push(tex);
                } else if !cols.is_empty() || classes.contains(&"ltx_td") {
                    cols.push(String::new());
                }
            }
            // Trim trailing empty alignment placeholders.
            while cols.last().is_some_and(String::is_empty) {
                cols.pop();
            }
            if cols.iter().any(|c| !c.is_empty()) {
                parsed_rows.push((cols, eqno));
            }
        }
        if parsed_rows.is_empty() {
            return false;
        }
        if parsed_rows.len() == 1 {
            let (cols, eqno) = parsed_rows.pop().unwrap();
            let mut tex = cols
                .into_iter()
                .filter(|c| !c.is_empty())
                .collect::<Vec<_>>()
                .join(" ");
            if let Some(tag) = eqno {
                tex.push_str(&format!("\\tag*{{{tag}}}"));
            }
            self.emit(BlockKind::Math { tex });
            return true;
        }
        let eqnos: Vec<&str> = parsed_rows
            .iter()
            .filter_map(|(_, e)| e.as_deref())
            .collect();
        let max_cols = parsed_rows.iter().map(|(c, _)| c.len()).max().unwrap_or(0);
        if eqnos.len() <= 1 && max_cols <= 2 {
            let lines: Vec<String> = parsed_rows
                .iter()
                .map(|(cols, _)| match cols.as_slice() {
                    [a, b] => format!("{a} & {b}"),
                    [a] => format!("& {a}"),
                    _ => String::new(),
                })
                .filter(|s| !s.is_empty())
                .collect();
            let mut tex = format!(
                "\\begin{{aligned}} {} \\end{{aligned}}",
                lines.join(" \\\\ ")
            );
            if let Some(tag) = eqnos.first() {
                tex.push_str(&format!("\\tag*{{{tag}}}"));
            }
            self.emit(BlockKind::Math { tex });
            return true;
        }
        for (cols, eqno) in parsed_rows {
            let mut tex = cols
                .into_iter()
                .filter(|c| !c.is_empty())
                .collect::<Vec<_>>()
                .join(" ");
            if let Some(tag) = eqno {
                tex.push_str(&format!("\\tag*{{{tag}}}"));
            }
            if !tex.is_empty() {
                self.emit(BlockKind::Math { tex });
            }
        }
        true
    }

    fn media(&mut self, el: ElementRef, media: MediaKind) {
        let src = el
            .value()
            .attr("src")
            .map(str::to_string)
            .or_else(|| {
                first_descendant(el, "source")
                    .and_then(|s| s.value().attr("src").map(str::to_string))
            })
            .and_then(|s| self.resolve(&s));
        let Some(src) = src else { return };
        self.flush();
        let poster = el.value().attr("poster").and_then(|p| self.resolve(p));
        let title = el.value().attr("title").map(str::to_string);
        self.emit(BlockKind::Media {
            media,
            src,
            poster,
            title,
        });
    }

    /// Converts an element's content into inline runs without emitting blocks.
    fn collect_runs(&mut self, el: ElementRef) -> Vec<Run> {
        self.collect_cell(el).0
    }

    /// Converts a table cell's content into inline runs plus any embedded
    /// images (for multi-panel figure grids such as arXiv comparison matrices).
    fn collect_cell(&mut self, el: ElementRef) -> (Vec<Run>, Vec<TableImage>) {
        let saved_runs = std::mem::take(&mut self.runs);
        let saved_blocks = self.blocks.len();
        let saved_item = self.item.take();
        self.walk_children(el);
        // Block-level content inside a cell collapses to inline runs or cell images.
        let extra: Vec<(u8, u8, BlockKind)> = self.blocks.drain(saved_blocks..).collect();
        let mut runs = Vec::new();
        let mut images = Vec::new();
        for (_, _, kind) in extra {
            match kind {
                BlockKind::Image {
                    src,
                    alt,
                    width,
                    height,
                    caption,
                } => {
                    images.push(TableImage {
                        src,
                        alt,
                        width,
                        height,
                    });
                    if !caption.is_empty() {
                        if !runs.is_empty() {
                            runs.push(Run::text(" "));
                        }
                        runs.extend(caption);
                    }
                }
                other => {
                    if let Some(r) = other.runs() {
                        if !runs.is_empty() {
                            runs.push(Run::text(" "));
                        }
                        runs.extend(r.iter().cloned());
                    }
                }
            }
        }
        if !runs.is_empty() && !self.runs.is_empty() {
            runs.push(Run::text(if images.is_empty() { " " } else { " · " }));
        }
        runs.extend(std::mem::take(&mut self.runs));
        self.runs = runs;
        let out = self.take_runs();
        self.runs = saved_runs;
        self.item = saved_item;
        (out, images)
    }

    fn resolve(&self, href: &str) -> Option<String> {
        let href = href.trim();
        if href.is_empty() || href.starts_with("data:") {
            return None;
        }
        let url = match &self.base {
            Some(base) => base.join(href).ok()?,
            None => Url::parse(href).ok()?,
        };
        // Files of an imported book or PDF stay addressable inside it; a
        // page from elsewhere cannot point into the library this way.
        let in_archive = matches!(url.scheme(), EPUB_SCHEME | PDF_SCHEME)
            && self
                .base
                .as_ref()
                .is_some_and(|b| b.scheme() == url.scheme());
        (matches!(url.scheme(), "http" | "https") || in_archive).then(|| url.to_string())
    }

    fn resolve_link(&self, href: &str) -> Option<String> {
        let href = href.trim();
        if href.starts_with("mailto:") {
            return Some(href.to_string());
        }
        if href.starts_with('#') {
            return None;
        }
        self.resolve(href)
    }
}

fn inline_style(name: &str) -> Option<u16> {
    Some(match name {
        "strong" | "b" => style::BOLD,
        "em" | "i" | "cite" | "dfn" | "var" => style::ITALIC,
        "code" | "kbd" | "samp" | "tt" => style::CODE,
        "s" | "del" | "strike" => style::STRIKE,
        "u" | "ins" => style::UNDERLINE,
        "sup" => style::SUPERSCRIPT,
        "sub" => style::SUBSCRIPT,
        "small" => style::SMALL,
        "mark" => style::MARK,
        _ => return None,
    })
}

/// Heading permalink anchors ("¶", "#") that docs generators append.
fn is_permalink(el: ElementRef) -> bool {
    let classy = el.value().classes().any(|c| {
        matches!(
            c,
            "headerlink"
                | "anchor"
                | "anchor-link"
                | "permalink"
                | "heading-anchor"
                | "header-anchor"
                | "hash-link"
        )
    });
    let text: String = el.text().collect();
    classy || matches!(text.trim(), "¶" | "#" | "§" | "🔗")
}

fn first_descendant<'a>(el: ElementRef<'a>, name: &str) -> Option<ElementRef<'a>> {
    el.descendants()
        .skip(1)
        .filter_map(ElementRef::wrap)
        .find(|e| e.value().name() == name)
}

/// Lazy image URLs in order of preference, also used before Readability
/// removes images it considers empty.
pub const LAZY_IMAGE_ATTRS: &[&str] = &[
    "data-src",
    "data-original",
    "data-lazy-src",
    "data-url",
    "data-delayed-url",
];

fn image_source(el: ElementRef) -> Option<String> {
    let attr = |name: &str| {
        el.value()
            .attr(name)
            .map(str::trim)
            .filter(|s| !s.is_empty())
    };
    let src = attr("src");
    let placeholder = src.is_none_or(|s| {
        s.starts_with("data:") || s.contains("placeholder") || s.contains("blank.gif")
    });
    if placeholder {
        for name in LAZY_IMAGE_ATTRS {
            if let Some(v) = attr(name) {
                return Some(v.to_string());
            }
        }
        for name in ["data-srcset", "srcset"] {
            if let Some(v) = attr(name).and_then(largest_srcset) {
                return Some(v);
            }
        }
    }
    src.map(str::to_string)
}

fn largest_srcset(srcset: &str) -> Option<String> {
    srcset
        .split(',')
        .filter_map(|candidate| {
            let mut parts = candidate.split_whitespace();
            let url = parts.next()?;
            let weight = parts
                .next()
                .and_then(|d| d.trim_end_matches(['w', 'x']).parse::<f64>().ok())
                .unwrap_or(1.0);
            Some((weight, url.to_string()))
        })
        .max_by(|a, b| a.0.total_cmp(&b.0))
        .map(|(_, url)| url)
}

fn dimension(el: ElementRef, name: &str) -> Option<u32> {
    el.value()
        .attr(name)?
        .trim()
        .trim_end_matches("px")
        .parse()
        .ok()
}

fn span(el: ElementRef, name: &str) -> u16 {
    el.value()
        .attr(name)
        .and_then(|v| v.trim().parse().ok())
        .filter(|v| (1..=50).contains(v))
        .unwrap_or(1)
}

/// Highlights with the declared language; a block that doesn't say, or
/// says something there is no grammar for, is highlighted as the language
/// it looks like. A block without a language takes the guessed one as its
/// own, so the reader can show and correct it.
pub(crate) fn highlight_code(
    declared: Option<String>,
    text: &str,
) -> (Option<String>, Vec<HighlightSpan>) {
    if let Some(lang) = declared.as_deref()
        && crate::highlight::knows_language(lang)
    {
        let highlights = highlight(text, lang);
        return (declared, highlights);
    }
    match crate::guess::guess_language(text) {
        Some(guess) => {
            let highlights = highlight(text, guess);
            (declared.or_else(|| Some(guess.to_string())), highlights)
        }
        None => (declared, Vec::new()),
    }
}

fn code_language(pre: ElementRef) -> Option<String> {
    let mut candidates = vec![pre];
    if let Some(code) = first_descendant(pre, "code") {
        candidates.push(code);
    }
    for el in candidates {
        if let Some(lang) = el
            .value()
            .attr("data-lang")
            .or(el.value().attr("data-language"))
        {
            return Some(lang.to_lowercase());
        }
        for class in el.value().classes() {
            for prefix in ["language-", "lang-", "highlight-source-", "brush:"] {
                if let Some(rest) = class.strip_prefix(prefix)
                    && !rest.is_empty()
                {
                    return Some(rest.to_lowercase());
                }
            }
        }
    }
    None
}

fn collect_pre_text(el: ElementRef, out: &mut String) {
    for child in el.children() {
        match child.value() {
            Node::Text(t) => out.push_str(t),
            Node::Element(e) if e.name() == "br" => out.push('\n'),
            Node::Element(_) => {
                if let Some(e) = ElementRef::wrap(child) {
                    collect_pre_text(e, out);
                    if matches!(e.value().name(), "div" | "p") && !out.ends_with('\n') {
                        out.push('\n');
                    }
                }
            }
            _ => {}
        }
    }
}

fn is_equation_table(table: ElementRef) -> bool {
    table
        .value()
        .classes()
        .any(|c| matches!(c, "ltx_eqn_table" | "ltx_equation" | "ltx_equationgroup"))
}

fn equation_cell_tex(cell: ElementRef) -> Option<String> {
    if let Some(math) = first_descendant(cell, "math")
        && let Some(tex) = math::tex_in(math)
        && !tex.is_empty()
    {
        return Some(tex);
    }
    let text = cell.text().collect::<String>().trim().to_string();
    for (open, close) in [("\\[", "\\]"), ("\\(", "\\)"), ("$$", "$$")] {
        if let Some(inner) = text.strip_prefix(open).and_then(|r| r.strip_suffix(close)) {
            let tex = math::normalize_tex(inner);
            if !tex.is_empty() {
                return Some(tex);
            }
        }
    }
    None
}

/// Tables holding figure images or standalone vector diagrams (such as LaTeXML
/// multi-panel figures) are layout grids, not text data tables.
fn has_figure_media(table: ElementRef) -> bool {
    table
        .descendants()
        .skip(1)
        .filter_map(ElementRef::wrap)
        .any(|e| match e.value().name() {
            "img" => {
                let small = dimension(e, "width").is_some_and(|w| w <= 32)
                    && dimension(e, "height").is_some_and(|h| h <= 32);
                !small && image_source(e).is_some()
            }
            "svg" => crate::svg::is_figure_svg(e),
            _ => false,
        })
}

/// Whether a table holds data, to be shown as a grid, rather than laying
/// out a page (a comment thread, an old site's columns). Along the lines
/// of Readability: a table that says so (headers, a caption, a summary) is
/// data; one that says it is presentation, nests another table, has a
/// single row or column, or has paragraphs and lists inside its cells is
/// layout.
fn is_data_table(table: ElementRef, rows: &[ElementRef]) -> bool {
    let attrs = table.value();
    if attrs.attr("role") == Some("presentation") || attrs.attr("datatable") == Some("0") {
        return false;
    }
    let columns = rows.iter().map(|r| cells(*r).len()).max().unwrap_or(0);
    if has_figure_media(table) {
        // Multi-column figure grids (e.g. arXiv comparison matrices) stay as
        // tables with images in their cells; single-column stacks unwrap.
        return rows.len() >= 2 && columns >= 2;
    }
    if attrs.attr("summary").is_some_and(|s| !s.trim().is_empty())
        || first_descendant(table, "caption").is_some()
        || first_descendant(table, "thead").is_some()
        || first_descendant(table, "th").is_some()
    {
        return true;
    }
    if first_descendant(table, "table").is_some() {
        return false;
    }
    if rows.len() < 2 || columns < 2 {
        return false;
    }
    const BLOCKS: &[&str] = &[
        "p",
        "ul",
        "ol",
        "blockquote",
        "pre",
        "h1",
        "h2",
        "h3",
        "h4",
        "h5",
        "h6",
    ];
    !rows
        .iter()
        .flat_map(|r| cells(*r))
        .any(|cell| BLOCKS.iter().any(|b| first_descendant(cell, b).is_some()))
}

fn table_rows(table: ElementRef) -> Vec<ElementRef> {
    let mut rows = Vec::new();
    for child in table.children().filter_map(ElementRef::wrap) {
        match child.value().name() {
            "tr" => rows.push(child),
            "thead" | "tbody" | "tfoot" => rows.extend(
                child
                    .children()
                    .filter_map(ElementRef::wrap)
                    .filter(|e| e.value().name() == "tr"),
            ),
            _ => {}
        }
    }
    rows
}

fn cells(row: ElementRef) -> Vec<ElementRef> {
    row.children()
        .filter_map(ElementRef::wrap)
        .filter(|e| matches!(e.value().name(), "td" | "th"))
        .collect()
}

fn drop_title_heading(blocks: &mut Vec<(u8, u8, BlockKind)>, title: Option<&str>) {
    let Some(title) = title.map(normalize_title).filter(|t| !t.is_empty()) else {
        return;
    };
    if let Some(pos) = blocks
        .iter()
        .position(|(_, cd, k)| *cd == 0 && !matches!(k, BlockKind::Rule))
        && let (_, 0, BlockKind::Heading { runs, .. }) = &blocks[pos]
        && normalize_title(&eddy_model::runs_plain_text(runs)) == title
        && pos < 3
    {
        blocks.remove(pos);
    }
}

fn normalize_title(s: &str) -> String {
    s.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .to_lowercase()
}

/// Gives every block a stable ID derived from its kind and content, so editing
/// one block leaves the others' IDs (and anchors pointing at them) intact.
fn assign_ids(blocks: Vec<(u8, u8, BlockKind)>) -> Vec<Block> {
    let mut seen: HashMap<String, u32> = HashMap::new();
    blocks
        .into_iter()
        .map(|(quote_depth, comment_depth, kind)| {
            let key = match &kind {
                BlockKind::Image { src, .. } | BlockKind::Media { src, .. } => src.clone(),
                _ => Block {
                    id: String::new(),
                    quote_depth,
                    comment_depth,
                    kind: kind.clone(),
                }
                .plain_text(),
            };
            let digest = sha256_hex(
                format!(
                    "{}\u{1f}{}",
                    kind.tag(),
                    key.split_whitespace().collect::<Vec<_>>().join(" ")
                )
                .as_bytes(),
            );
            let base = format!("b{}", &digest[..10]);
            let n = seen.entry(base.clone()).or_insert(0);
            *n += 1;
            let id = if *n == 1 { base } else { format!("{base}-{n}") };
            Block {
                id,
                quote_depth,
                comment_depth,
                kind,
            }
        })
        .collect()
}

const INLINE_IMAGE: &str = "data-eddy-inline";
const SMALL_IMAGE: &str = "data-eddy-small";

/// Attribute to stamp before extraction strips class and style. A font-relative
/// emoji height survives on its own. Pixel sizes still need surrounding text.
pub fn inline_image_marker(classes: &str, style: &str) -> Option<&'static str> {
    if classes.split_ascii_whitespace().any(|c| {
        let lower = c.to_ascii_lowercase();
        matches!(lower.as_str(), "emoji" | "twemoji")
            || lower.starts_with("smile_")
            || lower.contains("emoticon")
            || lower.contains("smiley")
    }) {
        return Some(INLINE_IMAGE);
    }
    let mut marker = None;
    for decl in style.split(';') {
        let Some((name, value)) = decl.split_once(':') else {
            continue;
        };
        let name = name.trim();
        if !name.eq_ignore_ascii_case("height") && !name.eq_ignore_ascii_case("max-height") {
            continue;
        }
        let value = value.trim().to_ascii_lowercase();
        let value = value.trim_end_matches("!important").trim_end();
        if let Some(em) = value.strip_suffix("em").and_then(|v| v.parse::<f32>().ok())
            && (0.5..=1.5).contains(&em)
        {
            return Some(INLINE_IMAGE);
        }
        if let Some(px) = value.strip_suffix("px").and_then(|v| v.parse::<f32>().ok())
            && (3.0..=36.0).contains(&px)
        {
            marker = Some(SMALL_IMAGE);
        }
    }
    marker
}

/// Count complete emoji sequences, including joined pictographs and flag pairs.
/// The Emoji property alone also includes ASCII digits, '#' and '*'.
static EMOJI_ALT: LazyLock<Regex> = LazyLock::new(|| {
    let part = r"[\p{Emoji}&&\p{Extended_Pictographic}][\u{FE0E}\u{FE0F}]?\p{Emoji_Modifier}?";
    Regex::new(&format!(
        r"\A(?:\p{{Regional_Indicator}}{{2}}|{part}(?:\u{{200D}}{part})*){{1,2}}\z"
    ))
    .unwrap()
});

fn is_inline_emoji(
    el: ElementRef,
    src: &str,
    alt: &str,
    width: Option<u32>,
    height: Option<u32>,
    has_runs: bool,
) -> bool {
    let marker = inline_image_marker(
        el.attr("class").unwrap_or(""),
        el.attr("style").unwrap_or(""),
    );
    if el.attr(INLINE_IMAGE).is_some() || marker == Some(INLINE_IMAGE) {
        return true;
    }
    let path = src
        .split(['?', '#'])
        .next()
        .unwrap_or("")
        .to_ascii_lowercase();
    if [
        "/post/smile/",
        "/emoticons/",
        "/smilies/",
        "/emoji/",
        "/emojis/",
        "/twemoji/",
        "/twemoji@",
        "://twemoji.maxcdn.com/",
    ]
    .iter()
    .any(|pattern| path.contains(pattern))
    {
        return true;
    }
    if width.is_none_or(|w| w <= 96) && height.is_none_or(|h| h <= 96) && EMOJI_ALT.is_match(alt) {
        return true;
    }
    let small_height = marker == Some(SMALL_IMAGE) || el.attr(SMALL_IMAGE).is_some();
    let small = match (width, height) {
        (Some(w), Some(h)) => w <= 48 && h <= 48,
        (Some(w), None) => el.attr("height").is_none() && (w <= 36 || (w <= 48 && small_height)),
        (None, Some(h)) => el.attr("width").is_none() && h <= 36,
        (None, None) => small_height && el.attr("width").is_none(),
    };
    small && (has_runs || followed_by_inline_text(el))
}

/// A leading icon can be wrapped in a link or followed by styled text.
/// Stop at block boundaries so the next paragraph cannot qualify a diagram.
fn followed_by_inline_text(mut el: ElementRef) -> bool {
    let inline =
        |name| matches!(name, "a" | "span" | "picture" | "q") || inline_style(name).is_some();
    loop {
        for sibling in el.next_siblings() {
            match sibling.value() {
                Node::Text(t) if !t.trim().is_empty() => return true,
                Node::Element(e) => {
                    return inline(e.name())
                        && e.attr("hidden").is_none()
                        && ElementRef::wrap(sibling)
                            .is_some_and(|e| e.text().any(|t| !t.trim().is_empty()));
                }
                _ => {}
            }
        }
        let Some(parent) = el.parent().and_then(ElementRef::wrap) else {
            return false;
        };
        if !inline(parent.value().name()) {
            return false;
        }
        el = parent;
    }
}

/// Stands in for whitespace that held a line break of the HTML source until
/// the characters on both sides are known.
const SOFT_BREAK: char = '\u{1}';

/// A source line break is a space between words, and nothing between two
/// Chinese characters, which are not separated by spaces.
fn resolve_soft_breaks(runs: &mut [Run]) {
    if !runs
        .iter()
        .any(|r| !r.math && r.image.is_none() && r.text.contains(SOFT_BREAK))
    {
        return;
    }
    // A formula or inline image stands between its neighbours like a Latin word.
    let chars: Vec<char> = runs
        .iter()
        .flat_map(|r| {
            if r.math || r.image.is_some() {
                "x".chars()
            } else {
                r.text.chars()
            }
        })
        .collect();
    let mut at = 0usize;
    for run in runs.iter_mut() {
        if run.math || run.image.is_some() {
            at += 1;
            continue;
        }
        let mut text = String::with_capacity(run.text.len());
        for ch in run.text.chars() {
            if ch != SOFT_BREAK {
                text.push(ch);
            } else {
                let before = at.checked_sub(1).map(|i| chars[i]);
                let after = chars.get(at + 1).copied();
                let joined = before.is_some_and(crate::typo::is_cjk)
                    && after.is_some_and(crate::typo::is_cjk);
                if !joined {
                    text.push(' ');
                }
            }
            at += 1;
        }
        run.text = text;
    }
}
