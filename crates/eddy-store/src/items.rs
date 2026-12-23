use eddy_model::{
    ContentFormat, ContentOrigin, ContentVersion, FullTextMode, Item, ItemKind, Locator,
    ReadingState, Series, Source, SourceKind, now_ms,
};
use rusqlite::{OptionalExtension, Row, params, params_from_iter, types::Value};

use crate::{Result, Store};

#[derive(Clone, Debug, PartialEq)]
pub enum ItemFilter {
    /// Subscription articles and saved pages (chapters live in their series).
    All,
    Starred,
    Saved,
    /// Started but not finished, most recently read first.
    ContinueReading,
    Source(String),
    Category(String),
    Series(String),
    Tag(String),
    Ids(Vec<String>),
    /// Articles and saved pages whose title contains the text, ignoring
    /// ASCII case; chapters are found through their series.
    Title(String),
    /// The Gallery: items of these sources plus these items, leaving out
    /// the ones resolved to have no media.
    Gallery {
        sources: Vec<String>,
        items: Vec<String>,
    },
}

#[derive(Clone, Debug)]
pub struct ItemQuery {
    pub filter: ItemFilter,
    pub unread_only: bool,
    /// Explicit status takes precedence over the legacy unread_only flag.
    pub reading_state: Option<ReadingState>,
    /// Retained across state changes: the article being read, and
    /// the ones read since the list was last reset, so rows stay in place.
    /// Continue Reading lists them too, even once they are read to the end.
    pub keep: Vec<String>,
    pub limit: u32,
    pub offset: u32,
}

impl Default for ItemQuery {
    fn default() -> Self {
        ItemQuery {
            filter: ItemFilter::All,
            unread_only: false,
            reading_state: None,
            keep: Vec::new(),
            limit: 200,
            offset: 0,
        }
    }
}

/// An item joined with its source title and content format for list display.
#[derive(Clone, Debug, PartialEq)]
pub struct ItemRow {
    pub item: Item,
    pub source_title: Option<String>,
    pub format: ContentFormat,
}

const ITEM_COLUMNS: &str =
    "i.id, i.source_id, i.account_id, i.upstream_id, i.kind, i.url, i.title, i.author,
    i.published_at, i.added_at, i.read, i.starred, i.series_id, i.chapter_index, i.current_version,
    i.excerpt, i.lang, i.text_len, i.progress, i.finished, i.last_read_at, s.title, cv.raw_mime, i.chapter_level, i.reading_state";

const ITEM_JOINS: &str = "items i LEFT JOIN sources s ON s.id=i.source_id
    LEFT JOIN content_versions cv ON cv.hash=i.current_version";

fn item_row(r: &Row) -> rusqlite::Result<ItemRow> {
    let kind: String = r.get(4)?;
    let raw_mime: Option<String> = r.get(22)?;
    Ok(ItemRow {
        format: ContentFormat::from_mime(raw_mime.as_deref()),
        item: Item {
            id: r.get(0)?,
            source_id: r.get(1)?,
            account_id: r.get(2)?,
            upstream_id: r.get(3)?,
            kind: ItemKind::parse(&kind).unwrap_or(ItemKind::Feed),
            url: r.get(5)?,
            title: r.get(6)?,
            author: r.get(7)?,
            published_at: r.get(8)?,
            added_at: r.get(9)?,
            reading_state: ReadingState::parse(&r.get::<_, String>(24)?)
                .ok_or(rusqlite::Error::InvalidQuery)?,
            read: r.get(10)?,
            starred: r.get(11)?,
            series_id: r.get(12)?,
            chapter_index: r.get(13)?,
            current_version: r.get(14)?,
            excerpt: r.get(15)?,
            lang: r.get(16)?,
            text_len: r.get(17)?,
            progress: r.get(18)?,
            finished: r.get(19)?,
            last_read_at: r.get(20)?,
            chapter_level: r.get(23)?,
        },
        source_title: r.get(21)?,
    })
}

fn source_row(r: &Row) -> rusqlite::Result<Source> {
    let kind: String = r.get(3)?;
    let full_text: String = r.get(7)?;
    Ok(Source {
        id: r.get(0)?,
        account_id: r.get(1)?,
        upstream_id: r.get(2)?,
        kind: if kind == "saved" {
            SourceKind::Saved
        } else {
            SourceKind::Feed
        },
        title: r.get(4)?,
        category: r.get(5)?,
        site_url: r.get(6)?,
        full_text: FullTextMode::parse(&full_text),
        truncated: r.get(8)?,
        gallery: r.get(9)?,
    })
}

const SOURCE_COLUMNS: &str =
    "id,account_id,upstream_id,kind,title,category,site_url,full_text,truncated,gallery";

fn series_row(r: &Row) -> rusqlite::Result<Series> {
    Ok(Series {
        id: r.get(0)?,
        title: r.get(1)?,
        toc_url: r.get(2)?,
        created_at: r.get(3)?,
        author: r.get(4)?,
        cover: r.get(5)?,
    })
}

fn version_row(r: &Row) -> rusqlite::Result<ContentVersion> {
    let origin: String = r.get(2)?;
    Ok(ContentVersion {
        hash: r.get(0)?,
        item_id: r.get(1)?,
        origin: ContentOrigin::parse(&origin).unwrap_or(ContentOrigin::Feed),
        source_url: r.get(3)?,
        raw_blob: r.get(4)?,
        raw_mime: r.get(5)?,
        doc_blob: r.get(6)?,
        doc_schema: r.get(7)?,
        text_len: r.get(8)?,
        created_at: r.get(9)?,
    })
}

impl Store {
    /// Inserts or refreshes a source's metadata; user policy (full-text mode)
    /// and detection results are preserved.
    pub fn upsert_source(&self, s: &Source) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO sources(id,account_id,upstream_id,kind,title,category,site_url,full_text,truncated,updated_at)
                 VALUES(?,?,?,?,?,?,?,?,?,?)
                 ON CONFLICT(id) DO UPDATE SET title=excluded.title, category=excluded.category,
                   site_url=excluded.site_url, updated_at=excluded.updated_at",
                params![
                    s.id, s.account_id, s.upstream_id, s.kind.as_str(), s.title, s.category, s.site_url,
                    s.full_text.as_str(), s.truncated, now_ms()
                ],
            )?;
            Ok(())
        })
    }

    pub fn sources(&self) -> Result<Vec<Source>> {
        self.with(|c| {
            let mut stmt = c.prepare(&format!(
                "SELECT {SOURCE_COLUMNS} FROM sources
                 ORDER BY kind DESC, COALESCE(category,''), title COLLATE NOCASE"
            ))?;
            let rows = stmt.query_map([], source_row)?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn source(&self, id: &str) -> Result<Option<Source>> {
        self.with(|c| {
            Ok(c.query_row(
                &format!("SELECT {SOURCE_COLUMNS} FROM sources WHERE id=?"),
                [id],
                source_row,
            )
            .optional()?)
        })
    }

    /// Drops the account's subscriptions that are not in `keep`, each with
    /// its articles (`remove_source`).
    pub fn remove_sources_not_in(&self, account_id: &str, keep: &[String]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            let gone: Vec<String> = {
                let mut stmt = tx.prepare("SELECT id FROM sources WHERE account_id=?")?;
                let ids = stmt.query_map([account_id], |r| r.get::<_, String>(0))?;
                ids.collect::<rusqlite::Result<Vec<_>>>()?
                    .into_iter()
                    .filter(|id| !keep.contains(id))
                    .collect()
            };
            for id in &gone {
                remove_source(&tx, id)?;
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Removes a subscription and takes its articles out of every list.
    pub fn remove_source(&self, id: &str) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            remove_source(&tx, id)?;
            tx.commit()?;
            Ok(())
        })
    }

    pub fn set_source_truncated(&self, id: &str, truncated: bool) -> Result<()> {
        self.with(|c| {
            c.execute(
                "UPDATE sources SET truncated=? WHERE id=?",
                params![truncated, id],
            )?;
            Ok(())
        })
    }

    /// Per-source totals for library views: (source_id, total, unread,
    /// latest published_at, latest last_read_at). Chapters are excluded.
    #[allow(clippy::type_complexity)]
    pub fn source_overview(&self) -> Result<Vec<(String, u32, u32, Option<i64>, Option<i64>)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT s.id, COUNT(i.id), COALESCE(SUM(CASE WHEN i.reading_state='unread' THEN 1 ELSE 0 END),0),
                        MAX(i.published_at), MAX(i.last_read_at)
                 FROM sources s LEFT JOIN items i ON i.source_id=s.id AND i.deleted=0 AND i.kind!='chapter'
                 GROUP BY s.id",
            )?;
            let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Unread counts per source (id → count).
    pub fn unread_counts(&self) -> Result<Vec<(String, u32)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT source_id, COUNT(*) FROM items WHERE reading_state='unread' AND deleted=0 AND kind!='chapter' AND source_id IS NOT NULL GROUP BY source_id",
            )?;
            let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Inserts an item if it does not exist yet. Returns whether it was new.
    pub fn insert_item(&self, item: &Item) -> Result<bool> {
        self.with(|c| {
            let tx = c.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let inserted = insert_item(&tx, item)? > 0;
            if inserted {
                crate::ops::reapply_existing_item_ops(&tx, item, item.upstream_id.is_some())?;
            }
            tx.commit()?;
            Ok(inserted)
        })
    }

    /// Refreshes metadata of an existing item from its upstream.
    pub fn update_item_meta(
        &self,
        id: &str,
        title: &str,
        url: Option<&str>,
        author: Option<&str>,
    ) -> Result<()> {
        self.with(|c| {
            c.execute("UPDATE items SET title=?, url=COALESCE(?,url), author=COALESCE(?,author) WHERE id=?", params![title, url, author, id])?;
            Ok(())
        })
    }

    pub fn item(&self, id: &str) -> Result<Option<ItemRow>> {
        self.with(|c| {
            Ok(c.query_row(
                &format!("SELECT {ITEM_COLUMNS} FROM {ITEM_JOINS} WHERE i.id=?"),
                [id],
                item_row,
            )
            .optional()?)
        })
    }

    pub fn items(&self, q: &ItemQuery) -> Result<Vec<ItemRow>> {
        let Some(Conditions {
            clauses,
            values,
            order,
        }) = conditions(q)
        else {
            return Ok(Vec::new());
        };
        let sql = format!(
            "SELECT {ITEM_COLUMNS} FROM {ITEM_JOINS} WHERE {} ORDER BY {order} LIMIT {} OFFSET {}",
            clauses.join(" AND "),
            q.limit,
            q.offset
        );
        let mut rows = self.with(|c| {
            let mut stmt = c.prepare(&sql)?;
            let rows = stmt.query_map(params_from_iter(values), item_row)?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })?;
        if let ItemFilter::Ids(ids) = &q.filter {
            rows.sort_by_key(|r| ids.iter().position(|id| id == &r.item.id));
        }
        Ok(rows)
    }

    /// How many items `items` would list without its limit and offset.
    pub fn count_items(&self, q: &ItemQuery) -> Result<u32> {
        let Some(Conditions {
            clauses, values, ..
        }) = conditions(q)
        else {
            return Ok(0);
        };
        let sql = format!(
            "SELECT COUNT(*) FROM {ITEM_JOINS} WHERE {}",
            clauses.join(" AND ")
        );
        self.with(|c| Ok(c.query_row(&sql, params_from_iter(values), |r| r.get(0))?))
    }

    /// Unread subscription articles a query lists that arrived by `until`
    /// (ms), whatever its limit. Match the sidebar badge and confirmation:
    /// bulk marking leaves articles in Reading untouched.
    pub fn unread_feed_ids(&self, q: &ItemQuery, until: i64) -> Result<Vec<String>> {
        let Some(Conditions {
            mut clauses,
            mut values,
            ..
        }) = conditions(q)
        else {
            return Ok(Vec::new());
        };
        clauses.push("i.kind='feed' AND i.reading_state='unread' AND i.added_at<=?".into());
        values.push(Value::Integer(until));
        let sql = format!(
            "SELECT i.id FROM {ITEM_JOINS} WHERE {}",
            clauses.join(" AND ")
        );
        self.with(|c| {
            let mut stmt = c.prepare(&sql)?;
            let rows = stmt.query_map(params_from_iter(values), |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<String>>>()?)
        })
    }
}

struct Conditions {
    clauses: Vec<String>,
    values: Vec<Value>,
    order: &'static str,
}

/// The WHERE clauses, their values and the order of a query; `None` when it
/// can match nothing.
fn conditions(q: &ItemQuery) -> Option<Conditions> {
    let mut clauses = vec!["i.deleted=0".to_string()];
    let mut values: Vec<Value> = Vec::new();
    let mut order = "i.published_at DESC, i.id";
    match &q.filter {
        ItemFilter::All => clauses.push("i.kind!='chapter'".into()),
        ItemFilter::Starred => clauses.push("i.starred=1".into()),
        ItemFilter::Saved => clauses.push("i.kind='saved'".into()),
        ItemFilter::ContinueReading => {
            let started = "i.reading_state='reading'";
            if q.keep.is_empty() {
                clauses.push(started.into());
            } else {
                clauses.push(format!(
                    "(({started}) OR i.id IN ({}))",
                    vec!["?"; q.keep.len()].join(",")
                ));
                values.extend(q.keep.iter().map(|k| Value::Text(k.clone())));
            }
            order = "i.last_read_at DESC, i.id";
        }
        ItemFilter::Source(id) => {
            clauses.push("i.source_id=?".into());
            values.push(Value::Text(id.clone()));
        }
        ItemFilter::Category(name) => {
            clauses.push("s.category=?".into());
            values.push(Value::Text(name.clone()));
        }
        ItemFilter::Series(id) => {
            clauses.push("i.series_id=?".into());
            values.push(Value::Text(id.clone()));
            order = "i.chapter_index ASC, i.id";
        }
        ItemFilter::Tag(tag) => {
            clauses.push("EXISTS(SELECT 1 FROM item_tags t WHERE t.item_id=i.id AND t.tag_id=? AND t.state IN ('confirmed','auto'))".into());
            values.push(Value::Text(tag.clone()));
        }
        ItemFilter::Ids(ids) => {
            if ids.is_empty() {
                return None;
            }
            clauses.push(format!("i.id IN ({})", vec!["?"; ids.len()].join(",")));
            values.extend(ids.iter().map(|i| Value::Text(i.clone())));
        }
        ItemFilter::Title(text) => {
            let text = text.trim();
            if text.is_empty() {
                return None;
            }
            let escaped = text
                .replace('\\', "\\\\")
                .replace('%', "\\%")
                .replace('_', "\\_");
            clauses.push("i.kind!='chapter' AND i.title LIKE ? ESCAPE '\\'".into());
            values.push(Value::Text(format!("%{escaped}%")));
        }
        ItemFilter::Gallery { sources, items } => {
            let mut either = Vec::new();
            if !sources.is_empty() {
                either.push(format!(
                    "i.source_id IN ({})",
                    vec!["?"; sources.len()].join(",")
                ));
                values.extend(sources.iter().map(|s| Value::Text(s.clone())));
            }
            if !items.is_empty() {
                either.push(format!("i.id IN ({})", vec!["?"; items.len()].join(",")));
                values.extend(items.iter().map(|s| Value::Text(s.clone())));
            }
            if either.is_empty() {
                return None;
            }
            clauses.push(format!("i.kind!='chapter' AND ({})", either.join(" OR ")));
            clauses.push(
                "NOT EXISTS(SELECT 1 FROM media_sets m WHERE m.item_id=i.id AND m.status='no_media')"
                    .into(),
            );
        }
    }
    if let Some(state) = q
        .reading_state
        .or(q.unread_only.then_some(ReadingState::Unread))
    {
        values.push(Value::Text(state.as_str().into()));
        if q.keep.is_empty() {
            clauses.push("i.reading_state=?".into());
        } else {
            clauses.push(format!(
                "(i.reading_state=? OR i.id IN ({}))",
                vec!["?"; q.keep.len()].join(",")
            ));
            values.extend(q.keep.iter().map(|k| Value::Text(k.clone())));
        }
    }
    Some(Conditions {
        clauses,
        values,
        order,
    })
}

impl Store {
    /// Items of an upstream account: (id, upstream_id, read, starred).
    pub fn upstream_items(&self, account_id: &str) -> Result<Vec<(String, String, bool, bool)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT id, upstream_id, read, starred FROM items WHERE account_id=? AND upstream_id IS NOT NULL AND deleted=0",
            )?;
            let rows = stmt.query_map([account_id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// On a server: removes upstream items that were stored but never
    /// published to the op log (the process stopped in between), so the next
    /// pull ingests and publishes them properly. Returns how many.
    pub fn drop_unpublished_items(&self, account_id: &str) -> Result<usize> {
        self.with(|c| {
            Ok(c.execute(
                "DELETE FROM items WHERE account_id=? AND upstream_id IS NOT NULL
                   AND NOT EXISTS(SELECT 1 FROM field_clock f
                                  WHERE f.entity='item' AND f.entity_id=items.id AND f.field='create')",
                [account_id],
            )?)
        })
    }

    /// Applies read/starred state reported by the upstream service, unless a
    /// local change to that field is still waiting to be pushed: a change made
    /// while a refresh was in flight must win over the stale copy.
    pub fn set_state_from_upstream(&self, item_id: &str, field: &str, value: bool) -> Result<bool> {
        self.with(|c| {
            if !upstream_differs(c, item_id, field, value)? {
                return Ok(false);
            }
            if field == eddy_model::fields::STARRED {
                c.execute(
                    "UPDATE items SET starred=? WHERE id=?",
                    params![value, item_id],
                )?;
            } else {
                crate::ops::set_reading_state(c, item_id, ReadingState::from_upstream(value))?;
            }
            Ok(true)
        })
    }

    /// Whether upstream state differs with no local change pending.
    pub fn upstream_state_differs(&self, item_id: &str, field: &str, value: bool) -> Result<bool> {
        self.with(|c| upstream_differs(c, item_id, field, value))
    }

    pub fn set_current_version(
        &self,
        item_id: &str,
        hash: &str,
        excerpt: &str,
        text_len: u32,
        lang: Option<&str>,
    ) -> Result<()> {
        self.with(|c| {
            c.execute(
                "UPDATE items SET current_version=?, excerpt=?, text_len=?, lang=COALESCE(?,lang) WHERE id=?",
                params![hash, excerpt, text_len, lang, item_id],
            )?;
            Ok(())
        })
    }

    pub fn insert_content_version(&self, v: &ContentVersion) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO content_versions(hash,item_id,origin,source_url,raw_blob,raw_mime,doc_blob,doc_schema,text_len,created_at)
                 VALUES(?,?,?,?,?,?,?,?,?,?)
                 ON CONFLICT(hash) DO UPDATE SET doc_blob=COALESCE(excluded.doc_blob,doc_blob),
                   doc_schema=COALESCE(excluded.doc_schema,doc_schema), text_len=excluded.text_len",
                params![
                    v.hash, v.item_id, v.origin.as_str(), v.source_url, v.raw_blob, v.raw_mime, v.doc_blob, v.doc_schema,
                    v.text_len, v.created_at
                ],
            )?;
            Ok(())
        })
    }

    pub fn content_version(&self, hash: &str) -> Result<Option<ContentVersion>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT hash,item_id,origin,source_url,raw_blob,raw_mime,doc_blob,doc_schema,text_len,created_at
                 FROM content_versions WHERE hash=?",
                [hash],
                version_row,
            )
            .optional()?)
        })
    }

    pub fn content_versions(&self, item_id: &str) -> Result<Vec<ContentVersion>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT hash,item_id,origin,source_url,raw_blob,raw_mime,doc_blob,doc_schema,text_len,created_at
                 FROM content_versions WHERE item_id=? ORDER BY created_at",
            )?;
            let rows = stmt.query_map([item_id], version_row)?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn set_doc_blob(
        &self,
        hash: &str,
        doc_blob: &str,
        schema: u32,
        text_len: u32,
    ) -> Result<()> {
        self.with(|c| {
            c.execute(
                "UPDATE content_versions SET doc_blob=?, doc_schema=?, text_len=? WHERE hash=?",
                params![doc_blob, schema, text_len, hash],
            )?;
            Ok(())
        })
    }

    pub fn progress(&self, item_id: &str) -> Result<Option<Locator>> {
        let raw: Option<String> = self.with(|c| {
            Ok(c.query_row(
                "SELECT locator FROM progress WHERE item_id=?",
                [item_id],
                |r| r.get(0),
            )
            .optional()?)
        })?;
        Ok(raw.map(|s| serde_json::from_str(&s)).transpose()?)
    }

    pub fn series_list(&self) -> Result<Vec<(Series, u32, u32)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT s.id, s.title, s.toc_url, s.created_at, s.author, s.cover,
                   (SELECT COUNT(*) FROM items i WHERE i.series_id=s.id AND i.deleted=0),
                   (SELECT COUNT(*) FROM items i WHERE i.series_id=s.id AND i.deleted=0 AND i.finished=1)
                 FROM series s WHERE s.deleted=0 ORDER BY s.created_at DESC",
            )?;
            let rows = stmt.query_map([], |r| Ok((series_row(r)?, r.get(6)?, r.get(7)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn series(&self, id: &str) -> Result<Option<Series>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT id,title,toc_url,created_at,author,cover FROM series WHERE id=? AND deleted=0",
                [id],
                series_row,
            )
            .optional()?)
        })
    }

    /// Items whose content versions are stored from the raw blob `key` (the
    /// chapters of an imported book, an imported PDF).
    pub fn items_with_raw_blob(&self, key: &str) -> Result<Vec<String>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT DISTINCT i.id FROM content_versions cv JOIN items i ON i.id=cv.item_id
                 WHERE cv.raw_blob=? AND i.deleted=0 ORDER BY i.chapter_index",
            )?;
            let rows = stmt.query_map([key], |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// What was found when a feed's icon was last looked for: the blob it
    /// is kept in (`None` when its site has none) and when (ms).
    pub fn source_icon(&self, source_id: &str) -> Result<Option<(Option<String>, i64)>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT blob_key, checked_at FROM source_icons WHERE source_id=?",
                [source_id],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?)
        })
    }

    pub fn set_source_icon(&self, source_id: &str, blob_key: Option<&str>, at: i64) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO source_icons(source_id,blob_key,checked_at) VALUES(?,?,?)
                 ON CONFLICT(source_id) DO UPDATE SET blob_key=excluded.blob_key,
                   checked_at=excluded.checked_at",
                params![source_id, blob_key, at],
            )?;
            Ok(())
        })
    }

    /// Resolved media of an item: (json, status, resolved_at ms).
    pub fn media_set(&self, item_id: &str) -> Result<Option<(String, String, i64)>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT json, status, resolved_at FROM media_sets WHERE item_id=?",
                [item_id],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?)
        })
    }

    pub fn put_media_set(&self, item_id: &str, json: &str, status: &str) -> Result<()> {
        self.with(|c| {
            c.execute(
                "INSERT INTO media_sets(item_id,json,status,resolved_at) VALUES(?,?,?,?)
                 ON CONFLICT(item_id) DO UPDATE SET json=excluded.json, status=excluded.status,
                   resolved_at=excluded.resolved_at",
                params![item_id, json, status, now_ms()],
            )?;
            Ok(())
        })
    }

    /// Feed items currently showing a page fetched from their link.
    pub fn feed_items_on_extracted_versions(&self) -> Result<Vec<String>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT i.id FROM items i JOIN content_versions cv ON cv.hash=i.current_version
                 WHERE i.kind='feed' AND cv.origin='extracted' AND i.deleted=0",
            )?;
            let rows = stmt.query_map([], |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// The item whose current content came from `url`.
    pub fn item_by_source_url(&self, url: &str) -> Result<Option<String>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT i.id FROM content_versions cv JOIN items i ON i.current_version=cv.hash
                 WHERE cv.source_url=? AND i.deleted=0 LIMIT 1",
                [url],
                |r| r.get(0),
            )
            .optional()?)
        })
    }

    /// Tags as (id, name), excluding deleted ones.
    pub fn tags(&self) -> Result<Vec<(String, String)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT id, name FROM tags WHERE deleted=0 ORDER BY name COLLATE NOCASE",
            )?;
            let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Tags with the number of items carrying them: (id, name, count).
    pub fn tag_counts(&self) -> Result<Vec<(String, String, u32)>> {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT t.id, t.name, (SELECT COUNT(*) FROM item_tags it JOIN items i ON i.id=it.item_id
                    WHERE it.tag_id=t.id AND it.state IN ('confirmed','auto') AND i.deleted=0)
                 FROM tags t WHERE t.deleted=0 ORDER BY t.name COLLATE NOCASE",
            )?;
            let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Item tag states: (tag_id, state).
    pub fn item_tag_states(&self, item_id: &str) -> Result<Vec<(String, String)>> {
        self.with(|c| {
            let mut stmt = c.prepare("SELECT tag_id, state FROM item_tags WHERE item_id=?")?;
            let rows = stmt.query_map([item_id], |r| Ok((r.get(0)?, r.get(1)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    /// Tag IDs attached to an item with the given state.
    pub fn item_tags(&self, item_id: &str, state: &str) -> Result<Vec<String>> {
        self.with(|c| {
            let mut stmt = c.prepare("SELECT tag_id FROM item_tags WHERE item_id=? AND state=?")?;
            let rows = stmt.query_map(params![item_id, state], |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn set_tag_suggestions(&self, item_id: &str, names: &[String]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            tx.execute("DELETE FROM tag_suggestions WHERE item_id=?", [item_id])?;
            for name in names {
                tx.execute(
                    "INSERT OR IGNORE INTO tag_suggestions(item_id,name) VALUES(?,?)",
                    params![item_id, name],
                )?;
            }
            tx.commit()?;
            Ok(())
        })
    }

    pub fn tag_suggestions(&self, item_id: &str) -> Result<Vec<String>> {
        self.with(|c| {
            let mut stmt =
                c.prepare("SELECT name FROM tag_suggestions WHERE item_id=? ORDER BY name")?;
            let rows = stmt.query_map([item_id], |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    #[allow(clippy::too_many_arguments)]
    pub fn put_ai_artifact(
        &self,
        key: &str,
        item_id: &str,
        kind: &str,
        content_hash: &str,
        lang: Option<&str>,
        model: Option<&str>,
        payload: &str,
        sync: bool,
    ) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            // A forced translation can delete and reinsert a key while an
            // upload is in flight. Never reuse a revision after deletion.
            tx.execute("INSERT INTO meta(key,value) VALUES('ai.revision',1)
                        ON CONFLICT(key) DO UPDATE SET value=value+1", [])?;
            tx.execute(
                "INSERT INTO ai_artifacts(key,item_id,kind,content_hash,lang,model,payload,sync,uploaded,created_at,revision)
                 VALUES(?,?,?,?,?,?,?,?,0,?,(SELECT value FROM meta WHERE key='ai.revision'))
                 ON CONFLICT(key) DO UPDATE SET payload=excluded.payload, model=excluded.model, sync=excluded.sync, uploaded=0, created_at=excluded.created_at, revision=excluded.revision",
                params![key, item_id, kind, content_hash, lang, model, payload, sync, now_ms()],
            )?;
            tx.commit()?;
            Ok(())
        })
    }

    /// Re-key only matching pre-upgrade artifacts. Keep their original
    /// publication flags, including private and already-uploaded results.
    pub fn rekey_ai_artifacts(
        &self,
        replacement: impl Fn(&str, &str, &str, &str) -> Option<String>,
    ) -> Result<()> {
        self.with(|c| {
            let tx=c.transaction()?;
            let keys = {
                let mut stmt=tx.prepare("SELECT key,item_id,content_hash,kind FROM ai_artifacts WHERE kind IN ('summary','translation','translation_partial')")?;
                stmt.query_map([],|r| Ok((r.get::<_,String>(0)?,r.get::<_,String>(1)?,r.get::<_,String>(2)?,r.get::<_,String>(3)?)))?
                    .collect::<rusqlite::Result<Vec<_>>>()?
            };
            for (old,id,hash,kind) in keys {
                if let Some(new)=replacement(&old,&id,&hash,&kind) {
                    tx.execute("UPDATE OR IGNORE ai_artifacts SET key=? WHERE key=?", params![new,old])?;
                }
            }
            tx.commit()?;
            Ok(())
        })
    }

    pub fn shared_artifact(&self, key: &str) -> Result<bool> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT EXISTS(SELECT 1 FROM ai_artifacts WHERE key=? AND sync=1)",
                [key],
                |r| r.get(0),
            )?)
        })
    }

    pub fn ai_artifact(&self, key: &str) -> Result<Option<String>> {
        self.with(|c| {
            Ok(
                c.query_row("SELECT payload FROM ai_artifacts WHERE key=?", [key], |r| {
                    r.get(0)
                })
                .optional()?,
            )
        })
    }

    /// Latest artifact of `kind` for an item: (content_hash, lang, payload).
    pub fn latest_ai_artifact(
        &self,
        item_id: &str,
        kind: &str,
    ) -> Result<Option<(String, Option<String>, String)>> {
        self.with(|c| {
            Ok(c.query_row(
                "SELECT content_hash, lang, payload FROM ai_artifacts WHERE item_id=? AND kind=? ORDER BY created_at DESC LIMIT 1",
                params![item_id, kind],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?)
        })
    }

    /// Drop only this translation and its resumable work. Older batch
    /// keys did not include a result key, so scope those by language.
    pub fn delete_translation(
        &self,
        item_id: &str,
        hash: &str,
        language: &str,
        key: &str,
    ) -> Result<()> {
        self.with(|c| {
            c.execute(
                "DELETE FROM ai_artifacts WHERE item_id=?1 AND content_hash=?2 AND
                 (key IN (?3, ?3 || '.partial') OR (kind='translation_batch' AND lang=?4))",
                params![item_id, hash, key, language],
            )?;
            Ok(())
        })
    }

    /// Synced artifacts not yet uploaded: (key, item_id, kind, content_hash, lang, model, payload, revision).
    #[allow(clippy::type_complexity)]
    pub fn unuploaded_ai_artifacts(
        &self,
    ) -> Result<
        Vec<(
            String,
            String,
            String,
            String,
            Option<String>,
            Option<String>,
            String,
            i64,
        )>,
    > {
        self.with(|c| {
            let mut stmt = c.prepare(
                "SELECT key,item_id,kind,content_hash,lang,model,payload,revision FROM ai_artifacts WHERE sync=1 AND uploaded=0",
            )?;
            let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?, r.get(5)?, r.get(6)?, r.get(7)?)))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn mark_ai_artifacts_uploaded(&self, keys: &[(String, i64)]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            for (key, revision) in keys {
                tx.execute(
                    "UPDATE ai_artifacts SET uploaded=1 WHERE key=? AND revision=?",
                    params![key, revision],
                )?;
            }
            tx.commit()?;
            Ok(())
        })
    }
}

/// Both legacy READ and protocol 5 reading_state map to the same FreshRSS
/// flag. An upstream UNREAD matches both unstarted and in-progress items.
pub(crate) fn upstream_differs(
    c: &rusqlite::Connection,
    id: &str,
    field: &str,
    value: bool,
) -> Result<bool> {
    use eddy_model::fields;
    let (column, pending) = match field {
        fields::READ | fields::READING_STATE => ("read", "field IN ('read','reading_state')"),
        fields::STARRED => ("starred", "field='starred'"),
        _ => return Ok(false),
    };
    Ok(c.prepare_cached(&format!(
        "SELECT 1 FROM items WHERE id=?1 AND {column}!=?2
         AND NOT EXISTS(SELECT 1 FROM ops WHERE entity='item' AND entity_id=?1
                        AND {pending} AND upstream_pending=1)"
    ))?
    .exists(params![id, value])?)
}

pub(crate) fn insert_item(c: &rusqlite::Connection, item: &Item) -> rusqlite::Result<usize> {
    let state = item.reading_state;
    let read = state == ReadingState::Read;
    let last_read = item.last_read_at.filter(|_| state != ReadingState::Unread);
    c.prepare_cached(
        "INSERT OR IGNORE INTO items(id,source_id,account_id,upstream_id,kind,url,title,author,published_at,added_at,
            read,starred,series_id,chapter_index,current_version,excerpt,lang,text_len,progress,finished,last_read_at,chapter_level,reading_state)
         VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
    )?
    .execute(
        params![
            item.id, item.source_id, item.account_id, item.upstream_id, item.kind.as_str(), item.url, item.title,
            item.author, item.published_at, item.added_at, read, item.starred, item.series_id, item.chapter_index,
            item.current_version, item.excerpt, item.lang, item.text_len, state.progress(item.progress), read, last_read,
            item.chapter_level, state.as_str()
        ],
    )
}

/// A subscription that is gone takes its articles with it: FreshRSS deletes
/// them when a feed is unsubscribed from, and left listed here they would
/// be articles of no feed that the next refresh marks read and unstarred.
/// They are hidden the way deleted items are, so what only they used is
/// released; pages saved from them are items of their own and stay.
pub(crate) fn remove_source(conn: &rusqlite::Connection, id: &str) -> rusqlite::Result<()> {
    conn.execute(
        "UPDATE items SET deleted=1 WHERE source_id=? AND kind='feed'",
        [id],
    )?;
    conn.execute("DELETE FROM source_icons WHERE source_id=?", [id])?;
    conn.execute("DELETE FROM sources WHERE id=?", [id])?;
    Ok(())
}
