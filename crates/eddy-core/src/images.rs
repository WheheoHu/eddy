use std::collections::BTreeMap;
use std::sync::Arc;

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use eddy_model::ids::sha256_hex;
use eddy_model::{BlockKind, Document, EPUB_SCHEME, PDF_SCHEME};

use crate::engine::Inner;
use crate::import::parse_pdf_image_url;
use crate::{EngineError, Result};

const MAX_IMAGE_BYTES: usize = 25 * 1024 * 1024;
/// Animated GIFs run long: Reddit's reach 100 MB.
const MAX_GIF_BYTES: usize = 120 * 1024 * 1024;

impl Inner {
    /// Image bytes for `url`, cached as a blob so articles render offline.
    /// `page` is the article showing it, used as the `Referer` for hosts that
    /// turn away requests without one.
    pub(crate) async fn image(&self, url: &str, page: Option<&str>) -> Result<(Vec<u8>, String)> {
        if let Some(encoded) = url.strip_prefix("data:image/svg+xml;base64,") {
            let bytes = BASE64
                .decode(encoded.as_bytes())
                .map_err(|_| EngineError::Invalid("图片数据无效。".into()))?;
            if bytes.len() > MAX_IMAGE_BYTES {
                return Err(EngineError::Invalid("图片太大。".into()));
            }
            return Ok((bytes, "image/svg+xml".into()));
        }
        let parsed =
            url::Url::parse(url).map_err(|_| EngineError::Invalid("图片地址无效。".into()))?;
        if !matches!(parsed.scheme(), "http" | "https" | EPUB_SCHEME | PDF_SCHEME) {
            return Err(EngineError::Invalid("图片地址无效。".into()));
        }
        let key = image_blob_key(url);
        if let Some(bytes) = self.store.get_blob(&key)? {
            let mime = self
                .store
                .blob_mime(&key)?
                .unwrap_or_else(|| "image/*".into());
            return Ok((bytes, mime));
        }
        if matches!(parsed.scheme(), EPUB_SCHEME | PDF_SCHEME) {
            // Not pinned: it can be read from the book or PDF again.
            let found = if parsed.scheme() == EPUB_SCHEME {
                self.archive_file(url).await?
            } else {
                self.pdf_image(url).await?
            };
            let (bytes, mime) = found.ok_or(EngineError::NotFound)?;
            if bytes.len() > MAX_IMAGE_BYTES {
                return Err(EngineError::Invalid("图片太大。".into()));
            }
            self.store.put_blob_keyed(&key, &bytes, mime, false)?;
            return Ok((bytes, mime.to_string()));
        }
        let response = self.fetch_image(&parsed, page).await?;
        let mime = response
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .unwrap_or("image/*")
            .to_string();
        let bytes = response
            .bytes()
            .await
            .map_err(|e| EngineError::Network(e.to_string()))?;
        let limit = if mime.contains("gif") {
            MAX_GIF_BYTES
        } else {
            MAX_IMAGE_BYTES
        };
        if bytes.len() > limit {
            return Err(EngineError::Invalid("图片太大。".into()));
        }
        self.store.put_blob_keyed(&key, &bytes, &mime, false)?;
        Ok((bytes.to_vec(), mime))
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
        let mut request = self
            .http
            .get(url.clone())
            // Room for a large GIF on a slow connection.
            .timeout(std::time::Duration::from_secs(180));
        if let Some(referer) = referer {
            request = request.header(reqwest::header::REFERER, referer);
        }
        request
            .send()
            .await
            .map_err(|e| EngineError::Network(e.to_string()))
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
                let Some((bytes, mime)) = picture else {
                    continue;
                };
                if bytes.len() > MAX_IMAGE_BYTES {
                    continue;
                }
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
