//! eddy-server: optional sync hub for Eddy clients. It owns the FreshRSS
//! account, keeps the op log every device syncs with, stores content blobs,
//! distributes private configuration and searches the full history.

pub mod admin;
pub mod pairing;
pub mod progress;
mod reader_ai;
pub mod secrets;
pub mod web;

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::ws::{Message, WebSocket, WebSocketUpgrade};
use axum::extract::{DefaultBodyLimit, FromRequestParts, Path, Query, State};
use axum::http::request::Parts;
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post, put};
use axum::{Json, Router};
use eddy_core::{
    Engine, EngineOptions, HistoryCallback, RetryFromStage, StartVideoJobOptions, TranscriptPolicy,
    VideoJobTarget, VideoPipelineMode, record_to_remote,
};
use eddy_model::ids::sha256_hex;
use eddy_store::Store;
use eddy_sync::{
    AccountInfo, AccountRequest, ConfigEntry, CreateVideoJobRequest, ErrorBody, MIN_PROTOCOL,
    PROTOCOL_HEADER, PROTOCOL_VERSION, PairRequest, PairResponse, ProbeVideoRequest, PullResponse,
    PushResponse, RawPushRequest, RejectedOp, RemoteVideoJob, RemoteVideoProbe, RemoteVideoStatus,
    RetryVideoJobRequest, SearchHit, ServerInfo, TestVideoStageRequest, TestVideoStageResponse,
};
use serde::Deserialize;
use tokio::sync::broadcast;

pub struct ServerConfig {
    pub data_dir: PathBuf,
    pub master_key: [u8; 32],
    /// Turns on the admin page at `/admin`; without it the page does not
    /// exist.
    pub admin_password: Option<String>,
    /// External origin for pairing links. When unset, use the environment.
    pub server_url: Option<String>,
}

pub struct AppState {
    pub engine: Engine,
    pub secrets: Arc<secrets::EncryptedSecrets>,
    /// Separate handle for devices, pairing codes and config.
    pub store: Store,
    pub server_id: String,
    pub server_url: Option<String>,
    pub bind_port: u16,
    pub changes: broadcast::Sender<i64>,
    pub video_events: broadcast::Sender<()>,
    /// Wakes live connections when the server shuts down, so they close
    /// instead of holding the shutdown open.
    pub closing: tokio::sync::Notify,
    /// IDs of devices as they are revoked, so their live connections close.
    pub revoked: broadcast::Sender<String>,
    pub data_dir: PathBuf,
    pub started_at: i64,
    /// Held while a FreshRSS refresh is running; single source of truth for
    /// both `is_refreshing()` and preventing overlapping admin refreshes.
    refresh_lock: Arc<tokio::sync::Mutex<()>>,
    /// Seconds between scheduled refreshes; 0 until the poller starts.
    pub refresh_interval: std::sync::atomic::AtomicU64,
    pub admin: Option<admin::Admin>,
    pub web_auth: web::WebAuth,
    /// Where each device is in the change feed.
    pub sync_log: progress::SyncLog,
    jobs: reader_ai::Jobs,
}

impl AppState {
    pub fn open(cfg: &ServerConfig) -> Result<Arc<AppState>, String> {
        let origins = match std::env::var("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS") {
            Ok(value) => value,
            Err(std::env::VarError::NotPresent) => String::new(),
            Err(std::env::VarError::NotUnicode(_)) => {
                return Err("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS must be UTF-8".into());
            }
        };
        let server_url = match &cfg.server_url {
            Some(raw) => Some(pairing::parse_server_url(raw)?),
            None => pairing::server_url_from_env()?,
        };
        let bind_port = pairing::bind_port(&std::env::var("EDDY_BIND").unwrap_or_default());
        Self::open_inner(cfg, &origins, server_url, bind_port)
    }

    /// Use explicit media and pairing origins without inheriting the
    /// process's deployment settings (for embedded and test servers).
    pub fn open_with_media_origins(
        cfg: &ServerConfig,
        origins: &str,
    ) -> Result<Arc<AppState>, String> {
        let server_url = cfg
            .server_url
            .as_deref()
            .map(pairing::parse_server_url)
            .transpose()?;
        Self::open_inner(cfg, origins, server_url, 8080)
    }

    fn open_inner(
        cfg: &ServerConfig,
        origins: &str,
        server_url: Option<String>,
        bind_port: u16,
    ) -> Result<Arc<AppState>, String> {
        let media_egress_policy = eddy_core::MediaEgressPolicy::server_safe(origins)
            .map_err(|e| format!("EDDY_ALLOWED_PRIVATE_MEDIA_ORIGINS: {e}"))?;
        std::fs::create_dir_all(&cfg.data_dir).map_err(|e| e.to_string())?;
        let secrets = Arc::new(
            secrets::EncryptedSecrets::open(cfg.data_dir.join("secrets.json"), &cfg.master_key)
                .map_err(|e| e.to_string())?,
        );
        let platform: Arc<dyn eddy_core::Platform> = Arc::clone(&secrets) as _;
        let engine = Engine::open(
            &cfg.data_dir,
            platform,
            EngineOptions {
                default_cache_limit: u64::MAX,
                server_role: true,
                media_egress_policy,
            },
        )
        .map_err(|e| e.to_string())?;
        let store = Store::open(&cfg.data_dir).map_err(|e| e.to_string())?;
        let server_id = match store.meta_get("server_id").map_err(|e| e.to_string())? {
            Some(id) => id,
            None => {
                let id = eddy_model::ids::new_local_id();
                store
                    .meta_set("server_id", &id)
                    .map_err(|e| e.to_string())?;
                id
            }
        };
        let (changes, _) = broadcast::channel(64);
        let (video_events, _) = broadcast::channel(64);
        let (revoked, _) = broadcast::channel(16);
        Ok(Arc::new(AppState {
            jobs: Default::default(),
            engine,
            secrets,
            store,
            server_id,
            server_url,
            bind_port,
            changes,
            video_events,
            closing: tokio::sync::Notify::new(),
            revoked,
            data_dir: cfg.data_dir.clone(),
            started_at: eddy_model::now_ms(),
            refresh_lock: Arc::new(tokio::sync::Mutex::new(())),
            refresh_interval: std::sync::atomic::AtomicU64::new(0),
            admin: cfg
                .admin_password
                .as_deref()
                .filter(|p| !p.is_empty())
                .map(admin::Admin::new),
            web_auth: web::WebAuth::default(),
            sync_log: progress::SyncLog::default(),
        }))
    }

    fn info(&self) -> Result<ServerInfo, ApiError> {
        Ok(ServerInfo {
            protocol: PROTOCOL_VERSION,
            server_id: self.server_id.clone(),
            account: self.engine.server_account().map(|a| AccountInfo {
                base_url: a.base_url,
                username: a.username,
            }),
            cursor: self.engine.server_cursor().map_err(ApiError::internal)?,
            video_capable: self.engine.server_video_capable(),
            min_protocol: MIN_PROTOCOL,
            version: eddy_core::core_version(),
            doc_schema: Some(eddy_core::DOC_SCHEMA_VERSION),
        })
    }

    /// A device's name for the log; its ID when it has none.
    fn device_name(&self, id: &str) -> String {
        self.store
            .devices()
            .ok()
            .and_then(|all| all.into_iter().find(|d| d.id == id))
            .map(|d| d.name)
            .filter(|name| !name.is_empty())
            .unwrap_or_else(|| id.to_string())
    }

    fn announce(&self) {
        if let Ok(cursor) = self.engine.server_cursor() {
            let _ = self.changes.send(cursor);
        }
    }

    fn announce_video_job_event(&self) {
        self.announce();
        let _ = self.video_events.send(());
    }

    /// Whether a FreshRSS refresh is currently running.
    pub fn is_refreshing(&self) -> bool {
        self.refresh_lock.try_lock().is_err()
    }

    /// Pulls FreshRSS now; announces new ops to listening devices. Older
    /// history then keeps loading in the background, announced page by page.
    pub async fn refresh(self: &Arc<Self>) -> Result<(), String> {
        if self.engine.server_account().is_none() {
            return Ok(());
        }
        let lock = Arc::clone(&self.refresh_lock).lock_owned().await;
        self.refresh_with_lock(lock).await
    }

    /// Starts a background refresh when none is already running, holding
    /// `refresh_lock` before returning so `is_refreshing()` is true at once.
    pub(crate) fn spawn_refresh(self: &Arc<Self>) -> bool {
        if self.engine.server_account().is_none() {
            return false;
        }
        let Ok(lock) = Arc::clone(&self.refresh_lock).try_lock_owned() else {
            return false;
        };
        let state = Arc::clone(self);
        tokio::spawn(async move {
            if let Err(e) = state.refresh_with_lock(lock).await {
                tracing::warn!("refresh from the admin page failed: {e}");
            }
        });
        true
    }

    async fn refresh_with_lock(
        self: &Arc<Self>,
        lock: tokio::sync::OwnedMutexGuard<()>,
    ) -> Result<(), String> {
        if self.engine.server_account().is_none() {
            return Ok(());
        }
        let before = self.engine.server_cursor().unwrap_or(0);
        let result = self
            .engine
            .refresh()
            .await
            .map(|_| ())
            .map_err(|e| e.to_string());
        if self.engine.server_cursor().unwrap_or(0) > before {
            self.announce();
        }
        if result.is_ok() {
            self.backfill_in_background();
        }
        drop(lock);
        result
    }

    fn backfill_in_background(self: &Arc<Self>) {
        let state = self.clone();
        tokio::spawn(async move {
            let announcer = state.clone();
            let on_page: HistoryCallback = Arc::new(move |_| announcer.announce());
            // The engine logs a failed page; the next refresh resumes from it.
            let _ = state.engine.backfill_history(Some(on_page)).await;
        });
    }
}

/// Creates a one-time pairing code valid for `ttl`, stored hashed.
pub fn create_pairing_code(store: &Store, ttl: Duration) -> Result<String, String> {
    let code = secrets::new_pairing_code();
    let expires = eddy_model::now_ms() + ttl.as_millis() as i64;
    store
        .add_pairing_code(&sha256_hex(code.as_bytes()), expires)
        .map_err(|e| e.to_string())?;
    Ok(code)
}

#[derive(Debug)]
pub struct ApiError(pub(crate) StatusCode, pub(crate) String);

impl ApiError {
    pub(crate) fn internal(e: impl std::fmt::Display) -> Self {
        ApiError(StatusCode::INTERNAL_SERVER_ERROR, e.to_string())
    }

    pub(crate) fn bad(e: impl std::fmt::Display) -> Self {
        ApiError(StatusCode::BAD_REQUEST, e.to_string())
    }
}

impl IntoResponse for ApiError {
    fn into_response(self) -> Response {
        (self.0, Json(ErrorBody { error: self.1 })).into_response()
    }
}

fn request_protocol(headers: &HeaderMap) -> u32 {
    headers
        .get(PROTOCOL_HEADER)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.trim().parse().ok())
        .unwrap_or(1)
}

// Shared by the normal extractor and requests rejected before extraction.
fn native_device(state: &AppState, headers: &HeaderMap) -> Result<Option<String>, ApiError> {
    let Some(token) = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
    else {
        return Ok(None);
    };
    let id = state
        .store
        .device_by_token(&sha256_hex(token.trim().as_bytes()))
        .map_err(ApiError::internal)?;
    if let Some(id) = &id {
        state
            .store
            .confirm_device(id, false)
            .map_err(ApiError::internal)?;
        state
            .store
            .set_device_protocol(id, request_protocol(headers))
            .map_err(ApiError::internal)?;
    }
    Ok(id)
}

/// A request from a paired device (bearer token).
pub struct Device(pub String);

impl FromRequestParts<Arc<AppState>> for Device {
    type Rejection = ApiError;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &Arc<AppState>,
    ) -> Result<Self, Self::Rejection> {
        native_device(state, &parts.headers)?
            .map(Device)
            .ok_or_else(|| ApiError(StatusCode::UNAUTHORIZED, "设备令牌无效或缺失".into()))
    }
}

pub fn router(state: Arc<AppState>) -> Router {
    Router::new()
        .route("/v1/health", get(health))
        .route("/v1/pair", post(pair))
        .route("/v1/device", delete(unpair))
        .route("/v1/info", get(info))
        .route("/v1/account", post(set_account))
        .route("/v1/refresh", post(refresh))
        .route("/v1/subscriptions", post(add_feed))
        .route("/v1/subscriptions/{id}", delete(remove_feed))
        .route("/v1/ops", post(push).get(pull))
        .route(
            "/v1/blobs/{key}",
            get(get_blob)
                .head(head_blob)
                .put(put_blob)
                .layer(DefaultBodyLimit::max(eddy_sync::MAX_BLOB_BYTES)),
        )
        .route("/v1/config", get(config))
        .route("/v1/config/{key}", put(put_config).delete(delete_config))
        .route("/v1/search", get(search))
        .route("/v1/video/status", get(video_status))
        .route("/v1/video/test", post(test_video_stage))
        .route("/v1/video/probe", post(probe_video))
        .route(
            "/v1/video-jobs",
            get(list_video_jobs).post(create_video_job),
        )
        .route("/v1/video-jobs/{id}/retry", post(retry_video_job))
        .route("/v1/video-jobs/{id}/cancel", post(cancel_video_job))
        .route("/v1/video-jobs/{id}", delete(dismiss_video_job))
        .route(
            "/v1/reader-ai",
            // A resumed book may carry thousands of completed segment IDs.
            post(reader_ai::endpoint).layer(DefaultBodyLimit::max(2 * 1024 * 1024)),
        )
        .route("/v1/ws", get(ws))
        .merge(admin::routes())
        .merge(web::routes())
        .layer(DefaultBodyLimit::max(80 * 1024 * 1024))
        .layer(axum::middleware::from_fn_with_state(
            state.clone(),
            require_protocol,
        ))
        // A first sync is hundreds of megabytes of JSON, which shrinks
        // several times over; the fastest level keeps the server from
        // becoming the slow part on a quick network.
        .layer(
            tower_http::compression::CompressionLayer::new()
                .quality(tower_http::CompressionLevel::Fastest),
        )
        .with_state(state)
}

async fn health(State(s): State<Arc<AppState>>) -> Result<&'static str, ApiError> {
    if s.engine.server_healthy() {
        Ok("ok")
    } else {
        Err(ApiError(
            StatusCode::SERVICE_UNAVAILABLE,
            "database unavailable".into(),
        ))
    }
}

/// Turns away clients that speak a protocol this server no longer reads,
/// before they push or pull anything. Clients older than the header do not
/// send it and count as protocol 1.
async fn require_protocol(
    State(state): State<Arc<AppState>>,
    request: axum::extract::Request,
    next: axum::middleware::Next,
) -> Response {
    // Health checks and browser routes (web reader and admin) come from curl
    // and browsers, not from sync clients.
    let path = request.uri().path();
    if !path.starts_with("/v1/") || path == "/v1/health" {
        return next.run(request).await;
    }
    let protocol = request_protocol(request.headers());
    // Compatible authenticated routes record this in Device. Pairing and
    // early rejections bypass the extractor, but may still carry a token.
    if (protocol < MIN_PROTOCOL || path == "/v1/pair")
        && let Err(error) = native_device(&state, request.headers())
    {
        return error.into_response();
    }
    if protocol < MIN_PROTOCOL {
        return ApiError(
            StatusCode::UPGRADE_REQUIRED,
            "这个版本的 Eddy 太旧，服务端已不再支持，请先更新 Eddy 再同步。".into(),
        )
        .into_response();
    }
    next.run(request).await
}

/// Refreshes FreshRSS every `interval` in the background.
pub fn spawn_poller(state: Arc<AppState>, interval: Duration) {
    state
        .refresh_interval
        .store(interval.as_secs(), std::sync::atomic::Ordering::SeqCst);
    tokio::spawn(async move {
        // The first tick fires at once: a restarted server catches up
        // instead of waiting a full interval.
        let mut tick = tokio::time::interval(interval);
        loop {
            tick.tick().await;
            if let Err(e) = state.refresh().await {
                tracing::warn!("scheduled refresh failed: {e}");
            }
        }
    });
}

async fn pair(
    State(s): State<Arc<AppState>>,
    headers: HeaderMap,
    Json(req): Json<PairRequest>,
) -> Result<Json<PairResponse>, ApiError> {
    let code = req.code.trim().to_uppercase();
    if !s
        .store
        .consume_pairing_code(&sha256_hex(code.as_bytes()))
        .map_err(ApiError::internal)?
    {
        return Err(ApiError(
            StatusCode::UNAUTHORIZED,
            "配对码无效或已过期".into(),
        ));
    }
    let token = secrets::new_token();
    let device_id = if req.device_id.trim().is_empty() {
        eddy_model::ids::new_local_id()
    } else {
        req.device_id.clone()
    };
    let name: String = req.device_name.chars().take(80).collect();
    // A device that pairs again replaces its old token.
    let _ = s.store.remove_device(&device_id);
    s.store
        .add_device(&device_id, &name, &sha256_hex(token.as_bytes()))
        .map_err(ApiError::internal)?;
    s.store
        .set_device_protocol(&device_id, request_protocol(&headers))
        .map_err(ApiError::internal)?;
    tracing::info!("paired device {name}");
    Ok(Json(PairResponse {
        token,
        info: s.info()?,
    }))
}

async fn info(State(s): State<Arc<AppState>>, _d: Device) -> Result<Json<ServerInfo>, ApiError> {
    Ok(Json(s.info()?))
}

async fn set_account(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Json(req): Json<AccountRequest>,
) -> Result<Json<ServerInfo>, ApiError> {
    s.engine
        .configure_freshrss(&req.base_url, &req.username, &req.password)
        .await
        .map_err(ApiError::bad)?;
    Ok(Json(s.info()?))
}

/// Subscribes to a feed in the server's FreshRSS account, for a device:
/// only the server writes to FreshRSS. The new source goes out to every
/// device as an op; its articles follow from a refresh started here.
async fn add_feed(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Json(req): Json<eddy_sync::AddFeedRequest>,
) -> Result<Json<eddy_sync::AddFeedResponse>, ApiError> {
    use eddy_core::EngineError;
    let added = s
        .engine
        .add_feed(&req.url, req.folder.as_deref())
        .await
        .map_err(|e| match e {
            // The request itself: no feed there, subscribed already, no
            // account to subscribe with.
            EngineError::Invalid(_) | EngineError::NotConfigured => {
                ApiError(StatusCode::UNPROCESSABLE_ENTITY, e.to_string())
            }
            // FreshRSS out of reach or failing. Not 502: devices read that
            // as this server being offline.
            other => ApiError::internal(other),
        })?;
    s.announce();
    let state = s.clone();
    tokio::spawn(async move {
        if let Err(e) = state.refresh().await {
            tracing::warn!("refresh after adding a feed failed: {e}");
        }
    });
    Ok(Json(eddy_sync::AddFeedResponse {
        source_id: added.source_id,
        title: added.title,
        folder: added.folder,
    }))
}

/// Unsubscribes from a feed in the server's FreshRSS account, for a
/// device. The source's removal goes out to every device as an op, and its
/// articles leave their lists with it.
async fn remove_feed(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    use eddy_core::EngineError;
    s.engine.remove_feed(&id).await.map_err(|e| match e {
        // Not 404: that is what a server without this route answers.
        EngineError::NotFound | EngineError::Invalid(_) | EngineError::NotConfigured => {
            ApiError(StatusCode::UNPROCESSABLE_ENTITY, e.to_string())
        }
        other => ApiError::internal(other),
    })?;
    s.announce();
    Ok(StatusCode::NO_CONTENT)
}

async fn refresh(State(s): State<Arc<AppState>>, _d: Device) -> Result<StatusCode, ApiError> {
    s.refresh()
        .await
        .map_err(|e| ApiError(StatusCode::BAD_GATEWAY, e))?;
    Ok(StatusCode::NO_CONTENT)
}

async fn push(
    State(s): State<Arc<AppState>>,
    Device(device): Device,
    Json(req): Json<RawPushRequest>,
) -> Result<Json<PushResponse>, ApiError> {
    let sent = req.ops.len();
    let state = s.clone();
    let from = device.clone();
    let outcome = blocking(move || state.engine.server_apply_ops(&from, &req.ops)).await?;
    if outcome.applied > 0 {
        s.announce();
    }
    if sent > 0 {
        let name = s.device_name(&device);
        match outcome.rejected.len() {
            0 => tracing::info!("device {name} uploaded {sent} changes"),
            refused => tracing::warn!("device {name} uploaded {sent} changes ({refused} refused)"),
        }
    }
    Ok(Json(PushResponse {
        applied: outcome.applied,
        cursor: outcome.cursor,
        rejected: outcome
            .rejected
            .into_iter()
            .map(|(op_id, reason)| RejectedOp { op_id, reason })
            .collect(),
    }))
}

/// A device signing out or disconnecting: its token stops working and it
/// leaves the device list.
async fn unpair(
    State(s): State<Arc<AppState>>,
    Device(device): Device,
) -> Result<StatusCode, ApiError> {
    let name = s.device_name(&device);
    s.revoke_device(&device).map_err(ApiError::internal)?;
    tracing::info!("device {name} signed out");
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct PullQuery {
    #[serde(default)]
    since: i64,
    #[serde(default = "default_limit")]
    limit: u32,
}

fn default_limit() -> u32 {
    1000
}

async fn pull(
    State(s): State<Arc<AppState>>,
    Device(device): Device,
    Query(q): Query<PullQuery>,
) -> Result<Json<PullResponse>, ApiError> {
    let state = s.clone();
    let page = blocking(move || state.engine.server_ops_since(q.since, q.limit)).await?;
    s.sync_log.pulled(progress::Pulled {
        device_id: &device,
        device_name: &s.device_name(&device),
        since: q.since,
        sent: page.ops.len(),
        cursor: page.cursor,
        more: page.more,
        remaining: page.remaining,
    });
    Ok(Json(PullResponse {
        ops: page.ops,
        cursor: page.cursor,
        more: page.more,
        head: Some(page.head),
        remaining: Some(page.remaining),
    }))
}

/// Runs database and file work off the async runtime, so a large page or
/// blob for one device does not hold up the others.
async fn blocking<T, E>(work: impl FnOnce() -> Result<T, E> + Send + 'static) -> Result<T, ApiError>
where
    T: Send + 'static,
    E: std::fmt::Display + Send + 'static,
{
    tokio::task::spawn_blocking(work)
        .await
        .map_err(ApiError::internal)?
        .map_err(ApiError::internal)
}

async fn get_blob(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(key): Path<String>,
) -> Result<Response, ApiError> {
    let state = s.clone();
    let blob = tokio::task::spawn_blocking(move || state.engine.server_blob(&key))
        .await
        .map_err(ApiError::internal)?
        .map_err(ApiError::bad)?;
    match blob {
        Some((bytes, mime)) => Ok(([(header::CONTENT_TYPE, mime)], bytes).into_response()),
        None => Err(ApiError(StatusCode::NOT_FOUND, "没有这个内容".into())),
    }
}

async fn head_blob(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(key): Path<String>,
) -> Result<StatusCode, ApiError> {
    Ok(if s.engine.server_has_blob(&key).map_err(ApiError::bad)? {
        StatusCode::OK
    } else {
        StatusCode::NOT_FOUND
    })
}

async fn put_blob(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(key): Path<String>,
    headers: HeaderMap,
    body: axum::body::Bytes,
) -> Result<StatusCode, ApiError> {
    let mime = headers
        .get(header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .unwrap_or("application/octet-stream")
        .to_string();
    let state = s.clone();
    tokio::task::spawn_blocking(move || state.engine.server_put_blob(&key, &body, &mime))
        .await
        .map_err(ApiError::internal)?
        .map_err(ApiError::bad)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn config(
    State(s): State<Arc<AppState>>,
    _d: Device,
) -> Result<Json<Vec<ConfigEntry>>, ApiError> {
    let entries = s.store.config_entries().map_err(ApiError::internal)?;
    Ok(Json(
        entries
            .into_iter()
            .map(|(key, value, updated_at)| ConfigEntry {
                key,
                value,
                updated_at,
            })
            .collect(),
    ))
}

fn valid_config_key(key: &str) -> bool {
    key.len() <= 160
        && key.split_once(':').is_some_and(|(ns, name)| {
            ns == "rulepack"
                && !name.is_empty()
                && name
                    .chars()
                    .all(|c| c.is_alphanumeric() || matches!(c, '-' | '_' | '.'))
        })
}

async fn put_config(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(key): Path<String>,
    body: String,
) -> Result<StatusCode, ApiError> {
    if !valid_config_key(&key) {
        return Err(ApiError::bad("不支持的配置项"));
    }
    s.store
        .config_set(&key, &body)
        .map_err(ApiError::internal)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn delete_config(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(key): Path<String>,
) -> Result<StatusCode, ApiError> {
    s.store.config_delete(&key).map_err(ApiError::internal)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct SearchQuery {
    q: String,
    #[serde(default = "default_search_limit")]
    limit: u32,
}

fn default_search_limit() -> u32 {
    50
}

async fn search(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Query(q): Query<SearchQuery>,
) -> Result<Json<Vec<SearchHit>>, ApiError> {
    let hits = s
        .engine
        .search(&q.q, q.limit.min(200))
        .map_err(ApiError::internal)?;
    Ok(Json(
        hits.into_iter()
            .map(|h| SearchHit {
                item_id: h.item.item.id,
                snippet: h.snippet,
                highlights: h.highlights,
            })
            .collect(),
    ))
}

async fn ws(
    State(s): State<Arc<AppState>>,
    Device(device): Device,
    upgrade: WebSocketUpgrade,
) -> Response {
    upgrade.on_upgrade(move |socket| live(socket, s, device))
}

async fn video_status(
    State(s): State<Arc<AppState>>,
    _d: Device,
) -> Result<Json<RemoteVideoStatus>, ApiError> {
    let state = s.clone();
    let status = blocking(move || state.engine.server_video_remote_status()).await?;
    Ok(Json(status))
}

async fn test_video_stage(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Json(req): Json<TestVideoStageRequest>,
) -> Result<Json<TestVideoStageResponse>, ApiError> {
    let role = eddy_core::VideoStageRole::parse_opt(&req.role).ok_or_else(|| {
        ApiError::bad("Unknown video stage role (expected stage1, vlm, stage2, or asr).")
    })?;
    let latency_ms = s
        .engine
        .server_test_video_stage(role, None)
        .await
        .map_err(ApiError::bad)?;
    Ok(Json(TestVideoStageResponse { latency_ms }))
}

async fn probe_video(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Json(req): Json<ProbeVideoRequest>,
) -> Result<Json<RemoteVideoProbe>, ApiError> {
    let probe = s
        .engine
        .server_probe_video(&req.source)
        .await
        .map_err(ApiError::bad)?;
    Ok(Json(RemoteVideoProbe {
        video_id: probe.video_id,
        source_url: probe.source_url,
        title: probe.title,
        author: probe.author,
        duration_ms: probe.duration_ms,
        chapters_count: probe.chapters.len() as u32,
        manual_sub_langs: probe.manual_sub_langs,
        auto_sub_langs: probe.auto_sub_langs,
    }))
}

async fn list_video_jobs(
    State(s): State<Arc<AppState>>,
    _d: Device,
) -> Result<Json<Vec<RemoteVideoJob>>, ApiError> {
    Ok(Json(s.video_jobs()?))
}

async fn create_video_job(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Json(req): Json<CreateVideoJobRequest>,
) -> Result<Json<RemoteVideoJob>, ApiError> {
    Ok(Json(s.create_video_job(req)?))
}

async fn retry_video_job(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(id): Path<String>,
    body: axum::body::Bytes,
) -> Result<Json<RemoteVideoJob>, ApiError> {
    let stage = parse_retry_stage_body(&body)?;
    Ok(Json(s.retry_video_job(&id, stage)?))
}

pub(crate) fn parse_retry_stage_body(body: &[u8]) -> Result<RetryFromStage, ApiError> {
    if body.iter().all(|b| b.is_ascii_whitespace()) {
        return Ok(RetryFromStage::Resume);
    }
    let req: RetryVideoJobRequest = serde_json::from_slice(body)
        .map_err(|e| ApiError::bad(format!("Invalid retry payload: {e}")))?;
    Ok(req
        .from_stage
        .as_deref()
        .map(RetryFromStage::parse)
        .unwrap_or(RetryFromStage::Resume))
}

async fn cancel_video_job(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(id): Path<String>,
) -> Result<Json<RemoteVideoJob>, ApiError> {
    Ok(Json(s.cancel_video_job(&id)?))
}

async fn dismiss_video_job(
    State(s): State<Arc<AppState>>,
    _d: Device,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    s.dismiss_video_job(&id)?;
    Ok(StatusCode::NO_CONTENT)
}

/// Video jobs, as devices and the admin page both drive them.
impl AppState {
    pub(crate) fn video_jobs(&self) -> Result<Vec<RemoteVideoJob>, ApiError> {
        let jobs_dir = self.engine.video_jobs_dir();
        let jobs = self
            .engine
            .local_video_job_records(50)
            .map_err(ApiError::internal)?;
        Ok(jobs
            .into_iter()
            .map(|r| record_to_remote(r, &jobs_dir))
            .collect())
    }

    fn video_job(&self, id: &str) -> Result<RemoteVideoJob, ApiError> {
        let jobs_dir = self.engine.video_jobs_dir();
        self.engine
            .local_video_job_record(id)
            .map_err(ApiError::internal)?
            .map(|r| record_to_remote(r, &jobs_dir))
            .ok_or_else(|| ApiError(StatusCode::NOT_FOUND, "Job not found".into()))
    }

    fn video_notifier(self: &Arc<Self>) -> Arc<dyn Fn() + Send + Sync> {
        let state = self.clone();
        Arc::new(move || state.announce_video_job_event())
    }

    pub(crate) fn create_video_job(
        self: &Arc<Self>,
        req: CreateVideoJobRequest,
    ) -> Result<RemoteVideoJob, ApiError> {
        let src = req.source.trim();
        if !(src.starts_with("https://") || src.starts_with("http://")) {
            return Err(ApiError::bad(
                "Server video jobs only accept http:// or https:// URLs.",
            ));
        }
        let pipeline = match req.pipeline.as_deref() {
            Some("gemini_two_stage") => Some(VideoPipelineMode::GeminiTwoStage),
            Some("local_frames_two_stage") => Some(VideoPipelineMode::LocalFramesTwoStage),
            Some("auto") => Some(VideoPipelineMode::Auto),
            _ => None,
        };
        let policy = match req.transcript_policy.as_deref() {
            Some("prefer_manual_subtitles") => Some(TranscriptPolicy::PreferManualSubtitles),
            Some("always_asr") => Some(TranscriptPolicy::AlwaysAsr),
            Some("prefer_any_subtitles") => Some(TranscriptPolicy::PreferAnySubtitles),
            _ => None,
        };
        let created = self
            .engine
            .enqueue_local_video_job(
                StartVideoJobOptions {
                    source: src.to_string(),
                    target: VideoJobTarget::Local,
                    pipeline,
                    transcript_policy: policy,
                    target_language: req.target_language,
                    cookies_from_browser: None,
                },
                Some(self.video_notifier()),
            )
            .map_err(ApiError::bad)?;
        self.announce_video_job_event();
        self.video_job(&created.id)
    }

    pub(crate) fn retry_video_job(
        self: &Arc<Self>,
        id: &str,
        from_stage: RetryFromStage,
    ) -> Result<RemoteVideoJob, ApiError> {
        self.engine
            .retry_local_video_job(id, from_stage, Some(self.video_notifier()))
            .map_err(ApiError::bad)?;
        self.announce_video_job_event();
        self.video_job(id)
    }

    pub(crate) fn cancel_video_job(&self, id: &str) -> Result<RemoteVideoJob, ApiError> {
        self.engine
            .cancel_local_video_job(id)
            .map_err(ApiError::bad)?;
        self.announce_video_job_event();
        self.video_job(id)
    }

    pub(crate) fn dismiss_video_job(&self, id: &str) -> Result<(), ApiError> {
        self.engine
            .dismiss_local_video_job(id)
            .map_err(ApiError::internal)?;
        self.announce_video_job_event();
        Ok(())
    }

    /// Revokes a device: its token stops working and its live connection
    /// closes.
    pub fn revoke_device(&self, id: &str) -> Result<(), String> {
        self.store.remove_device(id).map_err(|e| e.to_string())?;
        self.sync_log.forget(id);
        let _ = self.revoked.send(id.to_string());
        Ok(())
    }
}

pub const REVOCATION_EPOCH: &str = "server.revocation_epoch";

pub(crate) async fn live(socket: WebSocket, s: Arc<AppState>, device: String) {
    let mut gone = s.revoked.subscribe();
    let paired = || {
        s.store
            .devices()
            .is_ok_and(|devices| devices.iter().any(|d| d.id == device))
    };
    let Ok(mut epoch) = s.store.meta_get(REVOCATION_EPOCH) else {
        return;
    };
    // Subscribe first, then close the gap between authentication and upgrade.
    if !paired() {
        return;
    }
    // Race the entire socket loop, including blocked sends, against revocation.
    let revoked = async {
        let mut poll = tokio::time::interval(Duration::from_millis(100));
        poll.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        let mut checked = tokio::time::Instant::now();
        loop {
            tokio::select! {
                event = gone.recv() => match event {
                    Ok(id) if id == device => break,
                    Ok(_) => continue,
                    Err(broadcast::error::RecvError::Lagged(_)) => {}
                    Err(_) => break,
                },
                _ = poll.tick() => {
                    let Ok(next) = s.store.meta_get(REVOCATION_EPOCH) else { break };
                    // Also detect direct deletion or a CLI exit before writing the epoch.
                    if next == epoch && checked.elapsed() < Duration::from_millis(500) {
                        continue;
                    }
                    epoch = next;
                }
            }
            if !paired() {
                break;
            }
            checked = tokio::time::Instant::now();
        }
    };
    tokio::select! {
        _ = revoked => {},
        _ = s.closing.notified() => {},
        _ = stream_changes(socket, &s) => {},
    }
}

async fn stream_changes(mut socket: WebSocket, s: &AppState) {
    let mut rx = s.changes.subscribe();
    let mut vrx = s.video_events.subscribe();
    if let Ok(cursor) = s.engine.server_cursor()
        && socket
            .send(Message::Text(
                serde_json::json!({ "cursor": cursor }).to_string().into(),
            ))
            .await
            .is_err()
    {
        return;
    }
    loop {
        tokio::select! {
            change = rx.recv() => match change {
                Ok(cursor) => {
                    if socket.send(Message::Text(serde_json::json!({ "cursor": cursor }).to_string().into())).await.is_err() {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(_) => break,
            },
            v_ev = vrx.recv() => match v_ev {
                Ok(()) => {
                    if socket.send(Message::Text(serde_json::json!({ "video_jobs": true }).to_string().into())).await.is_err() {
                        break;
                    }
                }
                Err(broadcast::error::RecvError::Lagged(_)) => continue,
                Err(_) => break,
            },
            incoming = socket.recv() => match incoming {
                Some(Ok(Message::Close(_))) | None | Some(Err(_)) => break,
                _ => {}
            },
        }
    }
}
