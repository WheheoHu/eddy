use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use async_trait::async_trait;
use eddy_model::{
    Account, ContentOrigin, FullTextMode, Item, ItemKind, ReadingState, Source, SourceKind, fields,
    ids, now_ms,
};
use eddy_source_greader::{
    GReaderClient, GReaderError, READ, READING_LIST, STARRED, Subscription, UpstreamItem,
    history_path,
};

use crate::engine::{Engine, Inner, RefreshSummary};
use crate::subscribe::AddedFeed;
use crate::{LogLevel, Result};

/// Receives the running total of articles added, after each history page
/// that added some.
pub type HistoryCallback = Arc<dyn Fn(u32) + Send + Sync>;

/// Where the engine gets content and sends local changes. Standalone mode
/// talks to FreshRSS directly; server mode syncs with `eddy-server`. Every
/// other part of the engine is unaware of which one is active.
#[async_trait]
pub(crate) trait Upstream: Send + Sync {
    fn kind(&self) -> &'static str;

    /// Pushes pending local changes, then pulls new content and state.
    async fn sync(&self, inner: &Inner) -> Result<RefreshSummary>;

    /// Pushes pending local changes only (after a read/star toggle).
    async fn push(&self, inner: &Inner) -> Result<()>;

    /// Downloads a content blob that is not available locally.
    async fn fetch_blob(&self, _key: &str) -> Result<Option<(Vec<u8>, String)>> {
        Ok(None)
    }
}

/// Standalone mode: a FreshRSS (Google Reader API) account accessed directly.
pub(crate) struct DirectUpstream {
    pub account: Account,
    pub client: GReaderClient,
}

/// FreshRSS files every feed in a category. The ones filed nowhere sit in
/// its default one, which it names in the language of its user
/// ("Uncategorized", "未分类"): here those are feeds in no folder. The name
/// is learned the first time a feed is added without a folder, and kept
/// under this key with the account's ID.
const DEFAULT_FOLDER_META: &str = "freshrss_default_folder";
/// What FreshRSS calls it in English, until the account's own is known.
const DEFAULT_FOLDER_NAME: &str = "Uncategorized";

fn default_folder(inner: &Inner, account_id: &str) -> Result<String> {
    Ok(inner
        .store
        .meta_get(&format!("{DEFAULT_FOLDER_META}:{account_id}"))?
        .unwrap_or_else(|| DEFAULT_FOLDER_NAME.to_string()))
}

/// A subscription as the library keeps it. The ID follows from the account
/// and FreshRSS's own, so every device and the server arrive at the same.
/// `default_folder` is the category that stands for no folder.
fn feed_source(account_id: &str, sub: &Subscription, default_folder: &str) -> Source {
    Source {
        id: ids::feed_source_id(account_id, &sub.id),
        account_id: Some(account_id.to_string()),
        upstream_id: Some(sub.id.clone()),
        kind: SourceKind::Feed,
        title: sub.title.clone(),
        category: sub.category.clone().filter(|c| c != default_folder),
        site_url: sub.site_url.clone(),
        full_text: FullTextMode::Auto,
        truncated: false,
        gallery: false,
    }
}

const ID_CAP: usize = 50_000;
const MISSING_FETCH_CAP: usize = 1_000;

#[async_trait]
impl Upstream for DirectUpstream {
    fn kind(&self) -> &'static str {
        "direct"
    }

    async fn push(&self, inner: &Inner) -> Result<()> {
        let pending = inner.store.upstream_pending()?;
        if pending.is_empty() {
            return Ok(());
        }
        // Collapse to the latest value per (item, field) by timestamp, not by
        // arrival, then batch by value.
        let mut latest: HashMap<(String, String), (eddy_model::Hlc, bool, Vec<i64>)> =
            HashMap::new();
        let mut unrelated = Vec::new();
        for stored in pending {
            let op = &stored.op;
            let (field, value) = match op.field.as_str() {
                fields::READING_STATE => (fields::READ, op.value == "read"),
                fields::READ | fields::STARRED if op.value.is_boolean() => {
                    (op.field.as_str(), op.value == true)
                }
                _ => {
                    unrelated.push(stored.seq);
                    continue;
                }
            };
            let entry = latest
                .entry((op.entity_id.clone(), field.to_owned()))
                .or_insert((op.hlc.clone(), value, Vec::new()));
            if op.hlc >= entry.0 {
                entry.0 = op.hlc.clone();
                entry.1 = value;
            }
            entry.2.push(stored.seq);
        }
        inner.store.clear_upstream_pending(&unrelated)?;
        let mut batches: HashMap<(String, bool), (Vec<String>, Vec<i64>)> = HashMap::new();
        for ((item_id, field), (_, value, seqs)) in latest {
            let upstream_id = inner
                .store
                .item(&item_id)?
                .filter(|r| r.item.account_id.as_deref() == Some(self.account.id.as_str()))
                .and_then(|r| r.item.upstream_id);
            match upstream_id {
                Some(up) => {
                    let batch = batches.entry((field, value)).or_default();
                    batch.0.push(up);
                    batch.1.extend(seqs);
                }
                None => inner.store.clear_upstream_pending(&seqs)?,
            }
        }
        for ((field, value), (ids, seqs)) in batches {
            let tag = if field == fields::READ { READ } else { STARRED };
            self.client.edit_tag(&ids, tag, value).await?;
            inner.store.clear_upstream_pending(&seqs)?;
        }
        Ok(())
    }

    async fn sync(&self, inner: &Inner) -> Result<RefreshSummary> {
        // Local changes first, so upstream state already includes them.
        let push_error = self.push(inner).await.err();
        let summary = self.pull(inner, true).await?;
        // An out-of-order client read/star op may have matched a newly ingested
        // FreshRSS item during pull; push it back right away.
        if inner.options.server_role && !inner.store.upstream_pending()?.is_empty() {
            let _ = self.push(inner).await;
        }
        if let Some(e) = push_error {
            return Err(e);
        }
        Ok(summary)
    }
}

impl DirectUpstream {
    /// Has FreshRSS subscribe to `url` and files the feed in `folder`, then
    /// lists it here as the next refresh would, which brings its articles.
    /// Only for the side that writes to FreshRSS: standalone mode and the
    /// server.
    pub(crate) async fn add_feed(
        &self,
        inner: &Inner,
        url: &str,
        folder: Option<&str>,
    ) -> Result<AddedFeed> {
        let added = self.client.quickadd(url).await?;
        if let Some(folder) = folder {
            self.client.set_folder(&added.stream_id, folder).await?;
        }
        let account_id = self.account.id.as_str();
        // As FreshRSS lists it now: the title unescaped, the site's address.
        let listed = self
            .client
            .subscriptions()
            .await?
            .into_iter()
            .find(|s| s.id == added.stream_id);
        // A feed added without a folder shows what this account's FreshRSS
        // calls the category for those.
        if folder.is_none()
            && let Some(name) = listed.as_ref().and_then(|s| s.category.as_deref())
        {
            inner
                .store
                .meta_set(&format!("{DEFAULT_FOLDER_META}:{account_id}"), name)?;
        }
        let default_folder = default_folder(inner, account_id)?;
        let source = match &listed {
            Some(sub) => feed_source(account_id, sub, &default_folder),
            None => feed_source(
                account_id,
                &Subscription {
                    id: added.stream_id.clone(),
                    title: added.title.clone(),
                    category: folder.map(str::to_string),
                    site_url: None,
                    feed_url: None,
                },
                &default_folder,
            ),
        };
        inner.store.upsert_source(&source)?;
        inner.publish(
            eddy_model::Entity::Source,
            &source.id,
            fields::CREATE,
            serde_json::to_value(&source)?,
        )?;
        Ok(AddedFeed {
            source_id: source.id,
            title: source.title,
            folder: source.category,
        })
    }

    /// Has FreshRSS unsubscribe from the feed, then removes it here with
    /// its articles, as the next refresh would. Only for the side that
    /// writes to FreshRSS.
    pub(crate) async fn remove_feed(&self, inner: &Inner, source: &Source) -> Result<()> {
        let stream_id = source
            .upstream_id
            .as_deref()
            .filter(|_| source.account_id.as_deref() == Some(self.account.id.as_str()))
            .ok_or_else(|| crate::EngineError::Invalid("这不是这个账号的订阅源。".into()))?;
        match self.client.unsubscribe(stream_id).await {
            Ok(()) => {}
            // FreshRSS's answer for a feed it does not have: gone already
            // if it is not listed, anything else if it is.
            Err(GReaderError::Http(400))
                if !self
                    .client
                    .subscriptions()
                    .await?
                    .iter()
                    .any(|s| s.id == stream_id) => {}
            Err(e) => return Err(e.into()),
        }
        inner.publish(
            eddy_model::Entity::Source,
            &source.id,
            fields::DELETED,
            true.into(),
        )?;
        inner.store.remove_source(&source.id)?;
        Ok(())
    }

    /// Server mode with the server unreachable: brings in new articles only.
    /// The server stays the one that writes to FreshRSS and that decides
    /// read/star state and which feeds exist, so nothing is pushed and
    /// nothing already here is changed. Item IDs are deterministic: when the
    /// server comes back, its copy of these articles merges into them.
    pub(crate) async fn pull_new(&self, inner: &Inner) -> Result<RefreshSummary> {
        let mut summary = self.pull(inner, false).await?;
        summary.offline = true;
        Ok(summary)
    }

    /// Pulls subscriptions and new articles. `authoritative` also drops
    /// feeds that are gone, walks history and takes read/star state from
    /// FreshRSS (standalone mode and the server).
    async fn pull(&self, inner: &Inner, authoritative: bool) -> Result<RefreshSummary> {
        let account_id = self.account.id.as_str();
        if inner.options.server_role {
            let dropped = inner.store.drop_unpublished_items(account_id)?;
            if dropped > 0 {
                inner.platform.log(
                    LogLevel::Warn,
                    &format!("re-ingesting {dropped} articles left unpublished"),
                );
            }
        }
        let subscriptions = self.client.subscriptions().await?;
        let previous: HashMap<String, Source> = inner
            .store
            .sources()?
            .into_iter()
            .filter(|s| s.account_id.as_deref() == Some(account_id))
            .map(|s| (s.id.clone(), s))
            .collect();
        let mut source_ids = Vec::new();
        let mut feed_to_source = HashMap::new();
        let default_folder = default_folder(inner, account_id)?;
        for sub in &subscriptions {
            let source = feed_source(account_id, sub, &default_folder);
            let id = source.id.clone();
            // With the server away, what it said of a feed stands: only
            // feeds not here yet are taken from FreshRSS.
            if authoritative || !previous.contains_key(&id) {
                inner.store.upsert_source(&source)?;
            }
            let changed = previous.get(&id).is_none_or(|p| {
                p.title != source.title
                    || p.category != source.category
                    || p.site_url != source.site_url
            });
            if changed {
                inner.publish(
                    eddy_model::Entity::Source,
                    &id,
                    fields::CREATE,
                    serde_json::to_value(&source)?,
                )?;
            }
            feed_to_source.insert(sub.id.clone(), id.clone());
            source_ids.push(id);
        }
        if authoritative {
            for gone in previous.keys().filter(|id| !source_ids.contains(id)) {
                inner.publish(
                    eddy_model::Entity::Source,
                    gone,
                    fields::DELETED,
                    true.into(),
                )?;
            }
            inner.store.remove_sources_not_in(account_id, &source_ids)?;
        }

        let unread: HashSet<String> = self
            .client
            .item_ids(READING_LIST, Some(READ), ID_CAP)
            .await?
            .into_iter()
            .collect();
        let starred: HashSet<String> = self
            .client
            .item_ids(STARRED, None, ID_CAP)
            .await?
            .into_iter()
            .collect();
        let known: HashMap<String, String> = inner
            .store
            .upstream_items(account_id)?
            .into_iter()
            .map(|(id, up, _, _)| (up, id))
            .collect();

        let recent = self
            .client
            .stream_page(&history_path("all", false, None)?, None)
            .await?;
        let mut incoming: Vec<UpstreamItem> = recent
            .items
            .into_iter()
            .filter(|i| !known.contains_key(&i.id))
            .collect();
        let fetched: HashSet<String> = incoming.iter().map(|i| i.id.clone()).collect();
        let mut missing: Vec<String> = unread
            .iter()
            .chain(starred.iter())
            .filter(|id| !known.contains_key(*id) && !fetched.contains(*id))
            .cloned()
            .collect::<HashSet<_>>()
            .into_iter()
            .collect();
        // Hex IDs from FreshRSS grow over time; fetch the newest first.
        missing.sort_unstable_by(|a, b| b.cmp(a));
        missing.truncate(MISSING_FETCH_CAP);
        incoming.extend(self.client.contents(&missing).await?);

        let mut new_item_ids = Vec::new();
        for up in incoming {
            let source_id = feed_to_source.get(&up.feed_id).cloned();
            if let Some(id) = self.ingest(inner, &up, source_id)? {
                new_item_ids.push(id);
            }
        }
        if !authoritative {
            return Ok(RefreshSummary {
                new_items: new_item_ids.len() as u32,
                state_changes: 0,
                sources: subscriptions.len() as u32,
                new_item_ids,
                offline: false,
            });
        }
        self.start_history(inner, recent.continuation)?;

        let mut state_changes = 0;
        for (id, up, was_read, was_starred) in inner.store.upstream_items(account_id)? {
            // Compare the FreshRSS bit only. Its UNREAD represents both
            // Unread and Reading, so a refresh cannot erase progress.
            let read = !unread.contains(&up);
            if read != was_read
                && inner.set_reading_state(
                    &id,
                    ReadingState::from_upstream(read),
                    eddy_store::ReadingGuard::FreshRss,
                )?
            {
                state_changes += 1;
            }
            let star = starred.contains(&up);
            if star == was_starred {
                continue;
            }
            let changed = if inner.options.server_role {
                // On a server, upstream changes become ops so they reach clients.
                let differs = inner
                    .store
                    .upstream_state_differs(&id, fields::STARRED, star)?;
                if differs {
                    inner.record(
                        eddy_model::Entity::Item,
                        &id,
                        fields::STARRED,
                        star.into(),
                        false,
                    )?;
                }
                differs
            } else {
                inner
                    .store
                    .set_state_from_upstream(&id, fields::STARRED, star)?
            };
            if changed {
                state_changes += 1;
            }
        }
        Ok(RefreshSummary {
            new_items: new_item_ids.len() as u32,
            state_changes,
            sources: subscriptions.len() as u32,
            new_item_ids,
            offline: false,
        })
    }

    /// Where the reading list continues past pages already ingested. An empty
    /// value marks the end: it is never a valid continuation.
    fn history_key(&self) -> String {
        format!("history_cursor:{}", self.account.id)
    }

    /// On the first sync, remembers where history continues past the newest
    /// page. Later first pages only add articles on top of it.
    fn start_history(&self, inner: &Inner, after_first_page: Option<String>) -> Result<()> {
        let key = self.history_key();
        if inner.store.meta_get(&key)?.is_none() {
            inner
                .store
                .meta_set(&key, after_first_page.as_deref().unwrap_or(""))?;
        }
        Ok(())
    }

    /// Ingests the next older reading-list page and saves the cursor past it.
    /// Returns how many articles were new, or `None` when there is nothing
    /// left to walk (history complete, or no sync has run yet).
    async fn history_page(&self, inner: &Inner) -> Result<Option<u32>> {
        let key = self.history_key();
        let cursor = match inner.store.meta_get(&key)? {
            Some(cursor) if !cursor.is_empty() => cursor,
            _ => return Ok(None),
        };
        let path = history_path("all", false, Some(&cursor))?;
        let page = self.client.stream_page(&path, Some(&cursor)).await?;
        let feed_to_source: HashMap<String, String> = inner
            .store
            .sources()?
            .into_iter()
            .filter(|s| s.account_id.as_deref() == Some(self.account.id.as_str()))
            .filter_map(|s| Some((s.upstream_id?, s.id)))
            .collect();
        let mut added = 0;
        for up in page.items {
            let source_id = feed_to_source.get(&up.feed_id).cloned();
            if self.ingest(inner, &up, source_id)?.is_some() {
                added += 1;
            }
        }
        inner
            .store
            .meta_set(&key, page.continuation.as_deref().unwrap_or(""))?;
        Ok(Some(added))
    }

    /// Stores a new upstream item. Returns its ID when it was new.
    fn ingest(
        &self,
        inner: &Inner,
        up: &UpstreamItem,
        source_id: Option<String>,
    ) -> Result<Option<String>> {
        let account_id = self.account.id.as_str();
        let item_id = ids::feed_item_id(account_id, &up.id);
        let published = if up.published_ms > 0 {
            up.published_ms
        } else {
            now_ms()
        };
        let item = Item {
            id: item_id.clone(),
            source_id,
            account_id: Some(account_id.to_string()),
            upstream_id: Some(up.id.clone()),
            kind: ItemKind::Feed,
            url: up.url.clone(),
            title: up.title.clone(),
            author: up.author.clone(),
            published_at: published,
            added_at: now_ms(),
            reading_state: ReadingState::from_upstream(up.read),
            read: up.read,
            starred: up.starred,
            series_id: None,
            chapter_index: None,
            chapter_level: 0,
            current_version: None,
            excerpt: None,
            lang: None,
            text_len: 0,
            progress: f64::from(up.read),
            finished: up.read,
            last_read_at: None,
        };
        if !inner.store.insert_item(&item)? {
            inner.store.update_item_meta(
                &item_id,
                &up.title,
                up.url.as_deref(),
                up.author.as_deref(),
            )?;
            return Ok(None);
        }
        let ingested = inner.ingest_html(
            &item_id,
            &up.html,
            ContentOrigin::Feed,
            up.url.as_deref(),
            Some(&up.title),
            false,
        )?;
        inner.store.set_current_version(
            &item_id,
            &ingested.version.hash,
            &ingested.excerpt,
            ingested.version.text_len,
            ingested.lang.as_deref(),
        )?;
        if inner.options.server_role {
            inner.publish(
                eddy_model::Entity::Item,
                &item_id,
                fields::CREATE,
                serde_json::to_value(&item)?,
            )?;
            inner.publish(
                eddy_model::Entity::ContentVersion,
                &ingested.version.hash,
                fields::CREATE,
                serde_json::to_value(&ingested.version)?,
            )?;
            inner.publish(
                eddy_model::Entity::Item,
                &item_id,
                fields::VERSION,
                ingested.version.hash.clone().into(),
            )?;
            inner.publish(
                eddy_model::Entity::Item,
                &item_id,
                "meta",
                ingested.meta_value(),
            )?;
        }
        inner.after_ingest(&item_id, &ingested);
        Ok(Some(item_id))
    }

    /// Re-downloads feed content whose raw source was evicted from the cache.
    pub(crate) async fn refetch(
        &self,
        inner: &Inner,
        item_id: &str,
        upstream_id: &str,
    ) -> Result<bool> {
        let items = self.client.contents(&[upstream_id.to_string()]).await?;
        let Some(up) = items.into_iter().next() else {
            return Ok(false);
        };
        let ingested = inner.ingest_html(
            item_id,
            &up.html,
            ContentOrigin::Feed,
            up.url.as_deref(),
            Some(&up.title),
            false,
        )?;
        if inner
            .store
            .item(item_id)?
            .and_then(|r| r.item.current_version)
            .is_none_or(|v| v == ingested.version.hash)
        {
            inner.store.set_current_version(
                item_id,
                &ingested.version.hash,
                &ingested.excerpt,
                ingested.version.text_len,
                ingested.lang.as_deref(),
            )?;
        }
        Ok(true)
    }
}

/// Clears the running flag however the walk ends, cancellation included.
struct Running<'a>(&'a AtomicBool);

impl Drop for Running<'_> {
    fn drop(&mut self) {
        self.0.store(false, Ordering::SeqCst);
    }
}

impl Engine {
    /// Walks the FreshRSS reading list back to its oldest page, so articles
    /// read before this device (or server) joined become local too. Runs
    /// alongside refreshes and saves its position after every page, so a
    /// failed or interrupted walk resumes there on the next call. Backfilled
    /// articles are history, not arrivals: they are not counted as new or
    /// processed automatically. Returns how many were added; returns at once when
    /// the history is complete, no FreshRSS account is set up here, or another
    /// walk is running.
    pub async fn backfill_history(&self, on_page: Option<HistoryCallback>) -> Result<u32> {
        let inner = &self.inner;
        // In server mode the server walks the history; this device gets it
        // through the op log.
        if inner.is_hub() || inner.backfilling.swap(true, Ordering::SeqCst) {
            return Ok(0);
        }
        let _running = Running(&inner.backfilling);
        let mut added = 0;
        loop {
            // Looked up per page: the account may be replaced or removed
            // while the walk is under way.
            let direct = inner.direct.read().clone();
            let Some(direct) = direct else { break };
            let page = match direct.history_page(inner).await {
                Ok(Some(page)) => page,
                Ok(None) => break,
                Err(e) => {
                    inner
                        .platform
                        .log(LogLevel::Warn, &format!("history backfill paused: {e}"));
                    return Err(e);
                }
            };
            self.settle()?;
            if inner.options.server_role && !inner.store.upstream_pending()?.is_empty() {
                let _ = direct.push(inner).await;
            }
            if page > 0 {
                added += page;
                if let Some(on_page) = &on_page {
                    on_page(added);
                }
            }
        }
        Ok(added)
    }
}
