use eddy_model::{Entity, Hlc, Item, Locator, Op, ReadingState, fields};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde_json::Value;

use crate::{Result, Store, StoreError};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum OpOrigin {
    Local,
    Remote,
}

#[derive(Clone, Debug, PartialEq)]
pub struct StoredOp {
    pub seq: i64,
    pub op: Op,
}

/// What applying one op of a pulled page did.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct RemoteApplied {
    /// It won the last-writer-wins comparison for its field.
    pub applied: bool,
    /// An item CREATE for an item this device already had.
    pub known: bool,
}

/// Outcome of applying a batch of client ops on the server in one transaction.
#[derive(Clone, Debug, Default)]
pub struct BatchApplied {
    pub applied: u32,
    pub needs_push: bool,
    pub version_item_ids: Vec<String>,
    pub rejected: Vec<(String, String)>,
    pub cursor: i64,
}

/// Recheck the assumptions behind a reading change under the write lock.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReadingGuard<'a> {
    Manual,
    UnreadOnly,
    FreshRss,
    Renderer {
        version: &'a str,
        state: ReadingState,
    },
}

/// On a server switch, skip bodies of completed FreshRSS articles the
/// server can recover upstream. Retain unread, in-progress and saved content.
const SKIPPABLE_REMOTE_FEED_BODY: &str = "
    origin = 'remote'
    AND (
      (entity = 'item' AND field IN ('create', 'version', 'meta') AND EXISTS (
          SELECT 1 FROM items i
          WHERE i.id = ops.entity_id
            AND i.upstream_id IS NOT NULL
            AND NOT (
              i.deleted = 0 AND (
                i.starred = 1
                OR i.reading_state IN ('unread','reading')
                OR EXISTS (SELECT 1 FROM annotations a WHERE a.item_id = i.id AND a.deleted = 0)
                OR EXISTS (SELECT 1 FROM item_tags t WHERE t.item_id = i.id AND t.state IN ('manual', 'auto'))
                OR EXISTS (SELECT 1 FROM content_versions cv WHERE cv.item_id = i.id AND cv.origin <> 'feed')
                OR EXISTS (SELECT 1 FROM ai_artifacts aa WHERE aa.item_id = i.id AND aa.sync = 1)
              )
            )
      ))
      OR
      (entity = 'content_version' AND field = 'create' AND EXISTS (
          SELECT 1 FROM content_versions cv
          JOIN items i ON i.id = cv.item_id
          WHERE cv.hash = ops.entity_id
            AND cv.origin = 'feed'
            AND i.upstream_id IS NOT NULL
            AND NOT (
              i.deleted = 0 AND (
                i.starred = 1
                OR i.reading_state IN ('unread','reading')
                OR EXISTS (SELECT 1 FROM annotations a WHERE a.item_id = i.id AND a.deleted = 0)
                OR EXISTS (SELECT 1 FROM item_tags t WHERE t.item_id = i.id AND t.state IN ('manual', 'auto'))
                OR EXISTS (SELECT 1 FROM content_versions cv2 WHERE cv2.item_id = i.id AND cv2.origin <> 'feed')
                OR EXISTS (SELECT 1 FROM ai_artifacts aa WHERE aa.item_id = i.id AND aa.sync = 1)
              )
            )
      ))
    )
";

impl Store {
    /// Records a local change in the log and applies it. `upstream_pending`
    /// marks changes that the direct upstream (FreshRSS) still has to receive.
    pub fn record_local(&self, op: &Op, upstream_pending: bool) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            apply(&tx, op, OpOrigin::Local, upstream_pending, None)?;
            tx.commit()?;
            Ok(())
        })
    }

    /// The two fields compact independently, but local writes commit together.
    pub fn record_local_reading(
        &self,
        guard: ReadingGuard<'_>,
        progress: Option<&Op>,
        state: Option<&Op>,
        upstream_pending: bool,
    ) -> Result<bool> {
        let Some(change) = state.or(progress) else {
            return Ok(false);
        };
        let id = &change.entity_id;
        self.with(|c| {
            let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let allowed = match guard {
                ReadingGuard::Manual => true,
                ReadingGuard::UnreadOnly => tx.prepare_cached(
                    "SELECT 1 FROM items WHERE id=? AND reading_state='unread'"
                )?.exists([id])?,
                ReadingGuard::Renderer { version, state } => tx.prepare_cached(
                    "SELECT 1 FROM items WHERE id=? AND current_version=? AND reading_state=?"
                )?.exists(params![id, version, state.as_str()])?,
                ReadingGuard::FreshRss => crate::items::upstream_differs(
                    &tx, id, fields::READING_STATE, change.value == "read",
                )?,
            };
            if !allowed {
                return Ok(false);
            }
            if let Some(op) = progress {
                if !apply(&tx, op, OpOrigin::Local, false, None)? {
                    return Ok(false);
                }
                tx.execute("INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    params![format!("local_progress:{id}"), serde_json::to_string(&op.value)?])?;
            }
            if let Some(op) = state
                && !apply(&tx, op, OpOrigin::Local, upstream_pending, None)? {
                return Ok(false);
            }
            tx.commit()?;
            Ok(true)
        })
    }

    /// Applies an op received from another device. Returns whether it won the
    /// last-writer-wins comparison for its field.
    pub fn apply_remote(&self, op: &Op) -> Result<bool> {
        self.apply_remote_from(op, None, false)
    }

    /// Applies an op from `device`; on a server, `upstream_pending` queues it
    /// for the FreshRSS account the server manages.
    pub fn apply_remote_from(
        &self,
        op: &Op,
        device: Option<&str>,
        upstream_pending: bool,
    ) -> Result<bool> {
        self.with(|c| {
            let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let applied = apply(&tx, op, OpOrigin::Remote, upstream_pending, device)?;
            tx.commit()?;
            Ok(applied)
        })
    }

    /// Applies a batch of ops uploaded by `device` in one SQLite transaction,
    /// isolating per-op data errors with savepoints so one bad op is rejected
    /// without holding up the rest of the batch.
    pub fn apply_remote_batch(&self, device: &str, ops: &[Op]) -> Result<BatchApplied> {
        self.with(|c| {
            // BEGIN IMMEDIATE acquires the write lock up front so SQLite waits
            // on busy_timeout instead of throwing SQLITE_BUSY on a deferred
            // read-to-write lock upgrade when another connection writes concurrently.
            let mut tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let mut out = BatchApplied::default();
            for op in ops {
                let upstream_pending = op.entity == Entity::Item
                    && matches!(
                        op.field.as_str(),
                        fields::READING_STATE | fields::READ | fields::STARRED
                    )
                    && tx
                        .prepare_cached(
                            "SELECT 1 FROM items WHERE id=? AND upstream_id IS NOT NULL",
                        )?
                        .exists([&op.entity_id])?;
                let sp = tx.savepoint()?;
                match apply(&sp, op, OpOrigin::Remote, upstream_pending, Some(device)) {
                    Ok(applied) => {
                        sp.commit()?;
                        if applied {
                            out.applied += 1;
                            out.needs_push |= upstream_pending;
                            if op.entity == Entity::Item && op.field == fields::VERSION {
                                out.version_item_ids.push(op.entity_id.clone());
                            }
                        }
                    }
                    Err(e @ (StoreError::Invalid(_) | StoreError::Json(_))) => {
                        drop(sp);
                        out.rejected.push((op.op_id.clone(), e.to_string()));
                    }
                    Err(e) => return Err(e),
                }
            }
            out.cursor = max_op_seq_tx(&tx)?;
            tx.commit()?;
            Ok(out)
        })
    }

    /// Applies a page of ops received from the server in one transaction,
    /// and moves the pull cursor (`cursor`: meta key and value) with it, so
    /// a page is either wholly applied and counted or not at all.
    ///
    /// Per op: whether it won, and for an item CREATE whether the item was
    /// already here.
    pub fn apply_remote_page(
        &self,
        ops: &[Op],
        cursor: Option<(&str, &str)>,
    ) -> Result<Vec<RemoteApplied>> {
        self.with(|c| {
            let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            let mut out = Vec::with_capacity(ops.len());
            for op in ops {
                let known = op.entity == Entity::Item
                    && op.field == fields::CREATE
                    && tx
                        .prepare_cached("SELECT 1 FROM items WHERE id=?")?
                        .exists([&op.entity_id])?;
                let applied = apply(&tx, op, OpOrigin::Remote, false, None)?;
                out.push(RemoteApplied { applied, known });
            }
            if let Some((key, value)) = cursor {
                tx.execute(
                    "INSERT INTO meta(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    params![key, value],
                )?;
            }
            tx.commit()?;
            Ok(out)
        })
    }

    /// The change feed: ops after `seq`, with the device each came from.
    pub fn ops_since(&self, seq: i64, limit: u32) -> Result<Vec<(StoredOp, Option<String>)>> {
        self.ops_since_capped(seq, limit, usize::MAX)
    }

    /// `ops_since`, stopping once the values add up to `max_bytes` (always
    /// returning at least one op), so one page stays a reasonable size.
    pub fn ops_since_capped(
        &self,
        seq: i64,
        limit: u32,
        max_bytes: usize,
    ) -> Result<Vec<(StoredOp, Option<String>)>> {
        self.with(|c| {
            let mut stmt = c.prepare_cached(
                "SELECT seq, op_id, hlc, entity, entity_id, field, value, device FROM ops WHERE seq>? ORDER BY seq LIMIT ?",
            )?;
            let mut rows = stmt.query(params![seq, limit])?;
            let mut out = Vec::new();
            let mut bytes = 0usize;
            while let Some(r) = rows.next()? {
                if bytes >= max_bytes && !out.is_empty() {
                    break;
                }
                let value: String = r.get(6)?;
                bytes += value.len();
                let (Ok(hlc), Some(entity)) = (
                    r.get::<_, String>(2)?.parse(),
                    Entity::parse(&r.get::<_, String>(3)?),
                ) else {
                    continue;
                };
                let op = Op {
                    op_id: r.get(1)?,
                    hlc,
                    entity,
                    entity_id: r.get(4)?,
                    field: r.get(5)?,
                    value: serde_json::from_str(&value)?,
                };
                out.push((StoredOp { seq: r.get(0)?, op }, r.get(7)?));
            }
            Ok(out)
        })
    }

    pub fn max_op_seq(&self) -> Result<i64> {
        self.with(|c| Ok(max_op_seq_tx(c)?))
    }

    /// Number of live (compacted) ops after `seq`.
    pub fn count_ops_since(&self, seq: i64) -> Result<i64> {
        self.with(|c| Ok(c.query_row("SELECT COUNT(*) FROM ops WHERE seq>?", [seq], |r| r.get(0))?))
    }

    pub fn upstream_pending(&self) -> Result<Vec<StoredOp>> {
        self.query_ops("WHERE upstream_pending=1 ORDER BY seq", u32::MAX)
    }

    pub fn clear_upstream_pending(&self, seqs: &[i64]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            for seq in seqs {
                tx.execute("UPDATE ops SET upstream_pending=0 WHERE seq=?", [seq])?;
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Local ops not yet sent to a sync server, oldest first.
    pub fn unuploaded_ops(&self, limit: u32) -> Result<Vec<StoredOp>> {
        self.query_ops("WHERE uploaded=0 ORDER BY seq", limit)
    }

    pub fn mark_uploaded(&self, seqs: &[i64]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            for seq in seqs {
                tx.execute("UPDATE ops SET uploaded=1 WHERE seq=?", [seq])?;
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Ops the server refused (it will never accept them): kept in the log,
    /// never sent again.
    pub fn mark_rejected(&self, op_ids: &[String]) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction()?;
            for id in op_ids {
                tx.execute("UPDATE ops SET uploaded=2 WHERE op_id=?", [id])?;
            }
            tx.commit()?;
            Ok(())
        })
    }

    /// Queues refused ops again (the server changed and may accept them).
    pub fn retry_rejected(&self) -> Result<()> {
        self.with(|c| {
            c.execute("UPDATE ops SET uploaded=0 WHERE uploaded=2", [])?;
            Ok(())
        })
    }

    /// (waiting to upload, refused by the server), AI results included in
    /// the first.
    pub fn upload_counts(&self) -> Result<(u32, u32)> {
        self.with(|c| {
            let pending: u32 =
                c.query_row("SELECT COUNT(*) FROM ops WHERE uploaded=0", [], |r| {
                    r.get(0)
                })?;
            let artifacts: u32 = c.query_row(
                "SELECT COUNT(*) FROM ai_artifacts WHERE sync=1 AND uploaded=0",
                [],
                |r| r.get(0),
            )?;
            let rejected: u32 =
                c.query_row("SELECT COUNT(*) FROM ops WHERE uploaded=2", [], |r| {
                    r.get(0)
                })?;
            Ok((pending + artifacts, rejected))
        })
    }

    /// Queues the current winning state (and synced AI results) for upload to
    /// a server this device has not synced with before.
    ///
    /// Historical FreshRSS article bodies pulled from an earlier server are
    /// skipped unless the user interacted with the article (starred, annotated,
    /// tagged, fetched full text, in progress, or saved synced AI results): the
    /// new server pulls ordinary FreshRSS articles from FreshRSS directly.
    pub fn reset_uploaded(&self) -> Result<()> {
        self.with(|c| {
            let tx = c.transaction_with_behavior(TransactionBehavior::Immediate)?;
            tx.execute(
                &format!(
                    "UPDATE ops SET uploaded = CASE WHEN ({SKIPPABLE_REMOTE_FEED_BODY}) THEN 1 ELSE 0 END"
                ),
                [],
            )?;
            tx.execute("UPDATE ai_artifacts SET uploaded=0 WHERE sync=1", [])?;
            tx.commit()?;
            Ok(())
        })
    }

    /// Local read/star changes the server never received become FreshRSS's
    /// to receive (leaving server mode).
    pub fn requeue_unuploaded_for_upstream(&self) -> Result<()> {
        self.with(|c| {
            c.execute(
                "UPDATE ops SET upstream_pending=1
                 WHERE uploaded=0 AND origin='local' AND entity='item' AND field IN ('reading_state','read','starred')
                   AND entity_id IN (SELECT id FROM items WHERE upstream_id IS NOT NULL)
                   AND hlc=(SELECT hlc FROM field_clock f WHERE f.entity=ops.entity
                            AND f.entity_id=ops.entity_id AND f.field=ops.field)",
                [],
            )?;
            Ok(())
        })
    }

    /// The newest timestamp in the log, to seed the clock after a restart.
    pub fn max_hlc(&self) -> Result<Option<Hlc>> {
        self.with(|c| {
            // Compaction only replaces a winner with a strictly newer one at
            // a higher seq. The previous maximum therefore remains a lower
            // bound, even if its row has gone. The last seq alone isn't enough:
            // remote operations can arrive out of timestamp order.
            let readonly = c.is_readonly("main")?;
            let tx = c.transaction_with_behavior(if readonly {
                TransactionBehavior::Deferred
            } else {
                TransactionBehavior::Immediate
            })?;
            let end = max_op_seq_tx(&tx)?;
            let checkpoint = tx
                .query_row(
                    "SELECT value FROM meta WHERE key='hlc_checkpoint'",
                    [],
                    |r| r.get::<_, String>(0),
                )
                .optional()?
                .and_then(|raw| serde_json::from_str::<(i64, Hlc)>(&raw).ok())
                .filter(|(seq, _)| (1..=end).contains(seq));
            let latest = if let Some((seq, previous)) = checkpoint {
                if seq == end {
                    return Ok(Some(previous));
                }
                let delta: Option<String> =
                    tx.query_row("SELECT MAX(hlc) FROM ops WHERE seq > ?", [seq], |r| {
                        r.get(0)
                    })?;
                Some(previous).max(delta.and_then(|s| s.parse().ok()))
            } else {
                // The same winning clocks without the (potentially very large)
                // article payloads. Bootstrap once for pre-checkpoint libraries.
                let raw: Option<String> =
                    tx.query_row("SELECT MAX(hlc) FROM field_clock", [], |r| r.get(0))?;
                raw.and_then(|s| s.parse().ok())
            };
            if !readonly && let Some(clock) = &latest {
                tx.execute(
                    "INSERT INTO meta(key,value) VALUES('hlc_checkpoint',?)
                     ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                    [serde_json::to_string(&(end, clock))?],
                )?;
            }
            tx.commit()?;
            Ok(latest)
        })
    }

    /// Current winning timestamp for a field, if any op touched it.
    pub fn field_clock(&self, entity: Entity, entity_id: &str, field: &str) -> Result<Option<Hlc>> {
        let raw: Option<String> = self.with(|c| {
            Ok(c.query_row(
                "SELECT hlc FROM field_clock WHERE entity=? AND entity_id=? AND field=?",
                params![entity.as_str(), entity_id, field],
                |r| r.get(0),
            )
            .optional()?)
        })?;
        Ok(raw.and_then(|s| s.parse().ok()))
    }

    fn query_ops(&self, tail: &str, limit: u32) -> Result<Vec<StoredOp>> {
        self.with(|c| {
            let mut stmt = c.prepare(&format!(
                "SELECT seq, op_id, hlc, entity, entity_id, field, value FROM ops {tail} LIMIT {limit}"
            ))?;
            let rows = stmt.query_map([], |r| {
                Ok((
                    r.get::<_, i64>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                    r.get::<_, String>(5)?,
                    r.get::<_, String>(6)?,
                ))
            })?;
            let mut out = Vec::new();
            for row in rows {
                let (seq, op_id, hlc, entity, entity_id, field, value) = row?;
                let (Ok(hlc), Some(entity)) = (hlc.parse(), Entity::parse(&entity)) else { continue };
                out.push(StoredOp { seq, op: Op { op_id, hlc, entity, entity_id, field, value: serde_json::from_str(&value)? } });
            }
            Ok(out)
        })
    }
}

fn max_op_seq_tx(c: &rusqlite::Connection) -> rusqlite::Result<i64> {
    c.query_row(
        "SELECT MAX(
            COALESCE((SELECT MAX(seq) FROM ops), 0),
            COALESCE((SELECT seq FROM sqlite_sequence WHERE name='ops'), 0)
         )",
        [],
        |r| r.get(0),
    )
}

fn apply(
    tx: &Connection,
    op: &Op,
    origin: OpOrigin,
    upstream_pending: bool,
    device: Option<&str>,
) -> Result<bool> {
    // The statements every op runs are compiled once per connection, not
    // once per op: a first sync applies hundreds of thousands.
    let current: Option<String> = tx
        .prepare_cached("SELECT hlc FROM field_clock WHERE entity=? AND entity_id=? AND field=?")?
        .query_row(params![op.entity.as_str(), op.entity_id, op.field], |r| {
            r.get(0)
        })
        .optional()?;
    if let Some(current) = current.and_then(|s| s.parse::<Hlc>().ok())
        && current >= op.hlc
    {
        return Ok(false);
    }
    if tx
        .prepare_cached("SELECT 1 FROM ops WHERE op_id=?")?
        .exists([&op.op_id])?
    {
        return Ok(false);
    }
    // An orphaned legacy op may arrive after protocol 5 state. Never
    // queue its independent read bit for FreshRSS over the new state.
    if op.entity == Entity::Item
        && matches!(op.field.as_str(), fields::READ | fields::FINISHED)
        && has_reading_state(tx, &op.entity_id)?
    {
        return Ok(false);
    }
    // Pull can immediately echo an older upload. Its log entry still
    // advances the clock, but must not replace a newer pending generation.
    let pending_artifact = origin == OpOrigin::Remote
        && op.entity == Entity::Artifact
        && tx
            .prepare_cached("SELECT 1 FROM ai_artifacts WHERE key=? AND sync=1 AND uploaded=0")?
            .exists([&op.entity_id])?;
    // Compact in place: only the winning change per (entity, entity_id, field)
    // stays in the log. On the server the new row gets a strictly higher `seq`,
    // so incremental pulls never miss the latest value.
    tx.prepare_cached("DELETE FROM ops WHERE entity=? AND entity_id=? AND field=?")?
        .execute(params![op.entity.as_str(), op.entity_id, op.field])?;
    tx.prepare_cached(
        "INSERT INTO ops(op_id,hlc,entity,entity_id,field,value,origin,uploaded,upstream_pending,device)
         VALUES(?,?,?,?,?,?,?,?,?,?)",
    )?.execute(
        params![
            op.op_id,
            op.hlc.to_string(),
            op.entity.as_str(),
            op.entity_id,
            op.field,
            serde_json::to_string(&op.value)?,
            if origin == OpOrigin::Local { "local" } else { "remote" },
            origin == OpOrigin::Remote,
            upstream_pending,
            device,
        ],
    )?;
    tx.prepare_cached(
        "INSERT INTO field_clock(entity,entity_id,field,hlc) VALUES(?,?,?,?)
         ON CONFLICT(entity,entity_id,field) DO UPDATE SET hlc=excluded.hlc",
    )?
    .execute(params![
        op.entity.as_str(),
        op.entity_id,
        op.field,
        op.hlc.to_string()
    ])?;
    // A rejected effect rolls the log and field clock back with it.
    if !pending_artifact {
        effect(tx, op)?;
    }
    Ok(true)
}

/// Re-applies any already-stored winning ops for `item` right after it is
/// inserted into `items`, so state ops (read, starred, finished, progress…)
/// that arrived before `Item/create` or before a FreshRSS ingest still win.
/// When `mark_upstream` is true (server ingesting a FreshRSS item), client
/// read/starred ops that differ from FreshRSS's state are queued to push back.
pub(crate) fn reapply_existing_item_ops(
    tx: &Connection,
    item: &Item,
    mark_upstream: bool,
) -> Result<bool> {
    let existing: Vec<(Op, Option<String>)> = {
        let mut stmt = tx.prepare_cached(
            "SELECT op_id, hlc, entity, entity_id, field, value, device
             FROM ops
             WHERE (entity = 'item' AND entity_id = ?1 AND field <> 'create')
                OR (entity = 'progress' AND entity_id = ?1)
             ORDER BY seq",
        )?;
        let mut rows = stmt.query([&item.id])?;
        let mut out = Vec::new();
        while let Some(r) = rows.next()? {
            let (Ok(hlc), Some(entity)) = (
                r.get::<_, String>(1)?.parse(),
                Entity::parse(&r.get::<_, String>(2)?),
            ) else {
                continue;
            };
            let value_raw: String = r.get(5)?;
            let Ok(value) = serde_json::from_str(&value_raw) else {
                continue;
            };
            out.push((
                Op {
                    op_id: r.get(0)?,
                    hlc,
                    entity,
                    entity_id: r.get(3)?,
                    field: r.get(4)?,
                    value,
                },
                r.get(6)?,
            ));
        }
        out
    };
    let mut queued_upstream = false;
    for (op, device) in existing {
        effect(tx, &op)?;
        if mark_upstream
            && device.is_some()
            && op.entity == Entity::Item
            && ((op.field == fields::READING_STATE && (op.value == "read") != item.read)
                || (op.field == fields::READ && op.value.as_bool() == Some(!item.read))
                || (op.field == fields::STARRED && op.value.as_bool() == Some(!item.starred)))
        {
            tx.prepare_cached("UPDATE ops SET upstream_pending=1 WHERE op_id=?")?
                .execute([&op.op_id])?;
            queued_upstream = true;
        }
    }
    Ok(queued_upstream)
}

fn bool_value(v: &Value) -> Result<bool> {
    v.as_bool()
        .ok_or_else(|| StoreError::Invalid("expected boolean".into()))
}

fn str_value(v: &Value) -> Result<&str> {
    v.as_str()
        .ok_or_else(|| StoreError::Invalid("expected string".into()))
}

fn has_reading_state(tx: &Connection, id: &str) -> rusqlite::Result<bool> {
    tx.prepare_cached(
        "SELECT 1 FROM field_clock WHERE entity='item' AND entity_id=? AND field='reading_state'",
    )?
    .exists([id])
}

/// Project the winning state and position together. The raw locator lives
/// separately so marking an item read never loses the review position.
pub(crate) fn set_reading_state(tx: &Connection, id: &str, state: ReadingState) -> Result<()> {
    let position: Option<(f64, i64)> = tx
        .prepare_cached(
            "SELECT progression, updated_at FROM progress WHERE item_id=?
                         AND json_extract(locator,'$.position.block_id') IS NOT ''",
        )?
        .query_row([id], |r| Ok((r.get(0)?, r.get(1)?)))
        .optional()?;
    let read = state == ReadingState::Read;
    let progress = state.progress(position.map_or(0.0, |p| p.0));
    let last_read = position
        .filter(|_| state != ReadingState::Unread)
        .map(|p| p.1);
    tx.prepare_cached(
        "UPDATE items SET reading_state=?1, read=?2, finished=?2, progress=?3, last_read_at=?4 WHERE id=?5"
    )?.execute(params![state.as_str(),read,progress,last_read,id])?;
    Ok(())
}

fn effect(tx: &Connection, op: &Op) -> Result<()> {
    let id = op.entity_id.as_str();
    let v = &op.value;
    match (op.entity, op.field.as_str()) {
        (Entity::Item, fields::CREATE) => {
            let mut item: Item = serde_json::from_value(v.clone())?;
            // Old CREATE snapshots remain in the compacted log indefinitely.
            if v.get(fields::READING_STATE).is_none() {
                item.reading_state = if item.finished || (item.read && item.progress == 0.0) {
                    ReadingState::Read
                } else if item.progress > 0.0 {
                    ReadingState::Reading
                } else {
                    ReadingState::Unread
                };
            }
            if crate::items::insert_item(tx, &item)? > 0 {
                reapply_existing_item_ops(tx, &item, false)?;
            }
        }
        (Entity::Item, fields::READING_STATE) => {
            set_reading_state(tx, id, serde_json::from_value(v.clone())?)?;
        }
        (Entity::Item, fields::READ | fields::FINISHED) => {
            // Legacy operations can precede their CREATE during an upgrade.
            let read = bool_value(v)?;
            if !has_reading_state(tx, id)? {
                set_reading_state(tx, id, ReadingState::from_upstream(read))?;
            }
        }
        (Entity::Item, fields::STARRED) => {
            tx.execute(
                "UPDATE items SET starred=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::Item, fields::DELETED) => {
            tx.execute(
                "UPDATE items SET deleted=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::Item, fields::TITLE) => {
            tx.execute(
                "UPDATE items SET title=? WHERE id=?",
                params![str_value(v)?, id],
            )?;
        }
        (Entity::Item, fields::VERSION) => {
            tx.prepare_cached("UPDATE items SET current_version=? WHERE id=?")?
                .execute(params![str_value(v)?, id])?;
        }
        (Entity::Item, fields::SERIES) => {
            let series = v.get("series_id").and_then(Value::as_str);
            let index = v.get("chapter_index").and_then(Value::as_i64);
            let level = v.get("chapter_level").and_then(Value::as_i64).unwrap_or(0);
            tx.execute(
                "UPDATE items SET series_id=?, chapter_index=?, chapter_level=? WHERE id=?",
                params![series, index, level, id],
            )?;
        }
        (Entity::Progress, fields::LOCATOR) => {
            let locator: Locator = serde_json::from_value(v.clone())?;
            tx.execute(
                "INSERT INTO progress(item_id,locator,progression,updated_at,device) VALUES(?,?,?,?,?)
                 ON CONFLICT(item_id) DO UPDATE SET locator=excluded.locator, progression=excluded.progression,
                   updated_at=excluded.updated_at, device=excluded.device",
                params![id, serde_json::to_string(&locator)?, locator.progression, op.hlc.wall_ms as i64, op.hlc.node],
            )?;
            // The position and the state have independent clocks. In
            // particular a review scroll must never undo a completed read.
            // With no state op yet (legacy or split sync page), derive the
            // initial state from the position unless already complete.
            let current: Option<String> = tx
                .prepare_cached("SELECT reading_state FROM items WHERE id=?")?
                .query_row([id], |r| r.get(0))
                .optional()?;
            if let Some(mut state) = current.as_deref().and_then(ReadingState::parse) {
                if state != ReadingState::Read && !has_reading_state(tx, id)? {
                    state = if locator.progression >= 1.0 {
                        ReadingState::Read
                    } else if locator.progression > 0.0 {
                        ReadingState::Reading
                    } else {
                        ReadingState::Unread
                    };
                }
                set_reading_state(tx, id, state)?;
            }
        }
        (Entity::Annotation, fields::CREATE) => {
            tx.execute(
                "INSERT OR IGNORE INTO annotations(id,item_id,locator,kind,color,note,created_at) VALUES(?,?,?,?,?,?,?)",
                params![
                    id,
                    v.get("item_id").and_then(Value::as_str),
                    v.get("locator").map(|l| l.to_string()),
                    v.get("kind").and_then(Value::as_str).unwrap_or("highlight"),
                    v.get("color").and_then(Value::as_str),
                    v.get("note").and_then(Value::as_str),
                    op.hlc.wall_ms as i64
                ],
            )?;
        }
        (Entity::Annotation, "note") => {
            tx.execute(
                "UPDATE annotations SET note=? WHERE id=?",
                params![v.as_str(), id],
            )?;
        }
        (Entity::Annotation, fields::DELETED) => {
            tx.execute(
                "UPDATE annotations SET deleted=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::Tag, fields::CREATE) => {
            let name = v.get("name").and_then(Value::as_str).unwrap_or_default();
            tx.execute(
                "INSERT INTO tags(id,name,created_at) VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET deleted=0",
                params![id, name, op.hlc.wall_ms as i64],
            )?;
        }
        (Entity::Tag, fields::TITLE) => {
            tx.execute(
                "UPDATE tags SET name=? WHERE id=?",
                params![str_value(v)?, id],
            )?;
        }
        (Entity::Tag, fields::DELETED) => {
            tx.execute(
                "UPDATE tags SET deleted=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::ItemTag, fields::STATE) => {
            let (item_id, tag_id) = id
                .split_once('|')
                .ok_or_else(|| StoreError::Invalid("bad item_tag id".into()))?;
            tx.execute(
                "INSERT INTO item_tags(item_id,tag_id,state) VALUES(?,?,?)
                 ON CONFLICT(item_id,tag_id) DO UPDATE SET state=excluded.state",
                params![item_id, tag_id, str_value(v)?],
            )?;
        }
        (Entity::Series, fields::CREATE) => {
            tx.execute(
                "INSERT OR IGNORE INTO series(id,title,toc_url,created_at,author,cover) VALUES(?,?,?,?,?,?)",
                params![
                    id,
                    v.get("title").and_then(Value::as_str).unwrap_or("Series"),
                    v.get("toc_url").and_then(Value::as_str),
                    op.hlc.wall_ms as i64,
                    v.get("author").and_then(Value::as_str),
                    v.get("cover").and_then(Value::as_str)
                ],
            )?;
        }
        (Entity::Series, fields::TITLE) => {
            tx.execute(
                "UPDATE series SET title=? WHERE id=?",
                params![str_value(v)?, id],
            )?;
        }
        (Entity::Series, fields::DELETED) => {
            tx.execute(
                "UPDATE series SET deleted=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::Source, fields::FULL_TEXT) => {
            tx.execute(
                "UPDATE sources SET full_text=? WHERE id=?",
                params![str_value(v)?, id],
            )?;
        }
        (Entity::Source, fields::GALLERY) => {
            tx.execute(
                "UPDATE sources SET gallery=? WHERE id=?",
                params![bool_value(v)?, id],
            )?;
        }
        (Entity::Source, fields::CREATE) => {
            let s: eddy_model::Source = serde_json::from_value(v.clone())?;
            tx.execute(
                "INSERT INTO sources(id,account_id,upstream_id,kind,title,category,site_url,full_text,truncated,gallery,updated_at)
                 VALUES(?,?,?,?,?,?,?,?,?,?,?)
                 ON CONFLICT(id) DO UPDATE SET title=excluded.title, category=excluded.category,
                   site_url=excluded.site_url, truncated=excluded.truncated, updated_at=excluded.updated_at",
                params![s.id, s.account_id, s.upstream_id, s.kind.as_str(), s.title, s.category, s.site_url, s.full_text.as_str(), s.truncated, s.gallery, op.hlc.wall_ms as i64],
            )?;
        }
        (Entity::Source, fields::DELETED) => {
            if bool_value(v)? {
                crate::items::remove_source(tx, id)?;
            }
        }
        (Entity::ContentVersion, fields::CREATE) => {
            let cv: eddy_model::ContentVersion = serde_json::from_value(v.clone())?;
            tx.prepare_cached(
                "INSERT OR IGNORE INTO content_versions(hash,item_id,origin,source_url,raw_blob,raw_mime,doc_blob,doc_schema,text_len,created_at)
                 VALUES(?,?,?,?,?,?,?,?,?,?)",
            )?.execute(
                params![cv.hash, cv.item_id, cv.origin.as_str(), cv.source_url, cv.raw_blob, cv.raw_mime, cv.doc_blob, cv.doc_schema, cv.text_len, cv.created_at],
            )?;
        }
        (Entity::Item, "meta") => {
            tx.prepare_cached(
                "UPDATE items SET excerpt=?, text_len=?, lang=COALESCE(?,lang) WHERE id=?",
            )?
            .execute(params![
                v.get("excerpt").and_then(Value::as_str),
                v.get("text_len").and_then(Value::as_i64).unwrap_or(0),
                v.get("lang").and_then(Value::as_str),
                id
            ])?;
        }
        (Entity::Artifact, fields::CREATE) => {
            let get = |k: &str| v.get(k).and_then(Value::as_str);
            tx.execute(
                "INSERT INTO ai_artifacts(key,item_id,kind,content_hash,lang,model,payload,sync,uploaded,created_at)
                 VALUES(?,?,?,?,?,?,?,1,1,?)
                 ON CONFLICT(key) DO UPDATE SET payload=excluded.payload, model=excluded.model, sync=1, uploaded=1, created_at=excluded.created_at",
                params![id, get("item_id"), get("kind"), get("content_hash"), get("lang"), get("model"), get("payload"), op.hlc.wall_ms as i64],
            )?;
        }
        (Entity::Setting, fields::VALUE) => {
            tx.execute(
                "INSERT INTO settings(key,value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                params![id, v.to_string()],
            )?;
        }
        // Ops from newer clients stay in the log (and keep syncing) even when
        // this version has no effect for them.
        _ => {}
    }
    Ok(())
}
