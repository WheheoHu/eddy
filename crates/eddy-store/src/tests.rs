use eddy_model::{
    ContentOrigin, ContentVersion, Entity, Hlc, Item, ItemKind, Locator, Op, Position, TextQuote,
    fields,
};
use serde_json::json;

use super::*;

fn store() -> (tempfile::TempDir, Store) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::open(dir.path()).unwrap();
    (dir, store)
}

fn item(id: &str, published: i64) -> Item {
    Item {
        id: id.into(),
        source_id: Some("src".into()),
        account_id: Some("acct".into()),
        upstream_id: Some(format!("up-{id}")),
        kind: ItemKind::Feed,
        url: Some(format!("https://example.com/{id}")),
        title: id.into(),
        author: None,
        published_at: published,
        added_at: published,
        reading_state: eddy_model::ReadingState::Unread,
        read: false,
        starred: false,
        series_id: None,
        chapter_index: None,
        chapter_level: 0,
        current_version: None,
        excerpt: None,
        lang: None,
        text_len: 0,
        progress: 0.0,
        finished: false,
        last_read_at: None,
    }
}

fn op(n: u64, node: &str, entity: Entity, id: &str, field: &str, value: serde_json::Value) -> Op {
    Op {
        op_id: format!("{node}-{n}-{field}"),
        hlc: Hlc {
            wall_ms: n,
            counter: 0,
            node: node.into(),
        },
        entity,
        entity_id: id.into(),
        field: field.into(),
        value,
    }
}

#[test]
fn reopen_keeps_data_and_device_id() {
    let dir = tempfile::tempdir().unwrap();
    let id = {
        let s = Store::open(dir.path()).unwrap();
        s.insert_item(&item("a", 1)).unwrap();
        s.device_id().unwrap()
    };
    let s = Store::open(dir.path()).unwrap();
    assert_eq!(s.device_id().unwrap(), id);
    assert!(s.item("a").unwrap().is_some());
}

#[test]
fn last_writer_wins_per_field_and_duplicates_are_ignored() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    s.record_local(
        &op(10, "dev1", Entity::Item, "a", fields::STARRED, json!(true)),
        false,
    )
    .unwrap();
    // Older remote write loses, newer one wins, a replay is ignored.
    assert!(
        !s.apply_remote(&op(
            5,
            "dev2",
            Entity::Item,
            "a",
            fields::STARRED,
            json!(false)
        ))
        .unwrap()
    );
    assert!(s.item("a").unwrap().unwrap().item.starred);
    let newer = op(20, "dev2", Entity::Item, "a", fields::STARRED, json!(false));
    assert!(s.apply_remote(&newer).unwrap());
    assert!(!s.apply_remote(&newer).unwrap());
    assert!(!s.item("a").unwrap().unwrap().item.starred);
    // Fields are independent.
    assert!(
        s.apply_remote(&op(1, "dev2", Entity::Item, "a", fields::READ, json!(true)))
            .unwrap()
    );
    assert!(s.item("a").unwrap().unwrap().item.read);
    // The superseded local write (`dev1` STARRED) was compacted away by `dev2`'s
    // newer remote write, so nothing stale is queued for upload.
    assert!(s.unuploaded_ops(100).unwrap().is_empty());
    // An unsuperseded local write on another field stays queued, while remote ops do not.
    s.record_local(
        &op(30, "dev1", Entity::Item, "a", fields::FINISHED, json!(true)),
        false,
    )
    .unwrap();
    let pending = s.unuploaded_ops(100).unwrap();
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].op.field, fields::FINISHED);
    assert_eq!(pending[0].op.hlc.node, "dev1");
}

#[test]
fn upstream_state_does_not_clobber_pending_local_changes() {
    let (_d, s) = store();
    s.insert_item(&item("recent", 30)).unwrap();
    s.insert_item(&item("older", 20)).unwrap();
    s.record_local(
        &op(1, "dev", Entity::Item, "recent", fields::READ, json!(true)),
        true,
    )
    .unwrap();
    // A refresh started before the local change still reports it unread.
    assert!(
        !s.set_state_from_upstream("recent", fields::READ, false)
            .unwrap()
    );
    assert!(s.item("recent").unwrap().unwrap().item.read);
    assert!(
        s.set_state_from_upstream("older", fields::READ, true)
            .unwrap()
    );
    // After the push succeeds, upstream is authoritative again.
    let seqs: Vec<i64> = s
        .upstream_pending()
        .unwrap()
        .iter()
        .map(|o| o.seq)
        .collect();
    s.clear_upstream_pending(&seqs).unwrap();
    assert!(
        s.set_state_from_upstream("recent", fields::READ, false)
            .unwrap()
    );
}

#[test]
fn item_queries_filter_and_order() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    s.insert_item(&item("b", 3)).unwrap();
    let mut c = item("c", 2);
    c.kind = ItemKind::Saved;
    s.insert_item(&c).unwrap();
    let mut ch = item("ch", 9);
    ch.kind = ItemKind::Chapter;
    s.insert_item(&ch).unwrap();
    s.record_local(
        &op(1, "d", Entity::Item, "b", fields::READ, json!(true)),
        false,
    )
    .unwrap();
    s.record_local(
        &op(2, "d", Entity::Item, "a", fields::STARRED, json!(true)),
        false,
    )
    .unwrap();

    let ids = |q: ItemQuery| {
        s.items(&q)
            .unwrap()
            .into_iter()
            .map(|r| r.item.id)
            .collect::<Vec<_>>()
    };
    assert_eq!(ids(ItemQuery::default()), ["b", "c", "a"]);
    assert_eq!(
        ids(ItemQuery {
            unread_only: true,
            ..Default::default()
        }),
        ["c", "a"]
    );
    assert_eq!(
        ids(ItemQuery {
            unread_only: true,
            keep: vec!["b".into()],
            ..Default::default()
        }),
        ["b", "c", "a"]
    );
    assert_eq!(
        ids(ItemQuery {
            filter: ItemFilter::Saved,
            unread_only: true,
            keep: vec!["b".into()],
            ..Default::default()
        }),
        ["c"]
    );
    assert_eq!(
        ids(ItemQuery {
            filter: ItemFilter::Starred,
            ..Default::default()
        }),
        ["a"]
    );
    assert_eq!(
        ids(ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        }),
        ["c"]
    );
    assert_eq!(
        ids(ItemQuery {
            filter: ItemFilter::Ids(vec!["a".into(), "ch".into()]),
            ..Default::default()
        }),
        ["a", "ch"]
    );
    // Titles are the IDs; the chapter "ch" is left to its series.
    let titled = |text: &str| {
        ids(ItemQuery {
            filter: ItemFilter::Title(text.into()),
            ..Default::default()
        })
    };
    assert_eq!(titled("C"), ["c"]);
    assert!(titled("%").is_empty());
    assert!(titled("  ").is_empty());

    let loc = |p: f64| Locator {
        content_hash: "h".into(),
        position: Position::Block {
            block_id: "b1".into(),
            offset: 0,
        },
        quote: TextQuote::default(),
        progression: p,
    };
    s.record_local(
        &op(
            3,
            "d",
            Entity::Progress,
            "a",
            fields::LOCATOR,
            serde_json::to_value(loc(0.4)).unwrap(),
        ),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            4,
            "d",
            Entity::Progress,
            "c",
            fields::LOCATOR,
            serde_json::to_value(loc(0.97)).unwrap(),
        ),
        false,
    )
    .unwrap();
    assert_eq!(
        ids(ItemQuery {
            filter: ItemFilter::ContinueReading,
            ..Default::default()
        }),
        ["c", "a"]
    );
    assert_eq!(
        s.count_items(&ItemQuery {
            filter: ItemFilter::ContinueReading,
            limit: 0,
            ..Default::default()
        })
        .unwrap(),
        2
    );
    assert_eq!(
        s.count_items(&ItemQuery {
            filter: ItemFilter::Ids(vec![]),
            ..Default::default()
        })
        .unwrap(),
        0
    );
    assert_eq!(s.progress("a").unwrap().unwrap().progression, 0.4);
}

#[test]
fn tags_series_settings_and_sources_via_ops() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    s.record_local(
        &op(
            1,
            "d",
            Entity::Tag,
            "t1",
            fields::CREATE,
            json!({"name": "Rendering"}),
        ),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            2,
            "d",
            Entity::ItemTag,
            "a|t1",
            fields::STATE,
            json!("confirmed"),
        ),
        false,
    )
    .unwrap();
    assert_eq!(s.tags().unwrap(), vec![("t1".into(), "Rendering".into())]);
    assert_eq!(
        s.items(&ItemQuery {
            filter: ItemFilter::Tag("t1".into()),
            ..Default::default()
        })
        .unwrap()
        .len(),
        1
    );

    s.record_local(
        &op(
            3,
            "d",
            Entity::Series,
            "s1",
            fields::CREATE,
            json!({"title": "Book", "toc_url": null}),
        ),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            4,
            "d",
            Entity::Item,
            "a",
            fields::SERIES,
            json!({"series_id": "s1", "chapter_index": 2}),
        ),
        false,
    )
    .unwrap();
    let series = s.series_list().unwrap();
    assert_eq!(series[0].0.title, "Book");
    assert_eq!(series[0].1, 1);

    s.record_local(
        &op(
            5,
            "d",
            Entity::Setting,
            "ai",
            fields::VALUE,
            json!({"model": "m"}),
        ),
        false,
    )
    .unwrap();
    assert_eq!(s.setting("ai").unwrap(), Some(json!({"model": "m"})));
}

#[test]
fn gallery_lists_marked_sources_and_items_without_known_empty_ones() {
    let (_d, s) = store();
    let source = |id: &str| eddy_model::Source {
        id: id.into(),
        account_id: Some("acct".into()),
        upstream_id: None,
        kind: eddy_model::SourceKind::Feed,
        title: id.into(),
        category: Some("A".into()),
        site_url: None,
        full_text: eddy_model::FullTextMode::Auto,
        truncated: false,
        gallery: false,
    };
    s.upsert_source(&source("src")).unwrap();
    s.upsert_source(&source("other")).unwrap();
    for (id, src, t) in [("a", "src", 3), ("b", "src", 2), ("c", "other", 1)] {
        s.insert_item(&Item {
            source_id: Some(src.into()),
            ..item(id, t)
        })
        .unwrap();
    }

    s.record_local(
        &op(1, "d", Entity::Source, "src", fields::GALLERY, json!(true)),
        false,
    )
    .unwrap();
    assert!(s.source("src").unwrap().unwrap().gallery);
    // Metadata refreshes from the upstream keep the mark.
    s.upsert_source(&source("src")).unwrap();
    assert!(s.source("src").unwrap().unwrap().gallery);

    let gallery = |sources: &[&str], items: &[&str]| {
        s.items(&ItemQuery {
            filter: ItemFilter::Gallery {
                sources: sources.iter().map(|x| x.to_string()).collect(),
                items: items.iter().map(|x| x.to_string()).collect(),
            },
            ..Default::default()
        })
        .unwrap()
        .into_iter()
        .map(|r| r.item.id)
        .collect::<Vec<_>>()
    };
    assert_eq!(gallery(&["src"], &["c"]), ["a", "b", "c"]);
    assert!(gallery(&[], &[]).is_empty());

    s.put_media_set("b", "{}", "no_media").unwrap();
    s.put_media_set("a", "{\"items\":[]}", "ready").unwrap();
    assert_eq!(gallery(&["src"], &[]), ["a"]);
    let (json, status, _) = s.media_set("a").unwrap().unwrap();
    assert_eq!(
        (json.as_str(), status.as_str()),
        ("{\"items\":[]}", "ready")
    );
}

#[test]
fn blobs_round_trip_and_eviction_protects_unread_content() {
    let (_d, s) = store();
    let mut read_item = item("read", 1);
    read_item.reading_state = eddy_model::ReadingState::Read;
    s.insert_item(&read_item).unwrap();
    s.insert_item(&item("unread", 2)).unwrap();
    let old = s.put_blob(&vec![1u8; 1000], "text/html", false).unwrap();
    let keep = s.put_blob(&vec![2u8; 1000], "text/html", false).unwrap();
    let pinned = s.put_blob(&vec![3u8; 1000], "text/html", true).unwrap();
    for (item, blob) in [("read", &old), ("unread", &keep)] {
        s.insert_content_version(&ContentVersion {
            hash: format!("v-{item}"),
            item_id: item.into(),
            origin: ContentOrigin::Feed,
            source_url: None,
            raw_blob: blob.clone(),
            raw_mime: "text/html".into(),
            doc_blob: None,
            doc_schema: None,
            text_len: 0,
            created_at: 0,
        })
        .unwrap();
    }
    assert_eq!(s.get_blob(&old).unwrap().unwrap().len(), 1000);
    assert_eq!(s.blob_usage().unwrap(), 3000);
    let freed = s.evict(500).unwrap();
    assert_eq!(freed, 1000);
    assert!(!s.has_blob(&old).unwrap());
    assert!(s.has_blob(&keep).unwrap());
    assert!(s.has_blob(&pinned).unwrap());
    assert!(s.put_blob_keyed("../escape", b"x", "x", false).is_err());

    // Clearing the cache is evicting down to nothing: a cached picture
    // goes, what is unread or pinned stays however far over that is.
    s.put_blob_keyed("img0123", &[4u8; 300], "image/png", false)
        .unwrap();
    assert_eq!(s.evict(0).unwrap(), 300);
    assert!(!s.has_blob("img0123").unwrap());
    assert!(s.has_blob(&keep).unwrap() && s.has_blob(&pinned).unwrap());
    assert_eq!(s.evict(0).unwrap(), 0);
}

#[test]
fn deleted_items_hide_everywhere_and_release_files_only_they_use() {
    let (_d, s) = store();
    for id in ["gone", "kept"] {
        let mut saved = item(id, 1);
        saved.kind = ItemKind::Saved;
        s.insert_item(&saved).unwrap();
    }
    let book = s
        .put_blob(b"the whole book", "application/epub+zip", true)
        .unwrap();
    let only_gone = s
        .put_blob(b"gone's document", "application/json", false)
        .unwrap();
    for (item_id, doc) in [("gone", Some(&only_gone)), ("kept", None)] {
        s.insert_content_version(&ContentVersion {
            hash: format!("v-{item_id}"),
            item_id: item_id.into(),
            origin: ContentOrigin::Imported,
            source_url: None,
            raw_blob: book.clone(),
            raw_mime: "application/epub+zip".into(),
            doc_blob: doc.cloned(),
            doc_schema: Some(1),
            text_len: 0,
            created_at: 0,
        })
        .unwrap();
    }

    // A deletion synced from another device.
    assert!(
        s.apply_remote(&op(
            3,
            "dev2",
            Entity::Item,
            "gone",
            fields::DELETED,
            json!(true)
        ))
        .unwrap()
    );
    let saved = s
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(saved.len(), 1);
    assert_eq!(saved[0].item.id, "kept");
    assert!(s.items_with_raw_blob(&book).unwrap() == ["kept"]);

    assert_eq!(s.purge_orphan_blobs().unwrap(), 15);
    assert!(!s.has_blob(&only_gone).unwrap());
    assert!(s.has_blob(&book).unwrap(), "still used by a live item");

    s.record_local(
        &op(
            4,
            "dev1",
            Entity::Item,
            "kept",
            fields::DELETED,
            json!(true),
        ),
        false,
    )
    .unwrap();
    s.purge_orphan_blobs().unwrap();
    assert!(
        !s.has_blob(&book).unwrap(),
        "pinned originals go with their last item"
    );
    assert_eq!(s.blob_usage().unwrap(), 0);
}

#[test]
fn the_same_bytes_stored_from_several_threads_at_once_all_succeed() {
    let (dir, store) = store();
    let store = std::sync::Arc::new(store);
    let bytes = vec![7u8; 64 * 1024];
    let keys: Vec<String> = std::thread::scope(|scope| {
        let writers: Vec<_> = (0..8)
            .map(|_| scope.spawn(|| store.put_blob(&bytes, "text/html", false).unwrap()))
            .collect();
        writers.into_iter().map(|w| w.join().unwrap()).collect()
    });
    assert!(keys.iter().all(|k| k == &keys[0]));
    assert_eq!(store.get_blob(&keys[0]).unwrap().unwrap(), bytes);
    // Nothing but the blob is left in its directory.
    let shard = dir.path().join("blobs").join(&keys[0][keys[0].len() - 2..]);
    assert_eq!(std::fs::read_dir(shard).unwrap().count(), 1);
}

#[test]
fn freeing_files_never_scans_all_blobs_or_versions() {
    let (_d, s) = store();
    let plan: Vec<String> = s
        .with(|c| {
            let mut stmt = c.prepare(&format!("EXPLAIN QUERY PLAN {}", blobs::ORPHAN_BLOBS))?;
            let rows = stmt.query_map([], |r| r.get::<_, String>(3))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
        .unwrap();
    let scanned: Vec<&str> = plan
        .iter()
        .filter_map(|d| d.strip_prefix("SCAN ")?.split_whitespace().next())
        .collect();
    for table in ["b", "cv", "blobs", "content_versions"] {
        assert!(!scanned.contains(&table), "{table} scanned: {plan:#?}");
    }
}

#[test]
fn startup_clock_survives_out_of_order_changes_and_compaction() {
    let (dir, s) = store();
    assert_eq!(s.max_hlc().unwrap(), None);
    s.insert_item(&item("a", 1)).unwrap();
    let first = op(30, "me", Entity::Item, "a", fields::READ, json!(true));
    s.record_local(&first, false).unwrap();
    assert_eq!(s.max_hlc().unwrap(), Some(first.hlc.clone()));
    drop(s);

    let s = Store::open(dir.path()).unwrap();
    assert_eq!(s.max_hlc().unwrap(), Some(first.hlc.clone()));
    let late = op(10, "other", Entity::Item, "a", fields::STARRED, json!(true));
    s.apply_remote(&late).unwrap();
    assert_eq!(s.max_hlc().unwrap(), Some(first.hlc));
    let replacement = op(50, "me", Entity::Item, "a", fields::READ, json!(false));
    s.record_local(&replacement, false).unwrap();
    let last = op(
        40,
        "other",
        Entity::Item,
        "a",
        fields::STARRED,
        json!(false),
    );
    s.apply_remote(&last).unwrap();
    let expected = Some(replacement.hlc);
    assert_eq!(s.read_aside(|| s.max_hlc()).unwrap(), expected);
    assert_eq!(s.max_hlc().unwrap(), expected);
    s.meta_set("hlc_checkpoint", "invalid").unwrap();
    assert_eq!(s.max_hlc().unwrap(), expected);
}

#[test]
fn only_a_winning_change_is_owed_to_the_upstream_service() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    // On a server: the newer change arrives first, the older one after it.
    let newer = op(20, "dev1", Entity::Item, "a", fields::STARRED, json!(false));
    let older = op(10, "dev2", Entity::Item, "a", fields::STARRED, json!(true));
    assert!(s.apply_remote_from(&newer, Some("dev1"), true).unwrap());
    assert!(!s.apply_remote_from(&older, Some("dev2"), true).unwrap());
    let pending = s.upstream_pending().unwrap();
    assert_eq!(pending.len(), 1);
    assert_eq!(pending[0].op.op_id, newer.op_id);
    assert!(!s.item("a").unwrap().unwrap().item.starred);
}

#[test]
fn upload_bookkeeping_survives_refusals_and_a_new_server() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    let mine = op(10, "me", Entity::Item, "a", fields::READ, json!(true));
    let bad = op(11, "me", Entity::Item, "a", fields::STARRED, json!(true));
    s.record_local(&mine, false).unwrap();
    s.record_local(&bad, false).unwrap();
    s.apply_remote(&op(
        12,
        "other",
        Entity::Tag,
        "t",
        fields::CREATE,
        json!({"name": "T"}),
    ))
    .unwrap();
    assert_eq!(s.upload_counts().unwrap(), (2, 0));

    let seqs: Vec<i64> = s
        .unuploaded_ops(10)
        .unwrap()
        .iter()
        .map(|o| o.seq)
        .collect();
    s.mark_uploaded(&seqs).unwrap();
    s.mark_rejected(std::slice::from_ref(&bad.op_id)).unwrap();
    assert_eq!(s.upload_counts().unwrap(), (0, 1));
    assert!(
        s.unuploaded_ops(10).unwrap().is_empty(),
        "refused ops are not sent again"
    );

    // A changed server gets another try at what was refused...
    s.retry_rejected().unwrap();
    assert_eq!(s.upload_counts().unwrap(), (1, 0));
    // ...and a server this device never synced with gets the whole log,
    // what came from other devices included.
    s.reset_uploaded().unwrap();
    assert_eq!(s.unuploaded_ops(10).unwrap().len(), 3);
    assert_eq!(s.max_hlc().unwrap().unwrap().wall_ms, 12);
}

#[test]
fn leaving_the_server_hands_unsent_flags_to_the_upstream_service() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    s.insert_item(&item("b", 2)).unwrap();
    // Sent to the server already; not owed to anyone.
    s.record_local(
        &op(10, "me", Entity::Item, "a", fields::READ, json!(true)),
        false,
    )
    .unwrap();
    let sent: Vec<i64> = s
        .unuploaded_ops(10)
        .unwrap()
        .iter()
        .map(|o| o.seq)
        .collect();
    s.mark_uploaded(&sent).unwrap();
    // Never sent: star then unstar, and a tag (not FreshRSS's business).
    s.record_local(
        &op(11, "me", Entity::Item, "b", fields::STARRED, json!(true)),
        false,
    )
    .unwrap();
    s.record_local(
        &op(12, "me", Entity::Item, "b", fields::STARRED, json!(false)),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            13,
            "me",
            Entity::Tag,
            "t",
            fields::CREATE,
            json!({"name": "T"}),
        ),
        false,
    )
    .unwrap();
    s.requeue_unuploaded_for_upstream().unwrap();
    let pending = s.upstream_pending().unwrap();
    assert_eq!(
        pending.len(),
        1,
        "only the current value of the unsent flag"
    );
    assert_eq!(pending[0].op.hlc.wall_ms, 12);
}

#[test]
fn data_from_a_newer_version_is_refused_not_rewritten() {
    let dir = tempfile::tempdir().unwrap();
    drop(Store::open(dir.path()).unwrap());
    let conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
    let newer = (SCHEMA_VERSION + 1) as i64;
    conn.pragma_update(None, "user_version", newer).unwrap();
    drop(conn);
    match Store::open(dir.path()) {
        Err(StoreError::Newer { found, supported }) => {
            assert_eq!((found, supported), (SCHEMA_VERSION + 1, SCHEMA_VERSION));
        }
        other => panic!("expected a refusal, got {:?}", other.map(|_| ())),
    }
    // Nothing was touched: the version is still the newer one.
    let conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
    let version: i64 = conn
        .query_row("PRAGMA user_version", [], |r| r.get(0))
        .unwrap();
    assert_eq!(version, newer);
}

#[test]
fn migration_13_preserves_old_devices_and_tracks_protocols_individually() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
        crate::schema::migrate_to(&mut conn, 12).unwrap();
        for id in ["mac", "browser", "retired"] {
            conn.execute(
                "INSERT INTO devices(id,name,token_hash,created_at) VALUES(?1,'Same name',?1,0)",
                [id],
            )
            .unwrap();
        }
    }
    let store = Store::open(dir.path()).unwrap();
    let devices = store.devices().unwrap();
    assert_eq!(devices.len(), 3);
    assert!(devices.iter().all(|d| d.last_protocol.is_none()));
    assert_eq!(
        store.device_by_token("mac").unwrap().as_deref(),
        Some("mac")
    );
    store.confirm_device("browser", true).unwrap();
    store.confirm_device("mac", false).unwrap();
    store.set_device_protocol("browser", 5).unwrap();
    store.set_device_protocol("mac", 4).unwrap();
    drop(store);

    let store = Store::open(dir.path()).unwrap();
    let devices = store.devices().unwrap();
    let device = |id: &str| devices.iter().find(|d| d.id == id).unwrap();
    assert_eq!(device("browser").client_kind, "web");
    assert_eq!(device("browser").last_protocol, Some(5));
    assert_eq!(device("mac").client_kind, "native");
    assert_eq!(device("mac").last_protocol, Some(4));
    assert_eq!(device("retired").last_protocol, None);
    store.set_device_protocol("mac", 5).unwrap();
    assert!(
        store
            .devices()
            .unwrap()
            .iter()
            .any(|d| d.id == "mac" && d.last_protocol == Some(5))
    );
}

#[test]
fn an_older_database_is_migrated_forward() {
    let dir = tempfile::tempdir().unwrap();
    {
        // The first released schema, with a row in it.
        let mut conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
        crate::schema::migrate_to(&mut conn, 1).unwrap();
        conn.execute(
            "INSERT INTO items(id,kind,title,published_at,added_at) VALUES('old','saved','Old',1,1)",
            [],
        )
        .unwrap();
    }
    let s = Store::open(dir.path()).unwrap();
    let row = s.item("old").unwrap().unwrap();
    assert_eq!(row.item.title, "Old");
    assert_eq!(
        row.item.chapter_level, 0,
        "columns added later have defaults"
    );
    assert!(s.devices().unwrap().is_empty(), "tables added later exist");
}

#[test]
fn a_pulled_page_applies_like_its_ops_one_by_one_and_all_or_nothing() {
    let page = |extra: Option<Op>| {
        let mut ops = vec![
            op(
                1,
                "srv",
                Entity::Item,
                "a",
                fields::CREATE,
                serde_json::to_value(item("a", 1)).unwrap(),
            ),
            op(
                2,
                "srv",
                Entity::Item,
                "b",
                fields::CREATE,
                serde_json::to_value(item("b", 2)).unwrap(),
            ),
            op(20, "dev2", Entity::Item, "a", fields::STARRED, json!(true)),
            // Loses to the write above, and the one after it is a replay.
            op(5, "dev3", Entity::Item, "a", fields::STARRED, json!(false)),
            op(20, "dev2", Entity::Item, "a", fields::STARRED, json!(true)),
            op(30, "dev2", Entity::Item, "b", fields::READ, json!(true)),
        ];
        ops.extend(extra);
        ops
    };
    let (_d1, one_by_one) = store();
    let (_d2, paged) = store();
    // Item "a" is already on both devices; "b" is new.
    one_by_one.insert_item(&item("a", 1)).unwrap();
    paged.insert_item(&item("a", 1)).unwrap();

    let expected: Vec<bool> = page(None)
        .iter()
        .map(|o| one_by_one.apply_remote(o).unwrap())
        .collect();
    let got = paged
        .apply_remote_page(&page(None), Some(("cursor", "6")))
        .unwrap();
    assert_eq!(got.iter().map(|r| r.applied).collect::<Vec<_>>(), expected);
    assert_eq!(
        got.iter().map(|r| r.known).collect::<Vec<_>>(),
        [true, false, false, false, false, false]
    );
    assert_eq!(paged.meta_get("cursor").unwrap().as_deref(), Some("6"));
    for id in ["a", "b"] {
        assert_eq!(
            paged.item(id).unwrap().unwrap().item,
            one_by_one.item(id).unwrap().unwrap().item
        );
    }
    assert!(paged.unuploaded_ops(100).unwrap().is_empty());

    // An op that cannot be applied takes the whole page and the cursor with
    // it, so nothing is half done and the page is pulled again.
    let (_d3, broken) = store();
    let bad = op(
        40,
        "srv",
        Entity::Item,
        "c",
        fields::CREATE,
        json!("nonsense"),
    );
    assert!(
        broken
            .apply_remote_page(&page(Some(bad)), Some(("cursor", "7")))
            .is_err()
    );
    assert!(broken.item("b").unwrap().is_none());
    assert_eq!(broken.meta_get("cursor").unwrap(), None);
}

#[test]
fn reading_aside_sees_what_is_written_and_cannot_write() {
    let (_dir, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    assert_eq!(
        s.read_aside(|| s.unread_counts()).unwrap(),
        [("src".to_string(), 1)]
    );

    // Written since: the next look aside sees it.
    s.insert_item(&item("b", 2)).unwrap();
    assert_eq!(
        s.read_aside(|| s.unread_counts()).unwrap(),
        [("src".to_string(), 2)]
    );

    // Only reading is done there, and the thread is back on the main
    // connection afterwards, even for a look aside inside another.
    assert!(s.read_aside(|| s.meta_set("k", "v")).is_err());
    s.read_aside(|| s.read_aside(|| s.unread_counts()).unwrap());
    s.meta_set("k", "v").unwrap();
    assert_eq!(
        s.read_aside(|| s.meta_get("k")).unwrap().as_deref(),
        Some("v")
    );

    // Another thread is not kept waiting by one that reads aside.
    std::thread::scope(|scope| {
        let (entered, wait) = std::sync::mpsc::channel();
        let (release, held) = std::sync::mpsc::channel::<()>();
        let s = &s;
        scope.spawn(move || {
            s.read_aside(|| {
                s.with(|_| {
                    entered.send(()).unwrap();
                    held.recv().unwrap();
                    Ok(())
                })
            })
            .unwrap();
        });
        wait.recv().unwrap();
        assert!(s.item("a").unwrap().is_some());
        release.send(()).unwrap();
    });
}

#[test]
fn a_source_that_goes_takes_its_articles_out_of_the_lists() {
    let (_dir, s) = store();
    let source = |id: &str| eddy_model::Source {
        id: id.into(),
        account_id: Some("acct".into()),
        upstream_id: Some(format!("feed/{id}")),
        kind: eddy_model::SourceKind::Feed,
        title: id.into(),
        category: None,
        site_url: None,
        full_text: eddy_model::FullTextMode::Auto,
        truncated: false,
        gallery: false,
    };
    for id in ["src", "other", "third"] {
        s.upsert_source(&source(id)).unwrap();
    }
    s.insert_item(&item("a", 1)).unwrap();
    let mut starred = item("b", 2);
    starred.starred = true;
    s.insert_item(&starred).unwrap();
    let mut elsewhere = item("c", 3);
    elsewhere.source_id = Some("other".into());
    s.insert_item(&elsewhere).unwrap();
    // A saved page, even one filed under the feed's ID, is not its article.
    let mut saved = item("d", 4);
    saved.kind = ItemKind::Saved;
    saved.reading_state = eddy_model::ReadingState::Read;
    s.insert_item(&saved).unwrap();
    s.set_source_icon("src", None, 1).unwrap();
    let listed = |s: &Store| -> Vec<String> {
        let mut ids: Vec<String> = s
            .items(&ItemQuery {
                limit: 100,
                ..Default::default()
            })
            .unwrap()
            .into_iter()
            .map(|r| r.item.id)
            .collect();
        ids.sort();
        ids
    };
    assert_eq!(listed(&s), ["a", "b", "c", "d"]);

    // Its articles go, starred or not; a page saved under the same source
    // ID, and other feeds' articles, stay.
    s.remove_source("src").unwrap();
    assert_eq!(listed(&s), ["c", "d"]);
    assert!(s.source("src").unwrap().is_none());
    assert!(s.source_icon("src").unwrap().is_none());
    assert_eq!(s.unread_counts().unwrap(), [("other".to_string(), 1)]);

    // The same happens when the removal arrives as an op, and when a
    // refresh finds the account no longer lists the feed.
    s.apply_remote(&Op {
        op_id: "op-1".into(),
        hlc: Hlc {
            wall_ms: 10,
            counter: 0,
            node: "server".into(),
        },
        entity: Entity::Source,
        entity_id: "other".into(),
        field: fields::DELETED.into(),
        value: json!(true),
    })
    .unwrap();
    assert_eq!(listed(&s), ["d"]);
    s.remove_sources_not_in("acct", &[]).unwrap();
    assert!(s.source("third").unwrap().is_none());
}

#[test]
fn oplog_compacts_superseded_fields_and_ignores_losers() {
    let (_d, s) = store();
    s.insert_item(&item("a", 1)).unwrap();
    let loc = |p: f64| {
        serde_json::to_value(Locator {
            content_hash: "h".into(),
            position: Position::Block {
                block_id: "b1".into(),
                offset: 0,
            },
            quote: TextQuote::default(),
            progression: p,
        })
        .unwrap()
    };
    for i in 1..=50u64 {
        s.record_local(
            &op(
                i,
                "dev1",
                Entity::Progress,
                "a",
                fields::LOCATOR,
                loc(i as f64 / 50.0),
            ),
            false,
        )
        .unwrap();
    }
    for i in 51..=60u64 {
        s.record_local(
            &op(
                i,
                "dev1",
                Entity::Item,
                "a",
                fields::READ,
                json!(i % 2 == 0),
            ),
            false,
        )
        .unwrap();
    }
    // Stale remote writes never enter the op log.
    assert!(
        !s.apply_remote(&op(
            10,
            "dev2",
            Entity::Progress,
            "a",
            fields::LOCATOR,
            loc(0.1)
        ))
        .unwrap()
    );
    assert_eq!(s.count_ops_since(0).unwrap(), 2);
    assert!(s.max_op_seq().unwrap() >= 60);
    let pending = s.unuploaded_ops(100).unwrap();
    assert_eq!(pending.len(), 2);
    let progress_op = pending
        .iter()
        .find(|o| o.op.entity == Entity::Progress)
        .unwrap();
    assert_eq!(progress_op.op.hlc.wall_ms, 50);
    let read_op = pending.iter().find(|o| o.op.field == fields::READ).unwrap();
    assert_eq!(read_op.op.hlc.wall_ms, 60);
    assert_eq!(read_op.op.value, json!(true));
}

#[test]
fn reset_uploaded_skips_non_interacted_remote_freshrss_bodies_and_keeps_interacted_ones() {
    let (_d, s) = store();
    let feed_body = |id: &str, hlc_base: u64, starred: bool, origin: ContentOrigin| {
        let mut it = item(id, 100);
        it.starred = starred;
        let hash = format!("hash-{id}-{}", origin.as_str());
        let cv = ContentVersion {
            hash: hash.clone(),
            item_id: id.into(),
            origin,
            source_url: it.url.clone(),
            raw_blob: format!("raw-{id}"),
            raw_mime: "text/html".into(),
            doc_blob: Some(format!("doc-{id}")),
            doc_schema: Some(1),
            text_len: 100,
            created_at: 100,
        };
        s.apply_remote(&op(
            hlc_base,
            "srv",
            Entity::Item,
            id,
            fields::CREATE,
            serde_json::to_value(&it).unwrap(),
        ))
        .unwrap();
        s.apply_remote(&op(
            hlc_base + 1,
            "srv",
            Entity::ContentVersion,
            &hash,
            fields::CREATE,
            serde_json::to_value(&cv).unwrap(),
        ))
        .unwrap();
        s.apply_remote(&op(
            hlc_base + 2,
            "srv",
            Entity::Item,
            id,
            fields::VERSION,
            json!(hash),
        ))
        .unwrap();
        s.apply_remote(&op(
            hlc_base + 3,
            "srv",
            Entity::Item,
            id,
            "meta",
            json!({"excerpt": "ex", "text_len": 100, "lang": "en"}),
        ))
        .unwrap();
    };

    feed_body("unread", 4, false, ContentOrigin::Feed);
    // 1. Plain read+finished RSS item: body skipped, state kept.
    feed_body("plain", 10, false, ContentOrigin::Feed);
    s.record_local(
        &op(20, "me", Entity::Item, "plain", fields::READ, json!(true)),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            21,
            "me",
            Entity::Item,
            "plain",
            fields::FINISHED,
            json!(true),
        ),
        false,
    )
    .unwrap();

    // 2. Starred RSS item: body kept.
    feed_body("starred", 30, true, ContentOrigin::Feed);

    // 3. Annotated RSS item: body kept.
    feed_body("annotated", 40, false, ContentOrigin::Feed);
    s.record_local(
        &op(
            45,
            "me",
            Entity::Annotation,
            "ann-1",
            fields::CREATE,
            json!({"item_id": "annotated", "locator": {}, "kind": "highlight", "note": "good"}),
        ),
        false,
    )
    .unwrap();

    // 4. Tagged RSS item: body kept.
    feed_body("tagged", 50, false, ContentOrigin::Feed);
    s.record_local(
        &op(
            55,
            "me",
            Entity::Tag,
            "tag-1",
            fields::CREATE,
            json!({"name": "Read"}),
        ),
        false,
    )
    .unwrap();
    s.record_local(
        &op(
            56,
            "me",
            Entity::ItemTag,
            "tagged|tag-1",
            fields::STATE,
            json!("manual"),
        ),
        false,
    )
    .unwrap();

    // 5. In-progress RSS item (progress > 0, not finished): body kept.
    feed_body("reading", 60, false, ContentOrigin::Feed);
    s.record_local(
        &op(
            65,
            "me",
            Entity::Progress,
            "reading",
            fields::LOCATOR,
            serde_json::to_value(Locator {
                content_hash: "hash-reading-feed".into(),
                position: Position::Block {
                    block_id: "b1".into(),
                    offset: 0,
                },
                quote: TextQuote::default(),
                progression: 0.4,
            })
            .unwrap(),
        ),
        false,
    )
    .unwrap();

    // 6. RSS item with fulltext version fetched: body kept.
    feed_body("fulltext", 70, false, ContentOrigin::Feed);
    let ft_cv = ContentVersion {
        hash: "hash-fulltext-ft".into(),
        item_id: "fulltext".into(),
        origin: ContentOrigin::Extracted,
        source_url: Some("https://example.com/fulltext".into()),
        raw_blob: "raw-ft".into(),
        raw_mime: "text/html".into(),
        doc_blob: Some("doc-ft".into()),
        doc_schema: Some(1),
        text_len: 500,
        created_at: 75,
    };
    s.record_local(
        &op(
            75,
            "me",
            Entity::ContentVersion,
            &ft_cv.hash,
            fields::CREATE,
            serde_json::to_value(&ft_cv).unwrap(),
        ),
        false,
    )
    .unwrap();

    // 7. RSS item with synced AI artifact: body kept.
    feed_body("ai", 80, false, ContentOrigin::Feed);
    s.put_ai_artifact(
        "k-ai",
        "ai",
        "summary",
        "hash-ai-feed",
        Some("en"),
        Some("m"),
        "{}",
        true,
    )
    .unwrap();

    // 8. Deleted (unsubscribed) starred RSS item: body skipped.
    feed_body("deleted", 90, true, ContentOrigin::Feed);
    s.apply_remote(&op(
        95,
        "srv",
        Entity::Item,
        "deleted",
        fields::DELETED,
        json!(true),
    ))
    .unwrap();

    // 9. Saved web page (upstream_id = None): always kept.
    let mut saved = item("saved", 100);
    saved.kind = ItemKind::Saved;
    saved.upstream_id = None;
    saved.account_id = None;
    s.apply_remote(&op(
        100,
        "srv",
        Entity::Item,
        "saved",
        fields::CREATE,
        serde_json::to_value(&saved).unwrap(),
    ))
    .unwrap();

    // Mark everything uploaded, then simulate switching to a new server.
    let all_seqs: Vec<i64> = s
        .unuploaded_ops(1000)
        .unwrap()
        .iter()
        .map(|o| o.seq)
        .collect();
    s.mark_uploaded(&all_seqs).unwrap();
    s.reset_uploaded().unwrap();

    let queued = s.unuploaded_ops(1000).unwrap();
    let has = |entity: Entity, id: &str, field: &str| {
        queued
            .iter()
            .any(|o| o.op.entity == entity && o.op.entity_id == id && o.op.field == field)
    };

    // Plain RSS body ops are skipped, while its read/finished ops still upload.
    assert!(!has(Entity::Item, "plain", fields::CREATE));
    assert!(!has(
        Entity::ContentVersion,
        "hash-plain-feed",
        fields::CREATE
    ));
    assert!(!has(Entity::Item, "plain", fields::VERSION));
    assert!(!has(Entity::Item, "plain", "meta"));
    assert!(has(Entity::Item, "plain", fields::READ));
    assert!(has(Entity::Item, "plain", fields::FINISHED));

    // Deleted RSS body ops are skipped too.
    assert!(!has(Entity::Item, "deleted", fields::CREATE));
    assert!(!has(
        Entity::ContentVersion,
        "hash-deleted-feed",
        fields::CREATE
    ));

    // Every interacted RSS item keeps its full body so it cannot become orphaned.
    for id in [
        "unread",
        "starred",
        "annotated",
        "tagged",
        "reading",
        "fulltext",
        "ai",
    ] {
        assert!(
            has(Entity::Item, id, fields::CREATE),
            "{id} item create kept"
        );
        assert!(
            has(
                Entity::ContentVersion,
                &format!("hash-{id}-feed"),
                fields::CREATE
            ),
            "{id} feed version kept"
        );
        assert!(has(Entity::Item, id, fields::VERSION), "{id} version kept");
        assert!(has(Entity::Item, id, "meta"), "{id} meta kept");
    }
    // Saved non-RSS item is always kept.
    assert!(has(Entity::Item, "saved", fields::CREATE));
}

#[test]
fn migration_9_compacts_legacy_bloated_ops_and_trims_pending_feed_bodies() {
    let dir = tempfile::tempdir().unwrap();
    {
        let mut conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
        crate::schema::migrate_to(&mut conn, 8).unwrap();
        // Two RSS items: one plain, one starred.
        conn.execute(
            "INSERT INTO items(id,account_id,upstream_id,kind,title,published_at,added_at,starred)
             VALUES('plain','acct','up-plain','feed','Plain',1,1,0),
                   ('star','acct','up-star','feed','Star',2,2,1)",
            [],
        )
        .unwrap();
        conn.execute(
            "INSERT INTO content_versions(hash,item_id,origin,raw_blob,raw_mime,text_len,created_at)
             VALUES('cv-plain','plain','feed','r1','text/html',10,1),
                   ('cv-star','star','feed','r2','text/html',10,2)",
            [],
        )
        .unwrap();
        // Winning clocks.
        for (entity, id, field, hlc) in [
            ("item", "plain", "create", "0000000000001-000000-srv"),
            (
                "content_version",
                "cv-plain",
                "create",
                "0000000000002-000000-srv",
            ),
            ("item", "plain", "read", "0000000000020-000000-me"),
            ("item", "star", "create", "0000000000003-000000-srv"),
        ] {
            conn.execute(
                "INSERT INTO field_clock(entity,entity_id,field,hlc) VALUES(?,?,?,?)",
                params![entity, id, field, hlc],
            )
            .unwrap();
        }
        // Superseded ops + a duplicate same-HLC row + already-pending remote feed bodies.
        for (op_id, hlc, entity, id, field, val, origin, uploaded) in [
            (
                "p-create",
                "0000000000001-000000-srv",
                "item",
                "plain",
                "create",
                "{}",
                "remote",
                0,
            ),
            (
                "p-cv",
                "0000000000002-000000-srv",
                "content_version",
                "cv-plain",
                "create",
                "{}",
                "remote",
                0,
            ),
            (
                "p-read-old1",
                "0000000000010-000000-me",
                "item",
                "plain",
                "read",
                "true",
                "local",
                0,
            ),
            (
                "p-read-old2",
                "0000000000015-000000-me",
                "item",
                "plain",
                "read",
                "false",
                "local",
                0,
            ),
            (
                "p-read-win",
                "0000000000020-000000-me",
                "item",
                "plain",
                "read",
                "true",
                "local",
                0,
            ),
            (
                "p-read-dup",
                "0000000000020-000000-me",
                "item",
                "plain",
                "read",
                "true",
                "local",
                0,
            ),
            (
                "s-create",
                "0000000000003-000000-srv",
                "item",
                "star",
                "create",
                "{}",
                "remote",
                0,
            ),
        ] {
            conn.execute(
                "INSERT INTO ops(op_id,hlc,entity,entity_id,field,value,origin,uploaded,upstream_pending)
                 VALUES(?,?,?,?,?,?,?,?,0)",
                params![op_id, hlc, entity, id, field, val, origin, uploaded],
            )
            .unwrap();
        }
    }
    let s = Store::open(dir.path()).unwrap();
    // Superseded ops and same-HLC duplicate are gone: 4 winning ops left.
    assert_eq!(s.count_ops_since(0).unwrap(), 4);
    // Plain RSS remote body ops were marked uploaded=1; only plain's read and star's create stay pending.
    let pending = s.unuploaded_ops(100).unwrap();
    let mut ids: Vec<&str> = pending.iter().map(|o| o.op.op_id.as_str()).collect();
    ids.sort();
    assert_eq!(ids, ["s-create", "state:p-read-win"]);
}

#[test]
fn out_of_order_state_ops_apply_when_item_arrives_later() {
    let (_d, s) = store();
    // Client state ops arrive before Item/create (or before server FreshRSS ingest).
    let read_op = op(10, "devA", Entity::Item, "a", fields::READ, json!(true));
    let fin_op = op(11, "devA", Entity::Item, "a", fields::FINISHED, json!(true));
    let prog_op = op(
        12,
        "devA",
        Entity::Progress,
        "a",
        fields::LOCATOR,
        serde_json::to_value(Locator {
            content_hash: "h".into(),
            position: Position::Block {
                block_id: "b2".into(),
                offset: 3,
            },
            quote: TextQuote::default(),
            progression: 0.6,
        })
        .unwrap(),
    );
    assert!(s.apply_remote_from(&read_op, Some("devA"), false).unwrap());
    assert!(s.apply_remote_from(&fin_op, Some("devA"), false).unwrap());
    assert!(s.apply_remote_from(&prog_op, Some("devA"), false).unwrap());

    // Now the server ingests the article from FreshRSS (which still has read=false).
    assert!(s.insert_item(&item("a", 1)).unwrap());
    let row = s.item("a").unwrap().unwrap();
    assert!(row.item.read, "prior read op applied on insert");
    assert!(row.item.finished, "prior finished op applied on insert");
    assert_eq!(row.item.progress, 1.0);
    assert_eq!(s.progress("a").unwrap().unwrap().progression, 0.6);
    // Because the client's read=true differs from FreshRSS's read=false, it is
    // queued to push back to FreshRSS.
    let upstream = s.upstream_pending().unwrap();
    assert_eq!(upstream.len(), 1);
    assert_eq!(upstream[0].op.op_id, read_op.op_id);

    // Same commutativity when Item/create arrives via an op on another device.
    let (_d2, s2) = store();
    assert!(s2.apply_remote(&read_op).unwrap());
    assert!(s2.apply_remote(&fin_op).unwrap());
    assert!(
        s2.apply_remote(&op(
            20,
            "srv",
            Entity::Item,
            "a",
            fields::CREATE,
            serde_json::to_value(item("a", 1)).unwrap(),
        ))
        .unwrap()
    );
    let row2 = s2.item("a").unwrap().unwrap();
    assert!(row2.item.read && row2.item.finished);
}

#[test]
fn older_upload_and_echo_cannot_ack_a_regenerated_artifact() {
    let (_dir, s) = store();
    let write = |payload| {
        s.put_ai_artifact("key", "i", "summary", "v", Some("en"), None, payload, true)
            .unwrap();
    };
    write("first");
    let old = s.unuploaded_ai_artifacts().unwrap().pop().unwrap();
    write("second");
    s.mark_ai_artifacts_uploaded(&[(old.0, old.7)]).unwrap();
    s.apply_remote(&op(
        1,
        "hub",
        Entity::Artifact,
        "key",
        fields::CREATE,
        json!({"item_id":"i","kind":"summary","content_hash":"v","lang":"en","payload":"first"}),
    ))
    .unwrap();
    let new = s.unuploaded_ai_artifacts().unwrap().pop().unwrap();
    assert_eq!(new.6, "second");
    assert!(new.7 > old.7);
    s.mark_ai_artifacts_uploaded(&[(new.0, new.7)]).unwrap();
    assert!(s.unuploaded_ai_artifacts().unwrap().is_empty());
}

#[test]
fn migration_12_projects_legacy_states_and_replays_them_on_a_new_device() {
    use eddy_model::ReadingState::{Read, Reading, Unread};

    let dir = tempfile::tempdir().unwrap();
    {
        let mut conn = rusqlite::Connection::open(dir.path().join("eddy.sqlite3")).unwrap();
        crate::schema::migrate_to(&mut conn, 11).unwrap();
        conn.execute_batch(
            "INSERT INTO devices(id,name,token_hash,created_at,client_kind)
             VALUES('mac','Mac','one',0,'native'), ('web','Web','two',0,'web');
             INSERT INTO items(id,kind,title,published_at,added_at,read,finished,progress,last_read_at)
             VALUES ('top','saved','Top',1,1,0,0,0,123),
                    ('opened','saved','Opened',1,1,1,0,0,NULL),
                    ('done','saved','Done',1,1,0,1,0.4,123),
                    ('early','saved','Early',1,1,0,0,0.001,123),
                    ('late','saved','Late',1,1,1,0,0.97,123);
             INSERT INTO ops(op_id,hlc,entity,entity_id,field,value,origin,uploaded)
             VALUES ('r','0000000000010-000000-a','item','late','read','true','remote',1),
                    ('f','0000000000123-000000-b','item','late','finished','false','remote',1),
                    ('p','0000000000123-000000-b','progress','late','locator',
                    '{\"content_hash\":\"h\",\"position\":{\"type\":\"pdf\",\"page\":97,\"progression\":0.0},\"quote\":{\"exact\":\"\",\"prefix\":\"\",\"suffix\":\"\"},\"progression\":0.97}', 'local',0);"
        ).unwrap();
    }
    let upgraded = Store::open(dir.path()).unwrap();
    let devices = upgraded.devices().unwrap();
    assert!(
        devices
            .iter()
            .any(|d| d.id == "mac" && d.client_kind == "pending")
    );
    assert!(
        devices
            .iter()
            .any(|d| d.id == "web" && d.client_kind == "web")
    );
    for (id, state, progress, last) in [
        ("top", Unread, 0.0, None),
        ("opened", Read, 1.0, None),
        ("done", Read, 1.0, Some(123)),
        ("early", Reading, 0.001, Some(123)),
        ("late", Reading, 0.97, Some(123)),
    ] {
        let row = upgraded.item(id).unwrap().unwrap().item;
        assert_eq!(
            (row.reading_state, row.progress, row.last_read_at),
            (state, progress, last)
        );
        assert_eq!((row.read, row.finished), (state == Read, state == Read));
    }
    let ops = upgraded.unuploaded_ops(10).unwrap();
    assert_eq!(ops.len(), 2);
    assert_eq!(ops[1].op.field, fields::READING_STATE);
    assert_eq!(ops[1].op.value, "reading");
    assert_eq!(ops[1].op.hlc.wall_ms, 123);
    let (_dir, peer) = store();
    // State before position before CREATE, as can happen on a server switch.
    for entry in ops.iter().rev() {
        peer.apply_remote(&entry.op).unwrap();
    }
    let mut legacy = json!(item("late", 1));
    legacy.as_object_mut().unwrap().remove("reading_state");
    legacy["read"] = json!(true);
    peer.apply_remote(&op(1, "a", Entity::Item, "late", fields::CREATE, legacy))
        .unwrap();
    let row = peer.item("late").unwrap().unwrap().item;
    assert_eq!(
        (row.reading_state, row.progress, row.last_read_at),
        (Reading, 0.97, Some(123))
    );
    assert!(!row.read && !row.finished);
}

#[test]
fn reading_state_and_locator_converge_regardless_of_arrival_order() {
    use eddy_model::ReadingState::{Read, Reading, Unread};
    let position = op(
        50,
        "device",
        Entity::Progress,
        "a",
        fields::LOCATOR,
        json!(Locator {
            content_hash: "h".into(),
            position: Position::Pdf {
                page: 1,
                progression: 0.0
            },
            quote: TextQuote::default(),
            progression: 0.01,
        }),
    );
    let state = |n, value| {
        op(
            n,
            "device",
            Entity::Item,
            "a",
            fields::READING_STATE,
            json!(value),
        )
    };
    for order in [
        [state(20, "read"), position.clone()],
        [position.clone(), state(20, "read")],
    ] {
        let (_dir, s) = store();
        s.insert_item(&item("a", 1)).unwrap();
        for change in order {
            s.apply_remote(&change).unwrap();
        }
        let row = || s.item("a").unwrap().unwrap().item;
        assert_eq!((row().reading_state, row().progress), (Read, 1.0));
        assert_eq!(row().last_read_at, Some(50));
        assert_eq!(s.progress("a").unwrap().unwrap().progression, 0.01);
        assert!(!s.apply_remote(&state(10, "reading")).unwrap());
        assert!(s.apply_remote(&state(60, "reading")).unwrap());
        assert_eq!((row().reading_state, row().progress), (Reading, 0.01));
        assert!(s.apply_remote(&state(70, "unread")).unwrap());
        assert_eq!(
            (row().reading_state, row().progress, row().last_read_at),
            (Unread, 0.0, None)
        );
        let result = s
            .apply_remote_batch("device", &[state(80, "broken")])
            .unwrap();
        assert_eq!((result.applied, result.rejected.len()), (0, 1));
        assert_eq!(row().reading_state, Unread);
    }
}
