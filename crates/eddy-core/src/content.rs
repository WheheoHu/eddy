use std::collections::HashMap;

use eddy_doc::{ConvertOptions, SCHEMA_VERSION, html_to_document};
use eddy_model::{
    BlockKind, ContentOrigin, ContentVersion, Document, EPUB_MIME, Entity, PDF_MIME, fields,
    ids::sha256_hex, now_ms,
};

use crate::engine::Inner;
use crate::{Engine, EngineError, Result};

/// A content version together with its (possibly regenerated) document.
#[derive(Clone, Debug)]
pub struct LoadedDocument {
    pub version: ContentVersion,
    pub document: Document,
}

pub(crate) struct Ingested {
    pub version: ContentVersion,
    pub document: Document,
    pub excerpt: String,
    pub lang: Option<String>,
}

impl Ingested {
    /// Derived list metadata, synced as the item's `meta` op.
    pub(crate) fn meta_value(&self) -> serde_json::Value {
        serde_json::json!({ "excerpt": self.excerpt, "text_len": self.version.text_len, "lang": self.lang })
    }
}

impl Inner {
    /// Stores raw HTML as a new content version of `item_id` and converts it.
    /// Raw content of saved pages is pinned: it cannot be fetched again.
    pub(crate) fn ingest_html(
        &self,
        item_id: &str,
        html: &str,
        origin: ContentOrigin,
        source_url: Option<&str>,
        title: Option<&str>,
        pin_raw: bool,
    ) -> Result<Ingested> {
        let raw_blob = self.store.put_blob(html.as_bytes(), "text/html", pin_raw)?;
        let document = html_to_document(
            html,
            &ConvertOptions {
                base_url: source_url,
                title,
            },
        );
        let doc_blob =
            self.store
                .put_blob(&serde_json::to_vec(&document)?, "application/json", false)?;
        let hash =
            sha256_hex(format!("{}\u{0}{}\u{0}{}", item_id, origin.as_str(), raw_blob).as_bytes());
        let text_len = document.text_len() as u32;
        let version = ContentVersion {
            hash,
            item_id: item_id.to_string(),
            origin,
            source_url: source_url.map(str::to_string),
            raw_blob,
            raw_mime: "text/html".into(),
            doc_blob: Some(doc_blob),
            doc_schema: Some(SCHEMA_VERSION),
            text_len,
            created_at: now_ms(),
        };
        self.store.insert_content_version(&version)?;
        let excerpt = document.excerpt(240);
        let lang = detect_lang(&document);
        Ok(Ingested {
            version,
            document,
            excerpt,
            lang,
        })
    }

    /// Stores a document made from a raw file that is already stored (an
    /// import) as a new content version. It syncs: other devices cannot
    /// fetch the file from anywhere else.
    pub(crate) fn ingest_document(
        &self,
        item_id: &str,
        document: Document,
        raw_blob: &str,
        raw_mime: &str,
        source_url: Option<&str>,
    ) -> Result<Ingested> {
        let doc_blob =
            self.store
                .put_blob(&serde_json::to_vec(&document)?, "application/json", false)?;
        let origin = ContentOrigin::Imported;
        let hash =
            sha256_hex(format!("{}\u{0}{}\u{0}{}", item_id, origin.as_str(), raw_blob).as_bytes());
        let version = ContentVersion {
            hash,
            item_id: item_id.to_string(),
            origin,
            source_url: source_url.map(str::to_string),
            raw_blob: raw_blob.to_string(),
            raw_mime: raw_mime.to_string(),
            doc_blob: Some(doc_blob),
            doc_schema: Some(SCHEMA_VERSION),
            text_len: document.text_len() as u32,
            created_at: now_ms(),
        };
        self.store.insert_content_version(&version)?;
        self.record(
            Entity::ContentVersion,
            &version.hash,
            fields::CREATE,
            serde_json::to_value(&version)?,
            false,
        )?;
        let excerpt = document.excerpt(240);
        let lang = detect_lang(&document);
        Ok(Ingested {
            version,
            document,
            excerpt,
            lang,
        })
    }

    /// Loads the document of a content version, regenerating it from the raw
    /// source when it was evicted or produced by an older schema.
    pub(crate) fn load_version(
        &self,
        version: &ContentVersion,
        title: Option<&str>,
    ) -> Result<Option<Document>> {
        if version.doc_schema == Some(SCHEMA_VERSION)
            && let Some(blob) = &version.doc_blob
            && let Some(bytes) = self.store.get_blob(blob)?
            && let Ok(doc) = serde_json::from_slice::<Document>(&bytes)
        {
            return Ok(Some(doc));
        }
        let document = match version.raw_mime.as_str() {
            EPUB_MIME => match self.epub_chapter_document(version, title)? {
                Some(doc) => doc,
                None => return Ok(None),
            },
            // Without a PDF reader (servers, tools) the file still opens,
            // just without text; that is not worth caching.
            PDF_MIME => match self.pdf_document(&version.raw_blob)? {
                Some(doc) => doc,
                None => {
                    return Ok(Some(Document {
                        schema_version: SCHEMA_VERSION,
                        blocks: Vec::new(),
                        pages: Vec::new(),
                    }));
                }
            },
            _ => {
                let Some(raw) = self.store.get_blob(&version.raw_blob)? else {
                    return Ok(None);
                };
                let html = String::from_utf8_lossy(&raw);
                if version.raw_mime == crate::fulltext::PAGE_MIME {
                    match self.regenerate_page(version, &html) {
                        Some(doc) => doc,
                        None => return Ok(None),
                    }
                } else {
                    html_to_document(
                        &html,
                        &ConvertOptions {
                            base_url: version.source_url.as_deref(),
                            title,
                        },
                    )
                }
            }
        };
        let doc_blob =
            self.store
                .put_blob(&serde_json::to_vec(&document)?, "application/json", false)?;
        self.store.set_doc_blob(
            &version.hash,
            &doc_blob,
            SCHEMA_VERSION,
            document.text_len() as u32,
        )?;
        Ok(Some(document))
    }

    pub(crate) fn current_document(&self, item_id: &str) -> Result<Option<LoadedDocument>> {
        let row = self.store.item(item_id)?.ok_or(EngineError::NotFound)?;
        let Some(hash) = row.item.current_version.as_deref() else {
            return Ok(None);
        };
        let Some(version) = self.store.content_version(hash)? else {
            return Ok(None);
        };
        let mut document = self.load_version(&version, Some(&row.item.title))?;
        if let Some(document) = &mut document {
            self.apply_code_languages(item_id, document)?;
        }
        Ok(document.map(|document| LoadedDocument { version, document }))
    }

    /// Reads a locally cached `doc_blob` even when its `doc_schema` differs
    /// from `SCHEMA_VERSION`, without updating `doc_schema` in the store.
    /// Used as an offline/last-resort fallback after regeneration from the
    /// raw source could not run, so the item still upgrades once its raw
    /// source is reachable.
    pub(crate) fn fallback_document(&self, item_id: &str) -> Result<Option<LoadedDocument>> {
        let row = self.store.item(item_id)?.ok_or(EngineError::NotFound)?;
        let Some(hash) = row.item.current_version.as_deref() else {
            return Ok(None);
        };
        let Some(version) = self.store.content_version(hash)? else {
            return Ok(None);
        };
        let Some(blob) = version.doc_blob.as_deref() else {
            return Ok(None);
        };
        let Some(bytes) = self.store.get_blob(blob)? else {
            return Ok(None);
        };
        let Ok(mut document) = serde_json::from_slice::<Document>(&bytes) else {
            return Ok(None);
        };
        self.apply_code_languages(item_id, &mut document)?;
        Ok(Some(LoadedDocument { version, document }))
    }

    /// The languages the user set on the item's code blocks, by block ID.
    /// Local to this device: a reading preference, not content.
    pub(crate) fn code_languages(&self, item_id: &str) -> Result<HashMap<String, String>> {
        Ok(self
            .store
            .meta_get(&code_languages_key(item_id))?
            .and_then(|raw| serde_json::from_str(&raw).ok())
            .unwrap_or_default())
    }

    /// Re-highlights the code blocks the user picked a language for.
    fn apply_code_languages(&self, item_id: &str, document: &mut Document) -> Result<()> {
        let chosen = self.code_languages(item_id)?;
        if chosen.is_empty() {
            return Ok(());
        }
        for block in &mut document.blocks {
            let Some(language) = chosen.get(&block.id) else {
                continue;
            };
            if let BlockKind::Code {
                language: lang,
                text,
                highlights,
            } = &mut block.kind
            {
                *highlights = eddy_doc::highlight(text, language);
                *lang = Some(language.clone());
            }
        }
        Ok(())
    }
}

fn code_languages_key(item_id: &str) -> String {
    format!("code_lang:{item_id}")
}

impl Engine {
    /// Sets the language a code block is highlighted in, over what the page
    /// declared or the guess; `None` goes back to that. Stays on this device.
    pub fn set_code_language(
        &self,
        item_id: &str,
        block_id: &str,
        language: Option<&str>,
    ) -> Result<()> {
        let inner = &self.inner;
        let mut chosen = inner.code_languages(item_id)?;
        match language.map(str::trim).filter(|l| !l.is_empty()) {
            Some(language) => {
                chosen.insert(block_id.to_string(), language.to_lowercase());
            }
            None => {
                chosen.remove(block_id);
            }
        }
        let key = code_languages_key(item_id);
        if chosen.is_empty() {
            inner.store.meta_delete(&key)?;
        } else {
            inner
                .store
                .meta_set(&key, &serde_json::to_string(&chosen)?)?;
        }
        Ok(())
    }
}

/// ISO 639-3 code of the dominant language, when confidently detected.
pub(crate) fn detect_lang(doc: &Document) -> Option<String> {
    let text: String = doc.plain_text().chars().take(4000).collect();
    let info = whatlang::detect(&text)?;
    info.is_reliable().then(|| info.lang().code().to_string())
}

/// Authenticated pages must not contribute hidden text, metadata, script
/// payloads (including Markdown scripts), or lazy data attributes to
/// extraction. Keep selector hooks locally, then rebuild the extracted
/// fragment a second time with only safe article markup.
pub(crate) fn authenticated_article(
    html: &str,
    url: &str,
    rule: Option<&eddy_fetch::SiteRule>,
) -> Result<eddy_extract::Extracted> {
    let local = article_markup(html, url, true)?;
    let mut article = eddy_extract::extract(&local, url, rule)
        .map_err(|e| EngineError::Invalid(e.to_string()))?;
    article.content_html = sanitized_article_markup(&article.content_html, url)?;
    Ok(article)
}

pub(crate) fn sanitized_article_markup(html: &str, url: &str) -> Result<String> {
    article_markup(html, url, false)
}

fn article_markup(html: &str, url: &str, local: bool) -> Result<String> {
    fn escape(value: &str, out: &mut String) {
        for c in value.chars() {
            match c {
                '&' => out.push_str("&amp;"),
                '<' => out.push_str("&lt;"),
                '>' => out.push_str("&gt;"),
                '"' => out.push_str("&quot;"),
                _ => out.push(c),
            }
        }
    }

    fn hidden(el: scraper::ElementRef<'_>) -> bool {
        el.attr("hidden").is_some()
            || el.attr("inert").is_some()
            || el
                .attr("aria-hidden")
                .is_some_and(|v| v.trim().eq_ignore_ascii_case("true"))
            || el.attr("class").is_some_and(|v| {
                v.split_whitespace().any(|class| {
                    matches!(class, "hidden" | "sr-only" | "visually-hidden" | "d-none")
                })
            })
            || el.attr("style").is_some_and(|v| {
                let compact = v
                    .split_whitespace()
                    .collect::<String>()
                    .to_ascii_lowercase();
                [
                    "display:none",
                    "visibility:hidden",
                    "visibility:collapse",
                    "content-visibility:hidden",
                ]
                .iter()
                .any(|s| compact.contains(s))
                    || compact
                        .split(';')
                        .any(|decl| decl.trim_end_matches("!important") == "opacity:0")
            })
    }

    fn write(
        el: scraper::ElementRef<'_>,
        base: &url::Url,
        local: bool,
        depth: usize,
        out: &mut String,
    ) {
        if depth >= 128 || hidden(el) {
            return;
        }
        let tag = el.value().name();
        let keep = match tag {
            "script" | "style" | "meta" | "link" | "base" | "iframe" | "frame" | "noscript"
            | "template" | "form" | "input" | "button" | "textarea" | "select" | "option"
            | "fieldset" | "object" | "embed" | "canvas" | "svg" | "math" | "dialog" | "nav"
            | "footer" | "aside" => return,
            "html" | "head" | "body" | "title" => local,
            "main" | "article" | "section" | "header" | "div" | "span" | "p" | "br" | "hr"
            | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "ol" | "ul" | "li" | "dl" | "dt" | "dd"
            | "strong" | "b" | "em" | "i" | "s" | "u" | "del" | "sub" | "sup" | "small"
            | "mark" | "code" | "pre" | "blockquote" | "q" | "cite" | "kbd" | "samp" | "a"
            | "img" | "figure" | "figcaption" | "table" | "thead" | "tbody" | "tfoot" | "tr"
            | "th" | "td" | "caption" => true,
            _ => false, // Unwrap custom containers without copying attributes.
        };
        if keep {
            out.push('<');
            out.push_str(tag);
            for (name, value) in el.value().attrs() {
                let mut url;
                let value = match (tag, name) {
                    ("a", "href") | ("img", "src") => {
                        let Ok(parsed) = base.join(value.trim()) else {
                            continue;
                        };
                        if value.trim().is_empty()
                            || !matches!(parsed.scheme(), "http" | "https")
                            || !parsed.username().is_empty()
                            || parsed.password().is_some()
                        {
                            continue;
                        }
                        // Query and fragment names are site-defined. A blacklist
                        // cannot reliably distinguish a signature from a page ID.
                        url = parsed;
                        url.set_query(None);
                        url.set_fragment(None);
                        url.as_str()
                    }
                    ("img", "alt") => value,
                    ("th" | "td", "colspan" | "rowspan") | ("ol", "start")
                        if value.parse::<u16>().is_ok() =>
                    {
                        value
                    }
                    (_, "class" | "id") if local => value,
                    _ => continue,
                };
                out.push(' ');
                out.push_str(name);
                out.push_str("=\"");
                escape(value, out);
                out.push('"');
            }
            out.push('>');
            if matches!(tag, "br" | "hr" | "img") {
                return;
            }
        }
        for child in el.children() {
            if let Some(el) = scraper::ElementRef::wrap(child) {
                write(el, base, local, depth + 1, out);
            } else if let Some(text) = child.value().as_text() {
                escape(text, out);
            }
        }
        if keep {
            out.push_str("</");
            out.push_str(tag);
            out.push('>');
        }
    }

    let base =
        url::Url::parse(url).map_err(|_| EngineError::Invalid("Invalid article URL.".into()))?;
    let parsed = scraper::Html::parse_document(html);
    let mut out = String::new();
    write(parsed.root_element(), &base, local, 0, &mut out);
    Ok(out)
}
