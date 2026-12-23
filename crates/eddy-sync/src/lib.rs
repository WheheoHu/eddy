//! Sync protocol between Eddy clients and `eddy-server`: request and
//! response types shared by both sides, and the client used by the engine.
//!
//! Everything that changes is an op. Clients push their local ops and pull
//! the server's op log after a cursor (the server's op sequence number);
//! merges are per-field last-writer-wins by HLC on both sides. Content blobs
//! travel separately, on demand.

use std::time::Duration;

use eddy_model::Op;
use futures::StreamExt;
use serde::{Deserialize, Serialize};

/// Version of the wire protocol this build speaks. Raise it whenever an
/// older peer would misread the exchange: a new entity or field, or a field
/// whose meaning changes. See docs/adr/0009.
///
/// 3: a source's `deleted` takes the source's articles out of the lists
/// too. A peer on 2 still syncs, and goes on listing them.
///
/// 4: device AI providers and coordinated upgrades.
/// 5: explicit three-state reading, including reset and completion.
pub const PROTOCOL_VERSION: u32 = 5;

/// Oldest protocol this build still talks to, as a server (clients below it
/// get 426) and as a client (servers below it are refused).
pub const MIN_PROTOCOL: u32 = 5;

/// Request header carrying the client's protocol version.
pub const PROTOCOL_HEADER: &str = "x-eddy-protocol";

/// Largest content blob a server accepts (imported books and PDFs).
pub const MAX_BLOB_BYTES: usize = 256 * 1024 * 1024;

/// Blob transfers can be large; other requests keep the client's timeout.
const BLOB_TIMEOUT: Duration = Duration::from_secs(15 * 60);

/// An unreachable server should be noticed quickly: the app keeps working
/// offline and retries later.
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);

/// Search falls back to the local index, so it does not wait long.
const SEARCH_TIMEOUT: Duration = Duration::from_secs(8);

/// The live channel pings this often and gives up after three silent
/// intervals, so a dead connection is replaced instead of sitting open.
const LIVE_PING: Duration = Duration::from_secs(25);

#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    #[error("{0}")]
    Config(String),
    #[error("服务端拒绝了这台设备，请重新配对。")]
    Unauthorized,
    #[error("服务端返回 HTTP {0}：{1}")]
    Http(u16, String),
    #[error("连接服务端失败：{0}")]
    Network(String),
    /// The two sides speak incompatible protocol versions.
    #[error("{0}")]
    Upgrade(String),
    #[error("服务端返回的数据格式不正确：{0}")]
    Format(String),
}

pub type Result<T> = std::result::Result<T, SyncError>;

/// `POST /v1/subscriptions`: a feed for the server to subscribe to.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AddFeedRequest {
    /// The feed's address, or a page that names its feed.
    pub url: String,
    /// The folder to file it in; made if there is none by that name.
    #[serde(default)]
    pub folder: Option<String>,
}

/// The subscription made. The source itself reaches devices as an op, like
/// every other.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AddFeedResponse {
    pub source_id: String,
    pub title: String,
    #[serde(default)]
    pub folder: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AccountInfo {
    pub base_url: String,
    pub username: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ServerInfo {
    pub protocol: u32,
    pub server_id: String,
    pub account: Option<AccountInfo>,
    pub cursor: i64,
    #[serde(default)]
    pub video_capable: bool,
    /// Oldest client protocol the server accepts.
    #[serde(default = "first_protocol")]
    pub min_protocol: u32,
    /// The server's software version, for display.
    #[serde(default)]
    pub version: String,
    /// Document model schema version (`eddy_doc::SCHEMA_VERSION`) the server
    /// produces. `None` on older servers that predate this field.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub doc_schema: Option<u32>,
}

fn first_protocol() -> u32 {
    1
}

impl ServerInfo {
    /// Whether this build can sync with the server that sent this.
    pub fn check_protocol(&self) -> Result<()> {
        if self.min_protocol > PROTOCOL_VERSION {
            return Err(SyncError::Upgrade(
                "服务端比这个版本的 Eddy 新，请先更新 Eddy 再同步。".into(),
            ));
        }
        if self.protocol < MIN_PROTOCOL {
            return Err(SyncError::Upgrade(
                "服务端版本太旧，请先更新 eddy-server 再同步。".into(),
            ));
        }
        Ok(())
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct CreateVideoJobRequest {
    pub source: String,
    #[serde(default)]
    pub pipeline: Option<String>,
    #[serde(default)]
    pub transcript_policy: Option<String>,
    #[serde(default)]
    pub target_language: Option<String>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RetryVideoJobRequest {
    /// `"resume"`, `"write_chapters"`, `"plan_visuals"`, or `"full"`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from_stage: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteVideoJob {
    pub id: String,
    pub source: String,
    pub title: String,
    pub pipeline: String,
    pub transcript_policy: String,
    pub target_language: String,
    pub phase: String,
    pub status: String,
    pub completed_chapters: u32,
    pub total_chapters: u32,
    pub detail: String,
    pub error: Option<String>,
    pub result_series_id: Option<String>,
    pub result_item_id: Option<String>,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default)]
    pub can_rewrite_chapters: bool,
    #[serde(default)]
    pub can_replan_visuals: bool,
    #[serde(default)]
    pub cache_bytes: u64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteVideoToolchain {
    pub ffmpeg_path: Option<String>,
    pub ffprobe_path: Option<String>,
    pub yt_dlp_path: Option<String>,
    pub ffmpeg_version: Option<String>,
    pub yt_dlp_version: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteVideoStageStatus {
    pub protocol: String,
    pub url: String,
    pub model: String,
    pub key_mask: Option<String>,
    pub key_source: String,
    pub configured: bool,
    pub inherited_from_stage2: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteVideoStatus {
    pub capable: bool,
    pub has_asr: bool,
    pub toolchain: RemoteVideoToolchain,
    pub target_language: String,
    pub pipeline: String,
    pub transcript_policy: String,
    pub chapter_concurrency: u32,
    pub stage1: RemoteVideoStageStatus,
    pub vlm: RemoteVideoStageStatus,
    pub stage2: RemoteVideoStageStatus,
    pub asr: RemoteVideoStageStatus,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct TestVideoStageRequest {
    pub role: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct TestVideoStageResponse {
    pub latency_ms: u64,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ProbeVideoRequest {
    pub source: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RemoteVideoProbe {
    pub video_id: String,
    pub source_url: Option<String>,
    pub title: String,
    pub author: Option<String>,
    pub duration_ms: u64,
    pub chapters_count: u32,
    pub manual_sub_langs: Vec<String>,
    pub auto_sub_langs: Vec<String>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PairRequest {
    pub code: String,
    pub device_id: String,
    pub device_name: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PairResponse {
    pub token: String,
    pub info: ServerInfo,
}

#[derive(Clone, Serialize, Deserialize)]
pub struct AccountRequest {
    pub base_url: String,
    pub username: String,
    pub password: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PushRequest {
    pub ops: Vec<Op>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PushResponse {
    pub applied: u32,
    pub cursor: i64,
    /// Ops the server will never accept; the rest of the batch went through.
    #[serde(default)]
    pub rejected: Vec<RejectedOp>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RejectedOp {
    pub op_id: String,
    pub reason: String,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct PullResponse {
    pub ops: Vec<Op>,
    pub cursor: i64,
    pub more: bool,
    /// The newest change the server has, for showing how far a pull has to
    /// go. Older servers do not send it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub head: Option<i64>,
    /// Live (compacted) ops remaining after `cursor`. Older servers do not send it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub remaining: Option<i64>,
}

/// A push as the server reads it: ops it cannot parse (from a newer client)
/// are refused one by one instead of failing the whole request.
#[derive(Clone, Debug, Deserialize)]
pub struct RawPushRequest {
    pub ops: Vec<serde_json::Value>,
}

/// A pulled page as the client reads it. Ops this version cannot parse (an
/// entity added by a newer server) are counted in `skipped`, not fatal.
#[derive(Clone, Debug)]
pub struct PulledPage {
    pub ops: Vec<Op>,
    pub cursor: i64,
    pub more: bool,
    pub skipped: u32,
    /// The newest change the server has, when it says.
    pub head: Option<i64>,
    /// Live ops remaining after `cursor`, when the server reports it.
    pub remaining: Option<i64>,
}

#[derive(Deserialize)]
struct RawPullResponse {
    ops: Vec<serde_json::Value>,
    cursor: i64,
    more: bool,
    #[serde(default)]
    head: Option<i64>,
    #[serde(default)]
    remaining: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct ConfigEntry {
    pub key: String,
    pub value: String,
    pub updated_at: i64,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct SearchHit {
    pub item_id: String,
    pub snippet: String,
    pub highlights: Vec<(u32, u32)>,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ErrorBody {
    pub error: String,
}

/// Normalizes a server address: scheme and host required, no credentials,
/// queries or fragments; trailing slash removed.
pub fn normalize_server_url(input: &str) -> Result<String> {
    let url = url::Url::parse(input.trim()).map_err(|_| {
        SyncError::Config("请输入完整的服务端地址，例如 http://127.0.0.1:8787。".into())
    })?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
        return Err(SyncError::Config(
            "服务端地址需要以 http:// 或 https:// 开头。".into(),
        ));
    }
    if !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(SyncError::Config(
            "服务端地址里不能包含账号、参数或锚点。".into(),
        ));
    }
    Ok(url.to_string().trim_end_matches('/').to_string())
}

/// Paired readers can execute only an existing, matching library version.
/// No text, model URL or credentials ever travel in the request.
#[derive(Clone, Debug, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
pub enum AiAction {
    Probe,
    Start,
    Poll,
    Stop,
    Claim,
    Release,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AiRequest {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub completed: Vec<String>,
    pub item_id: String,
    pub version: String,
    pub key: String,
    pub summary: bool,
    pub automatic: bool,
    pub force: bool,
    pub accept_change: bool,
    pub action: AiAction,
    pub job: String,
    pub revision: usize,
}

#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct AiReply {
    #[serde(default)]
    pub provider_changed: bool,
    pub matched: bool,
    pub job: String,
    pub revision: usize,
    pub ready: bool,
    pub cached: bool,
    pub limited: bool,
    pub provider: String,
    pub complete: bool,
    pub finished: bool,
    pub error: Option<String>,
    pub segments: std::collections::HashMap<String, String>,
    pub summary: Option<serde_json::Value>,
}

/// Cheap to clone: clones share one connection pool.
#[derive(Clone)]
pub struct SyncClient {
    http: reqwest::Client,
    base: String,
    token: Option<String>,
}

impl SyncClient {
    pub fn new(base_url: &str, token: Option<String>) -> Result<Self> {
        let http = reqwest::Client::builder()
            .timeout(Duration::from_secs(60))
            .connect_timeout(CONNECT_TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .map_err(|e| SyncError::Network(e.to_string()))?;
        Ok(SyncClient {
            http,
            base: normalize_server_url(base_url)?,
            token,
        })
    }

    pub fn base_url(&self) -> &str {
        &self.base
    }

    fn url(&self, path: &str) -> String {
        format!("{}/v1/{path}", self.base)
    }

    fn auth(&self, req: reqwest::RequestBuilder) -> reqwest::RequestBuilder {
        let req = req.header(PROTOCOL_HEADER, PROTOCOL_VERSION);
        match &self.token {
            Some(t) => req.bearer_auth(t),
            None => req,
        }
    }

    async fn send(&self, req: reqwest::RequestBuilder) -> Result<reqwest::Response> {
        let response = self.auth(req).send().await.map_err(|e| {
            SyncError::Network(if e.is_timeout() {
                "请求超时".into()
            } else {
                e.without_url().to_string()
            })
        })?;
        let status = response.status();
        if status == reqwest::StatusCode::UNAUTHORIZED {
            return Err(SyncError::Unauthorized);
        }
        if !status.is_success() {
            let body = response.text().await.unwrap_or_default();
            let message = serde_json::from_str::<ErrorBody>(&body)
                .map(|b| b.error)
                .unwrap_or_else(|_| body.chars().take(200).collect());
            if status == reqwest::StatusCode::UPGRADE_REQUIRED {
                return Err(SyncError::Upgrade(message));
            }
            return Err(SyncError::Http(status.as_u16(), message));
        }
        Ok(response)
    }

    async fn json<T: serde::de::DeserializeOwned>(
        &self,
        req: reqwest::RequestBuilder,
    ) -> Result<T> {
        let response = self.send(req).await?;
        response
            .json()
            .await
            .map_err(|e| SyncError::Format(e.to_string()))
    }

    pub async fn pair(&self, req: &PairRequest) -> Result<PairResponse> {
        self.json(self.http.post(self.url("pair")).json(req)).await
    }

    /// Asks the server to forget this device: its token stops working and
    /// it leaves the device list. Servers that predate this answer 404 or
    /// 405.
    pub async fn unpair(&self) -> Result<()> {
        self.send(self.http.delete(self.url("device"))).await?;
        Ok(())
    }

    pub async fn info(&self) -> Result<ServerInfo> {
        self.json(self.http.get(self.url("info"))).await
    }

    pub async fn set_account(&self, req: &AccountRequest) -> Result<ServerInfo> {
        self.json(self.http.post(self.url("account")).json(req))
            .await
    }

    pub async fn refresh(&self) -> Result<()> {
        self.send(self.http.post(self.url("refresh")))
            .await
            .map(|_| ())
    }

    pub async fn push(&self, ops: Vec<Op>) -> Result<PushResponse> {
        self.json(self.http.post(self.url("ops")).json(&PushRequest { ops }))
            .await
    }

    pub async fn pull(&self, since: i64, limit: u32) -> Result<PulledPage> {
        let raw: RawPullResponse = self
            .json(
                self.http
                    .get(self.url("ops"))
                    .query(&[("since", since.to_string()), ("limit", limit.to_string())]),
            )
            .await?;
        let total = raw.ops.len();
        let ops: Vec<Op> = raw
            .ops
            .into_iter()
            .filter_map(|op| serde_json::from_value(op).ok())
            .collect();
        Ok(PulledPage {
            skipped: (total - ops.len()) as u32,
            ops,
            cursor: raw.cursor,
            more: raw.more,
            head: raw.head,
            remaining: raw.remaining,
        })
    }

    pub async fn has_blob(&self, key: &str) -> Result<bool> {
        let response = self
            .auth(self.http.head(self.url(&format!("blobs/{key}"))))
            .send()
            .await
            .map_err(|e| SyncError::Network(e.without_url().to_string()))?;
        match response.status().as_u16() {
            200 => Ok(true),
            404 => Ok(false),
            401 => Err(SyncError::Unauthorized),
            s => Err(SyncError::Http(s, String::new())),
        }
    }

    pub async fn put_blob(&self, key: &str, bytes: Vec<u8>, mime: &str) -> Result<()> {
        self.send(
            self.http
                .put(self.url(&format!("blobs/{key}")))
                .timeout(BLOB_TIMEOUT)
                .header("content-type", mime)
                .body(bytes),
        )
        .await
        .map(|_| ())
    }

    pub async fn get_blob(&self, key: &str) -> Result<Option<(Vec<u8>, String)>> {
        match self
            .send(
                self.http
                    .get(self.url(&format!("blobs/{key}")))
                    .timeout(BLOB_TIMEOUT),
            )
            .await
        {
            Ok(response) => {
                let mime = response
                    .headers()
                    .get("content-type")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("application/octet-stream")
                    .to_string();
                let bytes = response
                    .bytes()
                    .await
                    .map_err(|e| SyncError::Network(e.to_string()))?;
                Ok(Some((bytes.to_vec(), mime)))
            }
            Err(SyncError::Http(404, _)) => Ok(None),
            Err(e) => Err(e),
        }
    }

    pub async fn config(&self) -> Result<Vec<ConfigEntry>> {
        self.json(self.http.get(self.url("config"))).await
    }

    pub async fn put_config(&self, key: &str, value: &str) -> Result<()> {
        self.send(
            self.http
                .put(self.url(&format!("config/{key}")))
                .body(value.to_string()),
        )
        .await
        .map(|_| ())
    }

    pub async fn delete_config(&self, key: &str) -> Result<()> {
        self.send(self.http.delete(self.url(&format!("config/{key}"))))
            .await
            .map(|_| ())
    }

    pub async fn search(&self, query: &str, limit: u32) -> Result<Vec<SearchHit>> {
        self.json(
            self.http
                .get(self.url("search"))
                .timeout(SEARCH_TIMEOUT)
                .query(&[("q", query.to_string()), ("limit", limit.to_string())]),
        )
        .await
    }

    /// Has the server subscribe to a feed in its FreshRSS account. The
    /// server waits for FreshRSS, which fetches the feed first, so this is
    /// given longer than other requests. A server from before this answers
    /// 404; one whose FreshRSS would not subscribe, 422 with the reason.
    pub async fn add_feed(&self, req: &AddFeedRequest) -> Result<AddFeedResponse> {
        self.json(
            self.http
                .post(self.url("subscriptions"))
                .timeout(Duration::from_secs(120))
                .json(req),
        )
        .await
    }

    /// Has the server unsubscribe from a feed in its FreshRSS account. A
    /// server from before this answers 404 or 405; one that does not have
    /// the source, 422.
    pub async fn remove_feed(&self, source_id: &str) -> Result<()> {
        self.send(
            self.http
                .delete(self.url(&format!("subscriptions/{source_id}")))
                .timeout(Duration::from_secs(120)),
        )
        .await?;
        Ok(())
    }

    pub async fn reader_ai(&self, req: &AiRequest) -> Result<AiReply> {
        let timeout = if req.action == AiAction::Probe {
            Duration::from_secs(3)
        } else {
            Duration::from_secs(15)
        };
        self.json(
            self.http
                .post(self.url("reader-ai"))
                .timeout(timeout)
                .json(req),
        )
        .await
    }

    pub async fn video_jobs(&self) -> Result<Vec<RemoteVideoJob>> {
        self.json(self.http.get(self.url("video-jobs"))).await
    }

    pub async fn create_video_job(&self, req: &CreateVideoJobRequest) -> Result<RemoteVideoJob> {
        self.json(self.http.post(self.url("video-jobs")).json(req))
            .await
    }

    pub async fn retry_video_job(
        &self,
        id: &str,
        from_stage: Option<&str>,
    ) -> Result<RemoteVideoJob> {
        let mut req = self.http.post(self.url(&format!("video-jobs/{id}/retry")));
        if let Some(stage) = from_stage {
            req = req.json(&RetryVideoJobRequest {
                from_stage: Some(stage.to_string()),
            });
        }
        self.json(req).await
    }

    pub async fn cancel_video_job(&self, id: &str) -> Result<RemoteVideoJob> {
        self.json(self.http.post(self.url(&format!("video-jobs/{id}/cancel"))))
            .await
    }

    pub async fn dismiss_video_job(&self, id: &str) -> Result<()> {
        self.send(self.http.delete(self.url(&format!("video-jobs/{id}"))))
            .await
            .map(|_| ())
    }

    pub async fn video_status(&self) -> Result<RemoteVideoStatus> {
        self.json(self.http.get(self.url("video/status"))).await
    }

    pub async fn test_video_stage(&self, role: &str) -> Result<TestVideoStageResponse> {
        self.json(
            self.http
                .post(self.url("video/test"))
                .timeout(Duration::from_secs(90))
                .json(&TestVideoStageRequest {
                    role: role.to_string(),
                }),
        )
        .await
    }

    pub async fn probe_video(&self, source: &str) -> Result<RemoteVideoProbe> {
        self.json(
            self.http
                .post(self.url("video/probe"))
                .timeout(Duration::from_secs(90))
                .json(&ProbeVideoRequest {
                    source: source.to_string(),
                }),
        )
        .await
    }

    /// Opens the live channel and calls `on_change` with the server cursor
    /// whenever new ops land (`-1` for video job events). Returns when the
    /// connection closes or goes silent.
    pub async fn listen(&self, mut on_change: impl FnMut(i64) + Send) -> Result<()> {
        use futures::SinkExt;
        use tokio_tungstenite::tungstenite::Message;
        use tokio_tungstenite::tungstenite::client::IntoClientRequest;
        let ws = self.url("ws").replacen("http", "ws", 1);
        let mut request = ws
            .into_client_request()
            .map_err(|e| SyncError::Config(e.to_string()))?;
        request
            .headers_mut()
            .insert(PROTOCOL_HEADER, PROTOCOL_VERSION.into());
        if let Some(t) = &self.token {
            request.headers_mut().insert(
                "authorization",
                format!("Bearer {t}")
                    .parse()
                    .map_err(|_| SyncError::Unauthorized)?,
            );
        }
        let connecting = tokio_tungstenite::connect_async(request);
        let (mut stream, _) = tokio::time::timeout(CONNECT_TIMEOUT * 2, connecting)
            .await
            .map_err(|_| SyncError::Network("请求超时".into()))?
            .map_err(|e| match e {
                tokio_tungstenite::tungstenite::Error::Http(r) if r.status() == 401 => {
                    SyncError::Unauthorized
                }
                tokio_tungstenite::tungstenite::Error::Http(r) if r.status() == 426 => {
                    SyncError::Upgrade("服务端要求更新 Eddy 后再同步。".into())
                }
                e => SyncError::Network(e.to_string()),
            })?;
        let mut ping = tokio::time::interval(LIVE_PING);
        ping.tick().await;
        let mut silent = 0;
        loop {
            tokio::select! {
                message = stream.next() => {
                    let Some(message) = message else { break };
                    let message = message.map_err(|e| SyncError::Network(e.to_string()))?;
                    silent = 0;
                    if let Ok(text) = message.to_text()
                        && let Ok(n) = serde_json::from_str::<serde_json::Value>(text)
                    {
                        if let Some(cursor) = n["cursor"].as_i64() {
                            on_change(cursor);
                        } else if n["video_jobs"].as_bool() == Some(true) {
                            on_change(-1);
                        }
                    }
                }
                _ = ping.tick() => {
                    silent += 1;
                    if silent > 3 {
                        return Err(SyncError::Network("连接没有响应".into()));
                    }
                    stream
                        .send(Message::Ping(Default::default()))
                        .await
                        .map_err(|e| SyncError::Network(e.to_string()))?;
                }
            }
        }
        Ok(())
    }
}
