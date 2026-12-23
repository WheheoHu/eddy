use rusqlite::Connection;

/// Ordered migrations; `PRAGMA user_version` records how many have run.
const MIGRATIONS: &[&str] = &[
    // 1: core client schema
    r#"
    CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE settings(key TEXT PRIMARY KEY, value TEXT NOT NULL);
    CREATE TABLE accounts(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, base_url TEXT NOT NULL,
        username TEXT NOT NULL, created_at INTEGER NOT NULL);
    CREATE TABLE sources(
        id TEXT PRIMARY KEY, account_id TEXT, upstream_id TEXT, kind TEXT NOT NULL,
        title TEXT NOT NULL, category TEXT, site_url TEXT,
        full_text TEXT NOT NULL DEFAULT 'auto', truncated INTEGER NOT NULL DEFAULT 0,
        updated_at INTEGER NOT NULL);
    CREATE TABLE items(
        id TEXT PRIMARY KEY, source_id TEXT, account_id TEXT, upstream_id TEXT,
        kind TEXT NOT NULL, url TEXT, title TEXT NOT NULL, author TEXT,
        published_at INTEGER NOT NULL, added_at INTEGER NOT NULL,
        read INTEGER NOT NULL DEFAULT 0, starred INTEGER NOT NULL DEFAULT 0,
        series_id TEXT, chapter_index INTEGER, current_version TEXT,
        excerpt TEXT, lang TEXT, text_len INTEGER NOT NULL DEFAULT 0,
        progress REAL NOT NULL DEFAULT 0, finished INTEGER NOT NULL DEFAULT 0,
        last_read_at INTEGER, deleted INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX items_published ON items(published_at DESC);
    CREATE INDEX items_source ON items(source_id, published_at DESC);
    CREATE INDEX items_upstream ON items(account_id, upstream_id);
    CREATE INDEX items_series ON items(series_id, chapter_index);
    CREATE TABLE content_versions(
        hash TEXT PRIMARY KEY, item_id TEXT NOT NULL, origin TEXT NOT NULL,
        source_url TEXT, raw_blob TEXT NOT NULL, raw_mime TEXT NOT NULL,
        doc_blob TEXT, doc_schema INTEGER, text_len INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL);
    CREATE INDEX content_versions_item ON content_versions(item_id);
    CREATE TABLE blobs(
        key TEXT PRIMARY KEY, size INTEGER NOT NULL, mime TEXT,
        pinned INTEGER NOT NULL DEFAULT 0, last_access INTEGER NOT NULL);
    CREATE TABLE ops(
        seq INTEGER PRIMARY KEY AUTOINCREMENT, op_id TEXT NOT NULL UNIQUE,
        hlc TEXT NOT NULL, entity TEXT NOT NULL, entity_id TEXT NOT NULL,
        field TEXT NOT NULL, value TEXT NOT NULL, origin TEXT NOT NULL,
        uploaded INTEGER NOT NULL DEFAULT 0, upstream_pending INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX ops_pending ON ops(upstream_pending) WHERE upstream_pending = 1;
    CREATE INDEX ops_unuploaded ON ops(uploaded) WHERE uploaded = 0;
    CREATE TABLE field_clock(
        entity TEXT NOT NULL, entity_id TEXT NOT NULL, field TEXT NOT NULL,
        hlc TEXT NOT NULL, PRIMARY KEY(entity, entity_id, field));
    CREATE TABLE progress(
        item_id TEXT PRIMARY KEY, locator TEXT NOT NULL, progression REAL NOT NULL,
        updated_at INTEGER NOT NULL, device TEXT);
    CREATE TABLE annotations(
        id TEXT PRIMARY KEY, item_id TEXT NOT NULL, locator TEXT NOT NULL,
        kind TEXT NOT NULL, color TEXT, note TEXT, created_at INTEGER NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE tags(
        id TEXT PRIMARY KEY, name TEXT NOT NULL, created_at INTEGER NOT NULL,
        deleted INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE item_tags(
        item_id TEXT NOT NULL, tag_id TEXT NOT NULL, state TEXT NOT NULL,
        PRIMARY KEY(item_id, tag_id));
    CREATE TABLE tag_suggestions(
        item_id TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(item_id, name));
    CREATE TABLE series(
        id TEXT PRIMARY KEY, title TEXT NOT NULL, toc_url TEXT,
        created_at INTEGER NOT NULL, deleted INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE ai_artifacts(
        key TEXT PRIMARY KEY, item_id TEXT NOT NULL, kind TEXT NOT NULL,
        content_hash TEXT NOT NULL, lang TEXT, model TEXT, payload TEXT NOT NULL,
        sync INTEGER NOT NULL DEFAULT 0, uploaded INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL);
    CREATE INDEX ai_artifacts_item ON ai_artifacts(item_id, kind);
    CREATE TABLE ai_usage(day TEXT PRIMARY KEY, count INTEGER NOT NULL);
    "#,
    // 2: sync. The ops table doubles as the server's change feed (seq is the
    // cursor); `device` records which device an op came from.
    r#"
    ALTER TABLE ops ADD COLUMN device TEXT;
    CREATE TABLE devices(
        id TEXT PRIMARY KEY, name TEXT NOT NULL, token_hash TEXT NOT NULL UNIQUE,
        created_at INTEGER NOT NULL, last_seen INTEGER);
    CREATE TABLE pairing_codes(code_hash TEXT PRIMARY KEY, expires_at INTEGER NOT NULL);
    CREATE TABLE server_config(key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at INTEGER NOT NULL);
    "#,
    // 3: imported books
    r#"
    ALTER TABLE series ADD COLUMN author TEXT;
    ALTER TABLE series ADD COLUMN cover TEXT;
    CREATE INDEX content_versions_raw ON content_versions(raw_blob);
    CREATE INDEX content_versions_source ON content_versions(source_url);
    "#,
    // 4: freeing files after deletion looks blobs up from both columns and
    // starts from the few deleted items
    r#"
    CREATE INDEX content_versions_doc ON content_versions(doc_blob);
    CREATE INDEX items_deleted ON items(id) WHERE deleted = 1;
    "#,
    // 5: Gallery. Resolved media is local and derivable, so it is not synced.
    r#"
    ALTER TABLE sources ADD COLUMN gallery INTEGER NOT NULL DEFAULT 0;
    CREATE TABLE media_sets(
        item_id TEXT PRIMARY KEY, json TEXT NOT NULL, status TEXT NOT NULL,
        resolved_at INTEGER NOT NULL);
    "#,
    // 6: Chapters know their depth in the series' table of contents.
    r#"
    ALTER TABLE items ADD COLUMN chapter_level INTEGER NOT NULL DEFAULT 0;
    "#,
    // 7: Local/server background Video-to-Book job queue (device-local, not in OpLog).
    r#"
    CREATE TABLE video_jobs(
        id TEXT PRIMARY KEY,
        source TEXT NOT NULL,
        title TEXT NOT NULL,
        pipeline TEXT NOT NULL,
        transcript_policy TEXT NOT NULL,
        target_language TEXT NOT NULL,
        phase TEXT NOT NULL,
        status TEXT NOT NULL,
        completed_chapters INTEGER NOT NULL DEFAULT 0,
        total_chapters INTEGER NOT NULL DEFAULT 0,
        detail TEXT NOT NULL DEFAULT '',
        error TEXT,
        result_series_id TEXT,
        result_item_id TEXT,
        created_at INTEGER NOT NULL,
        updated_at INTEGER NOT NULL
    );
    CREATE INDEX video_jobs_created ON video_jobs(created_at DESC);
    "#,
    // 8: The icon found for a feed's site, or that none was (blob_key NULL),
    // and when that was looked for. Local and derivable, so it is not synced.
    r#"
    CREATE TABLE source_icons(
        source_id TEXT PRIMARY KEY, blob_key TEXT, checked_at INTEGER NOT NULL);
    "#,
    // 9: Compact the op log to the single winning change per (entity, entity_id,
    // field) and stop pending re-uploads of non-interacted FreshRSS article
    // bodies pulled from an earlier server.
    r#"
    CREATE INDEX ops_field ON ops(entity, entity_id, field);
    DELETE FROM ops
    WHERE NOT EXISTS (
        SELECT 1 FROM field_clock f
        WHERE f.entity = ops.entity
          AND f.entity_id = ops.entity_id
          AND f.field = ops.field
          AND f.hlc = ops.hlc
    )
    OR ops.seq <> (
        SELECT MIN(o2.seq) FROM ops o2
        WHERE o2.entity = ops.entity
          AND o2.entity_id = ops.entity_id
          AND o2.field = ops.field
          AND o2.hlc = ops.hlc
    );
    UPDATE ops SET uploaded = 1
    WHERE uploaded = 0
      AND origin = 'remote'
      AND (
        (entity = 'item' AND field IN ('create', 'version', 'meta') AND EXISTS (
            SELECT 1 FROM items i
            WHERE i.id = ops.entity_id
              AND i.upstream_id IS NOT NULL
              AND NOT (
                i.deleted = 0 AND (
                  i.starred = 1
                  OR (i.progress > 0 AND i.finished = 0)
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
                  OR (i.progress > 0 AND i.finished = 0)
                  OR EXISTS (SELECT 1 FROM annotations a WHERE a.item_id = i.id AND a.deleted = 0)
                  OR EXISTS (SELECT 1 FROM item_tags t WHERE t.item_id = i.id AND t.state IN ('manual', 'auto'))
                  OR EXISTS (SELECT 1 FROM content_versions cv2 WHERE cv2.item_id = i.id AND cv2.origin <> 'feed')
                  OR EXISTS (SELECT 1 FROM ai_artifacts aa WHERE aa.item_id = i.id AND aa.sync = 1)
                )
              )
        ))
      );
    "#,
    // Existing pairings predate classification. Never expire one on a timer.
    r#"
    ALTER TABLE devices ADD COLUMN client_kind TEXT NOT NULL DEFAULT 'pending';
    "#,
    // Acknowledgements identify the exact generation that was uploaded.
    r#"
    ALTER TABLE ai_artifacts ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;
    "#,
    // 12: Protocol 5. Native devices must acknowledge this upgrade again.
    r#"
    UPDATE devices SET client_kind='pending' WHERE client_kind='native';
    ALTER TABLE items ADD COLUMN reading_state TEXT NOT NULL DEFAULT 'unread'
        CHECK(reading_state IN ('unread','reading','read'));
    UPDATE items SET reading_state = CASE
        WHEN finished=1 OR (read=1 AND progress=0) THEN 'read'
        WHEN progress>0 THEN 'reading'
        ELSE 'unread' END;

    -- Fold v4's independent winners into one state op. Reuse the newest
    -- clock so offline changes keep their ordering. Append at a new seq so
    -- existing cursors, first sync and replay all see the same projection.
    WITH ranked AS (
        SELECT entity_id, op_id, hlc, origin, device,
               ROW_NUMBER() OVER (PARTITION BY entity_id ORDER BY hlc DESC, op_id DESC) AS rank,
               MIN(uploaded) OVER (PARTITION BY entity_id) AS upload_status,
               MAX(upstream_pending) OVER (PARTITION BY entity_id) AS pending
        FROM ops WHERE (entity='item' AND field IN ('read','finished'))
                    OR (entity='progress' AND field='locator')
    )
    INSERT INTO ops(op_id,hlc,entity,entity_id,field,value,origin,uploaded,upstream_pending,device)
    SELECT 'state:' || r.op_id, r.hlc, 'item', i.id, 'reading_state',
           json_quote(i.reading_state), r.origin, r.upload_status,
           r.pending OR (i.upstream_id IS NOT NULL AND i.read != (i.reading_state='read')), r.device
    FROM ranked r JOIN items i ON i.id=r.entity_id WHERE r.rank=1;
    INSERT INTO field_clock(entity,entity_id,field,hlc)
        SELECT entity,entity_id,field,hlc FROM ops WHERE entity='item' AND field='reading_state';
    DELETE FROM ops WHERE entity='item' AND field IN ('read','finished')
        AND entity_id IN (SELECT id FROM items);
    DELETE FROM field_clock WHERE entity='item' AND field IN ('read','finished')
        AND entity_id IN (SELECT id FROM items);

    UPDATE items SET read=(reading_state='read'), finished=(reading_state='read'),
        progress=CASE reading_state WHEN 'read' THEN 1.0 WHEN 'unread' THEN 0.0
                 ELSE MIN(progress,0.9999999999999999) END,
        last_read_at=CASE WHEN reading_state!='unread' THEN last_read_at END;
    CREATE INDEX items_state ON items(reading_state, last_read_at DESC);
    "#,
    // 13: Per-device protocol tracking. Compatibility is enforced per client.
    r#"
    ALTER TABLE devices ADD COLUMN last_protocol INTEGER;
    "#,
];

/// How many migrations this build knows: the schema version it writes.
pub const SCHEMA_VERSION: usize = MIGRATIONS.len();

/// The schema version of the database, before any migration runs.
pub fn version(conn: &Connection) -> rusqlite::Result<usize> {
    Ok(conn.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? as usize)
}

pub fn migrate(conn: &mut Connection) -> rusqlite::Result<()> {
    migrate_to(conn, SCHEMA_VERSION)
}

/// Runs the migrations up to schema version `target`.
pub(crate) fn migrate_to(conn: &mut Connection, target: usize) -> rusqlite::Result<()> {
    let current = version(conn)?;
    let mut vacuum = false;
    for (i, sql) in MIGRATIONS.iter().enumerate().take(target).skip(current) {
        let step = i + 1;
        let ops_before: i64 = if step == 9 {
            conn.query_row("SELECT COUNT(*) FROM ops", [], |r| r.get(0))?
        } else {
            0
        };
        let tx = conn.transaction()?;
        tx.execute_batch(sql)?;
        tx.pragma_update(None, "user_version", step as i64)?;
        tx.commit()?;
        if step == 9 {
            let ops_after: i64 = conn.query_row("SELECT COUNT(*) FROM ops", [], |r| r.get(0))?;
            if ops_before - ops_after >= 1000 {
                vacuum = true;
            }
        }
    }
    if vacuum {
        // Reclaim freed pages after compacting a large historical op log.
        let _ = conn.execute_batch("VACUUM;");
    }
    Ok(())
}
