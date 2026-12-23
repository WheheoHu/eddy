//! End-to-end sync: a standalone client migrates to a server, a second client
//! (separate data directory) joins, and changes flow between them and back to
//! FreshRSS.

mod common;

use std::time::Duration;

use common::*;
use eddy_core::{Engine, ItemFilter, ItemQuery, Mode};
use eddy_server::{AppState, ServerConfig, create_pairing_code, router};
use serde_json::json;
use wiremock::matchers::{method, path, path_regex, query_param, query_param_is_missing};
use wiremock::{Mock, MockServer, ResponseTemplate};

async fn pages() -> MockServer {
    let server = MockServer::start().await;
    let body: String = (0..20).map(|i| format!("<p>Paragraph {i} on importance sampling and multiple importance sampling weights.</p>")).collect();
    Mock::given(method("GET"))
        .and(path("/essay"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "text/html").set_body_string(format!(
            "<html><head><title>Sampling Essay</title></head><body><article><h1>Sampling Essay</h1>{body}</article></body></html>"
        )))
        .mount(&server)
        .await;
    server
}

/// A one-chapter EPUB with an image.
fn book() -> Vec<u8> {
    use std::io::Write;
    let files: [(&str, &[u8]); 5] = [
        ("META-INF/container.xml", br#"<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>"#),
        ("content.opf", br#"<package><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Path Tracing Notes</dc:title></metadata>
<manifest><item id="c" href="c.xhtml" media-type="application/xhtml+xml"/><item id="i" href="i.png" media-type="image/png"/></manifest>
<spine><itemref idref="c"/></spine></package>"#),
        ("c.xhtml", br#"<html><body><h1>Radiance</h1><p>Radiance is constant along rays in a vacuum.</p><img src="i.png"/></body></html>"#),
        ("i.png", b"\x89PNG\r\n\x1a\n-figure"),
        ("mimetype", b"application/epub+zip"),
    ];
    let mut zip = zip::ZipWriter::new(std::io::Cursor::new(Vec::new()));
    for (name, body) in files {
        zip.start_file(name, zip::write::SimpleFileOptions::default())
            .unwrap();
        zip.write_all(body).unwrap();
    }
    zip.finish().unwrap().into_inner()
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn standalone_client_migrates_and_a_second_device_joins() {
    let (fresh, fresh_state) = stateful_freshrss().await;
    let site = pages().await;

    // Client A starts standalone with real local data.
    let dir_a = tempfile::tempdir().unwrap();
    let a = client(dir_a.path());
    a.configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    a.refresh().await.unwrap();
    let new_post = find(&a, "New post");
    a.set_read(&new_post.item.id, true).await.unwrap();
    a.refresh().await.unwrap();
    assert!(
        !fresh_state.lock().unwrap().unread.contains(&2),
        "standalone pushes to FreshRSS directly"
    );
    let essay = a.save_url(&format!("{}/essay", site.uri())).await.unwrap();
    let essay_doc = a.document(&essay.item.id).await.unwrap().unwrap().document;
    let mid = essay_doc.blocks[essay_doc.blocks.len() / 2].id.clone();
    a.record_progress(&essay.item.id, &mid, 4, false, true)
        .unwrap();
    let tag = a.create_tag("Sampling").unwrap();
    a.set_item_tag(&essay.item.id, &tag, true).unwrap();
    let note = a
        .save_text(
            Some("Field notes"),
            "Rays are *straight*: $L_o = L_e$.",
            eddy_core::TextFormat::Markdown,
            None,
        )
        .await
        .unwrap();
    let note_doc = a.document(&note.item.id).await.unwrap().unwrap().document;
    let book_file = dir_a.path().join("notes.epub");
    std::fs::write(&book_file, book()).unwrap();
    let imported = a.import_file(&book_file).await.unwrap();
    a.import_rule_pack("private", "name = \"Private\"\nversion = 1\n[[site]]\ndomains = [\"example.com\"]\nstrategies = [\"archive\"]\n").unwrap();

    // The server starts empty.
    let server_dir = tempfile::tempdir().unwrap();
    let state = AppState::open(&ServerConfig {
        data_dir: server_dir.path().to_path_buf(),
        master_key: [9u8; 32],
        admin_password: None,
        server_url: None,
    })
    .unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(axum::serve(listener, router(state.clone())).into_future());

    // A migrates: its FreshRSS account and all local changes move over.
    let code = create_pairing_code(&state.store, Duration::from_secs(60)).unwrap();
    let status = a.connect_server(&url, &code, "Mac A").await.unwrap();
    assert_eq!(status.account.unwrap().username, "me");
    assert_eq!(a.status().unwrap().mode, Mode::Server);
    assert!(
        a.connect_server(&url, &code, "again").await.is_err(),
        "pairing codes are single use"
    );
    assert!(state.engine.server_account().is_some());
    let secrets = std::fs::read_to_string(server_dir.path().join("secrets.json")).unwrap();
    assert!(
        !secrets.contains("\"pw\""),
        "the FreshRSS password is encrypted at rest"
    );

    // B joins with its own data directory and receives everything.
    let dir_b = tempfile::tempdir().unwrap();
    let b = client(dir_b.path());
    let code_b = create_pairing_code(&state.store, Duration::from_secs(60)).unwrap();
    b.connect_server(&url, &code_b, "Mac B").await.unwrap();
    assert_eq!(b.items(&ItemQuery::default()).unwrap().len(), 5);
    assert!(find(&b, "New post").item.read, "read state from A");
    assert!(
        find(&b, "Old post").item.starred,
        "starred state from FreshRSS"
    );
    let b_essay = find(&b, "Sampling Essay");
    assert_eq!(b_essay.item.id, essay.item.id);
    let b_doc = b
        .document(&b_essay.item.id)
        .await
        .unwrap()
        .expect("blob fetched from the server")
        .document;
    assert_eq!(b_doc, essay_doc);
    // Text saved as it is has no page to fetch again: it comes whole.
    let b_note = find(&b, "Field notes");
    assert_eq!(
        (b_note.item.id.as_str(), &b_note.item.url),
        (note.item.id.as_str(), &None)
    );
    let b_note_doc = b
        .document(&b_note.item.id)
        .await
        .unwrap()
        .expect("saved text from the server")
        .document;
    assert_eq!(b_note_doc, note_doc);
    let resume = b.resume_point(&b_essay.item.id).unwrap().unwrap();
    assert!(resume.from_other_device);
    assert_eq!(resume.block_id.as_deref(), Some(mid.as_str()));
    assert_eq!(resume.offset, 4);
    assert_eq!(
        b.item_tags(&b_essay.item.id).unwrap().tags[0].name,
        "Sampling"
    );
    assert_eq!(
        b.rule_packs().packs,
        vec![("Private".to_string(), 1)],
        "private rule packs are distributed"
    );
    // An imported book arrives with its chapters; the book file itself
    // (for images) comes from the server on demand.
    let books = b.series_list().unwrap();
    let notes = books
        .iter()
        .find(|s| s.title == "Path Tracing Notes")
        .unwrap();
    assert_eq!(
        notes.next_item_id.as_deref(),
        Some(imported.item_id.as_str())
    );
    let chapter = b
        .document(&imported.item_id)
        .await
        .unwrap()
        .expect("chapter document from the server")
        .document;
    assert!(chapter.plain_text().contains("constant along rays"));
    let figure = chapter
        .blocks
        .iter()
        .find_map(|b| match &b.kind {
            eddy_model::BlockKind::Image { src, .. } => Some(src.clone()),
            _ => None,
        })
        .unwrap();
    assert_eq!(
        b.image(&figure, None).await.unwrap().0,
        b"\x89PNG\r\n\x1a\n-figure"
    );

    let feed_doc = b
        .document(&find(&b, "Unread elsewhere").item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    assert!(feed_doc.plain_text().contains("Unread elsewhere"));

    // Server-side search over the full history.
    let hits = b.search_all("importance sampling", 10).await.unwrap();
    assert_eq!(hits[0].item.item.id, essay.item.id);

    // A listens live; B stars an item; the server pushes it to FreshRSS and A
    // picks it up without a manual refresh.
    a.start_live_sync();
    tokio::time::sleep(Duration::from_millis(200)).await;
    let unread = find(&b, "Unread elsewhere");
    b.set_starred(&unread.item.id, true).await.unwrap();
    b.refresh().await.unwrap();
    assert!(
        eventually(|| fresh_state.lock().unwrap().starred.contains(&3)).await,
        "server pushed the star to FreshRSS"
    );
    let a_engine = a.clone();
    let id = unread.item.id.clone();
    assert!(
        eventually(move || a_engine.item(&id).unwrap().unwrap().item.starred).await,
        "live sync delivered the change to A"
    );

    // Concurrent progress on two devices: the later write wins everywhere.
    b.record_progress(&essay.item.id, &essay_doc.blocks[2].id, 0, false, true)
        .unwrap();
    b.refresh().await.unwrap();
    a.refresh().await.unwrap();
    assert_eq!(
        a.resume_point(&essay.item.id)
            .unwrap()
            .unwrap()
            .block_id
            .as_deref(),
        Some(essay_doc.blocks[2].id.as_str())
    );
    let shelf = a
        .items(&ItemQuery {
            filter: ItemFilter::ContinueReading,
            ..Default::default()
        })
        .unwrap();
    assert!(
        shelf[0].item.progress < 0.2,
        "A's list shows B's later position, not its own earlier one"
    );
    a.stop_live_sync();

    // An article already read on the FreshRSS web arrives read and is not
    // announced (or auto-processed) as new.
    fresh_state.lock().unwrap().listed.push(4);
    assert_eq!(b.refresh().await.unwrap().new_items, 0);
    assert!(find(&b, "Read on the web").item.read);

    // Deleting the book on A removes it, chapters included, from B.
    let book_id = imported.series_id.clone().unwrap();
    assert!(b.collection().unwrap().iter().any(|e| e.id == book_id));
    a.delete_entry(&book_id).await.unwrap();
    a.refresh().await.unwrap();
    b.refresh().await.unwrap();
    assert!(b.collection().unwrap().iter().all(|e| e.id != book_id));
    assert!(
        b.items(&ItemQuery {
            filter: ItemFilter::Series(book_id),
            ..Default::default()
        })
        .unwrap()
        .is_empty()
    );

    // Disconnecting keeps local data.
    b.disconnect_server().await.unwrap();
    assert_eq!(b.status().unwrap().mode, Mode::Unconfigured);
    assert_eq!(b.items(&ItemQuery::default()).unwrap().len(), 6);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn server_loads_history_in_the_background_and_announces_it() {
    let (fresh, _) = stateful_freshrss().await;
    let contents = "^/api/greader.php/reader/api/0/stream/contents/.*";
    let read_entry = |n: u64, title: &str| {
        json!({
            "id": format!("tag:google.com,2005:reader/item/{n:016x}"), "title": title, "published": 1_700_000_000 + n,
            "categories": ["user/-/state/com.google/reading-list", READ], "alternate": [{"href": format!("https://blog.example/{n}")}],
            "summary": {"content": format!("<p>Body of {title}.</p>")},
            "origin": {"streamId": "feed/1", "title": "Graphics Blog"}
        })
    };
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param_is_missing("c"))
        .respond_with(
            ResponseTemplate::new(200).set_body_json(
                json!({"items": [read_entry(1, "Old post")], "continuation": "older"}),
            ),
        )
        .with_priority(1)
        .mount(&fresh)
        .await;
    // Slow enough that the client has connected before the page lands.
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param("c", "older"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(Duration::from_secs(1))
                .set_body_json(json!({"items": [read_entry(9, "Archived")]})),
        )
        .with_priority(1)
        .expect(1)
        .mount(&fresh)
        .await;

    let server_dir = tempfile::tempdir().unwrap();
    let state = AppState::open(&ServerConfig {
        data_dir: server_dir.path().to_path_buf(),
        master_key: [3u8; 32],
        admin_password: None,
        server_url: None,
    })
    .unwrap();
    state
        .engine
        .configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(axum::serve(listener, router(state.clone())).into_future());

    let dir = tempfile::tempdir().unwrap();
    let device = client(dir.path());
    let code = create_pairing_code(&state.store, Duration::from_secs(60)).unwrap();
    device.connect_server(&url, &code, "Mac").await.unwrap();
    let has_archived = |engine: &Engine| {
        engine
            .items(&ItemQuery::default())
            .unwrap()
            .iter()
            .any(|r| r.item.title == "Archived")
    };
    assert!(!has_archived(&device), "history is not part of the refresh");

    device.start_live_sync();
    let watched = device.clone();
    assert!(
        eventually(move || has_archived(&watched)).await,
        "the server announced the history page"
    );
    assert!(find(&device, "Archived").item.read);
    device.stop_live_sync();
}

#[tokio::test]
async fn unauthenticated_and_tampered_requests_are_rejected() {
    let server_dir = tempfile::tempdir().unwrap();
    let state = AppState::open(&ServerConfig {
        data_dir: server_dir.path().to_path_buf(),
        master_key: [1u8; 32],
        admin_password: None,
        server_url: None,
    })
    .unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(axum::serve(listener, router(state.clone())).into_future());

    let anonymous = eddy_sync::SyncClient::new(&url, None).unwrap();
    assert!(matches!(
        anonymous.info().await,
        Err(eddy_sync::SyncError::Unauthorized)
    ));
    let forged = eddy_sync::SyncClient::new(&url, Some("f".repeat(64))).unwrap();
    assert!(matches!(
        forged.pull(0, 10).await,
        Err(eddy_sync::SyncError::Unauthorized)
    ));
    assert!(
        anonymous
            .pair(&eddy_sync::PairRequest {
                code: "WRONG-CODE".into(),
                device_id: "d".into(),
                device_name: "x".into()
            })
            .await
            .is_err()
    );

    let code = create_pairing_code(&state.store, Duration::from_secs(60)).unwrap();
    let paired = anonymous
        .pair(&eddy_sync::PairRequest {
            code: code.to_lowercase(),
            device_id: "d".into(),
            device_name: "x".into(),
        })
        .await
        .unwrap();
    let device = eddy_sync::SyncClient::new(&url, Some(paired.token)).unwrap();
    // Unconfigured server reports video_capable == false and lists empty video jobs.
    assert!(!paired.info.video_capable);
    assert_eq!(paired.info.doc_schema, Some(eddy_core::DOC_SCHEMA_VERSION));
    assert!(device.video_jobs().await.unwrap().is_empty());
    // Rejects non-HTTP local path on server video-jobs endpoint.
    assert!(
        device
            .create_video_job(&eddy_sync::CreateVideoJobRequest {
                source: "/etc/passwd".into(),
                pipeline: None,
                transcript_policy: None,
                target_language: None,
            })
            .await
            .is_err()
    );
    // A blob must match its hash.
    assert!(
        device
            .put_blob(&"0".repeat(64), b"content".to_vec(), "text/plain")
            .await
            .is_err()
    );
    let key = eddy_model::ids::sha256_hex(b"content");
    device
        .put_blob(&key, b"content".to_vec(), "text/plain")
        .await
        .unwrap();
    assert_eq!(device.get_blob(&key).await.unwrap().unwrap().0, b"content");
    assert!(device.put_config("../etc/passwd", "x").await.is_err());
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn switching_to_a_new_server_compacts_history_and_skips_plain_freshrss_bodies() {
    let (fresh, fresh_state) = stateful_freshrss().await;
    let first_dir = tempfile::tempdir().unwrap();
    let first = TestServer::start(first_dir.path()).await;

    // A starts standalone with FreshRSS, pairs with Server 1 (OrbStack).
    let dir_a = tempfile::tempdir().unwrap();
    let a = client(dir_a.path());
    a.configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    a.connect_server(&first.url, &first.code(), "Mac A")
        .await
        .unwrap();
    // Server 1 has synced 3 FreshRSS articles ("Old post" starred, "New post", "Unread elsewhere").
    assert_eq!(a.items(&ItemQuery::default()).unwrap().len(), 3);

    // Mark "New post" read+finished, save a note, and record 15 progress updates on it.
    let new_post = find(&a, "New post");
    a.mark_read(std::slice::from_ref(&new_post.item.id))
        .unwrap();
    let note = a
        .save_text(
            Some("Switch note"),
            "Paragraph one.\n\nParagraph two.\n\nParagraph three.",
            eddy_core::TextFormat::Markdown,
            None,
        )
        .await
        .unwrap();
    let note_doc = a.document(&note.item.id).await.unwrap().unwrap().document;
    for i in 0..15usize {
        let block = &note_doc.blocks[i % note_doc.blocks.len()].id;
        a.record_progress(&note.item.id, block, 0, false, true)
            .unwrap();
    }
    a.refresh().await.unwrap();
    assert_eq!(a.status().unwrap().pending_uploads, 0);
    first.stop().await;

    // Switch A from Server 1 to a brand-new empty Server 2 (NAS).
    let second_dir = tempfile::tempdir().unwrap();
    let second = TestServer::start(second_dir.path()).await;
    a.disconnect_server().await.unwrap();
    a.pair_server(&second.url, &second.code(), "Mac A")
        .await
        .unwrap();

    // Right after pairing (before syncing), verify the pending queue stayed compact:
    // - 15 progress updates collapsed into a locator and one state op
    // - Only the completed plain FreshRSS article can skip its body
    // - Total pending is far smaller than raw history + all 3 feed bodies
    let pending_before = a.status().unwrap().pending_uploads;
    assert!(
        pending_before < 20,
        "expected compact pending queue, got {pending_before}"
    );

    // Sync A with Server 2; Server 2 pulls FreshRSS and merges A's state.
    a.refresh().await.unwrap();
    assert_eq!(a.status().unwrap().pending_uploads, 0);

    // A second device B joins Server 2 and sees the complete converged state:
    // all 3 FreshRSS articles, New post read+finished, Old post starred, and the saved note.
    let dir_b = tempfile::tempdir().unwrap();
    let b = client(dir_b.path());
    b.connect_server(&second.url, &second.code(), "Mac B")
        .await
        .unwrap();
    assert_eq!(b.items(&ItemQuery::default()).unwrap().len(), 4);
    let b_new = find(&b, "New post");
    assert!(b_new.item.read && b_new.item.finished);
    assert_eq!(b_new.item.progress, 1.0);
    assert_eq!(b_new.item.reading_state, eddy_core::ReadingState::Read);
    assert!(find(&b, "Old post").item.starred);
    assert!(!find(&b, "Unread elsewhere").item.read);
    let b_note = find(&b, "Switch note");
    assert!(b.resume_point(&b_note.item.id).unwrap().is_some());
    assert!(
        eventually(|| !fresh_state.lock().unwrap().unread.contains(&2)).await,
        "New post read state stays reflected in FreshRSS"
    );
    second.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn stale_doc_schema_epub_upgrades_from_server_and_falls_back_offline() {
    let server_dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(server_dir.path()).await;

    // Import an EPUB directly on the server (the same path server Video-to-Book uses).
    let book_file = server_dir.path().join("dlss.epub");
    std::fs::write(&book_file, book()).unwrap();
    let imported = server.state.engine.import_file(&book_file).await.unwrap();

    // Simulate the book having been produced by an older eddy-server (schema N-1):
    // downgrade `doc_schema` in both the server's `content_versions` and its synced op.
    let old_schema = eddy_doc::SCHEMA_VERSION - 1;
    let conn = rusqlite::Connection::open(server_dir.path().join("eddy.sqlite3")).unwrap();
    conn.execute(
        "UPDATE content_versions SET doc_schema = ?1 WHERE item_id = ?2",
        rusqlite::params![old_schema, imported.item_id],
    )
    .unwrap();
    let (op_id, val_str): (String, String) = conn
        .query_row(
            "SELECT op_id, value FROM ops WHERE entity = 'content_version' AND field = 'create'",
            [],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    let mut val: serde_json::Value = serde_json::from_str(&val_str).unwrap();
    val["doc_schema"] = json!(old_schema);
    conn.execute(
        "UPDATE ops SET value = ?1 WHERE op_id = ?2",
        rusqlite::params![val.to_string(), op_id],
    )
    .unwrap();
    drop(conn);

    // Client A joins: sync + prefetch should obtain raw_blob and upgrade the chapter
    // automatically instead of leaving it unreadable.
    let dir_a = tempfile::tempdir().unwrap();
    let a = client(dir_a.path());
    a.connect_server(&server.url, &server.code(), "Mac A")
        .await
        .unwrap();
    let loaded_a = a
        .document(&imported.item_id)
        .await
        .unwrap()
        .expect("stale-schema chapter should regenerate from server raw_blob");
    assert_eq!(loaded_a.document.schema_version, eddy_doc::SCHEMA_VERSION);
    assert!(
        loaded_a
            .document
            .plain_text()
            .contains("constant along rays")
    );

    // Client B reproduces the exact state where an old doc_blob is already on disk,
    // raw_blob is NOT on disk, and doc_schema is N-1.
    let dir_b = tempfile::tempdir().unwrap();
    let b = client(dir_b.path());
    b.connect_server(&server.url, &server.code(), "Mac B")
        .await
        .unwrap();
    let b_conn = rusqlite::Connection::open(dir_b.path().join("eddy.sqlite3")).unwrap();
    let (raw_blob, doc_blob): (String, String) = b_conn
        .query_row(
            "SELECT raw_blob, doc_blob FROM content_versions WHERE item_id = ?1",
            [&imported.item_id],
            |r| Ok((r.get(0)?, r.get(1)?)),
        )
        .unwrap();
    // Remove raw_blob locally and reset doc_schema back to N-1 while keeping doc_blob on disk.
    let shard = &raw_blob[raw_blob.len() - 2..];
    let _ = std::fs::remove_file(dir_b.path().join("blobs").join(shard).join(&raw_blob));
    b_conn
        .execute("DELETE FROM blobs WHERE key = ?1", [&raw_blob])
        .unwrap();
    b_conn
        .execute(
            "UPDATE content_versions SET doc_schema = ?1 WHERE item_id = ?2",
            rusqlite::params![old_schema, imported.item_id],
        )
        .unwrap();
    drop(b_conn);

    // Online: opening the chapter must fetch raw_blob and upgrade doc_schema to SCHEMA_VERSION.
    let loaded_b =
        b.document(&imported.item_id).await.unwrap().expect(
            "on-demand fetch_missing_blobs must download raw_blob when doc_schema is stale",
        );
    assert_eq!(loaded_b.document.schema_version, eddy_doc::SCHEMA_VERSION);
    assert!(
        loaded_b
            .document
            .plain_text()
            .contains("constant along rays")
    );
    let b_conn = rusqlite::Connection::open(dir_b.path().join("eddy.sqlite3")).unwrap();
    let upgraded_schema: u32 = b_conn
        .query_row(
            "SELECT doc_schema FROM content_versions WHERE item_id = ?1",
            [&imported.item_id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(upgraded_schema, eddy_doc::SCHEMA_VERSION);

    // Now simulate offline with only the old doc_blob on disk (no raw_blob):
    // must fall back to rendering doc_blob without overwriting doc_schema.
    let _ = std::fs::remove_file(dir_b.path().join("blobs").join(shard).join(&raw_blob));
    b_conn
        .execute("DELETE FROM blobs WHERE key = ?1", [&raw_blob])
        .unwrap();
    b_conn
        .execute(
            "UPDATE content_versions SET doc_schema = ?1, doc_blob = ?2 WHERE item_id = ?3",
            rusqlite::params![old_schema, doc_blob, imported.item_id],
        )
        .unwrap();
    server.stop().await;

    let offline_doc =
        b.document(&imported.item_id).await.unwrap().expect(
            "offline client should fall back to cached doc_blob when raw_blob is unreachable",
        );
    assert!(
        offline_doc
            .document
            .plain_text()
            .contains("constant along rays")
    );
    let still_old: u32 = b_conn
        .query_row(
            "SELECT doc_schema FROM content_versions WHERE item_id = ?1",
            [&imported.item_id],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(still_old, old_schema);

    // Finally, simulate a document written by a future incompatible schema (> SCHEMA_VERSION)
    // whose JSON cannot be decoded and whose raw_blob is unavailable: must return UpgradeRequired.
    let future_schema = eddy_doc::SCHEMA_VERSION + 1;
    let bad_doc_bytes =
        br#"{"schema_version":999,"blocks":[{"id":"b1","kind":{"type":"future_block"}}]}"#;
    let bad_key = eddy_model::ids::sha256_hex(bad_doc_bytes);
    let bad_shard = &bad_key[bad_key.len() - 2..];
    std::fs::create_dir_all(dir_b.path().join("blobs").join(bad_shard)).unwrap();
    std::fs::write(
        dir_b.path().join("blobs").join(bad_shard).join(&bad_key),
        bad_doc_bytes,
    )
    .unwrap();
    b_conn
        .execute(
            "UPDATE content_versions SET doc_schema = ?1, doc_blob = ?2 WHERE item_id = ?3",
            rusqlite::params![future_schema, bad_key, imported.item_id],
        )
        .unwrap();
    drop(b_conn);

    let err = b.document(&imported.item_id).await.unwrap_err();
    assert!(
        matches!(err, eddy_core::EngineError::UpgradeRequired(_)),
        "expected UpgradeRequired for unreadable future schema, got {err:?}"
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn reading_survives_freshrss_refresh_and_bulk_marks_until_completion() {
    use eddy_core::ReadingState::{Read, Reading, Unread};

    let (fresh, upstream) = stateful_freshrss().await;
    let root = tempfile::tempdir().unwrap();
    let a = client(&root.path().join("a"));
    a.configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    a.refresh().await.unwrap();
    let post = find(&a, "New post").item;
    let id = &post.id;
    let block = &a.document(id).await.unwrap().unwrap().document.blocks[0].id;
    let item = || a.item(id).unwrap().unwrap().item;
    let filter = ItemFilter::Source(post.source_id.clone().unwrap());
    let unread = || {
        a.item_count(&ItemQuery {
            filter: filter.clone(),
            unread_only: true,
            ..Default::default()
        })
        .unwrap()
    };
    assert_eq!(unread(), 2);

    a.record_progress(id, block, 0, false, false).unwrap();
    assert_eq!(item().reading_state, Unread);
    a.record_progress(id, block, 1, false, false).unwrap();
    a.refresh().await.unwrap();
    let started = item();
    assert_eq!(started.reading_state, Reading);
    assert!(
        !started.read && !started.finished && started.progress > 0.0 && started.progress < 0.05
    );
    assert!(upstream.lock().unwrap().unread.contains(&2));
    assert_eq!(unread(), 1);
    assert_eq!(
        a.sources()
            .unwrap()
            .iter()
            .find(|s| Some(&s.source.id) == post.source_id.as_ref())
            .unwrap()
            .unread,
        1
    );
    assert_eq!(
        a.source_overview()
            .unwrap()
            .iter()
            .find(|s| Some(&s.source_id) == post.source_id.as_ref())
            .unwrap()
            .unread,
        1
    );
    assert_eq!(a.unread_feed_count(&filter, i64::MAX).unwrap(), 1);
    assert_eq!(a.mark_all_read(&filter, i64::MAX).unwrap(), 1);
    assert_eq!(unread(), 0);
    assert_eq!(item().reading_state, Reading);
    assert_eq!(find(&a, "Unread elsewhere").item.progress, 1.0);
    a.refresh().await.unwrap();

    // FreshRSS itself marks the in-progress item read, then unread.
    upstream.lock().unwrap().unread.remove(&2);
    a.refresh().await.unwrap();
    assert_eq!(item().reading_state, Read);
    assert_eq!(item().progress, 1.0);
    assert_eq!(a.resume_point(id).unwrap().unwrap().offset, 1);
    upstream.lock().unwrap().unread.insert(2);
    a.refresh().await.unwrap();
    assert_eq!(item().reading_state, Unread);
    assert_eq!((item().progress, item().last_read_at), (0.0, None));
    assert!(a.resume_point(id).unwrap().is_none());

    // Pair and exercise automatic completion and review on another device.
    let server = TestServer::start(&root.path().join("server")).await;
    a.connect_server(&server.url, &server.code(), "A")
        .await
        .unwrap();
    let b = client(&root.path().join("b"));
    b.connect_server(&server.url, &server.code(), "B")
        .await
        .unwrap();
    b.document(id).await.unwrap().unwrap();
    b.record_progress(id, block, 0, true, false).unwrap();
    b.refresh().await.unwrap();
    assert!(eventually(|| !upstream.lock().unwrap().unread.contains(&2)).await);
    b.record_progress(id, block, 2, false, true).unwrap();
    b.refresh().await.unwrap();
    a.refresh().await.unwrap();
    assert_eq!(item().reading_state, Read);
    assert!(item().read && item().finished && item().progress == 1.0);
    assert_eq!(a.resume_point(id).unwrap().unwrap().offset, 2);
    a.set_read(id, false).await.unwrap();
    a.refresh().await.unwrap();
    b.refresh().await.unwrap();
    assert_eq!(b.item(id).unwrap().unwrap().item.reading_state, Unread);
    assert!(b.resume_point(id).unwrap().is_none());
    assert!(eventually(|| upstream.lock().unwrap().unread.contains(&2)).await);
    server.stop().await;
}
