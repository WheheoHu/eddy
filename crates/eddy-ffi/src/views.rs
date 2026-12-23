//! FFI view types. They mirror the domain model in shapes convenient for
//! native UIs; conversions live next to each type.

use eddy_core::{EngineStatus, ItemRow, Mode, RefreshSummary, SourceInfo};
use eddy_model as m;

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum EngineMode {
    Unconfigured,
    Standalone,
    Server,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct AccountView {
    pub base_url: String,
    pub username: String,
}

/// A subscription just made with `add_feed`.
#[derive(uniffi::Record, Clone, Debug)]
pub struct AddedFeedView {
    pub source_id: String,
    pub title: String,
    /// The folder it was filed in, if any.
    pub folder: Option<String>,
}

/// What the sidebars and shelves are drawn from, read in one go.
#[derive(uniffi::Record, Clone, Debug)]
pub struct OverviewView {
    pub status: StatusView,
    pub sources: Vec<SourceView>,
    pub stats: Vec<crate::SourceStatsView>,
    pub series: Vec<crate::SeriesView>,
    pub collection: Vec<crate::CollectionEntryView>,
    pub tags: Vec<crate::TagView>,
    pub gallery_folders: Vec<String>,
    /// How many items Continue Reading lists.
    pub continue_reading: u32,
}

#[derive(uniffi::Enum, Clone, Debug)]
pub enum SyncBlock {
    UpgradePending { message: String },
    UpgradeRequired { message: String },
    Revoked { message: String },
    Offline { message: String },
}

impl From<eddy_core::SyncBlock> for SyncBlock {
    fn from(block: eddy_core::SyncBlock) -> Self {
        match block {
            eddy_core::SyncBlock::UpgradePending { message } => Self::UpgradePending { message },
            eddy_core::SyncBlock::UpgradeRequired { message } => Self::UpgradeRequired { message },
            eddy_core::SyncBlock::Revoked { message } => Self::Revoked { message },
            eddy_core::SyncBlock::Offline { message } => Self::Offline { message },
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct StatusView {
    pub mode: EngineMode,
    pub account: Option<AccountView>,
    pub last_refresh: Option<i64>,
    pub last_error: Option<String>,
    /// Server mode: whether the last request reached the server.
    pub server_online: bool,
    #[uniffi(default = None)]
    pub sync_block: Option<SyncBlock>,
    /// Local changes waiting to be uploaded to the server.
    pub pending_uploads: u32,
    /// Changes the server refused for good.
    pub rejected_uploads: u32,
    /// Server mode: new articles still arrive (from FreshRSS directly)
    /// while the server is offline.
    pub offline_refresh: bool,
    /// A sync with the server long enough to show; `None` otherwise.
    pub sync: Option<SyncProgressView>,
}

/// How far a long sync with the server has got.
#[derive(uniffi::Record, Clone, Debug)]
pub struct SyncProgressView {
    pub phase: SyncPhase,
    pub done: u64,
    /// Unknown against an older server.
    pub total: Option<u64>,
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum SyncPhase {
    /// Sending this device's changes.
    Uploading,
    /// Receiving the server's changes.
    Downloading,
    /// Downloading articles to read offline.
    FetchingContent,
}

impl From<EngineStatus> for StatusView {
    fn from(s: EngineStatus) -> Self {
        StatusView {
            mode: match s.mode {
                Mode::Unconfigured => EngineMode::Unconfigured,
                Mode::Standalone => EngineMode::Standalone,
                Mode::Server => EngineMode::Server,
            },
            account: s.account.map(|a| AccountView {
                base_url: a.base_url,
                username: a.username,
            }),
            last_refresh: s.last_refresh,
            last_error: s.last_error,
            server_online: s.server_online,
            sync_block: s.sync_block.map(Into::into),
            pending_uploads: s.pending_uploads,
            rejected_uploads: s.rejected_uploads,
            offline_refresh: s.offline_refresh,
            sync: s.sync.map(|p| SyncProgressView {
                phase: match p.phase {
                    eddy_core::SyncPhase::Uploading => SyncPhase::Uploading,
                    eddy_core::SyncPhase::Downloading => SyncPhase::Downloading,
                    eddy_core::SyncPhase::FetchingContent => SyncPhase::FetchingContent,
                },
                done: p.done,
                total: p.total,
            }),
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct RefreshSummaryView {
    pub new_items: u32,
    pub state_changes: u32,
    pub sources: u32,
    /// The server was unreachable: new articles came straight from FreshRSS.
    pub offline: bool,
}

impl From<RefreshSummary> for RefreshSummaryView {
    fn from(s: RefreshSummary) -> Self {
        RefreshSummaryView {
            new_items: s.new_items,
            state_changes: s.state_changes,
            sources: s.sources,
            offline: s.offline,
        }
    }
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum FullTextModeView {
    Auto,
    Always,
    Never,
}

impl From<m::FullTextMode> for FullTextModeView {
    fn from(v: m::FullTextMode) -> Self {
        match v {
            m::FullTextMode::Auto => FullTextModeView::Auto,
            m::FullTextMode::Always => FullTextModeView::Always,
            m::FullTextMode::Never => FullTextModeView::Never,
        }
    }
}

impl From<FullTextModeView> for m::FullTextMode {
    fn from(v: FullTextModeView) -> Self {
        match v {
            FullTextModeView::Auto => m::FullTextMode::Auto,
            FullTextModeView::Always => m::FullTextMode::Always,
            FullTextModeView::Never => m::FullTextMode::Never,
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct SourceView {
    pub id: String,
    pub saved: bool,
    pub title: String,
    pub category: Option<String>,
    pub site_url: Option<String>,
    pub unread: u32,
    /// The mode its new items get under the full-text rules.
    pub full_text: FullTextModeView,
    /// The mode of a rule for this source alone, if it has one.
    pub source_rule: Option<FullTextModeView>,
    pub truncated: bool,
    /// Marked for the Gallery on its own (its folder can also be).
    pub gallery: bool,
}

impl SourceView {
    pub fn new(s: SourceInfo, rules: &[m::FullTextRule]) -> Self {
        let source_rule = rules
            .iter()
            .find(|r| matches!(&r.scope, m::FullTextScope::Source { id } if *id == s.source.id))
            .map(|r| r.mode.into());
        SourceView {
            full_text: m::resolve_full_text(&s.source, rules).into(),
            source_rule,
            id: s.source.id,
            saved: s.source.kind == m::SourceKind::Saved,
            title: s.source.title,
            category: s.source.category,
            site_url: s.source.site_url,
            unread: s.unread,
            truncated: s.source.truncated,
            gallery: s.source.gallery,
        }
    }
}

#[derive(uniffi::Enum, Clone, Debug, PartialEq, Eq)]
pub enum FullTextScopeView {
    All,
    Category { name: String },
    Source { id: String },
}

#[derive(uniffi::Record, Clone, Debug, PartialEq, Eq)]
pub struct FullTextRuleView {
    pub scope: FullTextScopeView,
    pub mode: FullTextModeView,
}

impl From<m::FullTextRule> for FullTextRuleView {
    fn from(r: m::FullTextRule) -> Self {
        FullTextRuleView {
            scope: match r.scope {
                m::FullTextScope::All => FullTextScopeView::All,
                m::FullTextScope::Category { name } => FullTextScopeView::Category { name },
                m::FullTextScope::Source { id } => FullTextScopeView::Source { id },
            },
            mode: r.mode.into(),
        }
    }
}

impl From<FullTextRuleView> for m::FullTextRule {
    fn from(r: FullTextRuleView) -> Self {
        m::FullTextRule {
            scope: match r.scope {
                FullTextScopeView::All => m::FullTextScope::All,
                FullTextScopeView::Category { name } => m::FullTextScope::Category { name },
                FullTextScopeView::Source { id } => m::FullTextScope::Source { id },
            },
            mode: r.mode.into(),
        }
    }
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum ItemKindView {
    Feed,
    Saved,
    Chapter,
}

pub use eddy_model::ReadingState;

#[uniffi::remote(Enum)]
enum ReadingState {
    Unread,
    Reading,
    Read,
}

/// How to present an item: the reflowed reader, or a PDF view.
#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum ContentFormatView {
    Article,
    Pdf,
}

impl From<m::ContentFormat> for ContentFormatView {
    fn from(f: m::ContentFormat) -> Self {
        match f {
            m::ContentFormat::Article => ContentFormatView::Article,
            m::ContentFormat::Pdf => ContentFormatView::Pdf,
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct ItemView {
    pub id: String,
    pub kind: ItemKindView,
    pub format: ContentFormatView,
    pub title: String,
    pub url: Option<String>,
    pub author: Option<String>,
    pub source_id: Option<String>,
    pub source_title: Option<String>,
    pub published_at: i64,
    pub reading_state: ReadingState,
    pub read: bool,
    pub starred: bool,
    pub progress: f64,
    pub finished: bool,
    pub excerpt: Option<String>,
    pub lang: Option<String>,
    pub text_len: u32,
    pub series_id: Option<String>,
    pub chapter_index: Option<u32>,
    /// Depth in the series' table of contents; 0 at the top.
    pub chapter_level: u32,
    pub last_read_at: Option<i64>,
}

impl From<ItemRow> for ItemView {
    fn from(r: ItemRow) -> Self {
        let i = r.item;
        ItemView {
            id: i.id,
            kind: match i.kind {
                m::ItemKind::Feed => ItemKindView::Feed,
                m::ItemKind::Saved => ItemKindView::Saved,
                m::ItemKind::Chapter => ItemKindView::Chapter,
            },
            format: r.format.into(),
            title: i.title,
            url: i.url,
            author: i.author,
            source_id: i.source_id,
            source_title: r.source_title,
            published_at: i.published_at,
            reading_state: i.reading_state,
            read: i.read,
            starred: i.starred,
            progress: i.progress,
            finished: i.finished,
            excerpt: i.excerpt,
            lang: i.lang,
            text_len: i.text_len,
            series_id: i.series_id,
            chapter_index: i.chapter_index,
            chapter_level: i.chapter_level,
            last_read_at: i.last_read_at,
        }
    }
}

#[derive(uniffi::Enum, Clone, Debug)]
pub enum ItemFilterView {
    All,
    Starred,
    Saved,
    ContinueReading,
    Source {
        id: String,
    },
    Category {
        name: String,
    },
    Series {
        id: String,
    },
    Tag {
        id: String,
    },
    /// Articles and saved pages whose title contains `text`.
    Title {
        text: String,
    },
}

impl From<ItemFilterView> for eddy_core::ItemFilter {
    fn from(f: ItemFilterView) -> Self {
        use eddy_core::ItemFilter as F;
        match f {
            ItemFilterView::All => F::All,
            ItemFilterView::Starred => F::Starred,
            ItemFilterView::Saved => F::Saved,
            ItemFilterView::ContinueReading => F::ContinueReading,
            ItemFilterView::Source { id } => F::Source(id),
            ItemFilterView::Category { name } => F::Category(name),
            ItemFilterView::Series { id } => F::Series(id),
            ItemFilterView::Tag { id } => F::Tag(id),
            ItemFilterView::Title { text } => F::Title(text),
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct ItemQueryView {
    pub filter: ItemFilterView,
    pub unread_only: bool,
    #[uniffi(default = None)]
    pub reading_state: Option<ReadingState>,
    /// Listed by `unread_only` even when read: the article being read and
    /// the ones read since the list was last reset.
    pub keep: Vec<String>,
    pub limit: u32,
    pub offset: u32,
}

impl From<ItemQueryView> for eddy_core::ItemQuery {
    fn from(q: ItemQueryView) -> Self {
        eddy_core::ItemQuery {
            filter: q.filter.into(),
            unread_only: q.unread_only,
            reading_state: q.reading_state,
            keep: q.keep,
            limit: q.limit,
            offset: q.offset,
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct RunView {
    pub text: String,
    pub style: u16,
    pub link: Option<String>,
    pub math: bool,
    pub image: Option<String>,
}

impl From<m::Run> for RunView {
    fn from(r: m::Run) -> Self {
        RunView {
            text: r.text,
            style: r.style,
            link: r.link,
            math: r.math,
            image: r.image,
        }
    }
}

fn runs(v: Vec<m::Run>) -> Vec<RunView> {
    v.into_iter().map(Into::into).collect()
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum TokenClassView {
    Keyword,
    String,
    Comment,
    Number,
    Constant,
    Function,
    Type,
    Variable,
    Operator,
    Punctuation,
    Tag,
    Attribute,
}

impl From<m::TokenClass> for TokenClassView {
    fn from(c: m::TokenClass) -> Self {
        use m::TokenClass as T;
        match c {
            T::Keyword => Self::Keyword,
            T::String => Self::String,
            T::Comment => Self::Comment,
            T::Number => Self::Number,
            T::Constant => Self::Constant,
            T::Function => Self::Function,
            T::Type => Self::Type,
            T::Variable => Self::Variable,
            T::Operator => Self::Operator,
            T::Punctuation => Self::Punctuation,
            T::Tag => Self::Tag,
            T::Attribute => Self::Attribute,
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct HighlightView {
    pub start: u32,
    pub end: u32,
    pub class: TokenClassView,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct TableImageView {
    pub src: String,
    pub alt: String,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct TableCellView {
    pub header: bool,
    pub colspan: u16,
    pub rowspan: u16,
    pub runs: Vec<RunView>,
    pub images: Vec<TableImageView>,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct TableRowView {
    pub cells: Vec<TableCellView>,
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum MediaKindView {
    Video,
    Audio,
    Embed,
}

#[derive(uniffi::Enum, Clone, Debug)]
pub enum TextPartView {
    Inline { runs: Vec<RunView> },
    DisplayMath { tex: String },
}

impl From<eddy_core::TextPart> for TextPartView {
    fn from(part: eddy_core::TextPart) -> Self {
        match part {
            eddy_core::TextPart::Inline(runs) => TextPartView::Inline {
                runs: runs.into_iter().map(RunView::from).collect(),
            },
            eddy_core::TextPart::DisplayMath(tex) => TextPartView::DisplayMath { tex },
        }
    }
}

#[derive(uniffi::Enum, Clone, Debug)]
pub enum BlockKindView {
    Heading {
        level: u8,
        runs: Vec<RunView>,
    },
    Paragraph {
        runs: Vec<RunView>,
    },
    ListItem {
        ordered: bool,
        depth: u8,
        index: u32,
        marker: bool,
        runs: Vec<RunView>,
    },
    Code {
        language: Option<String>,
        text: String,
        highlights: Vec<HighlightView>,
    },
    Math {
        tex: String,
    },
    Image {
        src: String,
        alt: String,
        width: Option<u32>,
        height: Option<u32>,
        caption: Vec<RunView>,
    },
    Table {
        rows: Vec<TableRowView>,
    },
    Media {
        media: MediaKindView,
        src: String,
        poster: Option<String>,
        title: Option<String>,
    },
    CommentHeader {
        author: String,
        is_op: bool,
        floor: Option<String>,
        time: Option<String>,
        score: Option<String>,
    },
    Rule,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct BlockView {
    pub id: String,
    pub quote_depth: u8,
    pub comment_depth: u8,
    pub kind: BlockKindView,
}

impl From<m::Block> for BlockView {
    fn from(b: m::Block) -> Self {
        use m::BlockKind as K;
        let kind = match b.kind {
            K::Heading { level, runs: r } => BlockKindView::Heading {
                level,
                runs: runs(r),
            },
            K::Paragraph { runs: r } => BlockKindView::Paragraph { runs: runs(r) },
            K::ListItem {
                ordered,
                depth,
                index,
                marker,
                runs: r,
            } => BlockKindView::ListItem {
                ordered,
                depth,
                index,
                marker,
                runs: runs(r),
            },
            K::Code {
                language,
                text,
                highlights,
            } => BlockKindView::Code {
                language,
                text,
                highlights: highlights
                    .into_iter()
                    .map(|h| HighlightView {
                        start: h.start,
                        end: h.end,
                        class: h.class.into(),
                    })
                    .collect(),
            },
            K::Math { tex } => BlockKindView::Math { tex },
            K::Image {
                src,
                alt,
                width,
                height,
                caption,
            } => BlockKindView::Image {
                src,
                alt,
                width,
                height,
                caption: runs(caption),
            },
            K::Table { rows } => BlockKindView::Table {
                rows: rows
                    .into_iter()
                    .map(|row| TableRowView {
                        cells: row
                            .cells
                            .into_iter()
                            .map(|c| TableCellView {
                                header: c.header,
                                colspan: c.colspan,
                                rowspan: c.rowspan,
                                runs: runs(c.runs),
                                images: c
                                    .images
                                    .into_iter()
                                    .map(|img| TableImageView {
                                        src: img.src,
                                        alt: img.alt,
                                        width: img.width,
                                        height: img.height,
                                    })
                                    .collect(),
                            })
                            .collect(),
                    })
                    .collect(),
            },
            K::Media {
                media,
                src,
                poster,
                title,
            } => BlockKindView::Media {
                media: match media {
                    m::MediaKind::Video => MediaKindView::Video,
                    m::MediaKind::Audio => MediaKindView::Audio,
                    m::MediaKind::Embed => MediaKindView::Embed,
                },
                src,
                poster,
                title,
            },
            K::CommentHeader {
                author,
                is_op,
                floor,
                time,
                score,
            } => BlockKindView::CommentHeader {
                author,
                is_op,
                floor,
                time,
                score,
            },
            K::Rule => BlockKindView::Rule,
        };
        BlockView {
            id: b.id,
            quote_depth: b.quote_depth,
            comment_depth: b.comment_depth,
            kind,
        }
    }
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum ContentOriginView {
    Feed,
    Extracted,
    Captured,
    Imported,
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct DocumentView {
    pub content_hash: String,
    pub origin: ContentOriginView,
    pub format: ContentFormatView,
    pub source_url: Option<String>,
    /// For a PDF, its text (empty when it has none).
    pub blocks: Vec<BlockView>,
    /// For a PDF, the ID of the block each page starts at, by page index.
    pub pages: Vec<String>,
}

impl From<eddy_core::LoadedDocument> for DocumentView {
    fn from(d: eddy_core::LoadedDocument) -> Self {
        DocumentView {
            content_hash: d.version.hash,
            origin: match d.version.origin {
                m::ContentOrigin::Feed => ContentOriginView::Feed,
                m::ContentOrigin::Extracted => ContentOriginView::Extracted,
                m::ContentOrigin::Captured => ContentOriginView::Captured,
                m::ContentOrigin::Imported => ContentOriginView::Imported,
            },
            format: m::ContentFormat::from_mime(Some(&d.version.raw_mime)).into(),
            source_url: d.version.source_url,
            blocks: d.document.blocks.into_iter().map(Into::into).collect(),
            pages: d.document.pages,
        }
    }
}

/// What the rules did and ask for as an item is opened.
#[derive(uniffi::Record, Clone, Debug)]
pub struct RulesOnOpenView {
    /// The full text, fetched for them.
    pub document: Option<DocumentView>,
    /// Why the full text they wanted wasn't fetched.
    pub full_text_error: Option<String>,
    /// Show the summary, making it when it isn't yet.
    pub summarize: bool,
    /// Show the translation, making it when it isn't yet.
    pub translate: bool,
}

impl From<eddy_core::RulesOnOpen> for RulesOnOpenView {
    fn from(r: eddy_core::RulesOnOpen) -> Self {
        RulesOnOpenView {
            document: r.document.map(Into::into),
            full_text_error: r.full_text_error,
            summarize: r.summarize,
            translate: r.translate,
        }
    }
}

#[derive(uniffi::Record, Clone, Debug)]
pub struct ImageData {
    pub bytes: Vec<u8>,
    pub mime: String,
}

#[derive(uniffi::Enum, Clone, Copy, Debug, PartialEq, Eq)]
pub enum TypoKindView {
    /// Set in the Chinese font.
    Cjk,
    /// Pull the next character in by half an em.
    Squeeze,
    /// Push the next character out by a quarter em.
    Gap,
}

/// A range of text in UTF-16 code units.
#[derive(uniffi::Record, Clone, Copy, Debug, PartialEq, Eq)]
pub struct TypoSpanView {
    pub start: u32,
    pub end: u32,
    pub kind: TypoKindView,
}

impl From<eddy_core::TypoSpan> for TypoSpanView {
    fn from(s: eddy_core::TypoSpan) -> Self {
        TypoSpanView {
            start: s.start,
            end: s.end,
            kind: match s.kind {
                eddy_core::TypoKind::Cjk => TypoKindView::Cjk,
                eddy_core::TypoKind::Squeeze => TypoKindView::Squeeze,
                eddy_core::TypoKind::Gap => TypoKindView::Gap,
            },
        }
    }
}
