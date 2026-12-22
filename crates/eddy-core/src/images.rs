use std::collections::BTreeMap;
use std::sync::Arc;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use eddy_model::ids::sha256_hex;
use eddy_model::{BlockKind, Document, EPUB_SCHEME, PDF_SCHEME};

use crate::engine::Inner;
use crate::import::parse_pdf_image_url;
use crate::media_policy::{is_gif, read_limited};
use crate::{EngineError, Result};

const MAX_IMAGE_BYTES: usize = 25 * 1024 * 1024;
/// Animated GIFs run long: Reddit's reach 100 MB.
const MAX_GIF_BYTES: usize = 120 * 1024 * 1024;

fn invalid_image() -> EngineError {
    EngineError::Invalid("图片数据无效。".into())
}

/// The signature determines both the returned MIME and the size exception.
/// The caller's limit can only lower the ceiling (in particular for icons).
pub(crate) fn verified_image(
    mut bytes: Vec<u8>,
    ceiling: usize,
) -> Result<(Vec<u8>, &'static str)> {
    let limit = if is_gif(&bytes) {
        MAX_GIF_BYTES
    } else {
        MAX_IMAGE_BYTES
    };
    if bytes.len() > ceiling.min(limit) {
        return Err(EngineError::Invalid("图片太大。".into()));
    }
    let mime = if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        "image/png"
    } else if bytes.starts_with(b"\xff\xd8\xff") {
        "image/jpeg"
    } else if is_gif(&bytes) {
        "image/gif"
    } else if bytes.starts_with(b"RIFF") && bytes.get(8..12) == Some(b"WEBP") {
        "image/webp"
    } else if is_avif(&bytes) {
        "image/avif"
    } else if bytes.starts_with(b"BM") && bytes.len() >= 14 && bytes[6..10] == [0; 4] {
        "image/bmp"
    } else if bytes.starts_with(&[0, 0, 1, 0]) {
        "image/x-icon"
    } else if bytes.starts_with(b"II*\0") || bytes.starts_with(b"MM\0*") {
        "image/tiff"
    } else {
        sanitize_svg(&mut bytes)?;
        "image/svg+xml"
    };
    Ok((bytes, mime))
}

fn is_avif(bytes: &[u8]) -> bool {
    if bytes.get(4..8) != Some(b"ftyp") || bytes.len() < 16 {
        return false;
    }
    let end = u32::from_be_bytes(bytes[..4].try_into().unwrap()) as usize;
    let avif = |brand: &[u8]| matches!(brand, b"avif" | b"avis");
    // The primary brand may be mif1; bytes 12..16 are the minor version.
    bytes.get(16..end).is_some_and(|brands| {
        avif(&bytes[8..12]) || brands.as_chunks::<4>().0.iter().any(|brand| avif(brand))
    })
}

const SVG_NS: &str = "http://www.w3.org/2000/svg";

/// Accept a static SVG subset. Restrict references to this document and
/// exclude script, foreign content, stylesheets and SMIL attribute mutation.
fn svg_element(node: roxmltree::Node<'_, '_>) -> bool {
    let tag = node.tag_name();
    matches!(tag.namespace(), None | Some(SVG_NS))
        && matches!(
            tag.name(),
            "svg"
                | "g"
                | "defs"
                | "symbol"
                | "use"
                | "title"
                | "desc"
                | "a"
                | "circle"
                | "ellipse"
                | "line"
                | "path"
                | "polygon"
                | "polyline"
                | "rect"
                | "text"
                | "textPath"
                | "tspan"
                | "linearGradient"
                | "radialGradient"
                | "stop"
                | "pattern"
                | "clipPath"
                | "mask"
                | "marker"
                | "filter"
                | "feBlend"
                | "feColorMatrix"
                | "feComponentTransfer"
                | "feComposite"
                | "feDropShadow"
                | "feFlood"
                | "feGaussianBlur"
                | "feMerge"
                | "feMergeNode"
                | "feOffset"
                | "feFuncA"
                | "feFuncR"
                | "feFuncG"
                | "feFuncB"
        )
}

fn svg_attribute(attr: roxmltree::Attribute<'_, '_>) -> bool {
    let name = attr.name().to_ascii_lowercase();
    let value = attr.value().trim();
    if name == "href" {
        // Both href and xlink:href, after XML character references are decoded.
        return value.starts_with('#');
    }
    if attr.namespace().is_some() || name.starts_with("on") || name == "src" {
        return false;
    }
    let lower = value.to_ascii_lowercase();
    if lower.contains("url") {
        return lower
            .strip_prefix("url(#")
            .and_then(|s| s.strip_suffix(')'))
            .is_some_and(|id| {
                id.bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b"-_.".contains(&b))
            });
    }
    !lower.contains(['\\', '@'])
        && !lower.contains("/*")
        && !lower.contains("javascript:")
        && !lower.contains("data:")
}

/// roxmltree 0.20 descends recursively and reserves storage by counting '<'
/// and '=' before applying its node limit. Bound both on untrusted input.
/// This pass only budgets work; the XML parser validates the document.
fn check_svg_complexity(mut xml: &str) -> Result<()> {
    if xml
        .bytes()
        .filter(|b| matches!(b, b'<' | b'='))
        .nth(250_000)
        .is_some()
    {
        return Err(invalid_image());
    }
    let mut depth = 0usize;
    while let Some((_, tag)) = xml.split_once('<') {
        let special = [("!--", "-->"), ("![CDATA[", "]]>"), ("?", "?>")];
        if let Some((_, end)) = special.iter().find(|(start, _)| tag.starts_with(start)) {
            xml = tag.split_once(end).ok_or_else(invalid_image)?.1;
            continue;
        }
        let mut quote = None;
        let mut attributes = 0;
        let end = tag
            .bytes()
            .position(|b| match quote {
                Some(q) => {
                    if b == q {
                        quote = None;
                    }
                    false
                }
                None if matches!(b, b'\'' | b'"') => {
                    attributes += 1;
                    quote = Some(b);
                    false
                }
                None => b == b'>',
            })
            .ok_or_else(invalid_image)?;
        if attributes > 128 || depth >= 64 && !tag.starts_with('/') {
            return Err(invalid_image());
        }
        if tag.starts_with('/') {
            depth = depth.checked_sub(1).ok_or_else(invalid_image)?;
        } else if !tag[..end].ends_with('/') {
            depth += 1;
        }
        xml = &tag[end + 1..];
    }
    Ok(())
}

fn sanitize_svg(bytes: &mut Vec<u8>) -> Result<()> {
    let input = std::str::from_utf8(bytes).map_err(|_| invalid_image())?;
    check_svg_complexity(input)?;
    let doc = roxmltree::Document::parse_with_options(
        input,
        roxmltree::ParsingOptions {
            allow_dtd: false,
            nodes_limit: 100_000,
        },
    )
    .map_err(|_| invalid_image())?;
    let root = doc.root_element();
    if root.tag_name().name() != "svg" || !svg_element(root) {
        return Err(invalid_image());
    }
    // Copy only the root, omitting the encoding declaration and any PIs
    // outside it. XML ranges are in document order; skip entire subtrees
    // without recursive descent or reparsing attacker-controlled fragments.
    let range = root.range();
    let mut clean = Vec::with_capacity(range.len());
    let mut cursor = range.start;
    for node in root.descendants() {
        if node.range().start < cursor || node.is_text() {
            continue;
        }
        if !node.is_element() || !svg_element(node) {
            clean.extend_from_slice(&bytes[cursor..node.range().start]);
            cursor = node.range().end;
            continue;
        }
        for attr in node.attributes().filter(|a| !svg_attribute(*a)) {
            clean.extend_from_slice(&bytes[cursor..attr.range().start]);
            cursor = attr.range().end;
        }
    }
    clean.extend_from_slice(&bytes[cursor..range.end]);
    *bytes = clean;
    Ok(())
}

impl Inner {
    /// Image bytes for `url`, cached as a blob so articles render offline.
    /// `page` is the article showing it, used as the `Referer` for hosts that
    /// turn away requests without one.
    pub(crate) async fn image(&self, url: &str, page: Option<&str>) -> Result<(Vec<u8>, String)> {
        if let Some(encoded) = url.strip_prefix("data:image/svg+xml;base64,") {
            if encoded.len() > MAX_IMAGE_BYTES.div_ceil(3) * 4 {
                return Err(EngineError::Invalid("图片太大。".into()));
            }
            let bytes = BASE64
                .decode(encoded.as_bytes())
                .map_err(|_| invalid_image())?;
            let (bytes, mime) = verified_image(bytes, MAX_IMAGE_BYTES)?;
            if mime != "image/svg+xml" {
                return Err(invalid_image());
            }
            return Ok((bytes, mime.into()));
        }
        let parsed =
            url::Url::parse(url).map_err(|_| EngineError::Invalid("图片地址无效。".into()))?;
        if !matches!(parsed.scheme(), "http" | "https" | EPUB_SCHEME | PDF_SCHEME) {
            return Err(EngineError::Invalid("图片地址无效。".into()));
        }
        let key = image_blob_key(url);
        if let Some(bytes) = self.store.get_blob(&key)? {
            // Older caches trusted Content-Type and may include unsafe SVGs.
            let (bytes, mime) = verified_image(bytes, MAX_GIF_BYTES)?;
            return Ok((bytes, mime.into()));
        }
        let bytes = match parsed.scheme() {
            EPUB_SCHEME => {
                self.archive_file(url)
                    .await?
                    .ok_or(EngineError::NotFound)?
                    .0
            }
            PDF_SCHEME => self.pdf_image(url).await?.ok_or(EngineError::NotFound)?.0,
            _ => {
                let response = self.fetch_image(&parsed, page).await?;
                read_limited(response, MAX_IMAGE_BYTES, MAX_GIF_BYTES).await?
            }
        };
        let (bytes, mime) = verified_image(bytes, MAX_GIF_BYTES)?;
        self.store.put_blob_keyed(&key, &bytes, mime, false)?;
        Ok((bytes, mime.to_string()))
    }

    /// Asks the image's host for it. The first request names no `Referer`,
    /// which is what hosts serving feed readers expect (some refuse any page
    /// but their own). A host that answers 401 or 403 is asked once more with
    /// one, the way a browser showing the article would, and remembered.
    async fn fetch_image(&self, url: &url::Url, page: Option<&str>) -> Result<reqwest::Response> {
        let host = url.host_str().unwrap_or_default().to_string();
        let referer = referer_for(url, page);
        let wants_referer = self.referer_hosts.lock().contains(&host);
        let first = self
            .send_image_request(url, wants_referer.then_some(&referer))
            .await?;
        if first.status().is_success() {
            return Ok(first);
        }
        let refused = matches!(first.status().as_u16(), 401 | 403);
        if refused && !wants_referer {
            let second = self.send_image_request(url, Some(&referer)).await?;
            if second.status().is_success() {
                self.referer_hosts.lock().insert(host);
                return Ok(second);
            }
        }
        Err(EngineError::Network(format!(
            "HTTP {}",
            first.status().as_u16()
        )))
    }

    async fn send_image_request(
        &self,
        url: &url::Url,
        referer: Option<&String>,
    ) -> Result<reqwest::Response> {
        // Room for a large GIF on a slow connection.
        self.get_media(
            url.clone(),
            referer.map(String::as_str),
            std::time::Duration::from_secs(180),
        )
        .await
    }

    /// Renders the figures of a PDF document into the image cache in the
    /// background, a page at a time, so opening it shows them at once
    /// instead of rendering each as the reader reaches it. Figures already
    /// cached are skipped; a PDF being warmed is not started again. Without
    /// a PDF reader or a runtime (servers, tests of the store) nothing runs.
    pub(crate) fn warm_pdf_images(self: &Arc<Self>, document: &Document) {
        let reader = self.pdf_reader.read().clone();
        let Some(reader) = reader else { return };
        let Ok(handle) = tokio::runtime::Handle::try_current() else {
            return;
        };
        // Per PDF file: the pages and object indices still to render.
        let mut wanted: BTreeMap<String, Vec<(u32, u32)>> = BTreeMap::new();
        for block in &document.blocks {
            let BlockKind::Image { src, .. } = &block.kind else {
                continue;
            };
            let Some((file, page, index)) = parse_pdf_image_url(src) else {
                continue;
            };
            if self.store.has_blob(&image_blob_key(src)).unwrap_or(true) {
                continue;
            }
            wanted.entry(file).or_default().push((page, index));
        }
        for (file, mut requests) in wanted {
            if !self.pdf_warming.lock().insert(file.clone()) {
                continue;
            }
            requests.sort_unstable();
            requests.dedup();
            let inner = self.clone();
            let reader = reader.clone();
            handle.spawn(async move {
                let path = match inner.local_blob_file(&file).await {
                    Ok(Some(path)) => Some(path),
                    _ => None,
                };
                if let Some(path) = path {
                    inner
                        .render_pdf_figures(&reader, &file, &path, requests)
                        .await;
                }
                inner.pdf_warming.lock().remove(&file);
            });
        }
    }

    /// Renders `requests` from one PDF page by page, storing each page's
    /// pictures as soon as it is done.
    async fn render_pdf_figures(
        &self,
        reader: &Arc<dyn crate::PdfReader>,
        file: &str,
        path: &std::path::Path,
        requests: Vec<(u32, u32)>,
    ) {
        let mut pages: Vec<Vec<(u32, u32)>> = Vec::new();
        for request in requests {
            match pages.last_mut() {
                Some(page) if page[0].0 == request.0 => page.push(request),
                _ => pages.push(vec![request]),
            }
        }
        for page in pages {
            let reader = reader.clone();
            let path = path.to_path_buf();
            let batch = page.clone();
            let Ok(pictures) =
                tokio::task::spawn_blocking(move || reader.images(&path, &batch)).await
            else {
                return;
            };
            for ((page, index), picture) in page.into_iter().zip(pictures) {
                let Some((bytes, _)) = picture else {
                    continue;
                };
                let Ok((bytes, mime)) = verified_image(bytes, MAX_IMAGE_BYTES) else {
                    continue;
                };
                let url = format!("{PDF_SCHEME}://{file}/{page}/{index}");
                let _ = self
                    .store
                    .put_blob_keyed(&image_blob_key(&url), &bytes, mime, false);
            }
            // Leave room for the reader's own requests between pages.
            tokio::task::yield_now().await;
        }
    }
}

/// What a browser showing `page` would name as the `Referer` of a picture
/// on another site: the page's origin, no path. Without a page (or with one
/// that is not on the web) the image's own site stands in.
fn referer_for(image: &url::Url, page: Option<&str>) -> String {
    let page = page
        .and_then(|p| url::Url::parse(p).ok())
        .filter(|p| matches!(p.scheme(), "http" | "https"));
    let origin = page.as_ref().unwrap_or(image).origin();
    format!("{}/", origin.ascii_serialization())
}

/// Blob key of a cached image. What a PDF image address shows (which strips
/// and layers make one picture) is decided by the document model, so those
/// version with it.
pub(crate) fn image_blob_key(url: &str) -> String {
    let cache_name = if url.starts_with(&format!("{PDF_SCHEME}://")) {
        format!("{url}#{}", eddy_doc::SCHEMA_VERSION)
    } else {
        url.to_string()
    };
    format!("img{}", &sha256_hex(cache_name.as_bytes())[..40])
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};

    #[tokio::test]
    async fn native_media_checks_inline_and_network_payloads() {
        let dir = tempfile::tempdir().unwrap();
        let engine = crate::tests::open(dir.path());
        let source = r#"<svg onload="run()"><script>run()</script><rect/></svg>"#;
        let inline = format!("data:image/svg+xml;base64,{}", BASE64.encode(source));
        let (bytes, mime) = engine.image(&inline, None).await.unwrap();
        assert_eq!(mime, "image/svg+xml");
        let clean = std::str::from_utf8(&bytes).unwrap();
        assert!(clean.contains("<rect") && !clean.contains("run()"));

        let site = MockServer::start().await;
        Mock::given(method("GET"))
            .respond_with(ResponseTemplate::new(200).set_body_raw("{}", "image/png"))
            .mount(&site)
            .await;
        assert!(matches!(
            engine.image(&site.uri(), None).await,
            Err(EngineError::Invalid(_))
        ));
        assert!(
            !engine
                .inner
                .store
                .has_blob(&image_blob_key(&site.uri()))
                .unwrap()
        );
    }
}
