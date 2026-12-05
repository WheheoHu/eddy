use serde::{Deserialize, Serialize};
use url::Url;

use crate::VideoError;
use crate::redact::{REDACTED, mask_api_key};
use crate::toolchain::ToolchainStatus;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProtocolKind {
    #[default]
    Auto,
    #[serde(alias = "openai")]
    OpenAi,
    Gemini,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ResolvedProtocol {
    OpenAi,
    Gemini,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VideoPipelineMode {
    #[default]
    Auto,
    GeminiTwoStage,
    LocalFramesTwoStage,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TranscriptPolicy {
    PreferManualSubtitles,
    #[default]
    PreferAnySubtitles,
    AlwaysAsr,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum VideoStageRole {
    Asr,
    Stage1,
    Vlm,
    Stage2,
}

impl ProtocolKind {
    pub fn as_str(self) -> &'static str {
        match self {
            ProtocolKind::Auto => "auto",
            ProtocolKind::OpenAi => "openai",
            ProtocolKind::Gemini => "gemini",
        }
    }

    pub fn parse_opt(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "auto" => Some(ProtocolKind::Auto),
            "openai" | "open_ai" => Some(ProtocolKind::OpenAi),
            "gemini" => Some(ProtocolKind::Gemini),
            _ => None,
        }
    }
}

impl VideoPipelineMode {
    pub fn as_str(self) -> &'static str {
        match self {
            VideoPipelineMode::Auto => "auto",
            VideoPipelineMode::GeminiTwoStage => "gemini_two_stage",
            VideoPipelineMode::LocalFramesTwoStage => "local_frames_two_stage",
        }
    }

    pub fn parse_opt(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "auto" => Some(VideoPipelineMode::Auto),
            "gemini_two_stage" | "gemini-two-stage" => Some(VideoPipelineMode::GeminiTwoStage),
            "local_frames_two_stage" | "local-frames-two-stage" | "local" => {
                Some(VideoPipelineMode::LocalFramesTwoStage)
            }
            _ => None,
        }
    }
}

impl TranscriptPolicy {
    pub fn as_str(self) -> &'static str {
        match self {
            TranscriptPolicy::PreferManualSubtitles => "prefer_manual_subtitles",
            TranscriptPolicy::PreferAnySubtitles => "prefer_any_subtitles",
            TranscriptPolicy::AlwaysAsr => "always_asr",
        }
    }

    pub fn parse_opt(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "manual" | "prefer_manual_subtitles" => Some(TranscriptPolicy::PreferManualSubtitles),
            "always_asr" | "asr" => Some(TranscriptPolicy::AlwaysAsr),
            "prefer_any_subtitles" | "any" => Some(TranscriptPolicy::PreferAnySubtitles),
            _ => None,
        }
    }
}

impl VideoStageRole {
    pub fn as_str(self) -> &'static str {
        match self {
            VideoStageRole::Asr => "asr",
            VideoStageRole::Stage1 => "stage1",
            VideoStageRole::Vlm => "vlm",
            VideoStageRole::Stage2 => "stage2",
        }
    }

    pub fn parse_opt(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "asr" => Some(VideoStageRole::Asr),
            "stage1" => Some(VideoStageRole::Stage1),
            "vlm" => Some(VideoStageRole::Vlm),
            "stage2" => Some(VideoStageRole::Stage2),
            _ => None,
        }
    }

    pub fn secret_key(self) -> &'static str {
        match self {
            VideoStageRole::Asr => "video:asr-key",
            VideoStageRole::Stage1 => "video:stage1-key",
            VideoStageRole::Vlm => "video:vlm-key",
            VideoStageRole::Stage2 => "video:stage2-key",
        }
    }
}

/// Non-secret stage endpoint configuration persisted in settings.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct StageEndpointSettings {
    pub protocol: ProtocolKind,
    pub url: String,
    pub model: String,
}

/// Non-secret Video-to-Book settings. API keys stay in the local keychain
/// (or server environment variables).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct VideoSettings {
    pub pipeline: VideoPipelineMode,
    pub transcript_policy: TranscriptPolicy,
    /// Empty inherits `AiSettings::target_language`.
    pub target_language: String,
    pub chapter_concurrency: u32,
    /// Optional custom binary path overrides.
    pub ffmpeg_path: String,
    pub yt_dlp_path: String,
    pub asr: StageEndpointSettings,
    /// Stage 1A: Gemini Native Video Planner (`/v1beta` full-video stream localization).
    pub stage1: StageEndpointSettings,
    /// Stage 1B: Vision Language Model (`VLM`) for `LocalFramesTwoStage` candidate slide selection.
    pub vlm: StageEndpointSettings,
    /// Stage 2: Deep Chapter Writer.
    pub stage2: StageEndpointSettings,
}

impl Default for VideoSettings {
    fn default() -> Self {
        VideoSettings {
            pipeline: VideoPipelineMode::Auto,
            transcript_policy: TranscriptPolicy::PreferAnySubtitles,
            target_language: String::new(),
            chapter_concurrency: 2,
            ffmpeg_path: String::new(),
            yt_dlp_path: String::new(),
            asr: StageEndpointSettings::default(),
            stage1: StageEndpointSettings::default(),
            vlm: StageEndpointSettings::default(),
            stage2: StageEndpointSettings::default(),
        }
    }
}

impl VideoSettings {
    pub fn concurrency(&self) -> usize {
        self.chapter_concurrency.clamp(1, 6) as usize
    }
}

/// Resolved runtime endpoint including its secret key (redacted on Debug).
#[derive(Clone)]
pub struct StageEndpoint {
    pub protocol: ProtocolKind,
    pub url: String,
    pub model: String,
    pub api_key: String,
}

impl std::fmt::Debug for StageEndpoint {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("StageEndpoint")
            .field("protocol", &self.protocol)
            .field("url", &self.url)
            .field("model", &self.model)
            .field(
                "api_key",
                &if self.api_key.is_empty() {
                    "(empty)"
                } else {
                    REDACTED
                },
            )
            .finish()
    }
}

impl StageEndpoint {
    pub fn is_configured(&self) -> bool {
        !self.url.trim().is_empty()
            && !self.model.trim().is_empty()
            && !self.api_key.trim().is_empty()
    }

    pub fn resolved_protocol(&self) -> ResolvedProtocol {
        match self.protocol {
            ProtocolKind::OpenAi => return ResolvedProtocol::OpenAi,
            ProtocolKind::Gemini => return ResolvedProtocol::Gemini,
            ProtocolKind::Auto => {}
        }
        let raw = self.url.trim();
        if let Ok(parsed) = Url::parse(raw) {
            let host = parsed.host_str().unwrap_or_default().to_ascii_lowercase();
            let path = parsed.path().trim_end_matches('/').to_ascii_lowercase();
            if path.ends_with("/openai")
                || path.contains("/v1beta/openai")
                || path.ends_with("/v1")
                || path.contains("/compatible-mode")
                || path.ends_with("/chat/completions")
                || path.ends_with("/audio/transcriptions")
            {
                return ResolvedProtocol::OpenAi;
            }
            if host.ends_with("googleapis.com")
                || path.ends_with("/v1beta")
                || path.ends_with("/v1alpha")
                || path.contains("/v1beta/")
                || path.contains("/gemini")
                || path.contains(":generatecontent")
                || path.contains(":streamgeneratecontent")
            {
                return ResolvedProtocol::Gemini;
            }
        }
        ResolvedProtocol::OpenAi
    }

    pub fn normalized_openai_base_url(&self) -> Result<String, VideoError> {
        let mut parsed = Url::parse(self.url.trim()).map_err(|_| {
            VideoError::Config("Enter a complete API URL, e.g. https://api.example.com/v1.".into())
        })?;
        if !matches!(parsed.scheme(), "https" | "http") || parsed.host_str().is_none() {
            return Err(VideoError::Config(
                "API URL must start with https:// or http://.".into(),
            ));
        }
        parsed.set_query(None);
        parsed.set_fragment(None);
        let mut path = parsed.path().trim_end_matches('/').to_string();
        for suffix in ["/chat/completions", "/audio/transcriptions"] {
            if let Some(stripped) = path.strip_suffix(suffix) {
                path = stripped.trim_end_matches('/').to_string();
            }
        }
        if path.is_empty() {
            path = "/v1".into();
        }
        parsed.set_path(&path);
        Ok(parsed.to_string().trim_end_matches('/').to_string())
    }

    pub fn normalized_gemini_base_url(&self) -> Result<String, VideoError> {
        let mut parsed = Url::parse(self.url.trim()).map_err(|_| {
            VideoError::Config(
                "Enter a complete Gemini API URL, e.g. https://generativelanguage.googleapis.com/v1beta."
                    .into(),
            )
        })?;
        if !matches!(parsed.scheme(), "https" | "http") || parsed.host_str().is_none() {
            return Err(VideoError::Config(
                "API URL must start with https:// or http://.".into(),
            ));
        }
        parsed.set_query(None);
        parsed.set_fragment(None);
        let mut path = parsed.path().trim_end_matches('/').to_string();
        if let Some((before, _)) = path.split_once("/models/") {
            path = before.trim_end_matches('/').to_string();
        } else if let Some(stripped) = path.strip_suffix("/models") {
            path = stripped.trim_end_matches('/').to_string();
        }
        if !(path.ends_with("/v1beta") || path.ends_with("/v1alpha") || path.ends_with("/v1")) {
            path = if path.is_empty() {
                "/v1beta".into()
            } else {
                format!("{path}/v1beta")
            };
        }
        parsed.set_path(&path);
        Ok(parsed.to_string().trim_end_matches('/').to_string())
    }

    pub fn gemini_generate_content_url(&self) -> Result<String, VideoError> {
        let base = self.normalized_gemini_base_url()?;
        let clean_model = self.model.trim().trim_start_matches("models/");
        if clean_model.is_empty() {
            return Err(VideoError::Config("Model ID is empty.".into()));
        }
        Ok(format!("{base}/models/{clean_model}:generateContent"))
    }

    pub fn gemini_stream_generate_content_url(&self) -> Result<String, VideoError> {
        let base = self.normalized_gemini_base_url()?;
        let clean_model = self.model.trim().trim_start_matches("models/");
        if clean_model.is_empty() {
            return Err(VideoError::Config("Model ID is empty.".into()));
        }
        Ok(format!(
            "{base}/models/{clean_model}:streamGenerateContent?alt=sse"
        ))
    }

    pub fn is_official_google_host(&self) -> bool {
        Url::parse(self.url.trim())
            .ok()
            .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()))
            .is_some_and(|h| h.ends_with("googleapis.com"))
    }
}

/// Complete runtime configuration passed into `run_video_pipeline`.
#[derive(Clone, Debug)]
pub struct RuntimeVideoConfig {
    pub pipeline: VideoPipelineMode,
    pub transcript_policy: TranscriptPolicy,
    pub target_language: String,
    pub chapter_concurrency: usize,
    pub ffmpeg_path: Option<String>,
    pub yt_dlp_path: Option<String>,
    pub cookies_from_browser: Option<String>,
    pub asr: Option<StageEndpoint>,
    /// Stage 1A: Gemini Native Video Planner.
    pub stage1: StageEndpoint,
    /// Stage 1B: Vision Language Model (VLM) for `LocalFramesTwoStage`.
    pub vlm: StageEndpoint,
    /// Stage 2: Deep Chapter Writer.
    pub stage2: StageEndpoint,
}

impl RuntimeVideoConfig {
    pub fn all_secrets(&self) -> Vec<&str> {
        let mut out = Vec::new();
        if let Some(asr) = &self.asr
            && !asr.api_key.is_empty()
        {
            out.push(asr.api_key.as_str());
        }
        if !self.stage1.api_key.is_empty() {
            out.push(self.stage1.api_key.as_str());
        }
        if !self.vlm.api_key.is_empty() {
            out.push(self.vlm.api_key.as_str());
        }
        if !self.stage2.api_key.is_empty() {
            out.push(self.stage2.api_key.as_str());
        }
        out
    }

    pub fn effective_pipeline(&self) -> VideoPipelineMode {
        match self.pipeline {
            VideoPipelineMode::GeminiTwoStage => VideoPipelineMode::GeminiTwoStage,
            VideoPipelineMode::LocalFramesTwoStage => VideoPipelineMode::LocalFramesTwoStage,
            VideoPipelineMode::Auto => {
                if self.stage1.is_configured()
                    && self.stage1.resolved_protocol() == ResolvedProtocol::Gemini
                {
                    VideoPipelineMode::GeminiTwoStage
                } else {
                    VideoPipelineMode::LocalFramesTwoStage
                }
            }
        }
    }

    /// Reads server-side `EDDY_VIDEO_*` environment variables (`deploy/.env`).
    pub fn from_env() -> Option<Self> {
        let env = ServerVideoEnvSnapshot::from_process_env();
        resolve_server_video_config(
            &env,
            &ServerVideoOverrides::default(),
            &ServerVideoSecrets::default(),
        )
    }
}

/// Encrypted secret slots used on `eddy-server` for Admin Page API key overrides.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ServerVideoKeySlot {
    Default,
    Stage1,
    Vlm,
    Stage2,
    Asr,
}

impl ServerVideoKeySlot {
    pub const ALL: [Self; 5] = [
        Self::Default,
        Self::Stage1,
        Self::Vlm,
        Self::Stage2,
        Self::Asr,
    ];

    pub fn secret_key(self) -> &'static str {
        match self {
            Self::Default => "server_video:default-key",
            Self::Stage1 => "server_video:stage1-key",
            Self::Vlm => "server_video:vlm-key",
            Self::Stage2 => "server_video:stage2-key",
            Self::Asr => "server_video:asr-key",
        }
    }
}

/// Non-secret per-stage override stored in server `meta`. `None` inherits ENV.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerStageOverride {
    pub protocol: Option<ProtocolKind>,
    pub url: Option<String>,
    pub model: Option<String>,
}

impl ServerStageOverride {
    pub fn normalize(&mut self) {
        self.url = clean_opt(self.url.take());
        self.model = clean_opt(self.model.take());
    }

    pub fn is_empty(&self) -> bool {
        self.protocol.is_none() && self.url.is_none() && self.model.is_none()
    }
}

/// All non-secret server-side Video-to-Book overrides persisted in SQLite `meta`.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerVideoOverrides {
    pub target_language: Option<String>,
    pub pipeline: Option<VideoPipelineMode>,
    pub transcript_policy: Option<TranscriptPolicy>,
    pub chapter_concurrency: Option<u32>,
    pub default_url: Option<String>,
    pub stage1: ServerStageOverride,
    pub vlm: ServerStageOverride,
    pub stage2: ServerStageOverride,
    pub asr: ServerStageOverride,
}

impl ServerVideoOverrides {
    pub fn normalize(&mut self) {
        self.target_language = clean_opt(self.target_language.take());
        self.chapter_concurrency = self.chapter_concurrency.map(|c| c.clamp(1, 6));
        self.default_url = clean_opt(self.default_url.take());
        self.stage1.normalize();
        self.vlm.normalize();
        self.stage2.normalize();
        self.asr.normalize();
    }

    pub fn stage(&self, role: VideoStageRole) -> &ServerStageOverride {
        match role {
            VideoStageRole::Stage1 => &self.stage1,
            VideoStageRole::Vlm => &self.vlm,
            VideoStageRole::Stage2 => &self.stage2,
            VideoStageRole::Asr => &self.asr,
        }
    }

    pub fn stage_mut(&mut self, role: VideoStageRole) -> &mut ServerStageOverride {
        match role {
            VideoStageRole::Stage1 => &mut self.stage1,
            VideoStageRole::Vlm => &mut self.vlm,
            VideoStageRole::Stage2 => &mut self.stage2,
            VideoStageRole::Asr => &mut self.asr,
        }
    }
}

/// Server-side override API keys loaded from `EncryptedSecrets` (never serialized).
#[derive(Clone, Default)]
pub struct ServerVideoSecrets {
    pub default_key: Option<String>,
    pub stage1_key: Option<String>,
    pub vlm_key: Option<String>,
    pub stage2_key: Option<String>,
    pub asr_key: Option<String>,
}

impl std::fmt::Debug for ServerVideoSecrets {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let show = |v: &Option<String>| {
            if v.as_deref().is_some_and(|s| !s.trim().is_empty()) {
                REDACTED
            } else {
                "(none)"
            }
        };
        f.debug_struct("ServerVideoSecrets")
            .field("default_key", &show(&self.default_key))
            .field("stage1_key", &show(&self.stage1_key))
            .field("vlm_key", &show(&self.vlm_key))
            .field("stage2_key", &show(&self.stage2_key))
            .field("asr_key", &show(&self.asr_key))
            .finish()
    }
}

impl ServerVideoSecrets {
    pub fn get(&self, slot: ServerVideoKeySlot) -> Option<&str> {
        let opt = match slot {
            ServerVideoKeySlot::Default => &self.default_key,
            ServerVideoKeySlot::Stage1 => &self.stage1_key,
            ServerVideoKeySlot::Vlm => &self.vlm_key,
            ServerVideoKeySlot::Stage2 => &self.stage2_key,
            ServerVideoKeySlot::Asr => &self.asr_key,
        };
        opt.as_deref().map(str::trim).filter(|s| !s.is_empty())
    }

    pub fn set(&mut self, slot: ServerVideoKeySlot, value: Option<String>) {
        let cleaned = clean_opt(value);
        match slot {
            ServerVideoKeySlot::Default => self.default_key = cleaned,
            ServerVideoKeySlot::Stage1 => self.stage1_key = cleaned,
            ServerVideoKeySlot::Vlm => self.vlm_key = cleaned,
            ServerVideoKeySlot::Stage2 => self.stage2_key = cleaned,
            ServerVideoKeySlot::Asr => self.asr_key = cleaned,
        }
    }

    pub fn all_secrets(&self) -> Vec<&str> {
        ServerVideoKeySlot::ALL
            .into_iter()
            .filter_map(|s| self.get(s))
            .collect()
    }
}

/// How an Admin Page save or draft test changes one API key override slot.
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "action", content = "value", rename_all = "snake_case")]
pub enum KeyOverridePatch {
    /// Leave the persisted override key untouched.
    #[default]
    Keep,
    /// Save a new override key (empty clears the override and falls back to ENV).
    Set(String),
    /// Delete the override key and fall back to ENV.
    Clear,
}

/// Partial/full override update payload sent by the Admin Page (both for saving
/// and for in-memory draft stage testing).
#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct ServerVideoOverrideUpdate {
    pub overrides: ServerVideoOverrides,
    pub default_key: KeyOverridePatch,
    pub stage1_key: KeyOverridePatch,
    pub vlm_key: KeyOverridePatch,
    pub stage2_key: KeyOverridePatch,
    pub asr_key: KeyOverridePatch,
}

impl ServerVideoOverrideUpdate {
    pub fn key_patch(&self, slot: ServerVideoKeySlot) -> &KeyOverridePatch {
        match slot {
            ServerVideoKeySlot::Default => &self.default_key,
            ServerVideoKeySlot::Stage1 => &self.stage1_key,
            ServerVideoKeySlot::Vlm => &self.vlm_key,
            ServerVideoKeySlot::Stage2 => &self.stage2_key,
            ServerVideoKeySlot::Asr => &self.asr_key,
        }
    }

    pub fn apply_secrets(&self, base: &ServerVideoSecrets) -> ServerVideoSecrets {
        let mut next = base.clone();
        for slot in ServerVideoKeySlot::ALL {
            match self.key_patch(slot) {
                KeyOverridePatch::Keep => {}
                KeyOverridePatch::Clear => next.set(slot, None),
                KeyOverridePatch::Set(v) => next.set(slot, Some(v.clone())),
            }
        }
        next
    }
}

/// Snapshot of `EDDY_VIDEO_*` environment variables (injectable for tests).
#[derive(Clone, Default)]
pub struct ServerVideoEnvSnapshot {
    pub target_language: Option<String>,
    pub pipeline: Option<VideoPipelineMode>,
    pub pipeline_raw: Option<String>,
    pub transcript_policy: Option<TranscriptPolicy>,
    pub transcript_policy_raw: Option<String>,
    pub chapter_concurrency: Option<u32>,
    pub ffmpeg_path: Option<String>,
    pub yt_dlp_path: Option<String>,
    pub default_url: Option<String>,
    pub default_key: Option<String>,
    pub stage1: ServerStageEnv,
    pub vlm: ServerStageEnv,
    pub stage2: ServerStageEnv,
    pub asr: ServerStageEnv,
}

#[derive(Clone, Default)]
pub struct ServerStageEnv {
    pub protocol: Option<ProtocolKind>,
    pub url: Option<String>,
    pub model: Option<String>,
    pub key: Option<String>,
}

impl ServerVideoEnvSnapshot {
    pub fn from_process_env() -> Self {
        Self::from_lookup(|k| std::env::var(k).ok())
    }

    pub fn from_lookup(lookup: impl Fn(&str) -> Option<String>) -> Self {
        let get = |k: &str| clean_opt(lookup(k));
        let stage = |prefix: &str| ServerStageEnv {
            protocol: get(&format!("EDDY_VIDEO_{prefix}_PROTOCOL"))
                .and_then(|v| ProtocolKind::parse_opt(&v)),
            url: get(&format!("EDDY_VIDEO_{prefix}_URL")),
            model: get(&format!("EDDY_VIDEO_{prefix}_MODEL")),
            key: get(&format!("EDDY_VIDEO_{prefix}_KEY")),
        };
        let pipeline_raw = get("EDDY_VIDEO_PIPELINE");
        let pipeline = pipeline_raw
            .as_deref()
            .and_then(VideoPipelineMode::parse_opt);
        let transcript_policy_raw = get("EDDY_VIDEO_TRANSCRIPT_POLICY");
        let transcript_policy = transcript_policy_raw
            .as_deref()
            .and_then(TranscriptPolicy::parse_opt);
        let chapter_concurrency = get("EDDY_VIDEO_CHAPTER_CONCURRENCY")
            .and_then(|v| v.parse::<u32>().ok())
            .map(|c| c.clamp(1, 6));
        ServerVideoEnvSnapshot {
            target_language: get("EDDY_VIDEO_TARGET_LANGUAGE"),
            pipeline,
            pipeline_raw,
            transcript_policy,
            transcript_policy_raw,
            chapter_concurrency,
            ffmpeg_path: get("EDDY_VIDEO_FFMPEG_PATH"),
            yt_dlp_path: get("EDDY_VIDEO_YT_DLP_PATH"),
            default_url: get("EDDY_VIDEO_DEFAULT_URL"),
            default_key: get("EDDY_VIDEO_DEFAULT_KEY"),
            stage1: stage("STAGE1"),
            vlm: stage("VLM"),
            stage2: stage("STAGE2"),
            asr: stage("ASR"),
        }
    }

    pub fn stage(&self, role: VideoStageRole) -> &ServerStageEnv {
        match role {
            VideoStageRole::Stage1 => &self.stage1,
            VideoStageRole::Vlm => &self.vlm,
            VideoStageRole::Stage2 => &self.stage2,
            VideoStageRole::Asr => &self.asr,
        }
    }

    pub fn all_secrets(&self) -> Vec<&str> {
        [
            self.default_key.as_deref(),
            self.stage1.key.as_deref(),
            self.vlm.key.as_deref(),
            self.stage2.key.as_deref(),
            self.asr.key.as_deref(),
        ]
        .into_iter()
        .flatten()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .collect()
    }
}

/// Where an effective value came from (`override` > `env` > `inherited` / `default` / `unset`).
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ConfigValueSource {
    Override,
    Env,
    Inherited,
    Default,
    Unset,
}

impl ConfigValueSource {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Override => "override",
            Self::Env => "env",
            Self::Inherited => "inherited",
            Self::Default => "default",
            Self::Unset => "unset",
        }
    }
}

/// Display-safe inspection of one non-secret string field on the Admin Page.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct FieldInspection {
    pub env: Option<String>,
    pub override_value: Option<String>,
    pub effective: String,
    pub source: ConfigValueSource,
}

/// Display-safe inspection of one API key slot (masks only; never plaintext).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct KeyInspection {
    pub has_env: bool,
    pub env_mask: Option<String>,
    pub has_override: bool,
    pub override_mask: Option<String>,
    pub effective_mask: Option<String>,
    pub source: ConfigValueSource,
}

/// Display-safe inspection of one pipeline stage on the Admin Page.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct StageInspection {
    pub protocol: FieldInspection,
    pub url: FieldInspection,
    pub model: FieldInspection,
    pub key: KeyInspection,
    pub configured: bool,
    pub inherited_from_stage2: bool,
}

/// Complete display-safe server video config view (Admin Page + `/v1/video/status` basis).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct ServerVideoConfigView {
    pub capable: bool,
    pub has_asr: bool,
    pub toolchain: ToolchainStatus,
    pub target_language: FieldInspection,
    pub pipeline: FieldInspection,
    pub transcript_policy: FieldInspection,
    pub chapter_concurrency: FieldInspection,
    pub default_url: FieldInspection,
    pub default_key: KeyInspection,
    pub stage1: StageInspection,
    pub vlm: StageInspection,
    pub stage2: StageInspection,
    pub asr: StageInspection,
}

fn clean_opt(v: Option<String>) -> Option<String> {
    v.map(|s| s.trim().to_string()).filter(|s| !s.is_empty())
}

fn pick_str(
    ov: Option<&str>,
    env: Option<&str>,
    inherited: Option<&str>,
    default_val: Option<&str>,
) -> (String, ConfigValueSource) {
    if let Some(v) = ov.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Override);
    }
    if let Some(v) = env.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Env);
    }
    if let Some(v) = inherited.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Inherited);
    }
    if let Some(v) = default_val {
        return (v.to_string(), ConfigValueSource::Default);
    }
    (String::new(), ConfigValueSource::Unset)
}

fn pick_key(
    ov: Option<&str>,
    env: Option<&str>,
    inherited: Option<&str>,
) -> (String, ConfigValueSource) {
    if let Some(v) = ov.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Override);
    }
    if let Some(v) = env.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Env);
    }
    if let Some(v) = inherited.map(str::trim).filter(|s| !s.is_empty()) {
        return (v.to_string(), ConfigValueSource::Inherited);
    }
    (String::new(), ConfigValueSource::Unset)
}

fn resolve_stage_raw(
    env: &ServerStageEnv,
    ov: &ServerStageOverride,
    ov_key: Option<&str>,
    fallback_url: &str,
    fallback_key: &str,
) -> (StageEndpoint, bool) {
    let protocol = ov.protocol.or(env.protocol).unwrap_or(ProtocolKind::Auto);
    let url = ov
        .url
        .as_deref()
        .or(env.url.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(fallback_url)
        .to_string();
    let explicit_model = ov
        .model
        .as_deref()
        .or(env.model.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty());
    let model = explicit_model.unwrap_or_default().to_string();
    let api_key = ov_key
        .or(env.key.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or(fallback_key)
        .to_string();
    (
        StageEndpoint {
            protocol,
            url,
            model,
            api_key,
        },
        explicit_model.is_some(),
    )
}

/// Resolves the runtime server Video-to-Book configuration by layering persisted
/// overrides on top of `EDDY_VIDEO_*` environment variables.
pub fn resolve_server_video_config(
    env: &ServerVideoEnvSnapshot,
    overrides: &ServerVideoOverrides,
    secrets: &ServerVideoSecrets,
) -> Option<RuntimeVideoConfig> {
    let default_url = overrides
        .default_url
        .as_deref()
        .or(env.default_url.as_deref())
        .map(str::trim)
        .unwrap_or_default()
        .to_string();
    let default_key = secrets
        .get(ServerVideoKeySlot::Default)
        .or(env.default_key.as_deref())
        .map(str::trim)
        .unwrap_or_default()
        .to_string();

    let (stage2, s2_has_model) = resolve_stage_raw(
        &env.stage2,
        &overrides.stage2,
        secrets.get(ServerVideoKeySlot::Stage2),
        &default_url,
        &default_key,
    );
    if !s2_has_model || !stage2.is_configured() {
        return None;
    }

    let (stage1_raw, s1_has_model) = resolve_stage_raw(
        &env.stage1,
        &overrides.stage1,
        secrets.get(ServerVideoKeySlot::Stage1),
        &stage2.url,
        &stage2.api_key,
    );
    let stage1 = if s1_has_model && stage1_raw.is_configured() {
        stage1_raw
    } else {
        stage2.clone()
    };

    let (vlm_raw, vlm_has_model) = resolve_stage_raw(
        &env.vlm,
        &overrides.vlm,
        secrets.get(ServerVideoKeySlot::Vlm),
        &stage2.url,
        &stage2.api_key,
    );
    let vlm = if vlm_has_model && vlm_raw.is_configured() {
        vlm_raw
    } else {
        stage2.clone()
    };

    let (asr_raw, asr_has_model) = resolve_stage_raw(
        &env.asr,
        &overrides.asr,
        secrets.get(ServerVideoKeySlot::Asr),
        &default_url,
        &default_key,
    );
    let asr = (asr_has_model && asr_raw.is_configured()).then_some(asr_raw);

    let pipeline = overrides
        .pipeline
        .or(env.pipeline)
        .unwrap_or(VideoPipelineMode::Auto);
    let transcript_policy = overrides
        .transcript_policy
        .or(env.transcript_policy)
        .unwrap_or(TranscriptPolicy::PreferAnySubtitles);
    let chapter_concurrency = overrides
        .chapter_concurrency
        .or(env.chapter_concurrency)
        .unwrap_or(2)
        .clamp(1, 6) as usize;
    let target_language = overrides
        .target_language
        .as_deref()
        .or(env.target_language.as_deref())
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .unwrap_or("简体中文")
        .to_string();

    Some(RuntimeVideoConfig {
        pipeline,
        transcript_policy,
        target_language,
        chapter_concurrency,
        ffmpeg_path: env.ffmpeg_path.clone(),
        yt_dlp_path: env.yt_dlp_path.clone(),
        cookies_from_browser: None,
        asr,
        stage1,
        vlm,
        stage2,
    })
}

/// Resolves a single stage endpoint for connectivity testing, allowing testing
/// one stage even before `Stage 2` is fully configured.
pub fn resolve_server_stage_for_test(
    env: &ServerVideoEnvSnapshot,
    overrides: &ServerVideoOverrides,
    secrets: &ServerVideoSecrets,
    role: VideoStageRole,
) -> Result<StageEndpoint, VideoError> {
    let default_url = overrides
        .default_url
        .as_deref()
        .or(env.default_url.as_deref())
        .map(str::trim)
        .unwrap_or_default()
        .to_string();
    let default_key = secrets
        .get(ServerVideoKeySlot::Default)
        .or(env.default_key.as_deref())
        .map(str::trim)
        .unwrap_or_default()
        .to_string();

    let (stage2, _) = resolve_stage_raw(
        &env.stage2,
        &overrides.stage2,
        secrets.get(ServerVideoKeySlot::Stage2),
        &default_url,
        &default_key,
    );

    let ep = match role {
        VideoStageRole::Stage2 => stage2,
        VideoStageRole::Asr => {
            resolve_stage_raw(
                &env.asr,
                &overrides.asr,
                secrets.get(ServerVideoKeySlot::Asr),
                &default_url,
                &default_key,
            )
            .0
        }
        VideoStageRole::Stage1 => {
            let (raw, has_model) = resolve_stage_raw(
                &env.stage1,
                &overrides.stage1,
                secrets.get(ServerVideoKeySlot::Stage1),
                &stage2.url,
                &stage2.api_key,
            );
            if has_model {
                raw
            } else if stage2.is_configured() {
                stage2
            } else {
                raw
            }
        }
        VideoStageRole::Vlm => {
            let (raw, has_model) = resolve_stage_raw(
                &env.vlm,
                &overrides.vlm,
                secrets.get(ServerVideoKeySlot::Vlm),
                &stage2.url,
                &stage2.api_key,
            );
            if has_model {
                raw
            } else if stage2.is_configured() {
                stage2
            } else {
                raw
            }
        }
    };

    if ep.url.trim().is_empty() {
        return Err(VideoError::Config(format!(
            "{} API URL is not configured.",
            role.as_str()
        )));
    }
    if ep.model.trim().is_empty() {
        return Err(VideoError::Config(format!(
            "{} model is not configured.",
            role.as_str()
        )));
    }
    if ep.api_key.trim().is_empty() {
        return Err(VideoError::Config(format!(
            "{} API key is not configured.",
            role.as_str()
        )));
    }
    Ok(ep)
}

/// Builds the display-safe inspection view (ENV values, Override values,
/// effective values, and masked keys) for Admin Page and device status APIs.
pub fn inspect_server_video_config(
    env: &ServerVideoEnvSnapshot,
    overrides: &ServerVideoOverrides,
    secrets: &ServerVideoSecrets,
    toolchain: ToolchainStatus,
) -> ServerVideoConfigView {
    let runtime = resolve_server_video_config(env, overrides, secrets);
    let capable = runtime.is_some() && toolchain.can_process_remote_urls();
    let has_asr = runtime.as_ref().is_some_and(|c| c.asr.is_some());

    let (eff_lang, lang_src) = pick_str(
        overrides.target_language.as_deref(),
        env.target_language.as_deref(),
        None,
        Some("简体中文"),
    );
    let target_language = FieldInspection {
        env: env.target_language.clone(),
        override_value: overrides.target_language.clone(),
        effective: eff_lang,
        source: lang_src,
    };

    let (eff_pipe, pipe_src) = pick_str(
        overrides.pipeline.map(VideoPipelineMode::as_str),
        env.pipeline.map(VideoPipelineMode::as_str),
        None,
        Some(VideoPipelineMode::Auto.as_str()),
    );
    let pipeline = FieldInspection {
        env: env.pipeline.map(|v| v.as_str().to_string()),
        override_value: overrides.pipeline.map(|v| v.as_str().to_string()),
        effective: eff_pipe,
        source: pipe_src,
    };

    let (eff_pol, pol_src) = pick_str(
        overrides.transcript_policy.map(TranscriptPolicy::as_str),
        env.transcript_policy.map(TranscriptPolicy::as_str),
        None,
        Some(TranscriptPolicy::PreferAnySubtitles.as_str()),
    );
    let transcript_policy = FieldInspection {
        env: env.transcript_policy.map(|v| v.as_str().to_string()),
        override_value: overrides.transcript_policy.map(|v| v.as_str().to_string()),
        effective: eff_pol,
        source: pol_src,
    };

    let ov_conc = overrides
        .chapter_concurrency
        .map(|v| v.clamp(1, 6).to_string());
    let env_conc = env.chapter_concurrency.map(|v| v.clamp(1, 6).to_string());
    let (eff_conc, conc_src) = pick_str(ov_conc.as_deref(), env_conc.as_deref(), None, Some("2"));
    let chapter_concurrency = FieldInspection {
        env: env_conc,
        override_value: ov_conc,
        effective: eff_conc,
        source: conc_src,
    };

    let (eff_def_url, def_url_src) = pick_str(
        overrides.default_url.as_deref(),
        env.default_url.as_deref(),
        None,
        None,
    );
    let default_url = FieldInspection {
        env: env.default_url.clone(),
        override_value: overrides.default_url.clone(),
        effective: eff_def_url.clone(),
        source: def_url_src,
    };

    let ov_def_key = secrets.get(ServerVideoKeySlot::Default);
    let env_def_key = env.default_key.as_deref();
    let (eff_def_key, def_key_src) = pick_key(ov_def_key, env_def_key, None);
    let default_key = KeyInspection {
        has_env: env_def_key.is_some_and(|s| !s.trim().is_empty()),
        env_mask: env_def_key.and_then(mask_api_key),
        has_override: ov_def_key.is_some(),
        override_mask: ov_def_key.and_then(mask_api_key),
        effective_mask: mask_api_key(&eff_def_key),
        source: def_key_src,
    };

    let inspect_stage = |stage_env: &ServerStageEnv,
                         stage_ov: &ServerStageOverride,
                         stage_ov_key: Option<&str>,
                         fallback_url: &str,
                         fallback_key: &str,
                         inherit_stage2: Option<&StageEndpoint>|
     -> (StageInspection, StageEndpoint) {
        let own_has_model = stage_ov.model.is_some() || stage_env.model.is_some();
        let (own_ep, _) = resolve_stage_raw(
            stage_env,
            stage_ov,
            stage_ov_key,
            fallback_url,
            fallback_key,
        );
        let inherited_from_stage2 = inherit_stage2
            .is_some_and(|s2| s2.is_configured() && (!own_has_model || !own_ep.is_configured()));

        if let Some(s2) = inherit_stage2.filter(|_| inherited_from_stage2) {
            let proto = FieldInspection {
                env: stage_env.protocol.map(|p| p.as_str().to_string()),
                override_value: stage_ov.protocol.map(|p| p.as_str().to_string()),
                effective: s2.protocol.as_str().to_string(),
                source: ConfigValueSource::Inherited,
            };
            let url = FieldInspection {
                env: stage_env.url.clone(),
                override_value: stage_ov.url.clone(),
                effective: s2.url.clone(),
                source: ConfigValueSource::Inherited,
            };
            let model = FieldInspection {
                env: stage_env.model.clone(),
                override_value: stage_ov.model.clone(),
                effective: s2.model.clone(),
                source: ConfigValueSource::Inherited,
            };
            let key = KeyInspection {
                has_env: stage_env
                    .key
                    .as_deref()
                    .is_some_and(|s| !s.trim().is_empty()),
                env_mask: stage_env.key.as_deref().and_then(mask_api_key),
                has_override: stage_ov_key.is_some(),
                override_mask: stage_ov_key.and_then(mask_api_key),
                effective_mask: mask_api_key(&s2.api_key),
                source: ConfigValueSource::Inherited,
            };
            return (
                StageInspection {
                    protocol: proto,
                    url,
                    model,
                    key,
                    configured: true,
                    inherited_from_stage2: true,
                },
                s2.clone(),
            );
        }

        let (eff_proto, proto_src) = pick_str(
            stage_ov.protocol.map(ProtocolKind::as_str),
            stage_env.protocol.map(ProtocolKind::as_str),
            None,
            Some(ProtocolKind::Auto.as_str()),
        );
        let (eff_url, url_src) = pick_str(
            stage_ov.url.as_deref(),
            stage_env.url.as_deref(),
            Some(fallback_url),
            None,
        );
        let (eff_model, model_src) = pick_str(
            stage_ov.model.as_deref(),
            stage_env.model.as_deref(),
            None,
            None,
        );
        let (eff_key, key_src) =
            pick_key(stage_ov_key, stage_env.key.as_deref(), Some(fallback_key));
        let configured = own_ep.is_configured();
        (
            StageInspection {
                protocol: FieldInspection {
                    env: stage_env.protocol.map(|p| p.as_str().to_string()),
                    override_value: stage_ov.protocol.map(|p| p.as_str().to_string()),
                    effective: eff_proto,
                    source: proto_src,
                },
                url: FieldInspection {
                    env: stage_env.url.clone(),
                    override_value: stage_ov.url.clone(),
                    effective: eff_url,
                    source: url_src,
                },
                model: FieldInspection {
                    env: stage_env.model.clone(),
                    override_value: stage_ov.model.clone(),
                    effective: eff_model,
                    source: model_src,
                },
                key: KeyInspection {
                    has_env: stage_env
                        .key
                        .as_deref()
                        .is_some_and(|s| !s.trim().is_empty()),
                    env_mask: stage_env.key.as_deref().and_then(mask_api_key),
                    has_override: stage_ov_key.is_some(),
                    override_mask: stage_ov_key.and_then(mask_api_key),
                    effective_mask: mask_api_key(&eff_key),
                    source: key_src,
                },
                configured,
                inherited_from_stage2: false,
            },
            own_ep,
        )
    };

    let (stage2, s2_ep) = inspect_stage(
        &env.stage2,
        &overrides.stage2,
        secrets.get(ServerVideoKeySlot::Stage2),
        &eff_def_url,
        &eff_def_key,
        None,
    );
    let (stage1, _) = inspect_stage(
        &env.stage1,
        &overrides.stage1,
        secrets.get(ServerVideoKeySlot::Stage1),
        &s2_ep.url,
        &s2_ep.api_key,
        Some(&s2_ep),
    );
    let (vlm, _) = inspect_stage(
        &env.vlm,
        &overrides.vlm,
        secrets.get(ServerVideoKeySlot::Vlm),
        &s2_ep.url,
        &s2_ep.api_key,
        Some(&s2_ep),
    );
    let (asr, _) = inspect_stage(
        &env.asr,
        &overrides.asr,
        secrets.get(ServerVideoKeySlot::Asr),
        &eff_def_url,
        &eff_def_key,
        None,
    );

    ServerVideoConfigView {
        capable,
        has_asr,
        toolchain,
        target_language,
        pipeline,
        transcript_policy,
        chapter_concurrency,
        default_url,
        default_key,
        stage1,
        vlm,
        stage2,
        asr,
    }
}
