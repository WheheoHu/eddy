//! The built-in web reader at `/`: a paired-device browser client backed
//! directly by the server's `Engine` and `eddy-control`.
//!
//! A signed-in browser is stored as a normal paired device in `devices`, with
//! its bearer token kept in an `HttpOnly`, `SameSite=Strict` cookie
//! (`eddy_web`). Every state-changing request must also carry the `x-eddy-web`
//! header to prevent cross-site request forgery. Revoking the device from
//! `/admin` or the CLI immediately invalidates its cookie and closes any live
//! `/api/ws` socket.

use std::collections::BTreeMap;
use std::sync::atomic::Ordering;
use std::sync::{Arc, OnceLock};
use std::time::{Duration, Instant};

use axum::body::{Body, Bytes};
use axum::extract::ws::WebSocketUpgrade;
use axum::extract::{FromRequestParts, Path, Query, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode, header};
use axum::response::{Html, IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use eddy_control::dto::ItemDto;
use eddy_control::{ControlError, Request as ControlRequest};
use eddy_core::{
    AiKeyAction, AiRole, AiSettings, EngineError, ExportContentMode, ExportRequest, ExportScope,
    ItemFilter, ItemQuery, MAX_CONCURRENCY, ProviderSettings, sanitize_filename,
};
use eddy_model::ids::{new_local_id, sha256_hex};
use eddy_model::{
    ContentOrigin, Document, EPUB_MIME, FullTextMode, FullTextScope, PDF_MIME, resolve_full_text,
};
use eddy_sync::AccountInfo;
use futures::StreamExt;
use parking_lot::Mutex;
use serde::{Deserialize, Serialize};

use crate::{ApiError, AppState, secrets};

const PAGE: &str = include_str!("../assets/web/index.html");
const MANIFEST: &str = include_str!("../assets/web/manifest.webmanifest");
const SERVICE_WORKER_TEMPLATE: &str = include_str!("../assets/web/sw.js");
const ASSET_CSS: &str = include_str!("../assets/web/web.css");
const ASSET_FORMAT: &str = include_str!("../assets/web/format.mjs");
const ASSET_MATH: &str = include_str!("../assets/web/math.mjs");
const ASSET_DOC_RENDER: &str = include_str!("../assets/web/doc-render.mjs");
const ASSET_LAYOUT: &str = include_str!("../assets/web/layout.mjs");
const ASSET_READING: &str = include_str!("../assets/web/reading.mjs");
const ASSET_API: &str = include_str!("../assets/web/api.mjs");
const ASSET_OFFLINE: &str = include_str!("../assets/web/offline.mjs");
const ASSET_PWA: &str = include_str!("../assets/web/pwa.mjs");
const ASSET_APP: &str = include_str!("../assets/web/app.mjs");
const ASSET_ICON_32: &[u8] = include_bytes!("../assets/admin/icon-32.png");
const ASSET_ICON_128: &[u8] = include_bytes!("../assets/admin/icon-128.png");
const ASSET_ICON_180: &[u8] = include_bytes!("../assets/web/icon-180.png");
const ASSET_ICON_192: &[u8] = include_bytes!("../assets/web/icon-192.png");
const ASSET_ICON_512: &[u8] = include_bytes!("../assets/web/icon-512.png");
const ASSET_ICON_MASKABLE_512: &[u8] = include_bytes!("../assets/web/icon-maskable-512.png");

const COOKIE: &str = "eddy_web";
/// Header every state-changing web API request must carry.
pub const WEB_HEADER: &str = "x-eddy-web";
const COOKIE_MAX_AGE: u64 = 180 * 24 * 3600;
const FREE_ATTEMPTS: u32 = 5;
const MAX_LOCKOUT: Duration = Duration::from_secs(300);

const PAGE_CSP: &str = "default-src 'none'; style-src 'self'; font-src 'self'; script-src 'self'; worker-src 'self'; manifest-src 'self'; img-src 'self' data: blob:; media-src 'self' https:; frame-src 'self'; object-src 'self'; connect-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'self'";
const MEDIA_CSP: &str = "default-src 'none'; style-src 'unsafe-inline'; sandbox";

fn shell_version() -> &'static str {
    static VERSION: OnceLock<String> = OnceLock::new();
    VERSION.get_or_init(|| {
        let mut combined = Vec::new();
        for part in [
            PAGE.as_bytes(),
            MANIFEST.as_bytes(),
            SERVICE_WORKER_TEMPLATE.as_bytes(),
            ASSET_CSS.as_bytes(),
            ASSET_FORMAT.as_bytes(),
            ASSET_MATH.as_bytes(),
            ASSET_DOC_RENDER.as_bytes(),
            ASSET_LAYOUT.as_bytes(),
            ASSET_READING.as_bytes(),
            ASSET_API.as_bytes(),
            ASSET_OFFLINE.as_bytes(),
            ASSET_PWA.as_bytes(),
            ASSET_APP.as_bytes(),
            ASSET_ICON_32,
            ASSET_ICON_128,
            ASSET_ICON_180,
            ASSET_ICON_192,
            ASSET_ICON_512,
            ASSET_ICON_MASKABLE_512,
        ] {
            combined.extend_from_slice(part);
            combined.push(0);
        }
        sha256_hex(&combined)[..16].to_owned()
    })
}

fn service_worker_script() -> &'static str {
    static SCRIPT: OnceLock<String> = OnceLock::new();
    SCRIPT.get_or_init(|| SERVICE_WORKER_TEMPLATE.replace("__EDDY_SW_VERSION__", shell_version()))
}

/// Tracks consecutive failed web pairing attempts to slow brute-force tries.
#[derive(Default)]
pub struct WebAuth {
    failures: Mutex<(u32, Option<Instant>)>,
    ai_settings: Mutex<()>,
}

impl WebAuth {
    fn check_lockout(&self) -> Result<(), Duration> {
        let failures = self.failures.lock();
        if let Some(until) = failures.1
            && let Some(wait) = until.checked_duration_since(Instant::now())
        {
            return Err(wait);
        }
        Ok(())
    }

    fn record_failure(&self) {
        let mut failures = self.failures.lock();
        failures.0 += 1;
        if failures.0 >= FREE_ATTEMPTS {
            let doubling = (failures.0 - FREE_ATTEMPTS).min(16);
            let wait = Duration::from_secs(2u64.pow(doubling)).min(MAX_LOCKOUT);
            failures.1 = Some(Instant::now() + wait);
        }
    }

    fn reset(&self) {
        *self.failures.lock() = (0, None);
    }
}

fn cookie_value(headers: &HeaderMap, name: &str) -> Option<String> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .filter_map(|pair| pair.trim().split_once('='))
        .find(|(k, _)| *k == name)
        .map(|(_, value)| value.to_string())
}

fn is_https(headers: &HeaderMap) -> bool {
    headers
        .get("x-forwarded-proto")
        .and_then(|v| v.to_str().ok())
        .is_some_and(|v| v.eq_ignore_ascii_case("https"))
}

fn session_cookie(token: &str, secure: bool) -> String {
    format!(
        "{COOKIE}={token}; Path=/; HttpOnly; SameSite=Strict; Max-Age={COOKIE_MAX_AGE}{}",
        if secure { "; Secure" } else { "" }
    )
}

fn clear_cookie(secure: bool) -> String {
    format!(
        "{COOKIE}=; Path=/; HttpOnly; SameSite=Strict; Max-Age=0{}",
        if secure { "; Secure" } else { "" }
    )
}

fn not_found() -> ApiError {
    ApiError(StatusCode::NOT_FOUND, "Not found".into())
}

fn map_engine_error(e: EngineError) -> ApiError {
    let status = match &e {
        EngineError::NotFound => StatusCode::NOT_FOUND,
        EngineError::ProviderChanged { .. }
        | EngineError::Invalid(_)
        | EngineError::NotConfigured => StatusCode::BAD_REQUEST,
        EngineError::Network(_) | EngineError::Offline(_) | EngineError::Upstream(_) => {
            StatusCode::BAD_GATEWAY
        }
        EngineError::Unauthorized => StatusCode::UNAUTHORIZED,
        EngineError::UpgradeRequired(_) => StatusCode::UPGRADE_REQUIRED,
        EngineError::Store(_) => StatusCode::INTERNAL_SERVER_ERROR,
    };
    ApiError(status, e.to_string())
}

fn map_control_error(e: ControlError) -> ApiError {
    let status = match e.code.as_str() {
        "not_found" => StatusCode::NOT_FOUND,
        "invalid" | "bad_request" | "not_configured" | "no_content" => StatusCode::BAD_REQUEST,
        "network" | "offline" | "upstream" => StatusCode::BAD_GATEWAY,
        "unauthorized" => StatusCode::UNAUTHORIZED,
        _ => StatusCode::INTERNAL_SERVER_ERROR,
    };
    ApiError(status, e.message)
}

/// A signed-in web client request backed by a paired device cookie.
pub struct WebDevice {
    pub device_id: String,
}

impl FromRequestParts<Arc<AppState>> for WebDevice {
    type Rejection = ApiError;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &Arc<AppState>,
    ) -> Result<Self, Self::Rejection> {
        if parts.method != Method::GET
            && parts.method != Method::HEAD
            && !parts.headers.contains_key(WEB_HEADER)
        {
            return Err(ApiError(
                StatusCode::FORBIDDEN,
                "This request has to come from the Eddy web app.".into(),
            ));
        }
        let token = cookie_value(&parts.headers, COOKIE).ok_or_else(|| {
            ApiError(
                StatusCode::UNAUTHORIZED,
                "Sign in with a pairing code.".into(),
            )
        })?;
        match state
            .store
            .device_by_token(&sha256_hex(token.trim().as_bytes()))
        {
            Ok(Some(device_id)) => {
                state
                    .store
                    .confirm_device(&device_id, true)
                    .map_err(ApiError::internal)?;
                state
                    .store
                    .set_device_protocol(&device_id, eddy_sync::PROTOCOL_VERSION)
                    .map_err(ApiError::internal)?;
                // v3's offline queue drops most 4xx responses. It explicitly
                // preserves 503s, so an old tab can reload without losing edits.
                // Keep "Upgrade pending" so older bundles show the refresh hint.
                if parts.method != Method::GET
                    && parts.method != Method::HEAD
                    && parts.headers.get(WEB_HEADER).is_none_or(|h| h != "5")
                {
                    return Err(ApiError(
                        StatusCode::SERVICE_UNAVAILABLE,
                        "Upgrade pending. Refresh this Eddy tab to continue. Offline changes are kept.".into(),
                    ));
                }
                Ok(WebDevice { device_id })
            }
            Ok(None) => Err(ApiError(
                StatusCode::UNAUTHORIZED,
                "This browser session is no longer paired.".into(),
            )),
            Err(e) => Err(ApiError::internal(e)),
        }
    }
}

pub fn routes() -> Router<Arc<AppState>> {
    Router::new()
        .route("/", get(page))
        .route("/manifest.webmanifest", get(manifest))
        .route("/sw.js", get(service_worker))
        .route("/favicon.ico", get(favicon))
        .route("/assets/{file}", get(public_asset))
        .route("/assets/{version}/{file}", get(shell_asset))
        .route("/api/pair", post(pair))
        .route("/api/logout", post(logout))
        .route("/api/session", get(session))
        .route("/api/refresh", post(refresh))
        .route("/api/rpc", post(rpc))
        .route("/api/reader/{id}", get(reader).post(open_reader))
        .route("/api/reader/{id}/open", post(open_reader))
        .route("/api/reader/{id}/prepare", post(prepare_reader))
        .route(
            "/api/ai/settings",
            get(get_ai_settings).post(save_ai_settings),
        )
        .route("/api/ai/test", post(test_ai))
        .route("/api/items/{id}/translate", post(translate_item))
        .route(
            "/api/items/{id}/translate/cancel",
            post(cancel_translate_item),
        )
        .route("/api/items/{id}/summarize", post(summarize_item))
        .route("/api/items/{id}/full-text", post(set_full_text))
        .route(
            "/api/items/{id}/code-language",
            post(set_item_code_language),
        )
        .route(
            "/api/items/{id}/convert-series",
            post(convert_item_to_series),
        )
        .route("/api/items/{id}/progress", post(record_progress))
        .route("/api/items/{id}/file", get(item_file))
        .route("/api/export/{id}/epub", post(export_epub))
        .route("/api/feeds/full-text", get(feeds_full_text))
        .route("/api/feeds/{id}/full-text", post(set_feed_full_text))
        .route("/api/image", get(image))
        .route("/api/feeds/{id}/icon", get(feed_icon))
        .route("/api/link", get(resolve_link))
        .route("/api/ws", get(ws))
}

async fn page() -> Response {
    static HTML: OnceLock<String> = OnceLock::new();
    let page = HTML.get_or_init(|| PAGE.replace("__EDDY_SW_VERSION__", shell_version()));
    (
        [
            (header::CACHE_CONTROL, "no-cache"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::X_FRAME_OPTIONS, "SAMEORIGIN"),
            (header::REFERRER_POLICY, "no-referrer"),
            (header::CONTENT_SECURITY_POLICY, PAGE_CSP),
            (
                header::HeaderName::from_static("x-eddy-shell"),
                shell_version(),
            ),
        ],
        Html(page.as_str()),
    )
        .into_response()
}

async fn manifest() -> Response {
    (
        [
            (
                header::CONTENT_TYPE,
                "application/manifest+json; charset=utf-8",
            ),
            (header::CACHE_CONTROL, "no-cache"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::REFERRER_POLICY, "no-referrer"),
        ],
        MANIFEST,
    )
        .into_response()
}

async fn service_worker() -> Response {
    (
        [
            (header::CONTENT_TYPE, "text/javascript; charset=utf-8"),
            (header::CACHE_CONTROL, "no-cache"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::REFERRER_POLICY, "no-referrer"),
            (
                header::HeaderName::from_static("service-worker-allowed"),
                "/",
            ),
        ],
        service_worker_script(),
    )
        .into_response()
}

async fn favicon() -> Response {
    (
        [
            (header::CONTENT_TYPE, "image/png"),
            (header::CACHE_CONTROL, "no-cache"),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        ],
        ASSET_ICON_32,
    )
        .into_response()
}

async fn public_asset(Path(file): Path<String>) -> Result<Response, ApiError> {
    // Legacy unversioned imports must never receive a newer module.
    if file.ends_with(".mjs") || file.ends_with(".css") {
        return Err(not_found());
    }
    asset(file, false)
}

async fn shell_asset(Path((version, file)): Path<(String, String)>) -> Result<Response, ApiError> {
    if version != shell_version() {
        return Err(not_found());
    }
    asset(file, true)
}

fn asset(file: String, versioned: bool) -> Result<Response, ApiError> {
    let (content_type, body): (&str, &'static [u8]) = match file.as_str() {
        "web.css" => ("text/css; charset=utf-8", ASSET_CSS.as_bytes()),
        "format.mjs" => ("text/javascript; charset=utf-8", ASSET_FORMAT.as_bytes()),
        "math.mjs" => ("text/javascript; charset=utf-8", ASSET_MATH.as_bytes()),
        "doc-render.mjs" => (
            "text/javascript; charset=utf-8",
            ASSET_DOC_RENDER.as_bytes(),
        ),
        "layout.mjs" => ("text/javascript; charset=utf-8", ASSET_LAYOUT.as_bytes()),
        "reading.mjs" => ("text/javascript; charset=utf-8", ASSET_READING.as_bytes()),
        "wenkai-1.530-cjk.woff2" => (
            "font/woff2",
            include_bytes!("../assets/web/fonts/wenkai-1.530-cjk.woff2"),
        ),
        "wenkai-1.530-ext.woff2" => (
            "font/woff2",
            include_bytes!("../assets/web/fonts/wenkai-1.530-ext.woff2"),
        ),
        "wenkai-OFL.txt" => (
            "text/plain; charset=utf-8",
            include_bytes!("../assets/web/fonts/OFL.txt"),
        ),
        "api.mjs" => ("text/javascript; charset=utf-8", ASSET_API.as_bytes()),
        "offline.mjs" => ("text/javascript; charset=utf-8", ASSET_OFFLINE.as_bytes()),
        "pwa.mjs" => ("text/javascript; charset=utf-8", ASSET_PWA.as_bytes()),
        "app.mjs" => ("text/javascript; charset=utf-8", ASSET_APP.as_bytes()),
        "icon-32.png" => ("image/png", ASSET_ICON_32),
        "icon-128.png" => ("image/png", ASSET_ICON_128),
        "icon-180.png" => ("image/png", ASSET_ICON_180),
        "icon-192.png" => ("image/png", ASSET_ICON_192),
        "icon-512.png" => ("image/png", ASSET_ICON_512),
        "icon-maskable-512.png" => ("image/png", ASSET_ICON_MASKABLE_512),
        _ => return Err(not_found()),
    };
    let cache = if versioned || content_type == "font/woff2" {
        "public, max-age=31536000, immutable"
    } else {
        "no-cache"
    };
    Ok((
        [
            (header::CONTENT_TYPE, content_type),
            (header::CACHE_CONTROL, cache),
            (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
            (header::REFERRER_POLICY, "no-referrer"),
        ],
        body,
    )
        .into_response())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WebPairRequest {
    code: String,
    #[serde(default)]
    device_name: Option<String>,
}

#[derive(Serialize)]
struct SessionView {
    device_id: String,
    device_name: String,
    server_id: String,
    version: String,
    cursor: i64,
    account: Option<AccountInfo>,
    refreshing: bool,
    feeds: u32,
    articles: u32,
    loading_history: bool,
    last_refresh: Option<i64>,
    last_error: Option<String>,
    code_languages: Vec<&'static str>,
}

fn build_session(s: &AppState, device_id: &str) -> Result<SessionView, ApiError> {
    let overview = s.engine.server_overview().map_err(ApiError::internal)?;
    let cursor = s.engine.server_cursor().unwrap_or(0);
    Ok(SessionView {
        device_id: device_id.to_string(),
        device_name: s.device_name(device_id),
        server_id: s.server_id.clone(),
        version: eddy_core::core_version(),
        cursor,
        account: s.engine.server_account().map(|a| AccountInfo {
            base_url: a.base_url,
            username: a.username,
        }),
        refreshing: s.refreshing.load(Ordering::SeqCst),
        feeds: overview.feeds,
        articles: overview.articles,
        loading_history: overview.loading_history,
        last_refresh: overview.last_refresh,
        last_error: overview.last_error,
        code_languages: eddy_core::highlight_languages().to_vec(),
    })
}

async fn pair(
    State(s): State<Arc<AppState>>,
    headers: HeaderMap,
    Json(req): Json<WebPairRequest>,
) -> Result<Response, ApiError> {
    if !headers.contains_key(WEB_HEADER) {
        return Err(ApiError(
            StatusCode::FORBIDDEN,
            "This request has to come from the Eddy web app.".into(),
        ));
    }
    if headers.get(WEB_HEADER).is_none_or(|h| h != "5") {
        return Err(ApiError(
            StatusCode::SERVICE_UNAVAILABLE,
            "Upgrade pending. Refresh Eddy before pairing this browser.".into(),
        ));
    }
    if let Err(wait) = s.web_auth.check_lockout() {
        return Err(ApiError(
            StatusCode::TOO_MANY_REQUESTS,
            format!(
                "Too many invalid pairing codes. Try again in {} seconds.",
                wait.as_secs().max(1)
            ),
        ));
    }
    let code = req.code.trim().to_uppercase();
    if code.is_empty()
        || !s
            .store
            .consume_pairing_code(&sha256_hex(code.as_bytes()))
            .map_err(ApiError::internal)?
    {
        s.web_auth.record_failure();
        return Err(ApiError(
            StatusCode::UNAUTHORIZED,
            "Invalid or expired pairing code.".into(),
        ));
    }
    s.web_auth.reset();
    let device_id = new_local_id();
    let raw_name = req
        .device_name
        .as_deref()
        .map(str::trim)
        .filter(|n| !n.is_empty())
        .unwrap_or("Eddy Web");
    let name: String = raw_name.chars().take(80).collect();
    let token = secrets::new_token();
    s.store
        .add_device(&device_id, &name, &sha256_hex(token.as_bytes()))
        .map_err(ApiError::internal)?;
    s.store
        .confirm_device(&device_id, true)
        .map_err(ApiError::internal)?;
    s.store
        .set_device_protocol(&device_id, eddy_sync::PROTOCOL_VERSION)
        .map_err(ApiError::internal)?;
    tracing::info!("web device paired: {name}");
    let body = build_session(&s, &device_id)?;
    let cookie = session_cookie(&token, is_https(&headers));
    Ok(([(header::SET_COOKIE, cookie)], Json(body)).into_response())
}

async fn logout(
    State(s): State<Arc<AppState>>,
    headers: HeaderMap,
    d: WebDevice,
) -> Result<Response, ApiError> {
    let name = s.device_name(&d.device_id);
    s.revoke_device(&d.device_id).map_err(ApiError::internal)?;
    tracing::info!("web device signed out: {name}");
    Ok((
        [(header::SET_COOKIE, clear_cookie(is_https(&headers)))],
        StatusCode::NO_CONTENT,
    )
        .into_response())
}

async fn session(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
) -> Result<Json<SessionView>, ApiError> {
    Ok(Json(build_session(&s, &d.device_id)?))
}

async fn refresh(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
) -> Result<Json<SessionView>, ApiError> {
    s.refresh()
        .await
        .map_err(|e| ApiError(StatusCode::BAD_GATEWAY, e))?;
    Ok(Json(build_session(&s, &d.device_id)?))
}

async fn rpc(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Json(req): Json<ControlRequest>,
) -> Result<Json<serde_json::Value>, ApiError> {
    use ControlRequest::*;
    let req = match req {
        Search { query, limit, .. } => Search {
            query,
            limit: limit.min(200),
            local: true,
        },
        ItemsList { .. }
        | ItemsGet { .. }
        | ItemsMark { .. }
        | ItemsReadAll { .. }
        | ItemsDelete { .. }
        | ItemsTag { .. }
        | AddUrl { .. }
        | AddText { .. }
        | FeedsList
        | FeedsAdd { .. }
        | FeedsRemove { .. }
        | Folders
        | TagsList
        | TagsRename { .. }
        | TagsRemove { .. }
        | SeriesGet { .. }
        | SeriesDetect { .. }
        | SeriesCreate { .. }
        | SeriesRename { .. }
        | Collection { .. } => req,
        _ => return Err(ApiError::bad("Command unavailable in the web reader.")),
    };
    let before = s.engine.server_cursor().unwrap_or(0);
    let value = eddy_control::execute(&s.engine, req, Arc::new(|_| {}))
        .await
        .map_err(map_control_error)?;
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    Ok(Json(value))
}

#[derive(Serialize)]
struct ReaderBundle {
    needs_prepare: bool,
    item: ItemDto,
    document: Option<Document>,
    origin: Option<String>,
    content_hash: Option<String>,
    auto_translate: bool,
    auto_summarize: bool,
    full_text_on_open: bool,
    full_text_failed: bool,
    has_feed_version: bool,
    has_extracted_version: bool,
    has_raw_file: bool,
    resume: Option<ResumeView>,
    summary: Option<SummaryView>,
    translation: Option<TranslationView>,
    series: Option<ReaderSeriesView>,
}

#[derive(Serialize)]
struct ResumeView {
    block_id: Option<String>,
    offset: u32,
    page: Option<u32>,
    progression: f64,
    updated_at: i64,
    from_other_device: bool,
}

#[derive(Serialize)]
struct SummaryView {
    tldr: String,
    points: Vec<String>,
}

#[derive(Serialize)]
struct TranslationView {
    target_language: String,
    complete: bool,
    segments: BTreeMap<String, String>,
}

#[derive(Serialize)]
struct ReaderSeriesView {
    id: String,
    title: String,
    toc_url: Option<String>,
    prev_item_id: Option<String>,
    next_item_id: Option<String>,
    chapters: Vec<ReaderChapterView>,
}

#[derive(Serialize)]
struct ReaderChapterView {
    reading_state: eddy_model::ReadingState,
    id: String,
    title: String,
    chapter_index: Option<u32>,
    chapter_level: u32,
    finished: bool,
    progress: f64,
}

fn needs_prepare(item: &eddy_model::Item) -> bool {
    item.kind == eddy_model::ItemKind::Chapter
        && item.url.is_some()
        && item.current_version.is_none()
}

async fn load_reader_bundle(
    s: &Arc<AppState>,
    id: &str,
    device: &str,
) -> Result<ReaderBundle, ApiError> {
    let row = s
        .engine
        .item(id)
        .map_err(map_engine_error)?
        .ok_or_else(not_found)?;
    let tags = s
        .engine
        .item_tags(id)
        .map_err(map_engine_error)?
        .tags
        .into_iter()
        .map(|t| t.name)
        .collect();
    let item = ItemDto {
        tags: Some(tags),
        ..ItemDto::from(&row)
    };
    let resume = s
        .engine
        .resume_point(id)
        .map_err(map_engine_error)?
        .map(|r| ResumeView {
            block_id: r.block_id,
            offset: r.offset,
            page: r.page,
            progression: r.locator.progression,
            updated_at: r.updated_at,
            from_other_device: r.from_other_device,
        });
    let summary = s
        .engine
        .cached_summary(id)
        .map_err(map_engine_error)?
        .filter(|_| crate::reader_ai::visible(s, device, id, true))
        .map(|sum| SummaryView {
            tldr: sum.tldr,
            points: sum.points,
        });
    let translation = s
        .engine
        .cached_translation(id)
        .map_err(map_engine_error)?
        .filter(|_| crate::reader_ai::visible(s, device, id, false))
        .map(|tr| TranslationView {
            target_language: tr.target_language,
            complete: tr.complete,
            segments: tr.segments.into_iter().collect(),
        });
    // The local cache lookups above can regenerate stale document schemas
    // from stored raw bytes. Never ask the engine to recover missing content
    // here: that can contact the upstream or fetch an unopened chapter.
    let versions = s.store.content_versions(id).map_err(ApiError::internal)?;
    let has_feed_version = versions.iter().any(|v| v.origin == ContentOrigin::Feed);
    let has_extracted_version = versions
        .iter()
        .any(|v| v.origin == ContentOrigin::Extracted);
    let current = versions
        .iter()
        .find(|v| Some(&v.hash) == row.item.current_version.as_ref());
    let origin = current.map(|v| v.origin.as_str().to_owned());
    let has_raw_file = current
        .is_some_and(|v| v.raw_mime == PDF_MIME && s.store.has_blob(&v.raw_blob).unwrap_or(false));
    let mut document: Option<Document> = current
        .and_then(|v| v.doc_blob.as_deref())
        .map(|key| s.store.get_blob(key))
        .transpose()
        .map_err(ApiError::internal)?
        .flatten()
        .and_then(|bytes| serde_json::from_slice(&bytes).ok());
    // Re-highlighting is local to the engine. Only use its fast path for a
    // confirmed, decodable current-schema document with code blocks.
    if current.is_some_and(|v| v.doc_schema == Some(eddy_core::DOC_SCHEMA_VERSION))
        && document.as_ref().is_some_and(|d| {
            d.blocks
                .iter()
                .any(|b| matches!(b.kind, eddy_model::BlockKind::Code { .. }))
        })
    {
        document = s
            .engine
            .document(id)
            .await
            .map_err(map_engine_error)?
            .map(|l| l.document);
    }
    let series = if let Some(sid) = row.item.series_id.as_deref() {
        if let Some(info) = s.engine.series_info(sid).map_err(map_engine_error)? {
            let chapters = s
                .engine
                .items(&ItemQuery {
                    filter: ItemFilter::Series(sid.to_string()),
                    unread_only: false,
                    reading_state: None,
                    keep: Vec::new(),
                    limit: 10_000,
                    offset: 0,
                })
                .map_err(map_engine_error)?;
            let pos = chapters.iter().position(|c| c.item.id == id);
            let prev_item_id = pos
                .and_then(|i| i.checked_sub(1))
                .and_then(|i| chapters.get(i))
                .map(|c| c.item.id.clone());
            let next_item_id = pos
                .and_then(|i| chapters.get(i + 1))
                .map(|c| c.item.id.clone());
            Some(ReaderSeriesView {
                id: info.id,
                title: info.title,
                toc_url: info.toc_url,
                prev_item_id,
                next_item_id,
                chapters: chapters
                    .into_iter()
                    .map(|c| ReaderChapterView {
                        reading_state: c.item.reading_state,
                        id: c.item.id,
                        title: c.item.title,
                        chapter_index: c.item.chapter_index,
                        chapter_level: c.item.chapter_level,
                        finished: c.item.finished,
                        progress: c.item.progress,
                    })
                    .collect(),
            })
        } else {
            None
        }
    } else {
        None
    };

    let (auto_translate, auto_summarize) = s.engine.reader_rules(id).map_err(map_engine_error)?;
    Ok(ReaderBundle {
        auto_translate,
        auto_summarize,
        item,
        needs_prepare: needs_prepare(&row.item),
        content_hash: row.item.current_version.clone(),
        full_text_on_open: s
            .engine
            .web_full_text_on_open(id)
            .map_err(map_engine_error)?,
        full_text_failed: false,
        document,
        origin,
        has_feed_version,
        has_extracted_version,
        has_raw_file,
        resume,
        summary,
        translation,
        series,
    })
}

async fn reader(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
) -> Result<Json<ReaderBundle>, ApiError> {
    Ok(Json(load_reader_bundle(&s, &id, &_d.device_id).await?))
}

// Also announce on partial failure or if the request future is dropped.
struct AnnounceChanges<'a>(&'a AppState, i64);

impl<'a> AnnounceChanges<'a> {
    fn new(s: &'a AppState) -> Self {
        Self(s, s.engine.server_cursor().unwrap_or(0))
    }
}

impl Drop for AnnounceChanges<'_> {
    fn drop(&mut self) {
        if self.0.engine.server_cursor().unwrap_or(0) > self.1 {
            self.0.announce();
        }
    }
}

async fn prepare_reader(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
    Path(id): Path<String>,
) -> Result<Json<ReaderBundle>, ApiError> {
    let row = s
        .engine
        .item(&id)
        .map_err(map_engine_error)?
        .ok_or_else(not_found)?;
    if needs_prepare(&row.item) {
        let _notify = AnnounceChanges::new(&s);
        s.engine.document(&id).await.map_err(map_engine_error)?;
    }
    Ok(Json(load_reader_bundle(&s, &id, &d.device_id).await?))
}

/// Only an authenticated reader visit may switch versions. Background
/// cache fills use GET and never apply rules or fetch the original URL.
async fn open_reader(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
) -> Result<Json<ReaderBundle>, ApiError> {
    let before = s.engine.server_cursor().unwrap_or(0);
    let failed = s.engine.apply_web_full_text_rule(&id).await.is_err();
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    // Keep the subscription text usable after a failed extraction. Never
    // return upstream errors (which can contain private URLs) to the page.
    let mut bundle = load_reader_bundle(&s, &id, &_d.device_id).await?;
    bundle.full_text_failed = failed;
    Ok(Json(bundle))
}

fn default_true() -> bool {
    true
}

#[derive(Serialize)]
struct AiSettingsViewDto {
    share_translation_key: bool,
    settings: AiSettings,
    has_translation_key: bool,
    has_summary_key: bool,
    translation_configured: bool,
    summary_configured: bool,
    translation_usage_today: u32,
    summary_usage_today: u32,
    max_concurrency_limit: u32,
}

fn build_ai_settings_view(s: &AppState) -> Result<AiSettingsViewDto, ApiError> {
    let eddy_core::AiSettingsSnapshot {
        settings,
        has_translation_key,
        has_summary_key,
    } = s.engine.ai_settings_snapshot().map_err(map_engine_error)?;
    let share_translation_key = s
        .store
        .meta_get(SHARE_PREFERENCE)
        .map_err(ApiError::internal)?
        .as_deref()
        == Some("true");
    let translation_configured = has_translation_key
        && settings
            .translation_provider
            .as_ref()
            .is_some_and(|p| !p.base_url.trim().is_empty() && !p.model.trim().is_empty());
    let summary_configured = has_summary_key
        && settings
            .summary_provider
            .as_ref()
            .is_some_and(|p| !p.base_url.trim().is_empty() && !p.model.trim().is_empty());
    Ok(AiSettingsViewDto {
        share_translation_key,
        settings,
        has_translation_key,
        has_summary_key,
        translation_configured,
        summary_configured,
        translation_usage_today: s
            .engine
            .ai_role_usage_today(AiRole::Translation)
            .map_err(map_engine_error)?,
        summary_usage_today: s
            .engine
            .ai_role_usage_today(AiRole::Summary)
            .map_err(map_engine_error)?,
        max_concurrency_limit: MAX_CONCURRENCY,
    })
}

async fn get_ai_settings(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
) -> Result<Json<AiSettingsViewDto>, ApiError> {
    let _guard = s.web_auth.ai_settings.lock();
    Ok(Json(build_ai_settings_view(&s)?))
}

const SHARE_PREFERENCE: &str = "web.ai.share_translation_provider";

// Keep the web boundary strict even when the shared settings model changes.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WebProvider {
    #[serde(default)]
    protocol: eddy_core::AiProtocol,
    base_url: String,
    model: String,
    max_concurrency: Option<u32>,
}

impl From<WebProvider> for ProviderSettings {
    fn from(p: WebProvider) -> Self {
        Self {
            protocol: p.protocol,
            base_url: p.base_url.trim().to_owned(),
            model: p.model.trim().to_owned(),
            max_concurrency: p.max_concurrency.unwrap_or(1).clamp(1, MAX_CONCURRENCY),
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct UpdateAiSettingsRequest {
    translation_provider: Option<WebProvider>,
    target_language: String,
    #[serde(default)]
    glossary: String,
    #[serde(default = "default_true")]
    sync_translations: bool,
    summary_provider: Option<WebProvider>,
    #[serde(default)]
    summary_language: String,
    #[serde(default = "default_true")]
    sync_summaries: bool,
    translation_key: Option<String>,
    summary_key: Option<String>,
    #[serde(default)]
    share_translation_key: bool,
    #[serde(default)]
    reuse_translation_key: bool,
    #[serde(default)]
    reuse_summary_key: bool,
    #[serde(default, deserialize_with = "present_limit")]
    translation_daily_limit: Option<Option<u32>>,
    #[serde(default, deserialize_with = "present_limit")]
    summary_daily_limit: Option<Option<u32>>,
    #[serde(default)]
    rules: Option<Vec<eddy_core::AutoRule>>,
}

// Omitting the field keeps its old value. Explicit null removes the cap.
fn present_limit<'de, D: serde::Deserializer<'de>>(d: D) -> Result<Option<Option<u32>>, D::Error> {
    Option::<u32>::deserialize(d).map(Some)
}

fn key_action(key: Option<String>, reuse: bool) -> Result<AiKeyAction, ApiError> {
    match (key, reuse) {
        (Some(_), true) => Err(ApiError::bad("Choose only one key action.")),
        (None, true) => Ok(AiKeyAction::ReuseForNewOrigin),
        (None, false) => Ok(AiKeyAction::Keep),
        (Some(k), false) if k.trim().is_empty() => Ok(AiKeyAction::Clear),
        (Some(k), false) => Ok(AiKeyAction::Set(k)),
    }
}

async fn save_ai_settings(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Json(req): Json<UpdateAiSettingsRequest>,
) -> Result<Json<AiSettingsViewDto>, ApiError> {
    let _guard = s.web_auth.ai_settings.lock();
    let before = s.engine.server_cursor().unwrap_or(0);
    let current = s.engine.ai_settings().map_err(map_engine_error)?;
    let translation = key_action(req.translation_key, req.reuse_translation_key)?;
    let summary = if req.share_translation_key {
        if req.summary_key.is_some() || req.reuse_summary_key {
            return Err(ApiError::bad("Choose only one summary key action."));
        }
        AiKeyAction::ShareTranslation
    } else {
        key_action(req.summary_key, req.reuse_summary_key)?
    };
    if let Some(rules) = &req.rules {
        for rule in rules {
            match &rule.scope {
                eddy_core::RuleScope::Source { id } if id.trim().is_empty() => {
                    return Err(ApiError::bad("Choose a source for the automatic rule."));
                }
                eddy_core::RuleScope::Category { name } if name.trim().is_empty() => {
                    return Err(ApiError::bad("Choose a category for the automatic rule."));
                }
                _ => {}
            }
        }
    }
    let updated = AiSettings {
        local_translation_enabled: req.translation_provider.is_some(),
        local_summary_enabled: req.summary_provider.is_some(),
        translation_provider: req.translation_provider.map(Into::into),
        target_language: req.target_language,
        glossary: req.glossary,
        sync_translations: req.sync_translations,
        translation_daily_limit: req
            .translation_daily_limit
            .unwrap_or(current.translation_daily_limit),
        summary_provider: req.summary_provider.map(Into::into),
        summary_language: req.summary_language,
        sync_summaries: req.sync_summaries,
        summary_daily_limit: req
            .summary_daily_limit
            .unwrap_or(current.summary_daily_limit),
        rules: req.rules.unwrap_or(current.rules),
    };
    s.engine
        .commit_ai_settings(updated, translation, summary)
        .map_err(map_engine_error)?;

    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    s.store
        .meta_set(
            SHARE_PREFERENCE,
            if req.share_translation_key {
                "true"
            } else {
                "false"
            },
        )
        .map_err(ApiError::internal)?;
    Ok(Json(build_ai_settings_view(&s)?))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TestAiRequest {
    role: String,
    provider: WebProvider,
    key: Option<String>,
    language: String,
    #[serde(default)]
    share_translation_key: bool,
}

#[derive(Serialize)]
struct TestAiResponse {
    total: u32,
    passed: u32,
    elapsed_ms: u64,
    error: Option<String>,
}

async fn test_ai(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Json(req): Json<TestAiRequest>,
) -> Result<Json<TestAiResponse>, ApiError> {
    let provider = ProviderSettings::from(req.provider);
    if provider.base_url.is_empty() || provider.model.is_empty() {
        return Err(ApiError::bad(
            "Enter both API URL and model before testing.",
        ));
    }
    let role = match req.role.as_str() {
        "summary" => AiRole::Summary,
        "translation" => AiRole::Translation,
        _ => return Err(ApiError::bad("Unknown AI role.")),
    };
    let key = req.key.filter(|k| !k.trim().is_empty());
    let res = s
        .engine
        .test_provider_connection(
            role,
            provider,
            key.as_deref(),
            &req.language,
            req.share_translation_key,
        )
        .await
        .map_err(map_engine_error)?;
    Ok(Json(TestAiResponse {
        total: res.total,
        passed: res.passed,
        elapsed_ms: res.elapsed_ms,
        error: res.error,
    }))
}

fn web_ai_plan(
    s: &AppState,
    id: &str,
    summary: bool,
    content_hash: &str,
    request_id: &str,
) -> Result<eddy_core::AiPlan, ApiError> {
    if request_id.is_empty()
        || request_id.len() > 128
        || !request_id
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_'))
    {
        return Err(ApiError::bad("Invalid AI request ID."));
    }
    let plan = s.engine.ai_plan(id, summary).map_err(map_engine_error)?;
    if plan.hash != content_hash {
        return Err(ApiError(
            StatusCode::CONFLICT,
            "Article version changed. Reopen the article and try again.".into(),
        ));
    }
    Ok(plan)
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TranslateItemRequest {
    content_hash: String,
    request_id: String,
    #[serde(default)]
    automatic: bool,
    #[serde(default)]
    accept_change: bool,
    #[serde(default)]
    force: bool,
    focus_block_id: Option<String>,
}

async fn translate_item(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<TranslateItemRequest>,
) -> Result<Response, ApiError> {
    let plan = web_ai_plan(&s, &id, false, &req.content_hash, &req.request_id)?;
    if let Some(bid) = req
        .focus_block_id
        .as_deref()
        .filter(|b| !b.trim().is_empty())
    {
        s.engine.set_translation_focus(&id, bid);
    }
    let mut task = crate::reader_ai::request(&plan, req.force, req.accept_change);
    task.automatic = req.automatic;
    // Register before returning headers so a stop cannot overtake Start.
    let mut job = crate::reader_ai::start_web(&s, &d.device_id, &req.request_id, task)?;
    let (tx, rx) = tokio::sync::mpsc::channel::<Result<Bytes, std::io::Error>>(64);
    tokio::spawn(async move {
        loop {
            let reply = tokio::select! {
                _ = tx.closed() => break,
                reply = job.next() => reply,
            };
            let frame = if let Some(error) = reply.error {
                serde_json::json!({"type":"error", "error":error, "provider_changed":reply.provider_changed})
            } else if reply.finished {
                serde_json::json!({
                    "type":"done", "target_language":plan.language,
                    "complete":reply.complete, "segments":reply.segments,
                })
            } else if reply.segments.is_empty() {
                serde_json::json!({"type":"start"})
            } else {
                serde_json::json!({
                    "type":"batch", "target_language":plan.language, "segments":reply.segments,
                })
            };
            let line = Bytes::from(frame.to_string() + "\n");
            if tx.send(Ok(line)).await.is_err() || reply.finished {
                break;
            }
        }
    });
    let stream = futures::stream::unfold(rx, |mut rx| async move {
        rx.recv().await.map(|item| (item, rx))
    })
    .fuse();
    Ok((
        [
            (
                header::CONTENT_TYPE,
                HeaderValue::from_static("application/x-ndjson; charset=utf-8"),
            ),
            // Do not let middleware buffer the initial frame or small deltas.
            (
                header::CONTENT_ENCODING,
                HeaderValue::from_static("identity"),
            ),
            (header::CACHE_CONTROL, HeaderValue::from_static("no-store")),
            (
                header::X_CONTENT_TYPE_OPTIONS,
                HeaderValue::from_static("nosniff"),
            ),
        ],
        Body::from_stream(stream),
    )
        .into_response())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CancelTranslationRequest {
    content_hash: String,
    request_id: String,
}

async fn cancel_translate_item(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<CancelTranslationRequest>,
) -> Result<Json<serde_json::Value>, ApiError> {
    let plan = web_ai_plan(&s, &id, false, &req.content_hash, &req.request_id)?;
    crate::reader_ai::stop_web(&s, &plan, &d.device_id, &req.request_id);
    Ok(Json(serde_json::json!({ "ok": true })))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SummarizeItemRequest {
    content_hash: String,
    request_id: String,
    #[serde(default)]
    automatic: bool,
    #[serde(default)]
    force: bool,
}

async fn summarize_item(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<SummarizeItemRequest>,
) -> Result<Json<SummaryView>, ApiError> {
    let plan = web_ai_plan(&s, &id, true, &req.content_hash, &req.request_id)?;
    let mut task = crate::reader_ai::request(&plan, req.force, false);
    task.automatic = req.automatic;
    let mut job = crate::reader_ai::start_web(&s, &d.device_id, &req.request_id, task)?;
    let reply = loop {
        let reply = job.next().await;
        if let Some(error) = reply.error {
            return Err(ApiError::bad(error));
        }
        if reply.finished {
            break reply;
        }
    };
    let result: eddy_core::Summary =
        serde_json::from_value(reply.summary.ok_or_else(not_found)?).map_err(ApiError::internal)?;
    Ok(Json(SummaryView {
        tldr: result.tldr,
        points: result.points,
    }))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FullTextRequest {
    on: bool,
}

async fn set_full_text(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<FullTextRequest>,
) -> Result<Json<ReaderBundle>, ApiError> {
    let before = s.engine.server_cursor().unwrap_or(0);
    s.engine
        .set_full_text(&id, req.on)
        .await
        .map_err(map_engine_error)?;
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    Ok(Json(load_reader_bundle(&s, &id, &_d.device_id).await?))
}

#[derive(Serialize)]
struct FeedFullTextView {
    source_rule: Option<String>,
    effective: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SetFeedFullTextRequest {
    mode: Option<String>,
}

async fn feeds_full_text(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
) -> Result<Json<BTreeMap<String, FeedFullTextView>>, ApiError> {
    let rules = s.engine.full_text_rules().map_err(map_engine_error)?;
    let sources = s.engine.sources().map_err(map_engine_error)?;
    let mut out = BTreeMap::new();
    for src in sources {
        let source_rule = rules.iter().find_map(|r| match &r.scope {
            FullTextScope::Source { id } if id == &src.source.id => {
                Some(r.mode.as_str().to_string())
            }
            _ => None,
        });
        let effective = resolve_full_text(&src.source, &rules).as_str().to_string();
        out.insert(
            src.source.id,
            FeedFullTextView {
                source_rule,
                effective,
            },
        );
    }
    Ok(Json(out))
}

async fn set_feed_full_text(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<SetFeedFullTextRequest>,
) -> Result<Json<FeedFullTextView>, ApiError> {
    let parsed = match req.mode.as_deref() {
        None => None,
        Some("auto") => Some(FullTextMode::Auto),
        Some("always") => Some(FullTextMode::Always),
        Some("never") => Some(FullTextMode::Never),
        Some(_) => return Err(ApiError::bad("Invalid full-text mode.")),
    };
    let before = s.engine.server_cursor().unwrap_or(0);
    s.engine
        .set_source_full_text_rule(&id, parsed)
        .map_err(map_engine_error)?;
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    let effective = s
        .engine
        .effective_full_text(&id)
        .map_err(map_engine_error)?
        .as_str()
        .to_string();
    Ok(Json(FeedFullTextView {
        source_rule: parsed.map(|m| m.as_str().to_string()),
        effective,
    }))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CodeLanguageRequest {
    block_id: String,
    language: Option<String>,
}

async fn set_item_code_language(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<CodeLanguageRequest>,
) -> Result<Json<ReaderBundle>, ApiError> {
    s.engine
        .set_code_language(&id, &req.block_id, req.language.as_deref())
        .map_err(map_engine_error)?;
    Ok(Json(load_reader_bundle(&s, &id, &_d.device_id).await?))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ConvertSeriesRequest {
    #[serde(default)]
    confirm: bool,
    title: Option<String>,
}

#[derive(Serialize)]
struct ConvertSeriesResponse {
    created: bool,
    series_id: Option<String>,
    first_item_id: Option<String>,
    title: String,
    chapters: u32,
}

async fn convert_item_to_series(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<ConvertSeriesRequest>,
) -> Result<Json<ConvertSeriesResponse>, ApiError> {
    let row = s
        .engine
        .item(&id)
        .map_err(map_engine_error)?
        .ok_or_else(not_found)?;
    let url = row
        .item
        .url
        .clone()
        .ok_or_else(|| ApiError::bad("This page has no URL."))?;
    let mut proposal = s.engine.detect_series_in(&id).map_err(map_engine_error)?;
    if proposal.is_none() {
        proposal = s
            .engine
            .detect_series_at(&url)
            .await
            .map_err(map_engine_error)?;
    }
    let Some(proposal) = proposal else {
        return Err(ApiError::bad("No table of contents found on this page."));
    };
    let chapters = proposal.chapters.len() as u32;
    if !req.confirm {
        return Ok(Json(ConvertSeriesResponse {
            created: false,
            series_id: None,
            first_item_id: None,
            title: proposal.title,
            chapters,
        }));
    }
    let final_title = req
        .title
        .as_deref()
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .unwrap_or(&proposal.title)
        .to_string();
    let before = s.engine.server_cursor().unwrap_or(0);
    let series_id = s
        .engine
        .create_series(&final_title, Some(&url), &proposal.chapters)
        .map_err(map_engine_error)?;
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    let first_item_id = s
        .engine
        .series_info(&series_id)
        .map_err(map_engine_error)?
        .and_then(|info| info.resume_item_id);
    Ok(Json(ConvertSeriesResponse {
        created: true,
        series_id: Some(series_id),
        first_item_id,
        title: final_title,
        chapters,
    }))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WebExportRequest {
    #[serde(default)]
    from_reader: bool,
    mode: Option<String>,
    include_summary: Option<bool>,
}

fn rfc5987_encode(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for b in s.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

// Core writes through its own temporary file and atomically replaces this
// reserved destination. Guard the path, not the original file descriptor.
struct WebExportFile(std::path::PathBuf);

impl WebExportFile {
    fn new() -> Result<Self, ApiError> {
        let path = std::env::temp_dir().join(format!("eddy-web-export-{}.epub", new_local_id()));
        std::fs::File::create_new(&path).map_err(ApiError::internal)?;
        Ok(Self(path))
    }
}

impl Drop for WebExportFile {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

async fn export_epub(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(q): Json<WebExportRequest>,
) -> Result<Response, ApiError> {
    if q.mode.as_deref().is_some_and(|m| m != "original") || q.include_summary.unwrap_or(false) {
        return Err(ApiError::bad(
            "Only original text without summaries can be exported.",
        ));
    }
    let opts = s
        .engine
        .export_options(&id, q.from_reader)
        .map_err(map_engine_error)?;
    if !opts.exportable {
        return Err(ApiError::bad("This item does not support EPUB export."));
    }
    let (scope, stem) = if q.from_reader && opts.chapter_item_id.is_some() {
        (
            ExportScope::CurrentChapter,
            opts.chapter_filename.unwrap_or(opts.whole_filename),
        )
    } else {
        (ExportScope::Whole, opts.whole_filename)
    };
    let _notify = AnnounceChanges::new(&s);
    let tmp = WebExportFile::new()?;
    s.engine
        .export_epub(
            ExportRequest {
                job_id: new_local_id(),
                target_id: id,
                destination_path: tmp
                    .0
                    .to_str()
                    .ok_or_else(|| ApiError::bad("Invalid temporary path."))?
                    .to_owned(),
                scope,
                mode: ExportContentMode::Original,
                include_summary: false,
            },
            None,
        )
        .await
        .map_err(map_engine_error)?;
    let bytes = std::fs::read(&tmp.0).map_err(ApiError::internal)?;
    let mut filename = sanitize_filename(&stem);
    if !filename.to_lowercase().ends_with(".epub") {
        filename.push_str(".epub");
    }
    let ascii_name: String = filename
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ' ') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let encoded_utf8 = rfc5987_encode(&filename);
    let disposition =
        format!("attachment; filename=\"{ascii_name}\"; filename*=UTF-8''{encoded_utf8}");
    let disposition = HeaderValue::from_str(&disposition)
        .unwrap_or_else(|_| HeaderValue::from_static("attachment; filename=\"export.epub\""));
    Ok((
        [
            (header::CONTENT_TYPE, HeaderValue::from_static(EPUB_MIME)),
            (header::CONTENT_DISPOSITION, disposition),
            (
                header::X_CONTENT_TYPE_OPTIONS,
                HeaderValue::from_static("nosniff"),
            ),
            (header::CACHE_CONTROL, HeaderValue::from_static("no-store")),
        ],
        bytes,
    )
        .into_response())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ProgressRequest {
    content_hash: Option<String>,
    // Client-side resume hints travel with queued operations. The engine
    // derives the authoritative position and clock from its own document.
    #[serde(rename = "client_timestamp")]
    _client_timestamp: Option<i64>,
    #[serde(rename = "progression")]
    _progression: Option<f64>,
    block_id: Option<String>,
    #[serde(default)]
    offset: u32,
    #[serde(default)]
    at_end: bool,
    page: Option<u32>,
    page_count: Option<u32>,
    #[serde(default)]
    force: bool,
}

#[derive(Serialize)]
struct ProgressResponse {
    reading_state: eddy_model::ReadingState,
    progress: f64,
    finished: bool,
    read: bool,
}

async fn record_progress(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
    Json(req): Json<ProgressRequest>,
) -> Result<Json<ProgressResponse>, ApiError> {
    let before = s.engine.server_cursor().unwrap_or(0);
    if let (Some(page), Some(page_count)) = (req.page, req.page_count) {
        let row = s
            .engine
            .item(&id)
            .map_err(map_engine_error)?
            .ok_or_else(not_found)?;
        if req.content_hash.is_none() || req.content_hash == row.item.current_version {
            s.engine
                .record_page_progress(&id, page, page_count, req.force)
                .map_err(map_engine_error)?;
        }
    } else if let Some(block_id) = req.block_id.as_deref() {
        s.engine
            .record_progress_for_version(
                &id,
                req.content_hash.as_deref(),
                block_id,
                req.offset,
                req.at_end,
                req.force,
            )
            .map_err(map_engine_error)?;
    } else {
        return Err(ApiError::bad("Provide block_id or page/page_count."));
    }
    if s.engine.server_cursor().unwrap_or(0) > before {
        s.announce();
    }
    let row = s
        .engine
        .item(&id)
        .map_err(map_engine_error)?
        .ok_or_else(not_found)?;
    Ok(Json(ProgressResponse {
        reading_state: row.item.reading_state,
        progress: row.item.progress,
        finished: row.item.finished,
        read: row.item.read,
    }))
}

#[derive(Deserialize)]
struct UrlQuery {
    u: String,
    #[serde(default)]
    r: Option<String>,
}

async fn image(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Query(q): Query<UrlQuery>,
) -> Result<Response, ApiError> {
    let (bytes, mime) = s
        .engine
        .image(&q.u, q.r.as_deref())
        .await
        .map_err(map_engine_error)?;
    let content_type = HeaderValue::from_str(&mime)
        .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream"));
    Ok((
        [
            (header::CONTENT_TYPE, content_type),
            (
                header::CACHE_CONTROL,
                HeaderValue::from_static("private, max-age=86400"),
            ),
            (
                header::X_CONTENT_TYPE_OPTIONS,
                HeaderValue::from_static("nosniff"),
            ),
            (
                header::CONTENT_SECURITY_POLICY,
                HeaderValue::from_static(MEDIA_CSP),
            ),
        ],
        bytes,
    )
        .into_response())
}

async fn feed_icon(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
) -> Result<Response, ApiError> {
    let Some((bytes, mime)) = s.engine.feed_icon(&id).await.map_err(map_engine_error)? else {
        return Err(not_found());
    };
    let content_type = HeaderValue::from_str(&mime)
        .unwrap_or_else(|_| HeaderValue::from_static("application/octet-stream"));
    Ok((
        [
            (header::CONTENT_TYPE, content_type),
            (
                header::CACHE_CONTROL,
                HeaderValue::from_static("private, max-age=86400"),
            ),
            (
                header::X_CONTENT_TYPE_OPTIONS,
                HeaderValue::from_static("nosniff"),
            ),
            (
                header::CONTENT_SECURITY_POLICY,
                HeaderValue::from_static(MEDIA_CSP),
            ),
        ],
        bytes,
    )
        .into_response())
}

async fn item_file(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Path(id): Path<String>,
) -> Result<Response, ApiError> {
    let row = s
        .engine
        .item(&id)
        .map_err(map_engine_error)?
        .ok_or_else(not_found)?;
    let hash = row.item.current_version.as_deref().ok_or_else(not_found)?;
    let version = s
        .store
        .content_version(hash)
        .map_err(ApiError::internal)?
        .ok_or_else(not_found)?;
    // Only PDF files are streamed inline; raw scraped HTML must never render
    // on the server's origin.
    if version.raw_mime != PDF_MIME {
        return Err(not_found());
    }
    let bytes = s
        .store
        .get_blob(&version.raw_blob)
        .map_err(ApiError::internal)?
        .ok_or_else(not_found)?;
    let mut filename = sanitize_filename(&row.item.title);
    if !filename.to_lowercase().ends_with(".pdf") {
        filename.push_str(".pdf");
    }
    let ascii_name: String = filename
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || matches!(c, '.' | '-' | '_' | ' ') {
                c
            } else {
                '_'
            }
        })
        .collect();
    let disposition = format!("inline; filename=\"{ascii_name}\"");
    let disposition = HeaderValue::from_str(&disposition)
        .unwrap_or_else(|_| HeaderValue::from_static("inline; filename=\"document.pdf\""));
    Ok((
        [
            (header::CONTENT_TYPE, HeaderValue::from_static(PDF_MIME)),
            (header::CONTENT_DISPOSITION, disposition),
            (
                header::X_FRAME_OPTIONS,
                HeaderValue::from_static("SAMEORIGIN"),
            ),
            (
                header::X_CONTENT_TYPE_OPTIONS,
                HeaderValue::from_static("nosniff"),
            ),
            (
                header::CACHE_CONTROL,
                HeaderValue::from_static("private, max-age=3600"),
            ),
        ],
        bytes,
    )
        .into_response())
}

#[derive(Serialize)]
struct LinkResponse {
    item_id: Option<String>,
}

async fn resolve_link(
    State(s): State<Arc<AppState>>,
    _d: WebDevice,
    Query(q): Query<UrlQuery>,
) -> Result<Json<LinkResponse>, ApiError> {
    let item_id = s.engine.item_for_link(&q.u).map_err(map_engine_error)?;
    Ok(Json(LinkResponse { item_id }))
}

fn same_origin_ws(headers: &HeaderMap) -> bool {
    let Some(origin) = headers.get(header::ORIGIN).and_then(|v| v.to_str().ok()) else {
        return true;
    };
    let Some(host) = headers.get(header::HOST).and_then(|v| v.to_str().ok()) else {
        return false;
    };
    let Ok(parsed) = url::Url::parse(origin) else {
        return false;
    };
    let Some(origin_host) = parsed.host_str() else {
        return false;
    };
    let origin_authority = match parsed.port() {
        Some(port) => format!("{origin_host}:{port}"),
        None => origin_host.to_string(),
    };
    origin_authority.eq_ignore_ascii_case(host)
}

async fn ws(
    State(s): State<Arc<AppState>>,
    d: WebDevice,
    headers: HeaderMap,
    upgrade: WebSocketUpgrade,
) -> Result<Response, ApiError> {
    if !same_origin_ws(&headers) {
        return Err(ApiError(
            StatusCode::FORBIDDEN,
            "Cross-origin WebSocket connections are not allowed.".into(),
        ));
    }
    Ok(upgrade.on_upgrade(move |socket| crate::live(socket, s, d.device_id)))
}
