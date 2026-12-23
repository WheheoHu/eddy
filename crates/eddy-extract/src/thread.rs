//! Structural extraction for discussion threads (NGA, Hacker News, V2EX,
//! Reddit, Lobsters). Emits clean semantic HTML using `<section data-eddy-comment>`
//! wrappers and `data-eddy-inline="1"` for inline smilies so `eddy-doc` builds
//! a typed discussion document instead of flattening comments through Readability.

use scraper::{ElementRef, Html, Node, Selector};
use url::Url;

use crate::{Extracted, page_title, text_len_of};

struct Comment {
    depth: u8,
    author: String,
    is_op: bool,
    floor: Option<String>,
    time: Option<String>,
    score: Option<String>,
    body_html: String,
}

/// Attempts to extract a discussion thread page. Returns `None` for ordinary
/// articles so they fall through to Readability.
pub(crate) fn extract_thread(html: &str, url: &str) -> Option<Extracted> {
    let host = Url::parse(url)
        .ok()
        .and_then(|u| u.host_str().map(str::to_ascii_lowercase))
        .unwrap_or_default();

    if looks_like_nga(html, &host)
        && let Some(out) = extract_nga(html, url)
    {
        return Some(out);
    }
    if looks_like_hn(html, &host)
        && let Some(out) = extract_hn(html, url)
    {
        return Some(out);
    }
    if looks_like_v2ex(html, &host)
        && let Some(out) = extract_v2ex(html)
    {
        return Some(out);
    }
    if looks_like_reddit(html, &host)
        && let Some(out) = extract_reddit(html, url)
    {
        return Some(out);
    }
    if looks_like_lobsters(html, &host)
        && let Some(out) = extract_lobsters(html, url)
    {
        return Some(out);
    }
    None
}

fn looks_like_nga(html: &str, host: &str) -> bool {
    let host_match = host == "nga.178.com"
        || host == "bbs.nga.cn"
        || host == "ngabbs.com"
        || host.ends_with(".nga.cn")
        || host.ends_with(".178.com");
    (host_match || html.contains("postcontent0") || html.contains("forumbox postbox"))
        && (html.contains("postrow") || html.contains("postcontent"))
}

fn looks_like_hn(html: &str, host: &str) -> bool {
    (host == "news.ycombinator.com" || html.contains("comment-tree") || html.contains("fatitem"))
        && html.contains("fatitem")
}

fn looks_like_v2ex(html: &str, host: &str) -> bool {
    (host == "v2ex.com" || host.ends_with(".v2ex.com") || html.contains("reply_content"))
        && (html.contains("topic_content") || html.contains("reply_content"))
}

fn looks_like_reddit(html: &str, host: &str) -> bool {
    let host_match = host == "reddit.com" || host.ends_with(".reddit.com");
    html.contains("<shreddit-post")
        || ((host_match || html.contains("nestedlisting"))
            && html.contains("linklisting")
            && html.contains("commentarea"))
}

fn looks_like_lobsters(html: &str, host: &str) -> bool {
    (host == "lobste.rs" || html.contains("story_liner"))
        && html.contains("story_liner")
        && (html.contains("comments_subtree") || html.contains("story_text"))
}

// ---------------------------------------------------------------------------
// NGA (bbs.nga.cn / nga.178.com / ngabbs.com)
// ---------------------------------------------------------------------------

fn extract_nga(html: &str, url: &str) -> Option<Extracted> {
    let doc = Html::parse_document(html);
    let post_sel = Selector::parse("#m_posts_c tr.postrow, #m_posts tr.postrow").ok()?;
    let mut rows: Vec<ElementRef> = doc.select(&post_sel).collect();
    if rows.is_empty() {
        let fallback = Selector::parse("table.postbox tr.postrow, tr.postrow").ok()?;
        rows = doc.select(&fallback).collect();
    }
    if rows.is_empty() {
        return None;
    }

    let title = select_clean_text(&doc, "h3#postsubject0")
        .or_else(|| {
            let nav_sel = Selector::parse("#m_nav a.nav_link").ok()?;
            doc.select(&nav_sel).filter_map(clean_text).next_back()
        })
        .or_else(|| page_title(&doc))
        .map(strip_nga_title_suffix);

    let mut main_html = String::new();
    let mut comments: Vec<Comment> = Vec::new();
    let mut op_author: Option<String> = None;
    let mut op_uid: Option<String> = None;
    let mut main_time: Option<String> = None;

    for (seq, row) in rows.iter().enumerate() {
        let container = select_first(*row, "td.c2").unwrap_or(*row);
        let floor_text = select_first(container, ".postoptswb, a[id^='postoptswb']")
            .and_then(clean_text)
            .unwrap_or_else(|| format!("#{seq}"));
        let is_main =
            seq == 0 && (floor_text == "#0" || row.value().attr("id") == Some("post1strow0"));

        let author_el = select_first(container, "a[id^='postauthor'], a.author");
        let author = author_el
            .and_then(clean_text)
            .map(|s| s.trim_matches(['[', ']']).trim().to_string())
            .unwrap_or_default();
        let uid = author_el
            .and_then(|a| a.value().attr("href"))
            .and_then(extract_uid_param)
            .or_else(|| select_first(container, "a[name='uid']").and_then(clean_text));
        let time = select_first(container, "span[id^='postdate'], .postdatec").and_then(clean_text);
        let score = select_first(container, "span.recommendvalue")
            .and_then(clean_text)
            .and_then(|s| normalize_nga_score(&s));

        let content_el = select_first(container, "[id^='postcontent'].postcontent, .postcontent");
        let mut body_html = content_el
            .map(|el| clean_nga_content(el, url))
            .unwrap_or_default();

        // Preserve rendered attachment images (skipping the "显示全部附件" toggle button).
        if let Some(attach) = select_first(container, "[id^='postattach']") {
            let img_sel = Selector::parse("img").unwrap();
            for img in attach.select(&img_sel) {
                if let Some(tag) = render_nga_img(img, url) {
                    body_html.push_str(&format!("<p>{tag}</p>"));
                }
            }
        }

        if is_main {
            if !author.is_empty() {
                op_author = Some(author.clone());
            }
            op_uid = uid;
            main_time = time;
            main_html.push_str(&body_html);
        } else if !body_html.trim().is_empty() {
            let is_op = match (&op_uid, &uid) {
                (Some(a), Some(b)) => a == b,
                _ => op_author
                    .as_deref()
                    .is_some_and(|op| !op.is_empty() && op == author),
            };
            comments.push(Comment {
                depth: 1,
                author,
                is_op,
                floor: Some(floor_text),
                time,
                score,
                body_html,
            });
        }

        // Sub-comments / 贴条 attached to this floor.
        extract_nga_subcomments(container, url, &op_uid, &op_author, &mut comments);
    }

    build_extracted(
        title,
        op_author,
        main_time,
        Some("NGA".into()),
        &main_html,
        &comments,
    )
}

fn extract_nga_subcomments(
    container: ElementRef,
    url: &str,
    op_uid: &Option<String>,
    op_author: &Option<String>,
    out: &mut Vec<Comment>,
) {
    let Ok(sel) = Selector::parse("[id^='comment_c_'] tr, .comment_c tr") else {
        return;
    };
    for tr in container.select(&sel) {
        let Some(body_el) =
            select_first(tr, ".comment_c_content, .ubbcode, span[id^='postcontent']")
        else {
            continue;
        };
        let body_html = clean_nga_content(body_el, url);
        if body_html.trim().is_empty() {
            continue;
        }
        let author_el = select_first(tr, "a.author, a.userlink");
        let author = author_el
            .and_then(clean_text)
            .map(|s| s.trim_matches(['[', ']']).trim().to_string())
            .unwrap_or_default();
        let uid = author_el
            .and_then(|a| a.value().attr("href"))
            .and_then(extract_uid_param);
        let time = select_first(tr, ".postdatec, .silver").and_then(clean_text);
        let is_op = match (op_uid, &uid) {
            (Some(a), Some(b)) => a == b,
            _ => op_author
                .as_deref()
                .is_some_and(|op| !op.is_empty() && op == author),
        };
        out.push(Comment {
            depth: 2,
            author,
            is_op,
            floor: None,
            time,
            score: None,
            body_html,
        });
    }
}

fn clean_nga_content(el: ElementRef, base_url: &str) -> String {
    let mut out = String::new();
    write_nga_children(el, base_url, &mut out);
    out
}

fn write_nga_children(el: ElementRef, base_url: &str, out: &mut String) {
    for child in el.children() {
        match child.value() {
            Node::Text(t) => out.push_str(&escape_html(t)),
            Node::Element(_) => {
                if let Some(e) = ElementRef::wrap(child) {
                    write_nga_element(e, base_url, out);
                }
            }
            _ => {}
        }
    }
}

fn write_nga_element(el: ElementRef, base_url: &str, out: &mut String) {
    let name = el.value().name();
    if matches!(name, "script" | "style" | "noscript" | "button" | "form") {
        return;
    }
    let classes: Vec<&str> = el.value().classes().collect();
    if classes.iter().any(|c| {
        matches!(
            *c,
            "postBtnPos"
                | "posterInfoLineB"
                | "usercol"
                | "contentFullWidthButton"
                | "postbodysubtitle"
        )
    }) {
        return;
    }
    if name == "div" && classes.contains(&"quote") {
        out.push_str("<blockquote>");
        write_nga_quote(el, base_url, out);
        out.push_str("</blockquote>");
        return;
    }
    // NGA `[collapse=title]` renders a toggle button and a hidden content div.
    if classes.iter().any(|c| c.contains("collapse_btn")) {
        if let Some(label) = clean_text(el) {
            let trimmed = label.trim_start_matches('+').trim();
            if !trimmed.is_empty() && !trimmed.contains("点击显示隐藏的内容") {
                out.push_str(&format!(
                    "<p><small><strong>{}</strong></small></p>",
                    escape_html(trimmed)
                ));
            }
        }
        return;
    }
    if classes.iter().any(|c| c.contains("collapse_content")) {
        out.push_str("<blockquote>");
        write_nga_children(el, base_url, out);
        out.push_str("</blockquote>");
        return;
    }
    if name == "img" {
        if let Some(tag) = render_nga_img(el, base_url) {
            out.push_str(&tag);
        }
        return;
    }
    match name {
        "br" => out.push_str("<br>"),
        "hr" => out.push_str("<hr>"),
        "a" => {
            if let Some(href) = el
                .value()
                .attr("href")
                .filter(|h| !h.starts_with("javascript:"))
            {
                let resolved = resolve_url(base_url, href);
                out.push_str(&format!("<a href=\"{}\">", escape_attr(&resolved)));
                write_nga_children(el, base_url, out);
                out.push_str("</a>");
            } else {
                write_nga_children(el, base_url, out);
            }
        }
        "b" | "strong" | "i" | "em" | "u" | "s" | "del" | "sup" | "sub" | "code" | "pre"
        | "blockquote" | "p" | "ul" | "ol" | "li" | "table" | "thead" | "tbody" | "tr" | "th"
        | "td" | "h3" | "h4" | "h5" | "h6" => {
            if name == "pre"
                && let Some(lang) = el.value().attr("data-lang")
            {
                out.push_str(&format!("<pre data-lang=\"{}\">", escape_attr(lang)));
            } else {
                out.push('<');
                out.push_str(name);
                out.push('>');
            }
            write_nga_children(el, base_url, out);
            out.push_str("</");
            out.push_str(name);
            out.push('>');
        }
        "div" => {
            out.push_str("<div>");
            write_nga_children(el, base_url, out);
            out.push_str("</div>");
        }
        _ => write_nga_children(el, base_url, out),
    }
}

/// Cleans NGA's `div.quote`, stripping the `+` and `R` jump buttons and placing
/// the quoted author/timestamp attribution cleanly on its own subtle line.
fn write_nga_quote(el: ElementRef, base_url: &str, out: &mut String) {
    let mut header_author: Option<String> = None;
    let mut header_time: Option<String> = None;
    let mut body = String::new();
    let mut past_header = false;

    for child in el.children() {
        match child.value() {
            Node::Text(t) => {
                let raw: &str = t.as_ref();
                if !past_header {
                    let trimmed = raw.trim();
                    if trimmed.is_empty()
                        || trimmed.eq_ignore_ascii_case("by")
                        || trimmed.eq_ignore_ascii_case("reply to")
                        || trimmed == ":"
                    {
                        continue;
                    }
                    // Strip leading "Reply to ... :" or "Post by " prefix if present.
                    past_header = true;
                }
                body.push_str(&escape_html(raw));
            }
            Node::Element(_) => {
                let Some(e) = ElementRef::wrap(child) else {
                    continue;
                };
                let name = e.value().name();
                let classes: Vec<&str> = e.value().classes().collect();
                // Drop NGA's `[+]` and `[R]` buttons inside quotes.
                if name == "a" && classes.contains(&"block_txt") {
                    continue;
                }
                if !past_header && name == "a" && classes.contains(&"userlink") {
                    if let Some(a) = clean_text(e) {
                        header_author = Some(a.trim_matches(['[', ']']).trim().to_string());
                    }
                    continue;
                }
                if !past_header
                    && name == "span"
                    && classes.contains(&"silver")
                    && header_time.is_none()
                {
                    if let Some(t) = clean_text(e) {
                        header_time = Some(t.trim_matches(['(', ')']).trim().to_string());
                    }
                    continue;
                }
                if !past_header && name == "br" {
                    past_header = true;
                    continue;
                }
                past_header = true;
                write_nga_element(e, base_url, &mut body);
            }
            _ => {}
        }
    }

    if header_author.is_some() || header_time.is_some() {
        out.push_str("<p><small>");
        if let Some(a) = &header_author {
            out.push_str("<strong>");
            out.push_str(&escape_html(a));
            out.push_str("</strong>");
        }
        if let Some(t) = &header_time {
            if header_author.is_some() {
                out.push_str(" · ");
            }
            out.push_str(&escape_html(t));
        }
        out.push_str("</small></p>");
    }
    if !body.trim().is_empty() {
        out.push_str("<p>");
        out.push_str(body.trim());
        out.push_str("</p>");
    }
}

fn render_nga_img(el: ElementRef, base_url: &str) -> Option<String> {
    let src = el
        .value()
        .attr("src")
        .or_else(|| el.value().attr("data-srcorg"))
        .or_else(|| el.value().attr("data-src"))?
        .trim();
    if src.is_empty() || src.starts_with("data:") {
        return None;
    }
    let resolved = resolve_url(base_url, src);
    let alt = el.value().attr("alt").unwrap_or("").trim();
    let mut tag = format!(
        "<img src=\"{}\" alt=\"{}\"",
        escape_attr(&resolved),
        escape_attr(alt)
    );
    let marker = if el.attr("data-eddy-inline").is_some() || resolved.contains("/post/smile/") {
        Some("data-eddy-inline")
    } else {
        eddy_doc::inline_image_marker(
            el.attr("class").unwrap_or(""),
            el.attr("style").unwrap_or(""),
        )
    };
    if let Some(marker) = marker {
        tag.push_str(&format!(" {marker}=\"1\""));
    }
    for dimension in ["width", "height"] {
        if let Some(value) = el.attr(dimension) {
            tag.push_str(&format!(" {dimension}=\"{}\"", escape_attr(value)));
        }
    }
    tag.push('>');
    Some(tag)
}

fn strip_nga_title_suffix(title: String) -> String {
    for suffix in [" NGA玩家社区", " - NGA玩家社区", " | NGA玩家社区"] {
        if let Some(rest) = title.strip_suffix(suffix) {
            let trimmed = rest.trim();
            if !trimmed.is_empty() {
                return trimmed.to_string();
            }
        }
    }
    title
}

fn extract_uid_param(href: &str) -> Option<String> {
    let idx = href.find("uid=")?;
    let rest = &href[idx + 4..];
    let digits: String = rest
        .chars()
        .take_while(|c| c.is_ascii_digit() || *c == '-')
        .collect();
    (!digits.is_empty()).then_some(digits)
}

fn normalize_nga_score(raw: &str) -> Option<String> {
    let t = raw.trim().trim_matches('\u{a0}').trim();
    if t.is_empty() || t == "0" {
        return None;
    }
    if t.chars().all(|c| c.is_ascii_digit()) {
        Some(format!("+{t}"))
    } else {
        Some(t.to_string())
    }
}

// ---------------------------------------------------------------------------
// Hacker News (news.ycombinator.com/item?id=...)
// ---------------------------------------------------------------------------

fn extract_hn(html: &str, url: &str) -> Option<Extracted> {
    let doc = Html::parse_document(html);
    let fatitem_sel = Selector::parse("table.fatitem").ok()?;
    let fatitem = doc.select(&fatitem_sel).next()?;

    let title_link = select_first(fatitem, "span.titleline > a, a.titlelink, a.storylink");
    let title = title_link
        .and_then(clean_text)
        .or_else(|| page_title(&doc))
        .map(|t| {
            t.strip_suffix(" | Hacker News")
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .unwrap_or(t)
        });

    let external_url = title_link
        .and_then(|a| a.value().attr("href"))
        .map(str::trim)
        .filter(|h| !h.is_empty() && !h.starts_with("item?id="))
        .map(|h| resolve_url(url, h));

    let op_author = select_first(
        fatitem,
        "td.subtext a[href^='user?id='], td.subtext a.hnuser",
    )
    .and_then(clean_text);
    let score = select_first(fatitem, "td.subtext span.score").and_then(clean_text);
    let time =
        select_first(fatitem, "td.subtext span.age > a, td.subtext span.age").and_then(clean_text);
    let comment_count = Selector::parse("td.subtext a[href^='item?id=']")
        .ok()
        .and_then(|sel| {
            fatitem
                .select(&sel)
                .filter_map(clean_text)
                .find(|t| t.contains("comment"))
        });

    let mut main_html = String::new();
    if let Some(ext) = &external_url {
        main_html.push_str(&format!(
            "<p><a href=\"{0}\">{1}</a></p>",
            escape_attr(ext),
            escape_html(ext)
        ));
    }
    let meta_parts: Vec<&str> = [score.as_deref(), comment_count.as_deref()]
        .into_iter()
        .flatten()
        .collect();
    if !meta_parts.is_empty() {
        main_html.push_str(&format!(
            "<p><small>{}</small></p>",
            escape_html(&meta_parts.join(" · "))
        ));
    }
    if let Some(toptext) = select_first(fatitem, "div.toptext") {
        let self_html = clean_hn_commtext(toptext, url);
        if !self_html.trim().is_empty() {
            main_html.push_str(&self_html);
        }
    }

    // Parse all comments first so we know whether a deleted/dead comment has children.
    let comtr_sel = Selector::parse("table.comment-tree tr.athing.comtr, tr.comtr").ok()?;
    struct RawHnComment {
        depth: u8,
        author: String,
        time: Option<String>,
        body_html: String,
        is_deleted: bool,
    }
    let mut raw: Vec<RawHnComment> = Vec::new();
    for tr in doc.select(&comtr_sel) {
        let indent = select_first(tr, "td.ind")
            .and_then(|td| {
                td.value()
                    .attr("indent")
                    .and_then(|s| s.trim().parse::<u8>().ok())
                    .or_else(|| {
                        select_first(td, "img")
                            .and_then(|img| img.value().attr("width"))
                            .and_then(|w| w.trim().parse::<u32>().ok())
                            .map(|w| (w / 40).min(250) as u8)
                    })
            })
            .unwrap_or(0);
        let depth = indent.saturating_add(1);
        let author = select_first(
            tr,
            "span.comhead a[href^='user?id='], span.comhead a.hnuser",
        )
        .and_then(clean_text)
        .unwrap_or_default();
        let time = select_first(tr, "span.comhead span.age > a, span.comhead span.age")
            .and_then(clean_text);
        let commtext = select_first(tr, ".commtext");
        let plain = commtext.and_then(clean_text).unwrap_or_default();
        let is_deleted = author.is_empty()
            || plain.is_empty()
            || matches!(plain.as_str(), "[dead]" | "[flagged]" | "[deleted]");
        let body_html = if is_deleted {
            String::new()
        } else {
            commtext
                .map(|c| clean_hn_commtext(c, url))
                .unwrap_or_default()
        };
        raw.push(RawHnComment {
            depth,
            author,
            time,
            body_html,
            is_deleted,
        });
    }

    let mut comments = Vec::new();
    for i in 0..raw.len() {
        let item = &raw[i];
        if item.is_deleted {
            let has_children = raw.get(i + 1).is_some_and(|next| next.depth > item.depth);
            if !has_children {
                continue;
            }
            comments.push(Comment {
                depth: item.depth,
                author: if item.author.is_empty() {
                    "[deleted]".into()
                } else {
                    item.author.clone()
                },
                is_op: false,
                floor: None,
                time: item.time.clone(),
                score: None,
                body_html: "<p><em>[deleted]</em></p>".into(),
            });
            continue;
        }
        let is_op = op_author
            .as_deref()
            .is_some_and(|op| !op.is_empty() && op == item.author);
        comments.push(Comment {
            depth: item.depth,
            author: item.author.clone(),
            is_op,
            floor: None,
            time: item.time.clone(),
            score: None,
            body_html: item.body_html.clone(),
        });
    }

    build_extracted(
        title,
        op_author,
        time,
        Some("Hacker News".into()),
        &main_html,
        &comments,
    )
}

/// Converts an HN `.commtext` or `.toptext` into clean paragraphs and turns
/// lines/paragraphs prefixed with `>` into proper `<blockquote>` elements.
fn clean_hn_commtext(el: ElementRef, base_url: &str) -> String {
    let mut blocks: Vec<(bool, String)> = Vec::new(); // (is_block_raw_html, html)
    let mut current_inline = String::new();

    let flush_inline = |buf: &mut String, out: &mut Vec<(bool, String)>| {
        let trimmed = buf.trim().to_string();
        buf.clear();
        if !trimmed.is_empty() {
            out.push((false, trimmed));
        }
    };

    for child in el.children() {
        match child.value() {
            Node::Text(t) => current_inline.push_str(&escape_html(t)),
            Node::Element(_) => {
                let Some(e) = ElementRef::wrap(child) else {
                    continue;
                };
                let name = e.value().name();
                if name == "div" && e.value().classes().any(|c| c == "reply") {
                    continue;
                }
                if name == "p" {
                    flush_inline(&mut current_inline, &mut blocks);
                    let inner = render_hn_inline_children(e, base_url);
                    if !inner.trim().is_empty() {
                        blocks.push((false, inner.trim().to_string()));
                    }
                } else if name == "pre" {
                    flush_inline(&mut current_inline, &mut blocks);
                    blocks.push((true, e.html()));
                } else {
                    current_inline.push_str(&render_hn_inline_node(e, base_url));
                }
            }
            _ => {}
        }
    }
    flush_inline(&mut current_inline, &mut blocks);

    let mut out = String::new();
    for (is_raw_block, piece) in blocks {
        if is_raw_block {
            out.push_str(&piece);
            continue;
        }
        if let Some(quoted) = strip_leading_gt(&piece) {
            out.push_str("<blockquote><p>");
            out.push_str(quoted);
            out.push_str("</p></blockquote>");
        } else {
            out.push_str("<p>");
            out.push_str(&piece);
            out.push_str("</p>");
        }
    }
    out
}

fn render_hn_inline_children(el: ElementRef, base_url: &str) -> String {
    let mut out = String::new();
    for child in el.children() {
        match child.value() {
            Node::Text(t) => out.push_str(&escape_html(t)),
            Node::Element(_) => {
                if let Some(e) = ElementRef::wrap(child) {
                    out.push_str(&render_hn_inline_node(e, base_url));
                }
            }
            _ => {}
        }
    }
    out
}

fn render_hn_inline_node(el: ElementRef, base_url: &str) -> String {
    let name = el.value().name();
    match name {
        "a" => {
            if let Some(href) = el.value().attr("href") {
                let resolved = resolve_url(base_url, href);
                let inner = render_hn_inline_children(el, base_url);
                format!("<a href=\"{}\">{inner}</a>", escape_attr(&resolved))
            } else {
                render_hn_inline_children(el, base_url)
            }
        }
        "i" | "em" | "b" | "strong" | "code" | "u" | "s" => {
            let inner = render_hn_inline_children(el, base_url);
            format!("<{name}>{inner}</{name}>")
        }
        "pre" => el.html(),
        "br" => "<br>".into(),
        "div" if el.value().classes().any(|c| c == "reply") => String::new(),
        _ => render_hn_inline_children(el, base_url),
    }
}

/// Detects an HN quoted paragraph starting with `&gt;` (possibly wrapped in `<i>` or `<em>`).
fn strip_leading_gt(html: &str) -> Option<&str> {
    let s = html.trim_start();
    if let Some(rest) = s.strip_prefix("&gt;") {
        let rest = rest.trim_start();
        return (!rest.is_empty()).then_some(rest);
    }
    None
}

// ---------------------------------------------------------------------------
// V2EX (v2ex.com/t/...)
// ---------------------------------------------------------------------------

fn extract_v2ex(html: &str) -> Option<Extracted> {
    let doc = Html::parse_document(html);
    let title = select_clean_text(&doc, "#Main .box .header h1")
        .or_else(|| page_title(&doc))
        .map(|t| {
            t.strip_suffix(" - V2EX")
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .map(str::to_string)
                .unwrap_or(t)
        });
    let op_author = select_clean_text(&doc, "#Main .box .header small.gray a[href^='/member/']");
    let topic_sel =
        Selector::parse("#Main .box .cell .topic_content, #Main .box > .topic_content").ok()?;
    let reply_sel = Selector::parse("#Main .box .cell[id^='r_'], .cell[id^='r_']").ok()?;

    let mut main_html = String::new();
    for topic in doc.select(&topic_sel) {
        main_html.push_str(&topic.inner_html());
    }
    // Appendices (附言).
    if let Ok(subtle_sel) = Selector::parse("#Main .box .subtle") {
        for subtle in doc.select(&subtle_sel) {
            let heading = select_first(subtle, ".fade").and_then(clean_text);
            let body = select_first(subtle, ".topic_content").map(|e| e.inner_html());
            if let Some(body) = body
                && !body.trim().is_empty()
            {
                main_html.push_str("<blockquote>");
                if let Some(h) = heading {
                    main_html.push_str(&format!(
                        "<p><small><strong>{}</strong></small></p>",
                        escape_html(&h)
                    ));
                }
                main_html.push_str(&body);
                main_html.push_str("</blockquote>");
            }
        }
    }

    let mut comments = Vec::new();
    for cell in doc.select(&reply_sel) {
        let Some(body_el) = select_first(cell, ".reply_content") else {
            continue;
        };
        let body_html = body_el.inner_html();
        if body_html.trim().is_empty() {
            continue;
        }
        let author = select_first(cell, "strong a.dark, a[href^='/member/']")
            .and_then(clean_text)
            .unwrap_or_default();
        let floor = select_first(cell, "span.no").and_then(clean_text).map(|n| {
            if n.starts_with('#') {
                n
            } else {
                format!("#{n}")
            }
        });
        let time = select_first(cell, "span.ago").and_then(clean_text);
        let score = Selector::parse("span.small.fade").ok().and_then(|sel| {
            cell.select(&sel)
                .filter_map(clean_text)
                .find(|t| t.contains('♥') || t.contains("❤"))
        });
        let is_op = op_author
            .as_deref()
            .is_some_and(|op| !op.is_empty() && op == author);
        comments.push(Comment {
            depth: 1,
            author,
            is_op,
            floor,
            time,
            score,
            body_html,
        });
    }

    if main_html.trim().is_empty() && comments.is_empty() {
        return None;
    }

    build_extracted(
        title,
        op_author,
        None,
        Some("V2EX".into()),
        &main_html,
        &comments,
    )
}

// ---------------------------------------------------------------------------
// Reddit (shreddit-* new Reddit & old.reddit.com)
// ---------------------------------------------------------------------------

fn extract_reddit(html: &str, url: &str) -> Option<Extracted> {
    let doc = Html::parse_document(html);
    if html.contains("<shreddit-post")
        && let Some(out) = extract_new_reddit(&doc, url)
    {
        return Some(out);
    }
    extract_old_reddit(&doc, url)
}

fn extract_new_reddit(doc: &Html, url: &str) -> Option<Extracted> {
    let post_sel = Selector::parse("shreddit-post").ok()?;
    let post = doc.select(&post_sel).next()?;

    let title = post
        .value()
        .attr("post-title")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string)
        .or_else(|| select_first(post, "h1[slot='title'], h1").and_then(clean_text))
        .or_else(|| page_title(doc));
    let op_author = post
        .value()
        .attr("author")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_string);
    let score = post
        .value()
        .attr("score")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| format!("{s} points"));
    let comment_count = post
        .value()
        .attr("comment-count")
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(|s| format!("{s} comments"));

    let mut main_html = String::new();
    if let Some(href) = post
        .value()
        .attr("content-href")
        .map(str::trim)
        .filter(|h| !h.is_empty() && !h.contains("/comments/"))
    {
        let resolved = resolve_url(url, href);
        main_html.push_str(&format!(
            "<p><a href=\"{0}\">{1}</a></p>",
            escape_attr(&resolved),
            escape_html(&resolved)
        ));
    }
    let meta: Vec<&str> = [score.as_deref(), comment_count.as_deref()]
        .into_iter()
        .flatten()
        .collect();
    if !meta.is_empty() {
        main_html.push_str(&format!(
            "<p><small>{}</small></p>",
            escape_html(&meta.join(" · "))
        ));
    }
    if let Some(body) = select_first(post, "[slot='text-body'], div[id$='-post-rtjson-content']") {
        main_html.push_str(&body.inner_html());
    }

    let comment_sel = Selector::parse("shreddit-comment").ok()?;
    let mut comments = Vec::new();
    for c in doc.select(&comment_sel) {
        let depth = c
            .value()
            .attr("depth")
            .and_then(|s| s.trim().parse::<u8>().ok())
            .unwrap_or(0)
            .saturating_add(1);
        let author = c
            .value()
            .attr("author")
            .map(str::trim)
            .unwrap_or_default()
            .to_string();
        let score = c
            .value()
            .attr("score")
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| format!("{s} points"));
        let is_op = c.value().attr("is-op").is_some()
            || op_author
                .as_deref()
                .is_some_and(|op| !op.is_empty() && op == author);
        // Find direct child body so we do not swallow nested `shreddit-comment`s.
        let body_el = c
            .children()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().attr("slot") == Some("comment"))
            .or_else(|| {
                c.children().filter_map(ElementRef::wrap).find(|e| {
                    e.value()
                        .attr("id")
                        .is_some_and(|id| id.ends_with("-comment-rtjson-content"))
                })
            });
        let time = c
            .children()
            .filter_map(ElementRef::wrap)
            .filter(|e| e.value().name() != "shreddit-comment")
            .find_map(|e| select_first(e, "time").and_then(clean_text));
        let body_html = body_el.map(|e| e.inner_html()).unwrap_or_default();
        if body_html.trim().is_empty() {
            continue;
        }
        comments.push(Comment {
            depth,
            author,
            is_op,
            floor: None,
            time,
            score,
            body_html,
        });
    }

    build_extracted(
        title,
        op_author,
        None,
        Some("Reddit".into()),
        &main_html,
        &comments,
    )
}

fn extract_old_reddit(doc: &Html, url: &str) -> Option<Extracted> {
    let post_sel = Selector::parse(".sitetable.linklisting .thing.link").ok()?;
    let post = doc.select(&post_sel).next()?;

    let title_link = select_first(post, "a.title");
    let title = title_link.and_then(clean_text).or_else(|| page_title(doc));
    let op_author = select_first(post, "p.tagline a.author").and_then(clean_text);
    let score = select_first(post, ".score.unvoted").and_then(clean_text);

    let mut main_html = String::new();
    if let Some(href) = title_link
        .and_then(|a| a.value().attr("href"))
        .map(str::trim)
        .filter(|h| !h.is_empty() && !h.starts_with("/r/") && !h.contains("reddit.com/r/"))
    {
        let resolved = resolve_url(url, href);
        main_html.push_str(&format!(
            "<p><a href=\"{0}\">{1}</a></p>",
            escape_attr(&resolved),
            escape_html(&resolved)
        ));
    }
    if let Some(s) = &score {
        main_html.push_str(&format!("<p><small>{} points</small></p>", escape_html(s)));
    }
    if let Some(md) = select_first(post, ".expando .usertext-body .md") {
        main_html.push_str(&md.inner_html());
    }

    let mut comments = Vec::new();
    if let Ok(root_sel) = Selector::parse(".commentarea > .sitetable.nestedlisting")
        && let Some(root) = doc.select(&root_sel).next()
    {
        walk_old_reddit_listing(root, 1, &op_author, &mut comments);
    }

    build_extracted(
        title,
        op_author,
        None,
        Some("Reddit".into()),
        &main_html,
        &comments,
    )
}

fn walk_old_reddit_listing(
    listing: ElementRef,
    depth: u8,
    op_author: &Option<String>,
    out: &mut Vec<Comment>,
) {
    for child in listing.children().filter_map(ElementRef::wrap) {
        if !child.value().classes().any(|c| c == "comment") {
            continue;
        }
        let entry = child
            .children()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().classes().any(|c| c == "entry"));
        if let Some(entry) = entry {
            let author_el = select_first(entry, "p.tagline a.author");
            let author = author_el.and_then(clean_text).unwrap_or_default();
            let is_op = author_el.is_some_and(|a| a.value().classes().any(|c| c == "submitter"))
                || op_author
                    .as_deref()
                    .is_some_and(|op| !op.is_empty() && op == author);
            let score = select_first(entry, "p.tagline span.score.unvoted").and_then(clean_text);
            let time = select_first(entry, "p.tagline time").and_then(clean_text);
            let md = entry
                .children()
                .filter_map(ElementRef::wrap)
                .find(|e| e.value().classes().any(|c| c == "usertext"))
                .and_then(|f| select_first(f, ".usertext-body .md"));
            if let Some(md) = md {
                let body_html = md.inner_html();
                if !body_html.trim().is_empty() {
                    out.push(Comment {
                        depth,
                        author,
                        is_op,
                        floor: None,
                        time,
                        score,
                        body_html,
                    });
                }
            }
        }
        if let Some(child_div) = child
            .children()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().classes().any(|c| c == "child"))
            && let Some(nested) = child_div
                .children()
                .filter_map(ElementRef::wrap)
                .find(|e| e.value().classes().any(|c| c == "sitetable"))
        {
            walk_old_reddit_listing(nested, depth.saturating_add(1), op_author, out);
        }
    }
}

// ---------------------------------------------------------------------------
// Lobsters (lobste.rs/s/...)
// ---------------------------------------------------------------------------

fn extract_lobsters(html: &str, url: &str) -> Option<Extracted> {
    let doc = Html::parse_document(html);
    let liner_sel = Selector::parse(".story_liner").ok()?;
    let liner = doc.select(&liner_sel).next()?;

    let title_link = select_first(liner, ".link a.u-url, .link a");
    let title = title_link.and_then(clean_text).or_else(|| page_title(&doc));
    let op_author =
        select_first(liner, ".byline a.u-author, .byline a[href^='/~']").and_then(clean_text);
    let score = select_first(liner, ".voters a.upvoter, .voters .score").and_then(clean_text);

    let mut main_html = String::new();
    if let Some(href) = title_link
        .and_then(|a| a.value().attr("href"))
        .map(str::trim)
        .filter(|h| !h.is_empty() && !h.starts_with("/s/"))
    {
        let resolved = resolve_url(url, href);
        main_html.push_str(&format!(
            "<p><a href=\"{0}\">{1}</a></p>",
            escape_attr(&resolved),
            escape_html(&resolved)
        ));
    }
    if let Some(s) = &score
        && !s.is_empty()
    {
        main_html.push_str(&format!("<p><small>{} points</small></p>", escape_html(s)));
    }
    if let Ok(sel) = Selector::parse(".story_text")
        && let Some(st) = doc.select(&sel).next()
    {
        main_html.push_str(&st.inner_html());
    }

    let mut comments = Vec::new();
    if let Ok(sel) = Selector::parse("ol.comments.comments1, ol.comments")
        && let Some(root) = doc.select(&sel).next()
    {
        walk_lobsters_ol(root, 1, &op_author, &mut comments);
    }

    build_extracted(
        title,
        op_author,
        None,
        Some("Lobsters".into()),
        &main_html,
        &comments,
    )
}

fn walk_lobsters_ol(ol: ElementRef, depth: u8, op_author: &Option<String>, out: &mut Vec<Comment>) {
    for li in ol.children().filter_map(ElementRef::wrap) {
        if li.value().name() != "li" {
            continue;
        }
        if let Some(comment_div) = li
            .children()
            .filter_map(ElementRef::wrap)
            .find(|e| e.value().classes().any(|c| c == "comment"))
        {
            let author_el = select_first(comment_div, ".byline a[href^='/~']");
            let author = author_el.and_then(clean_text).unwrap_or_default();
            let is_op = author_el.is_some_and(|a| a.value().classes().any(|c| c == "op"))
                || op_author
                    .as_deref()
                    .is_some_and(|op| !op.is_empty() && op == author);
            let score = select_first(comment_div, ".voters .upvoter, .voters .score")
                .and_then(clean_text)
                .filter(|s| !s.is_empty() && s != "0")
                .map(|s| format!("{s} points"));
            let time =
                select_first(comment_div, ".byline time, .byline span[title]").and_then(clean_text);
            if let Some(body) = select_first(comment_div, ".comment_text") {
                let body_html = body.inner_html();
                if !body_html.trim().is_empty() {
                    out.push(Comment {
                        depth,
                        author,
                        is_op,
                        floor: None,
                        time,
                        score,
                        body_html,
                    });
                }
            }
        }
        for child_ol in li
            .children()
            .filter_map(ElementRef::wrap)
            .filter(|e| e.value().name() == "ol")
        {
            walk_lobsters_ol(child_ol, depth.saturating_add(1), op_author, out);
        }
    }
}

// ---------------------------------------------------------------------------
// Shared assembly & helpers
// ---------------------------------------------------------------------------

fn build_extracted(
    title: Option<String>,
    byline: Option<String>,
    published: Option<String>,
    site_name: Option<String>,
    main_html: &str,
    comments: &[Comment],
) -> Option<Extracted> {
    let mut content_html = String::new();
    if !main_html.trim().is_empty() {
        content_html.push_str("<div class=\"eddy-thread-op\">");
        content_html.push_str(main_html);
        content_html.push_str("</div>\n");
    }
    for c in comments {
        content_html.push_str("<section data-eddy-comment=\"1\" data-depth=\"");
        content_html.push_str(&c.depth.max(1).to_string());
        content_html.push('"');
        if !c.author.is_empty() {
            content_html.push_str(" data-author=\"");
            content_html.push_str(&escape_attr(&c.author));
            content_html.push('"');
        }
        if c.is_op {
            content_html.push_str(" data-op=\"1\"");
        }
        if let Some(floor) = &c.floor
            && !floor.is_empty()
        {
            content_html.push_str(" data-floor=\"");
            content_html.push_str(&escape_attr(floor));
            content_html.push('"');
        }
        if let Some(time) = &c.time
            && !time.is_empty()
        {
            content_html.push_str(" data-time=\"");
            content_html.push_str(&escape_attr(time));
            content_html.push('"');
        }
        if let Some(score) = &c.score
            && !score.is_empty()
        {
            content_html.push_str(" data-score=\"");
            content_html.push_str(&escape_attr(score));
            content_html.push('"');
        }
        content_html.push('>');
        content_html.push_str(&c.body_html);
        content_html.push_str("</section>\n");
    }

    let text_len = text_len_of(&content_html);
    (text_len > 0).then_some(Extracted {
        title,
        byline,
        content_html,
        text_len,
        excerpt: None,
        published,
        site_name,
        next_page: None,
    })
}

fn select_first<'a>(el: ElementRef<'a>, selector: &str) -> Option<ElementRef<'a>> {
    let sel = Selector::parse(selector).ok()?;
    el.select(&sel).next()
}

fn select_clean_text(doc: &Html, selector: &str) -> Option<String> {
    let sel = Selector::parse(selector).ok()?;
    doc.select(&sel).next().and_then(clean_text)
}

fn clean_text(el: ElementRef) -> Option<String> {
    let t: String = el.text().collect();
    let t = t.split_whitespace().collect::<Vec<_>>().join(" ");
    (!t.is_empty()).then_some(t)
}

fn resolve_url(base: &str, href: &str) -> String {
    Url::parse(base)
        .ok()
        .and_then(|b| b.join(href).ok())
        .map(|u| u.to_string())
        .unwrap_or_else(|| href.to_string())
}

fn escape_html(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}

fn escape_attr(s: &str) -> String {
    s.replace('&', "&amp;")
        .replace('"', "&quot;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
}
