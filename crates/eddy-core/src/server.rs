//! Engine operations used by eddy-server. The server runs the same engine in
//! server role: its op log is the change feed clients pull from.

use eddy_model::{Op, ids::sha256_hex};

use crate::engine::Engine;
use crate::hub::plausible_hlc;
use crate::{EngineError, Result};

/// Outcome of a device's push.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct AppliedOps {
    /// Ops that won their merge.
    pub applied: u32,
    /// The server's cursor afterwards.
    pub cursor: i64,
    /// Ops refused for good: (op ID, reason).
    pub rejected: Vec<(String, String)>,
}

/// A page of the change feed for a device.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct OpsPage {
    pub ops: Vec<Op>,
    /// Where the next page starts.
    pub cursor: i64,
    /// There is more after this page.
    pub more: bool,
    /// The newest change the server has.
    pub head: i64,
    /// Live (compacted) ops remaining after `cursor`.
    pub remaining: i64,
}

/// Values in one pulled page add up to about this much.
const PULL_PAGE_BYTES: usize = 8 * 1024 * 1024;

/// What a server holds, for its admin page.
#[derive(Clone, Debug, Default, PartialEq)]
pub struct ServerOverview {
    pub feeds: u32,
    pub articles: u32,
    /// Bytes of stored content (articles, saved pages, books).
    pub content_bytes: u64,
    /// Older FreshRSS articles are still being loaded.
    pub loading_history: bool,
    pub last_refresh: Option<i64>,
    pub last_error: Option<String>,
}

impl Engine {
    pub fn server_overview(&self) -> Result<ServerOverview> {
        let inner = &self.inner;
        let feeds = inner
            .store
            .sources()?
            .iter()
            .filter(|s| s.kind == eddy_model::SourceKind::Feed)
            .count() as u32;
        Ok(ServerOverview {
            feeds,
            articles: inner.store.count_items(&eddy_store::ItemQuery::default())?,
            content_bytes: inner.store.blob_usage()?,
            loading_history: inner.backfilling.load(std::sync::atomic::Ordering::SeqCst),
            last_refresh: inner
                .store
                .meta_get("last_refresh")?
                .and_then(|v| v.parse().ok()),
            last_error: inner.store.meta_get("last_error")?,
        })
    }

    /// The FreshRSS account the server manages, if configured.
    pub fn server_account(&self) -> Option<eddy_model::Account> {
        self.inner.direct.read().as_ref().map(|d| d.account.clone())
    }

    /// Applies ops uploaded by `device`. Read/star changes on FreshRSS items
    /// are queued for the account and pushed in the background.
    ///
    /// An op the server cannot use (it does not parse, its value is wrong,
    /// its clock is far ahead) is refused on its own: the rest of the batch
    /// still applies, and the device stops sending that one.
    pub fn server_apply_ops(&self, device: &str, ops: &[serde_json::Value]) -> Result<AppliedOps> {
        let inner = &self.inner;
        let mut rejected = Vec::new();
        let mut parsed = Vec::with_capacity(ops.len());
        for raw in ops {
            let op_id = raw["op_id"].as_str().unwrap_or_default().to_string();
            let op: Op = match serde_json::from_value(raw.clone()) {
                Ok(op) => op,
                Err(_) => {
                    rejected.push((op_id, "这个版本的服务端不认识这种改动。".to_string()));
                    continue;
                }
            };
            if !plausible_hlc(&op.hlc) {
                rejected.push((op_id, "操作的时间戳超前太多，请检查设备时间。".to_string()));
                continue;
            }
            inner.clock.observe(&op.hlc);
            parsed.push(op);
        }
        let outcome = inner.store.apply_remote_batch(device, &parsed)?;
        for item_id in &outcome.version_item_ids {
            inner.index_current(item_id);
        }
        rejected.extend(outcome.rejected);
        if outcome.needs_push {
            inner.push_in_background();
        }
        inner.commit_index();
        Ok(AppliedOps {
            applied: outcome.applied,
            cursor: outcome.cursor,
            rejected,
        })
    }

    /// Whether the database answers, for health checks.
    pub fn server_healthy(&self) -> bool {
        self.inner.store.max_op_seq().is_ok()
    }

    /// A page of ops after `since`, at most `limit` of them and about
    /// `PULL_PAGE_BYTES` of values.
    pub fn server_ops_since(&self, since: i64, limit: u32) -> Result<OpsPage> {
        let limit = limit.clamp(1, 5000);
        let page = self
            .inner
            .store
            .ops_since_capped(since, limit, PULL_PAGE_BYTES)?;
        let head = self.inner.store.max_op_seq()?;
        let cursor = page.last().map(|(o, _)| o.seq).unwrap_or(since.max(0));
        let remaining = self.inner.store.count_ops_since(cursor)?;
        Ok(OpsPage {
            more: !page.is_empty() && remaining > 0,
            ops: page.into_iter().map(|(o, _)| o.op).collect(),
            cursor,
            head,
            remaining,
        })
    }

    pub fn server_cursor(&self) -> Result<i64> {
        Ok(self.inner.store.max_op_seq()?)
    }

    pub fn server_blob(&self, key: &str) -> Result<Option<(Vec<u8>, String)>> {
        let Some(bytes) = self.inner.store.get_blob(key)? else {
            return Ok(None);
        };
        let mime = self
            .inner
            .store
            .blob_mime(key)?
            .unwrap_or_else(|| "application/octet-stream".into());
        Ok(Some((bytes, mime)))
    }

    pub fn server_has_blob(&self, key: &str) -> Result<bool> {
        Ok(self.inner.store.has_blob(key)?)
    }

    /// Stores a blob uploaded by a client. Keys are content hashes, verified
    /// here so a device cannot overwrite content under another hash.
    pub fn server_put_blob(&self, key: &str, bytes: &[u8], mime: &str) -> Result<()> {
        if sha256_hex(bytes) != key {
            return Err(EngineError::Invalid("内容与哈希不符。".into()));
        }
        // Uploaded blobs are user content (saved pages); keep them.
        self.inner.store.put_blob_keyed(key, bytes, mime, true)?;
        Ok(())
    }
}
