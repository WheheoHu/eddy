//! UniFFI surface of the Eddy engine for Swift and Kotlin.

mod ai;
mod control;
mod export;
mod media;
mod progress;
mod sync;
mod video;
mod views;

use std::path::PathBuf;
use std::sync::Arc;

use eddy_core::{Engine, EngineError, EngineOptions, LogLevel, Platform};

pub use ai::*;
pub use export::*;
pub use media::*;
pub use progress::*;
pub use sync::*;
pub use video::*;
pub use views::*;

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum EddyError {
    #[error("{message}")]
    NotConfigured { message: String },
    #[error("{message}")]
    NotFound { message: String },
    /// The sync server cannot be reached. Local work continues.
    #[error("{message}")]
    Offline { message: String },
    /// The server no longer accepts this device: pair again.
    #[error("{message}")]
    Unauthorized { message: String },
    /// Client and server versions are too far apart to sync.
    #[error("{message}")]
    UpgradeRequired { message: String },
    #[error("{message}")]
    Failed { message: String },
    #[error("{message}")]
    ProviderChanged {
        target_server: bool,
        message: String,
    },
}

impl From<EngineError> for EddyError {
    fn from(e: EngineError) -> Self {
        let message = e.to_string();
        match e {
            EngineError::NotConfigured => Self::NotConfigured { message },
            EngineError::NotFound => Self::NotFound { message },
            EngineError::Offline(_) => Self::Offline { message },
            EngineError::Unauthorized => Self::Unauthorized { message },
            EngineError::UpgradeRequired(_) => Self::UpgradeRequired { message },
            EngineError::ProviderChanged { target_server, .. } => Self::ProviderChanged {
                target_server,
                message,
            },
            _ => Self::Failed { message },
        }
    }
}

type R<T> = Result<T, EddyError>;

/// Implemented by the host app: keychain access and logging.
#[uniffi::export(with_foreign)]
pub trait PlatformServices: Send + Sync {
    fn secrets_available(&self) -> bool;
    fn secret_get(&self, key: String) -> Option<String>;
    fn secret_set(&self, key: String, value: String) -> bool;
    fn secret_update(
        &self,
        values: std::collections::HashMap<String, String>,
        removing: Vec<String>,
    ) -> bool;
    fn secret_delete(&self, key: String) -> bool;
    /// Forgets every secret, for signing out.
    fn secret_clear(&self) -> bool;
    fn log(&self, level: String, message: String);
}

#[derive(uniffi::Record)]
pub struct RenderedPage {
    pub html: String,
    pub authenticated: bool,
}

/// Implemented by the host app: renders a page in a WebView (JavaScript,
/// the user's own sessions) and returns its HTML, or `None` on failure.
#[uniffi::export(with_foreign)]
#[async_trait::async_trait]
pub trait WebPageRenderer: Send + Sync {
    async fn render(&self, url: String) -> Option<RenderedPage>;
}

struct RendererAdapter(Arc<dyn WebPageRenderer>);

#[async_trait::async_trait]
impl eddy_core::WebRenderer for RendererAdapter {
    async fn render(&self, url: &str) -> Option<String> {
        self.render_with_session(url).await.map(|p| p.0)
    }

    async fn render_with_session(&self, url: &str) -> Option<(String, bool)> {
        self.0
            .render(url.to_string())
            .await
            .map(|p| (p.html, p.authenticated))
    }
}

/// Receives the running total of older articles added while FreshRSS
/// history loads.
#[uniffi::export(with_foreign)]
pub trait HistoryListener: Send + Sync {
    fn on_progress(&self, added: u32);
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct ImportResultView {
    /// What to open: the PDF, or the book's first chapter.
    pub item_id: String,
    pub series_id: Option<String>,
    pub title: String,
    /// The file had been imported before.
    pub existing: bool,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct RulePackView {
    pub name: String,
    pub sites: u32,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct RulePackSummaryView {
    pub packs: Vec<RulePackView>,
    pub ftr_sites: u32,
}

impl From<eddy_core::RulePackSummary> for RulePackSummaryView {
    fn from(s: eddy_core::RulePackSummary) -> Self {
        RulePackSummaryView {
            packs: s
                .packs
                .into_iter()
                .map(|(name, sites)| RulePackView { name, sites })
                .collect(),
            ftr_sites: s.ftr_sites,
        }
    }
}

/// Chrome extension ID allowed to talk to the capture host.
#[uniffi::export]
pub fn chrome_extension_id() -> String {
    eddy_core::CHROME_EXTENSION_ID.to_string()
}

/// Registers the capture host with Chrome-family browsers; returns the
/// manifest files written.
#[uniffi::export]
pub fn install_native_host(host_path: String) -> Result<Vec<String>, EddyError> {
    let files = eddy_core::install_native_host(std::path::Path::new(&host_path))?;
    Ok(files
        .into_iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect())
}

struct PlatformAdapter(Arc<dyn PlatformServices>);

impl Platform for PlatformAdapter {
    fn secrets_available(&self) -> bool {
        self.0.secrets_available()
    }

    fn secret_get(&self, key: &str) -> Option<String> {
        self.0.secret_get(key.to_string())
    }

    fn secret_set(&self, key: &str, value: &str) -> bool {
        self.0.secret_set(key.to_string(), value.to_string())
    }

    fn secret_update(&self, changes: &[(&str, Option<&str>)]) -> bool {
        let mut values = std::collections::HashMap::new();
        let mut removing = Vec::new();
        for &(key, value) in changes {
            if let Some(value) = value {
                values.insert(key.to_owned(), value.to_owned());
            } else {
                removing.push(key.to_owned());
            }
        }
        self.0.secret_update(values, removing)
    }

    fn secret_delete(&self, key: &str) -> bool {
        self.0.secret_delete(key.to_string())
    }

    fn secret_clear(&self) -> bool {
        self.0.secret_clear()
    }

    fn log(&self, level: LogLevel, message: &str) {
        let level = match level {
            LogLevel::Debug => "debug",
            LogLevel::Info => "info",
            LogLevel::Warn => "warn",
            LogLevel::Error => "error",
        };
        self.0.log(level.to_string(), message.to_string())
    }
}

/// Where a renderer acts on mixed Chinese and Latin text: which ranges take
/// the Chinese font, and which characters get tighter or looser spacing.
#[uniffi::export]
pub fn typography_spans(text: String) -> Vec<TypoSpanView> {
    eddy_core::typography_spans(&text)
        .into_iter()
        .map(TypoSpanView::from)
        .collect()
}

/// Version of the Rust core, e.g. `0.2.0`. The app has its own version.
#[uniffi::export]
pub fn core_version() -> String {
    eddy_core::CORE_VERSION.to_string()
}

/// Short hash of the commit the core was built from.
#[uniffi::export]
pub fn core_commit() -> String {
    eddy_core::CORE_COMMIT.to_string()
}

/// Version of the sync protocol the core speaks.
#[uniffi::export]
pub fn core_protocol_version() -> u32 {
    eddy_core::SYNC_PROTOCOL_VERSION
}

/// Version of the reflowed document schema the core produces.
#[uniffi::export]
pub fn core_doc_schema_version() -> u32 {
    eddy_core::DOC_SCHEMA_VERSION
}

#[derive(uniffi::Object)]
pub struct EddyEngine {
    pub(crate) engine: Engine,
    pub(crate) data_dir: PathBuf,
    /// The socket the command line reaches this engine through, while it
    /// is being answered.
    pub(crate) control: std::sync::Mutex<Option<eddy_control::ServerHandle>>,
}

#[uniffi::export(async_runtime = "tokio")]
impl EddyEngine {
    #[uniffi::constructor]
    pub fn new(
        data_dir: String,
        platform: Arc<dyn PlatformServices>,
        default_cache_limit: u64,
    ) -> R<Arc<Self>> {
        let data_dir = PathBuf::from(data_dir);
        let engine = Engine::open(
            &data_dir,
            Arc::new(PlatformAdapter(platform)),
            EngineOptions {
                default_cache_limit,
                server_role: false,
                media_egress_policy: Default::default(),
            },
        )?;
        engine.set_pdf_reader(Some(Arc::new(eddy_pdf::PdfiumReader::new())));
        Ok(Arc::new(EddyEngine {
            engine,
            data_dir,
            control: Default::default(),
        }))
    }

    pub fn device_id(&self) -> String {
        self.engine.device_id()
    }

    pub fn status(&self) -> R<StatusView> {
        Ok(self.engine.status()?.into())
    }

    pub async fn configure_freshrss(
        &self,
        url: String,
        username: String,
        password: String,
    ) -> R<AccountView> {
        let a = self
            .engine
            .configure_freshrss(&url, &username, &password)
            .await?;
        Ok(AccountView {
            base_url: a.base_url,
            username: a.username,
        })
    }

    pub fn remove_account(&self) -> R<()> {
        Ok(self.engine.remove_account()?)
    }

    pub async fn refresh(&self) -> R<RefreshSummaryView> {
        Ok(self.engine.refresh().await?.into())
    }

    /// Loads older FreshRSS articles page by page until the history is
    /// complete. Returns how many were added; returns at once when there is
    /// nothing left or a walk is already running.
    pub async fn backfill_history(&self, listener: Option<Arc<dyn HistoryListener>>) -> R<u32> {
        let callback = listener
            .map(|l| Arc::new(move |added| l.on_progress(added)) as eddy_core::HistoryCallback);
        Ok(self.engine.backfill_history(callback).await?)
    }

    /// Subscribes to the feed at `url`, or the one the page there names, in
    /// `folder` if given (made if there is none by that name). In server
    /// mode the server does it, and `Offline` says it could not be reached.
    /// The feed is listed when this returns; a refresh brings its articles.
    pub async fn add_feed(&self, url: String, folder: Option<String>) -> R<AddedFeedView> {
        let added = self.engine.add_feed(&url, folder.as_deref()).await?;
        Ok(AddedFeedView {
            source_id: added.source_id,
            title: added.title,
            folder: added.folder,
        })
    }

    /// Unsubscribes from a feed, which leaves with its articles (starred
    /// ones too; saved pages stay). In server mode the server does it, and
    /// `Offline` says it could not be reached.
    pub async fn remove_feed(&self, source_id: String) -> R<()> {
        Ok(self.engine.remove_feed(&source_id).await?)
    }

    /// Status, sources, their counts, series, collection, tags and Gallery
    /// folders at once, read on a connection of their own: counting a large
    /// library takes a while, and this way it can be done on a background
    /// thread without making the calls the interface goes on making wait.
    pub fn overview(&self) -> R<OverviewView> {
        self.engine.read_aside(|| {
            Ok(OverviewView {
                status: self.status()?,
                sources: self.sources()?,
                stats: self.source_overview()?,
                series: self.series_list()?,
                collection: self.collection()?,
                tags: self.tags()?,
                gallery_folders: self.gallery_folders()?,
                continue_reading: self.engine.item_count(&eddy_core::ItemQuery {
                    filter: eddy_core::ItemFilter::ContinueReading,
                    unread_only: false,
                    reading_state: None,
                    keep: Vec::new(),
                    limit: 0,
                    offset: 0,
                })?,
            })
        })
    }

    pub fn sources(&self) -> R<Vec<SourceView>> {
        let rules = self.engine.full_text_rules()?;
        Ok(self
            .engine
            .sources()?
            .into_iter()
            .map(|s| SourceView::new(s, &rules))
            .collect())
    }

    pub fn items(&self, query: ItemQueryView) -> R<Vec<ItemView>> {
        Ok(self
            .engine
            .items(&query.into())?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    /// How many items `items` would list without its limit and offset.
    pub fn item_count(&self, query: ItemQueryView) -> R<u32> {
        Ok(self.engine.item_count(&query.into())?)
    }

    /// How many unread subscription articles in a list arrived by `until`
    /// (ms): what `mark_all_read` with the same arguments marks.
    pub fn unread_feed_count(&self, filter: ItemFilterView, until: i64) -> R<u32> {
        Ok(self.engine.unread_feed_count(&filter.into(), until)?)
    }

    /// Marks read the unread subscription articles in a list that arrived
    /// by `until` (ms); returns how many.
    pub async fn mark_all_read(&self, filter: ItemFilterView, until: i64) -> R<u32> {
        Ok(self.engine.mark_all_read(&filter.into(), until)?)
    }

    pub fn item(&self, id: String) -> R<Option<ItemView>> {
        Ok(self.engine.item(&id)?.map(Into::into))
    }

    pub async fn document(&self, item_id: String) -> R<Option<DocumentView>> {
        Ok(self.engine.document(&item_id).await?.map(Into::into))
    }

    /// Highlights a code block as `language` from now on (`None`: as the
    /// page declared or the guess). The next `document` call reflects it.
    pub fn set_code_language(
        &self,
        item_id: String,
        block_id: String,
        language: Option<String>,
    ) -> R<()> {
        Ok(self
            .engine
            .set_code_language(&item_id, &block_id, language.as_deref())?)
    }

    /// Language tokens there are grammars for, for a language picker.
    pub fn highlight_languages(&self) -> Vec<String> {
        eddy_core::highlight_languages()
            .iter()
            .map(|s| s.to_string())
            .collect()
    }

    /// A translation as runs: the formulas it kept between dollars become
    /// math runs, to render like the original's.
    pub fn translated_runs(&self, text: String) -> Vec<RunView> {
        eddy_core::translated_runs(&text)
            .into_iter()
            .map(RunView::from)
            .collect()
    }

    /// Splits rich prose (such as an AI summary) into inline runs and
    /// standalone display formulas (`$$…$$`, `\[…\]`).
    pub fn rich_text_parts(&self, text: String) -> Vec<TextPartView> {
        eddy_core::rich_text_parts(&text)
            .into_iter()
            .map(TextPartView::from)
            .collect()
    }

    /// Explicitly complete or reset an item. Report opening and scrolling
    /// through the progress methods instead.
    pub async fn set_read(&self, item_id: String, read: bool) -> R<()> {
        Ok(self.engine.set_read(&item_id, read).await?)
    }

    pub async fn set_starred(&self, item_id: String, starred: bool) -> R<()> {
        Ok(self.engine.set_starred(&item_id, starred).await?)
    }

    /// `page` is the address of the article showing the image, if any.
    #[uniffi::method(default(page = None))]
    pub async fn image(&self, url: String, page: Option<String>) -> R<ImageData> {
        let (bytes, mime) = self.engine.image(&url, page.as_deref()).await?;
        Ok(ImageData { bytes, mime })
    }

    /// The icon of a subscription's site, looked for once and then kept;
    /// `None` when the site has none or it can't be looked for just now.
    pub async fn feed_icon(&self, source_id: String) -> R<Option<ImageData>> {
        Ok(self
            .engine
            .feed_icon(&source_id)
            .await?
            .map(|(bytes, mime)| ImageData { bytes, mime }))
    }

    pub fn cache_limit(&self) -> R<u64> {
        Ok(self.engine.cache_limit()?)
    }

    pub fn set_cache_limit(&self, bytes: u64) -> R<()> {
        Ok(self.engine.set_cache_limit(bytes)?)
    }

    pub fn cache_usage(&self) -> R<u64> {
        Ok(self.engine.cache_usage()?)
    }

    /// Removes from the offline cache everything that can be fetched again
    /// and is not being kept (unread, starred, saved, in progress). Returns
    /// the bytes freed. It deletes files: call it off the main thread.
    pub fn clear_cache(&self) -> R<u64> {
        Ok(self.engine.clear_cache()?)
    }

    /// Full-text rules, top (highest priority) first.
    pub fn full_text_rules(&self) -> R<Vec<FullTextRuleView>> {
        Ok(self
            .engine
            .full_text_rules()?
            .into_iter()
            .map(Into::into)
            .collect())
    }

    pub fn set_full_text_rules(&self, rules: Vec<FullTextRuleView>) -> R<()> {
        Ok(self
            .engine
            .set_full_text_rules(rules.into_iter().map(Into::into).collect())?)
    }

    /// Puts a rule for this source alone at the top, replacing any it had;
    /// `None` removes it so the other rules apply.
    pub fn set_source_full_text_rule(
        &self,
        source_id: String,
        mode: Option<FullTextModeView>,
    ) -> R<()> {
        Ok(self
            .engine
            .set_source_full_text_rule(&source_id, mode.map(Into::into))?)
    }

    pub async fn fetch_full_text(&self, item_id: String) -> R<DocumentView> {
        Ok(self.engine.fetch_full_text(&item_id).await?.into())
    }

    /// Shows a subscription article's full text or the feed's content; the
    /// page is fetched only the first time. The choice is remembered.
    pub async fn set_full_text(&self, item_id: String, on: bool) -> R<DocumentView> {
        Ok(self.engine.set_full_text(&item_id, on).await?.into())
    }

    pub fn has_feed_content(&self, item_id: String) -> R<bool> {
        Ok(self.engine.has_feed_content(&item_id)?)
    }

    /// Applies the full-text and automatic AI rules to an item being
    /// opened: the full text they fetched, and what they ask to show.
    pub async fn apply_rules(&self, item_id: String) -> R<RulesOnOpenView> {
        Ok(self.engine.apply_rules(&item_id).await?.into())
    }

    /// Return the current document if another task replaced the requested
    /// version before this reader had a chance to apply its rules.
    pub async fn apply_reader_rules(
        &self,
        item_id: String,
        shown: Option<String>,
    ) -> R<RulesOnOpenView> {
        Ok(self
            .engine
            .apply_reader_rules(&item_id, shown)
            .await?
            .into())
    }

    /// Whether opening the item is about to fetch its full text.
    pub fn full_text_on_open(&self, item_id: String) -> R<bool> {
        Ok(self.engine.full_text_on_open(&item_id)?)
    }

    pub async fn save_url(&self, url: String) -> R<ItemView> {
        Ok(self.engine.save_url(&url).await?.into())
    }

    /// Save selected reader text as an independent note, like Web's add.text.
    pub async fn save_selection(&self, body: String, source_url: Option<String>) -> R<ItemView> {
        let source = source_url
            .as_deref()
            .filter(|url| url.starts_with("https://") || url.starts_with("http://"));
        Ok(self
            .engine
            .save_text(None, &body, eddy_core::TextFormat::Markdown, source)
            .await?
            .into())
    }

    pub fn spool_dir(&self) -> String {
        self.engine.spool_dir().to_string_lossy().into_owned()
    }

    pub async fn import_captures(&self) -> R<u32> {
        Ok(self.engine.import_captures().await?)
    }

    /// The saved page at `url`, for showing it from the browser.
    pub fn saved_item_for_url(&self, url: String) -> R<Option<String>> {
        Ok(self.engine.saved_item_for_url(&url)?)
    }

    pub fn import_rule_pack(&self, name: String, contents: String) -> R<RulePackSummaryView> {
        Ok(self.engine.import_rule_pack(&name, &contents)?.into())
    }

    pub fn import_ftr_rule(&self, domain: String, contents: String) -> R<RulePackSummaryView> {
        Ok(self.engine.import_ftr_rule(&domain, &contents)?.into())
    }

    pub fn remove_rule_pack(&self, name: String) -> R<RulePackSummaryView> {
        Ok(self.engine.remove_rule_pack(&name)?.into())
    }

    pub fn rule_packs(&self) -> RulePackSummaryView {
        self.engine.rule_packs().into()
    }

    pub fn set_web_renderer(&self, renderer: Option<Arc<dyn WebPageRenderer>>) -> R<()> {
        let renderer =
            renderer.map(|r| Arc::new(RendererAdapter(r)) as Arc<dyn eddy_core::WebRenderer>);
        Ok(self.engine.set_web_renderer(renderer)?)
    }

    /// Imports an EPUB (as a publication) or a PDF (as a saved document).
    pub async fn import_file(&self, path: String) -> R<ImportResultView> {
        let imported = self.engine.import_file(std::path::Path::new(&path)).await?;
        Ok(ImportResultView {
            item_id: imported.item_id,
            series_id: imported.series_id,
            title: imported.title,
            existing: imported.existing,
        })
    }

    /// Local path of an item's original file (an imported PDF), downloaded
    /// from the sync server when needed.
    pub async fn content_file(&self, item_id: String) -> R<Option<String>> {
        Ok(self
            .engine
            .content_file(&item_id)
            .await?
            .map(|p| p.to_string_lossy().into_owned()))
    }

    /// The chapter an in-book link (`epub://…`) points to.
    pub fn item_for_link(&self, url: String) -> R<Option<String>> {
        Ok(self.engine.item_for_link(&url)?)
    }
}
