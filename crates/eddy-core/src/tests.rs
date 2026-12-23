use std::sync::Arc;

use eddy_model::BlockKind;
use serde_json::json;
use wiremock::matchers::{
    body_string_contains, method, path, path_regex, query_param, query_param_is_missing,
};
use wiremock::{Mock, MockServer, ResponseTemplate};

use crate::*;

fn chapter(title: &str, url: String) -> ChapterLink {
    ChapterLink {
        title: title.into(),
        url,
        level: 0,
    }
}

pub(crate) async fn mock_freshrss() -> MockServer {
    mock_freshrss_linking("https://blog.example").await
}

/// Mock FreshRSS whose items link to `{article_base}/{n}`.
pub(crate) async fn mock_freshrss_linking(article_base: &str) -> MockServer {
    let server = MockServer::start().await;
    let item = |n: u64, title: &str, read: bool| item_at(article_base, n, title, read);
    Mock::given(method("POST"))
        .and(path("/api/greader.php/accounts/ClientLogin"))
        .respond_with(ResponseTemplate::new(200).set_body_string("Auth=tok\n"))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/subscription/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "subscriptions": [{"id": "feed/1", "title": "Graphics Blog", "categories": [{"label": "Tech"}]}]
        })))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/stream/items/ids"))
        .and(query_param("s", "user/-/state/com.google/reading-list"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_json(json!({"itemRefs": [{"id": "2"}, {"id": "3"}]})),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/stream/items/ids"))
        .and(query_param("s", "user/-/state/com.google/starred"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"itemRefs": [{"id": "1"}]})))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex(
            "^/api/greader.php/reader/api/0/stream/contents/.*",
        ))
        .respond_with(ResponseTemplate::new(200).set_body_json(
            json!({"items": [item(1, "Old post", true), item(2, "New post", false)]}),
        ))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/greader.php/reader/api/0/stream/items/contents"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_json(json!({"items": [item(3, "Unread elsewhere", false)]})),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/token"))
        .respond_with(ResponseTemplate::new(200).set_body_string("T"))
        .mount(&server)
        .await;
    server
}

fn item_at(base: &str, n: u64, title: &str, read: bool) -> serde_json::Value {
    let mut cats = vec!["user/-/state/com.google/reading-list"];
    if read {
        cats.push("user/-/state/com.google/read");
    }
    json!({
        "id": format!("tag:google.com,2005:reader/item/{n:016x}"),
        "title": title,
        "published": 1_700_000_000 + n,
        "categories": cats,
        "alternate": [{"href": format!("{base}/{n}")}],
        "summary": {"content": format!("<h1>{title}</h1><p>Body of {title} with <img src=\"/img/{n}.png\"></p>")},
        "origin": {"streamId": "feed/1", "title": "Graphics Blog"}
    })
}

pub(crate) fn open(dir: &std::path::Path) -> Engine {
    open_with(dir, Arc::new(MemoryPlatform::default()))
}

pub(crate) fn open_with(dir: &std::path::Path, platform: Arc<MemoryPlatform>) -> Engine {
    Engine::open(dir, platform, EngineOptions::default()).unwrap()
}

#[tokio::test]
async fn standalone_refresh_ingests_items_and_reconciles_state() {
    let server = mock_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let keychain = Arc::new(MemoryPlatform::default());
    let engine = open_with(dir.path(), keychain.clone());
    assert_eq!(engine.status().unwrap().mode, Mode::Unconfigured);
    assert!(matches!(
        engine.refresh().await,
        Err(EngineError::NotConfigured)
    ));

    let account = engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    assert_eq!(
        account.base_url,
        format!("{}/api/greader.php", server.uri())
    );
    assert_eq!(engine.status().unwrap().mode, Mode::Standalone);

    let summary = engine.refresh().await.unwrap();
    assert_eq!(summary.new_items, 3);
    assert_eq!(summary.sources, 1);

    let rows = engine.items(&ItemQuery::default()).unwrap();
    let titles: Vec<_> = rows.iter().map(|r| r.item.title.as_str()).collect();
    assert_eq!(titles, ["Unread elsewhere", "New post", "Old post"]);
    let old = rows.iter().find(|r| r.item.title == "Old post").unwrap();
    assert!(old.item.read && old.item.starred);
    assert_eq!(old.source_title.as_deref(), Some("Graphics Blog"));
    assert_eq!(
        engine
            .sources()
            .unwrap()
            .iter()
            .find(|s| s.source.title == "Graphics Blog")
            .unwrap()
            .unread,
        2
    );

    let doc = engine
        .document(&old.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    // The leading heading repeats the title and is dropped.
    assert!(matches!(doc.blocks[0].kind, BlockKind::Paragraph { .. }));
    assert!(doc.blocks.iter().any(|b| matches!(&b.kind, BlockKind::Image { src, .. } if src == "https://blog.example/img/1.png")));

    // A second refresh is idempotent.
    assert_eq!(engine.refresh().await.unwrap().new_items, 0);

    // Reopening restores standalone mode from the keychain.
    drop(engine);
    let engine = open_with(dir.path(), keychain);
    assert_eq!(engine.status().unwrap().mode, Mode::Standalone);
}

#[tokio::test]
async fn read_history_backfills_in_the_background_and_resumes() {
    let server = mock_freshrss().await;
    let contents = "^/api/greader.php/reader/api/0/stream/contents/.*";
    let item = |n: u64, title: &str| item_at("https://blog.example", n, title, true);
    let page = |items: Vec<serde_json::Value>, next: Option<&str>| {
        ResponseTemplate::new(200).set_body_json(json!({"items": items, "continuation": next}))
    };
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param_is_missing("c"))
        .respond_with(page(
            vec![
                item_at("https://blog.example", 1, "Old post", true),
                item_at("https://blog.example", 2, "New post", false),
            ],
            Some("p2"),
        ))
        .with_priority(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param("c", "p2"))
        .respond_with(page(vec![item(10, "Archived one")], Some("p3")))
        .with_priority(1)
        .expect(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param("c", "p3"))
        .respond_with(ResponseTemplate::new(500))
        .with_priority(1)
        .up_to_n_times(1)
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex(contents))
        .and(query_param("c", "p3"))
        .respond_with(page(vec![item(11, "Archived two")], None))
        .with_priority(1)
        .expect(1)
        .mount(&server)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    let titles = |engine: &Engine| -> Vec<String> {
        engine
            .items(&ItemQuery::default())
            .unwrap()
            .into_iter()
            .map(|r| r.item.title)
            .collect()
    };

    // Nothing to walk before the first sync has found where history starts.
    assert_eq!(engine.backfill_history(None).await.unwrap(), 0);

    // A refresh takes only the newest page; history stays out of its way.
    let summary = engine.refresh().await.unwrap();
    assert_eq!(summary.new_items, 3);
    assert!(!titles(&engine).contains(&"Archived one".to_string()));

    // The walk reports progress per page and stops at a failing one; a
    // second walk started meanwhile returns at once.
    let totals = Arc::new(parking_lot::Mutex::new(Vec::new()));
    let seen = totals.clone();
    let on_page: HistoryCallback = Arc::new(move |added| seen.lock().push(added));
    let (walk, overlapping) = tokio::join!(
        engine.backfill_history(Some(on_page)),
        engine.backfill_history(None)
    );
    assert!(walk.is_err());
    assert_eq!(overlapping.unwrap(), 0);
    assert_eq!(*totals.lock(), [1]);
    assert!(!titles(&engine).contains(&"Archived two".to_string()));
    let archived = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .find(|r| r.item.title == "Archived one")
        .unwrap();
    assert!(archived.item.read);
    assert_eq!(archived.source_title.as_deref(), Some("Graphics Blog"));

    // Refreshing keeps the saved position; the next walk resumes there and
    // reaches the end.
    assert_eq!(engine.refresh().await.unwrap().new_items, 0);
    assert_eq!(engine.backfill_history(None).await.unwrap(), 1);
    assert!(titles(&engine).contains(&"Archived two".to_string()));

    // Once complete, older pages are not requested again.
    assert_eq!(engine.backfill_history(None).await.unwrap(), 0);
    engine.refresh().await.unwrap();
}

#[tokio::test]
async fn local_changes_are_pushed_to_freshrss() {
    let server = mock_freshrss().await;
    Mock::given(method("POST"))
        .and(path("/api/greader.php/reader/api/0/edit-tag"))
        .and(body_string_contains(
            "a=user%2F-%2Fstate%2Fcom.google%2Fread",
        ))
        .and(body_string_contains("0000000000000002"))
        .respond_with(ResponseTemplate::new(200).set_body_string("OK"))
        .expect(1..)
        .mount(&server)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let new_post = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .find(|r| r.item.title == "New post")
        .unwrap();
    engine.set_read(&new_post.item.id, true).await.unwrap();
    assert!(engine.item(&new_post.item.id).unwrap().unwrap().item.read);
    // Refresh pushes pending changes before pulling.
    engine.refresh().await.unwrap();
    assert!(engine.inner.store.upstream_pending().unwrap().is_empty());
}

#[tokio::test]
async fn mark_all_read_takes_unread_subscription_articles_up_to_a_moment() {
    let server = mock_freshrss().await;
    Mock::given(method("POST"))
        .and(path("/api/greader.php/reader/api/0/edit-tag"))
        .respond_with(ResponseTemplate::new(200).set_body_string("OK"))
        .mount(&server)
        .await;
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let saved = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    engine.set_read(&saved.item.id, false).await.unwrap();
    let unread_articles = |e: &Engine| {
        e.items(&ItemQuery {
            unread_only: true,
            ..Default::default()
        })
        .unwrap()
        .iter()
        .filter(|r| r.item.kind == eddy_model::ItemKind::Feed)
        .count()
    };
    let before = unread_articles(&engine);
    assert!(before > 0);

    // Nothing had arrived by the start of time.
    assert_eq!(engine.unread_feed_count(&ItemFilter::All, 0).unwrap(), 0);
    assert_eq!(engine.mark_all_read(&ItemFilter::All, 0).unwrap(), 0);

    let now = i64::MAX;
    assert_eq!(
        engine.unread_feed_count(&ItemFilter::All, now).unwrap() as usize,
        before
    );
    assert_eq!(
        engine.mark_all_read(&ItemFilter::All, now).unwrap() as usize,
        before
    );
    assert_eq!(unread_articles(&engine), 0);
    // Saved pages aren't subscription articles.
    assert!(!engine.item(&saved.item.id).unwrap().unwrap().item.read);
    // The marks reach FreshRSS with the next refresh.
    engine.refresh().await.unwrap();
    assert!(engine.inner.store.upstream_pending().unwrap().is_empty());
}

#[tokio::test]
async fn unpushed_local_changes_survive_a_refresh() {
    // No edit-tag endpoint: every push fails.
    let server = mock_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let new_post = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .find(|r| r.item.title == "New post")
        .unwrap();
    engine.set_read(&new_post.item.id, true).await.unwrap();
    assert!(engine.refresh().await.is_err());
    assert!(engine.item(&new_post.item.id).unwrap().unwrap().item.read);
    assert_eq!(engine.inner.store.upstream_pending().unwrap().len(), 1);
    assert!(engine.status().unwrap().last_error.is_some());
}

fn article_html(title: &str, paragraphs: usize) -> String {
    let body: String = (0..paragraphs)
        .map(|i| format!("<p>Paragraph {i} of {title} explains importance sampling and why the estimator stays unbiased.</p>"))
        .collect();
    format!(
        "<html><head><title>{title} | Site</title></head><body><nav><a href='/'>Home</a></nav><article><h1>{title}</h1>{body}</article><footer>Footer</footer></body></html>"
    )
}

async fn mock_pages() -> MockServer {
    let server = MockServer::start().await;
    for n in 1..=3 {
        Mock::given(method("GET"))
            .and(path(format!("/{n}")))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("content-type", "text/html")
                    .set_body_string(article_html(&format!("Full {n}"), 30)),
            )
            .mount(&server)
            .await;
    }
    Mock::given(method("GET"))
        .and(path("/essay"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(article_html("An Essay", 20)),
        )
        .mount(&server)
        .await;
    server
}

#[tokio::test]
async fn full_text_replaces_a_truncated_feed_version() {
    let pages = mock_pages().await;
    let server = mock_freshrss_linking(&pages.uri()).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let row = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .find(|r| r.item.title == "New post")
        .unwrap();
    let before = engine.document(&row.item.id).await.unwrap().unwrap();

    let full = engine.fetch_full_text(&row.item.id).await.unwrap();
    assert_eq!(full.version.origin, eddy_model::ContentOrigin::Extracted);
    assert!(full.document.text_len() > before.document.text_len() * 3);
    assert!(!full.document.plain_text().contains("Footer"));

    let current = engine.document(&row.item.id).await.unwrap().unwrap();
    assert_eq!(current.version.hash, full.version.hash);
    let source = engine
        .sources()
        .unwrap()
        .into_iter()
        .find(|s| s.source.title == "Graphics Blog")
        .unwrap();
    assert!(source.source.truncated);
    // Switching versions is an op, so it syncs like any other change.
    assert!(
        engine
            .inner
            .store
            .unuploaded_ops(100)
            .unwrap()
            .iter()
            .any(|o| o.op.field == "version")
    );
}

#[tokio::test]
async fn full_text_switches_off_and_back_without_refetching_and_stays() {
    use eddy_model::ContentOrigin;
    let pages = mock_pages().await;
    let server = mock_freshrss_linking(&pages.uri()).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .set_full_text_rules(vec![eddy_model::FullTextRule {
            scope: eddy_model::FullTextScope::All,
            mode: eddy_model::FullTextMode::Never,
        }])
        .unwrap();
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let id = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .find(|r| r.item.title == "New post")
        .unwrap()
        .item
        .id;
    // Off while it is already the feed's content: nothing changes.
    let feed = engine.set_full_text(&id, false).await.unwrap();
    assert_eq!(feed.version.origin, ContentOrigin::Feed);
    let page_requests = || async { pages.received_requests().await.unwrap().len() };
    assert_eq!(page_requests().await, 0);

    // On the first time fetches the page.
    let full = engine.set_full_text(&id, true).await.unwrap();
    assert_eq!(full.version.origin, ContentOrigin::Extracted);
    assert!(engine.has_feed_content(&id).unwrap());
    let fetched = page_requests().await;
    assert!(fetched > 0);

    // Off and on again switch between the kept versions.
    let back = engine.set_full_text(&id, false).await.unwrap();
    assert_eq!(back.version.hash, feed.version.hash);
    assert_eq!(
        engine.document(&id).await.unwrap().unwrap().version.origin,
        ContentOrigin::Feed
    );
    let again = engine.set_full_text(&id, true).await.unwrap();
    assert_eq!(again.version.hash, full.version.hash);
    assert_eq!(page_requests().await, fetched);

    // The choice stays, including across a refresh and reopening.
    engine.set_full_text(&id, false).await.unwrap();
    engine.refresh().await.unwrap();
    drop(engine);
    let engine = open(dir.path());
    assert_eq!(
        engine.document(&id).await.unwrap().unwrap().version.origin,
        ContentOrigin::Feed
    );
}

#[tokio::test]
async fn full_text_rules_pick_the_mode_with_the_top_rule_winning() {
    use eddy_model::{FullTextMode as M, FullTextRule, FullTextScope as S};
    let pages = mock_pages().await;
    let server = mock_freshrss_linking(&pages.uri()).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    // Before anything arrives: nothing in the "Tech" folder is fetched.
    engine
        .set_full_text_rules(vec![
            FullTextRule {
                scope: S::Category {
                    name: "Tech".into(),
                },
                mode: M::Never,
            },
            FullTextRule {
                scope: S::All,
                mode: M::Always,
            },
        ])
        .unwrap();
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let source = engine
        .sources()
        .unwrap()
        .into_iter()
        .find(|s| s.source.title == "Graphics Blog")
        .unwrap()
        .source;
    let ids: Vec<String> = engine
        .items(&ItemQuery::default())
        .unwrap()
        .into_iter()
        .map(|r| r.item.id)
        .collect();
    assert_eq!(engine.effective_full_text(&source.id).unwrap(), M::Never);
    assert!(engine.inner.auto_full_text(&ids).is_empty());

    // Choosing a mode for the subscription puts its rule on top.
    engine
        .set_source_full_text_rule(&source.id, Some(M::Auto))
        .unwrap();
    engine
        .set_source_full_text_rule(&source.id, Some(M::Always))
        .unwrap();
    let rules = engine.full_text_rules().unwrap();
    assert_eq!(rules.len(), 3);
    assert_eq!(
        rules[0],
        FullTextRule {
            scope: S::Source {
                id: source.id.clone()
            },
            mode: M::Always
        }
    );
    assert_eq!(engine.effective_full_text(&source.id).unwrap(), M::Always);
    assert_eq!(engine.inner.auto_full_text(&ids).len(), ids.len());

    // Dropping it leaves the folder rule in charge again.
    engine.set_source_full_text_rule(&source.id, None).unwrap();
    assert_eq!(engine.full_text_rules().unwrap().len(), 2);
    assert_eq!(engine.effective_full_text(&source.id).unwrap(), M::Never);

    // Rules are a synced setting: another device applying the ops agrees.
    engine
        .set_source_full_text_rule(&source.id, Some(M::Always))
        .unwrap();
    let other_dir = tempfile::tempdir().unwrap();
    let other = open(other_dir.path());
    other
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    other.refresh().await.unwrap();
    assert_eq!(other.effective_full_text(&source.id).unwrap(), M::Auto);
    for op in engine.inner.store.unuploaded_ops(1000).unwrap() {
        if op.op.entity == eddy_model::Entity::Setting {
            other.inner.store.apply_remote(&op.op).unwrap();
        }
    }
    assert_eq!(
        other.full_text_rules().unwrap(),
        engine.full_text_rules().unwrap()
    );
    assert_eq!(other.effective_full_text(&source.id).unwrap(), M::Always);
}

#[tokio::test]
async fn walls_and_short_pages_never_replace_feed_content() {
    let pages = MockServer::start().await;
    let html = |body: &str| {
        ResponseTemplate::new(200)
            .insert_header("content-type", "text/html")
            .set_body_string(format!("<html><body>{body}</body></html>"))
    };
    Mock::given(method("GET"))
        .and(path("/1"))
        .respond_with(html(
            "<div class='consent'><p>We use cookies to enhance your browsing experience and analyse our traffic. By clicking accept you consent.</p></div>",
        ))
        .mount(&pages)
        .await;
    Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(html(
            "<p>Sign up for the most real communities. Continue with phone. Continue with email.</p>\
             <ac-track san=\"xpromo|click|blocking_xpromo_nsfw_blocking\"></ac-track>",
        ))
        .mount(&pages)
        .await;
    let server = mock_freshrss_linking(&pages.uri()).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let id_of = |title: &str| {
        engine
            .items(&ItemQuery::default())
            .unwrap()
            .into_iter()
            .find(|r| r.item.title == title)
            .unwrap()
            .item
            .id
    };
    let origin_of = |engine: &Engine, id: &str| {
        let row = engine.inner.store.item(id).unwrap().unwrap();
        engine
            .inner
            .store
            .content_version(row.item.current_version.as_deref().unwrap())
            .unwrap()
            .unwrap()
            .origin
    };
    let (old, new) = (id_of("Old post"), id_of("New post"));

    // A sign-in prompt is refused even when asked for.
    assert!(matches!(
        engine.fetch_full_text(&new).await,
        Err(EngineError::Invalid(m)) if m.contains("登录")
    ));
    assert_eq!(origin_of(&engine, &new), eddy_model::ContentOrigin::Feed);

    // In the background, a page that adds little keeps the feed version.
    assert!(engine.inner.fetch_full_text(&old, true).await.is_err());
    assert_eq!(origin_of(&engine, &old), eddy_model::ContentOrigin::Feed);

    // Pages that replaced short feed content before go back to the feed
    // version once, on opening.
    engine.fetch_full_text(&old).await.unwrap();
    assert_eq!(
        origin_of(&engine, &old),
        eddy_model::ContentOrigin::Extracted
    );
    engine
        .inner
        .store
        .meta_delete("restored_feed_versions")
        .unwrap();
    drop(engine);
    let engine = open(dir.path());
    assert_eq!(origin_of(&engine, &old), eddy_model::ContentOrigin::Feed);
    assert!(
        engine
            .inner
            .store
            .meta_get("restored_feed_versions")
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn the_gallery_holds_marked_sources_folders_and_saved_media() {
    let server = mock_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let all = || engine.gallery_count(&GalleryScope::All, false).unwrap();
    assert_eq!(all(), 0);

    engine.set_folder_gallery("Tech", true).unwrap();
    assert_eq!(engine.gallery_folders().unwrap(), ["Tech"]);
    assert_eq!(all(), 3);
    assert_eq!(
        engine
            .gallery_count(&GalleryScope::Folder("Tech".into()), false)
            .unwrap(),
        3
    );
    engine.set_folder_gallery("Tech", false).unwrap();
    assert_eq!(all(), 0);

    let source = engine
        .sources()
        .unwrap()
        .into_iter()
        .find(|s| s.source.title == "Graphics Blog")
        .unwrap()
        .source;
    engine.set_source_gallery(&source.id, true).unwrap();
    assert_eq!(all(), 3);
    let entries = engine
        .gallery_items(&GalleryScope::Source(source.id.clone()), false, 10, 0)
        .unwrap();
    assert_eq!(entries[0].row.item.title, "Unread elsewhere");
    assert!(engine.in_gallery(&entries[0].row).unwrap());

    // A link that is no media and a feed body without pictures: once
    // resolved, the item leaves the Gallery.
    let text_only = entries
        .iter()
        .find(|e| e.row.item.title == "Unread elsewhere")
        .unwrap();
    let set = engine
        .resolve_media(&text_only.row.item.id, false)
        .await
        .unwrap();
    assert_eq!(set.status, MediaStatus::NoMedia);
    assert_eq!(all(), 2);

    // Saved media links are the collection's Media part and in the Gallery.
    let saved = engine
        .inner
        .create_saved(
            "https://youtu.be/abcdefghijk",
            &article_html("A Talk", 5),
            eddy_model::ContentOrigin::Captured,
            None,
        )
        .unwrap();
    let entry = engine
        .collection()
        .unwrap()
        .into_iter()
        .find(|e| e.id == saved.item.id)
        .unwrap();
    assert_eq!(entry.kind, CollectionKind::Media);
    let saved_entries = engine
        .gallery_items(&GalleryScope::Saved, false, 10, 0)
        .unwrap();
    assert_eq!(saved_entries.len(), 1);
    assert!(saved_entries[0].media.is_none());
    let set = engine.resolve_media(&saved.item.id, false).await.unwrap();
    assert_eq!(set.items[0].kind, MediaType::Embed);
    assert_eq!(
        set.thumbnail.as_deref(),
        Some("https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg")
    );
    let again = engine
        .gallery_items(&GalleryScope::Saved, false, 10, 0)
        .unwrap();
    assert_eq!(again[0].media.as_ref(), Some(&set));
    assert_eq!(all(), 3);
}

#[tokio::test]
async fn removed_media_is_dropped_and_empty_items_leave_the_gallery() {
    let server = mock_freshrss().await;
    let files = MockServer::start().await;
    for (p, status) in [("/kept.jpg", 200), ("/gone.jpg", 404), ("/thumb.jpg", 410)] {
        Mock::given(path(p))
            .respond_with(ResponseTemplate::new(status))
            .mount(&files)
            .await;
    }
    // Imgur-style: a removed file redirects to a stand-in picture.
    Mock::given(path("/moved.jpg"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("location", format!("{}/removed.png", files.uri())),
        )
        .mount(&files)
        .await;
    Mock::given(path("/removed.png"))
        .respond_with(ResponseTemplate::new(200))
        .mount(&files)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    engine.set_folder_gallery("Tech", true).unwrap();
    let entries = engine
        .gallery_items(&GalleryScope::All, false, 10, 0)
        .unwrap();
    let (a, b) = (&entries[0].row.item.id, &entries[1].row.item.id);
    let url = |p: &str| format!("{}{p}", files.uri());
    let store = |id: &str, set: &MediaSet| {
        engine
            .inner
            .store
            .put_media_set(id, &serde_json::to_string(set).unwrap(), "ready")
            .unwrap();
    };
    store(
        a,
        &MediaSet {
            status: MediaStatus::Ready,
            items: vec![
                eddy_media::MediaItem::image(url("/gone.jpg")),
                eddy_media::MediaItem::image(url("/kept.jpg")),
                // No answer at all is not "removed".
                eddy_media::MediaItem::image("http://127.0.0.1:9/unreachable.jpg"),
            ],
            thumbnail: Some(url("/thumb.jpg")),
        },
    );
    store(
        b,
        &MediaSet {
            status: MediaStatus::Ready,
            items: vec![
                eddy_media::MediaItem::image(url("/gone.jpg")),
                eddy_media::MediaItem::image(url("/moved.jpg")),
            ],
            thumbnail: Some(url("/gone.jpg")),
        },
    );
    let count = || engine.gallery_count(&GalleryScope::All, false).unwrap();
    assert_eq!(count(), 3);

    let a_set = engine.verify_media(a).await.unwrap().unwrap();
    assert_eq!(a_set.status, MediaStatus::Ready);
    let srcs: Vec<&str> = a_set.items.iter().map(|m| m.src.as_str()).collect();
    assert_eq!(
        srcs,
        [
            url("/kept.jpg").as_str(),
            "http://127.0.0.1:9/unreachable.jpg"
        ]
    );
    assert_eq!(a_set.thumbnail, Some(url("/kept.jpg")));

    let b_set = engine.verify_media(b).await.unwrap().unwrap();
    assert_eq!(b_set.status, MediaStatus::NoMedia);
    assert!(b_set.items.is_empty() && b_set.thumbnail.is_none());
    assert_eq!(count(), 2);
    // Kept across reopening, like any resolved set.
    assert_eq!(
        engine.resolve_media(b, false).await.unwrap().status,
        MediaStatus::NoMedia
    );
}

#[tokio::test]
async fn saving_a_media_link_keeps_the_media_instead_of_a_page() {
    let server = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/clip.mp4"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "video/mp4"))
        .mount(&server)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let url = format!("{}/clip.mp4", server.uri());
    let row = engine.save_url(&url).await.unwrap();
    assert_eq!(row.item.title, "127.0.0.1 · clip.mp4");
    let doc = engine
        .document(&row.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    assert!(doc.blocks.iter().any(|b| matches!(
        &b.kind,
        BlockKind::Media { media: eddy_model::MediaKind::Video, src, .. } if src == &url
    )));
    let entry = engine
        .collection()
        .unwrap()
        .into_iter()
        .find(|e| e.id == row.item.id)
        .unwrap();
    assert_eq!(entry.kind, CollectionKind::Media);
    let entries = engine
        .gallery_items(&GalleryScope::Saved, false, 10, 0)
        .unwrap();
    assert_eq!(entries[0].media.as_ref().unwrap().items[0].src, url);
    // Saving it again finds the same item.
    assert_eq!(engine.save_url(&url).await.unwrap().item.id, row.item.id);
}

#[tokio::test]
async fn saving_urls_and_importing_captures() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());

    let saved = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    assert_eq!(saved.item.title, "An Essay");
    assert_eq!(saved.item.kind, eddy_model::ItemKind::Saved);
    let again = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    assert_eq!(again.item.id, saved.item.id);
    let doc = engine.document(&saved.item.id).await.unwrap().unwrap();
    assert!(doc.document.text_len() > 500);

    // A capture written by the browser host, with logged-in content.
    let spool = engine.spool_dir();
    std::fs::create_dir_all(&spool).unwrap();
    std::fs::write(
        spool.join("0001.json"),
        serde_json::to_vec(&json!({"url": "https://paper.example/members/1", "title": "Members only", "html": article_html("Members only", 15)})).unwrap(),
    )
    .unwrap();
    std::fs::write(spool.join("0002.json"), b"not json").unwrap();
    assert_eq!(engine.import_captures().await.unwrap(), 1);
    assert!(spool.join("failed/0002.json").exists());
    let saved_items = engine
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    let captured = saved_items
        .iter()
        .find(|r| r.item.title == "Members only")
        .unwrap();
    let doc = engine.document(&captured.item.id).await.unwrap().unwrap();
    assert_eq!(doc.version.origin, eddy_model::ContentOrigin::Captured);
    // The extension's "Show" finds it by the address it captured.
    assert_eq!(
        engine
            .saved_item_for_url("https://paper.example/members/1")
            .unwrap()
            .as_deref(),
        Some(captured.item.id.as_str())
    );
    assert_eq!(
        engine
            .saved_item_for_url(&format!("{}/essay", pages.uri()))
            .unwrap(),
        Some(saved.item.id.clone())
    );
    assert_eq!(
        engine
            .saved_item_for_url("https://paper.example/other")
            .unwrap(),
        None
    );

    // Evicting the derived document regenerates it by re-extracting the page.
    let blob = doc.version.doc_blob.clone().unwrap();
    std::fs::remove_file(
        dir.path()
            .join("blobs")
            .join(&blob[blob.len() - 2..])
            .join(&blob),
    )
    .unwrap();
    let regenerated = engine.document(&captured.item.id).await.unwrap().unwrap();
    assert_eq!(regenerated.document, doc.document);
}

#[tokio::test]
async fn text_is_saved_as_a_document_of_its_own() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let notes = "https://notes.example/tides/";
    let markdown = r#"# Field notes

The *tide* turns at $t_0 = \frac{T}{2}$, see [the table](tables/1.html); it costs \$5.

$$
\begin{aligned} a_1 &= b \\ c_1 &= d \end{aligned}
$$

> Quoted, with `code` in it.

1. First
    - nested
2. Second

| Station | Height |
| --- | --- |
| Dover | 6.7 |

```rust
fn main() {}
```
"#;
    let saved = engine
        .save_text(None, markdown, TextFormat::Markdown, Some(notes))
        .await
        .unwrap();
    assert_eq!(saved.item.title, "Field notes");
    assert_eq!(saved.item.kind, eddy_model::ItemKind::Saved);
    assert_eq!(saved.item.url, None);
    let loaded = engine.document(&saved.item.id).await.unwrap().unwrap();
    let doc = &loaded.document;
    assert!(
        !doc.blocks
            .iter()
            .any(|b| matches!(b.kind, BlockKind::Heading { .. })),
        "the heading that became the title is not repeated"
    );
    // TeX arrives as written: no Markdown escapes or emphasis inside it.
    let runs: Vec<&eddy_model::Run> = doc
        .blocks
        .iter()
        .flat_map(|b| b.kind.runs().unwrap_or(&[]))
        .collect();
    let inline: Vec<&str> = runs
        .iter()
        .filter(|r| r.math)
        .map(|r| r.text.as_str())
        .collect();
    assert_eq!(inline, ["t_0 = \\frac{T}{2}"]);
    assert!(doc.blocks.iter().any(|b| matches!(
        &b.kind,
        BlockKind::Math { tex } if tex == "\\begin{aligned} a_1 &= b \\\\ c_1 &= d \\end{aligned}"
    )));
    assert!(doc.plain_text().contains("it costs $5."));
    // Where the text came from is the base of its links, not its address.
    assert!(
        runs.iter()
            .any(|r| r.link.as_deref() == Some("https://notes.example/tides/tables/1.html"))
    );
    assert_eq!(loaded.version.source_url.as_deref(), Some(notes));
    assert_eq!(loaded.version.raw_mime, "text/html");
    assert_eq!(engine.saved_item_for_url(notes).unwrap(), None);
    let listed = engine
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(listed.len(), 1);
    assert_eq!(engine.search("Dover", 5).unwrap().len(), 1);

    // What is written out as Markdown saves back as the same document.
    let written = doc.to_markdown(&eddy_model::MarkdownOptions {
        title: Some(&saved.item.title),
        blocks: None,
    });
    let again = engine
        .save_text(None, &written, TextFormat::Markdown, Some(notes))
        .await
        .unwrap();
    assert_ne!(again.item.id, saved.item.id);
    assert_eq!(again.item.title, "Field notes");
    let second = engine.document(&again.item.id).await.unwrap().unwrap();
    let kinds =
        |d: &eddy_model::Document| d.blocks.iter().map(|b| b.kind.clone()).collect::<Vec<_>>();
    assert_eq!(kinds(&second.document), kinds(doc), "{written}");

    // The stored HTML is enough to make the document again.
    let blob = loaded.version.doc_blob.clone().unwrap();
    std::fs::remove_file(
        dir.path()
            .join("blobs")
            .join(&blob[blob.len() - 2..])
            .join(&blob),
    )
    .unwrap();
    let regenerated = engine.document(&saved.item.id).await.unwrap().unwrap();
    assert_eq!(&regenerated.document, doc);
}

#[tokio::test]
async fn saved_text_takes_html_and_a_title_and_refuses_what_it_cannot_keep() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let saved = engine
        .save_text(
            Some("  Reading list  "),
            "<h1>Reading list</h1><p>Start with <b>Feynman</b>.</p>",
            TextFormat::Html,
            None,
        )
        .await
        .unwrap();
    assert_eq!(saved.item.title, "Reading list");
    let doc = engine.document(&saved.item.id).await.unwrap().unwrap();
    assert_eq!(doc.document.plain_text(), "Start with Feynman.");
    assert_eq!(doc.version.source_url, None);

    // Without a heading, the opening words name it.
    let long = format!("{} end", "word ".repeat(40));
    let untitled = engine
        .save_text(None, &long, TextFormat::Markdown, None)
        .await
        .unwrap();
    assert_eq!(untitled.item.title.chars().count(), 81);
    assert!(untitled.item.title.ends_with('…'));

    for (body, url) in [
        ("   \n", None),
        ("<script>1</script>", None),
        ("text", Some("not a url")),
        ("text", Some("file:///etc/passwd")),
    ] {
        let refused = engine
            .save_text(None, body, TextFormat::Html, url)
            .await
            .unwrap_err();
        assert_eq!(refused.code(), "invalid", "{body:?} {url:?}");
    }
    let huge = "a".repeat(MAX_TEXT_BYTES + 1);
    assert!(
        engine
            .save_text(None, &huge, TextFormat::Markdown, None)
            .await
            .is_err()
    );
    let kept = engine
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(kept.len(), 2, "nothing refused was stored");
}

#[tokio::test]
async fn private_rule_packs_load_from_the_data_directory() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    assert!(engine.rule_packs().packs.is_empty());
    let summary = engine
        .import_rule_pack("mine", "name = \"Mine\"\nversion = 1\n[[site]]\ndomains = [\"example.com\"]\nstrategies = [\"archive\"]\n")
        .unwrap();
    assert_eq!(summary.packs, vec![("Mine".to_string(), 1)]);
    assert!(engine.import_rule_pack("bad", "[[site]\n").is_err());
    assert!(
        engine
            .import_rule_pack("../escape", "name = \"x\"")
            .is_err()
    );
    let summary = engine
        .import_ftr_rule(".example.org", "body: //article\n")
        .unwrap();
    assert_eq!(summary.ftr_sites, 1);
    assert_eq!(
        engine
            .inner
            .fetcher
            .read()
            .rule_for("https://www.example.com/a")
            .unwrap()
            .strategies,
        ["archive"]
    );
    assert!(
        engine
            .inner
            .fetcher
            .read()
            .rule_for("https://news.example.org/a")
            .is_some()
    );
}

async fn mock_llm() -> MockServer {
    let server = MockServer::start().await;
    let reply = |content: serde_json::Value| {
        ResponseTemplate::new(200)
            .set_body_json(json!({"choices": [{"message": {"content": content.to_string()}}]}))
    };
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(body_string_contains("You summarize articles"))
        .respond_with(reply(json!({"tldr": "一句话", "points": ["要点"]})))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(body_string_contains("reader's own tags"))
        .respond_with(reply(
            json!({"tags": ["Rendering", "Rust"], "suggestions": ["Sampling"]}),
        ))
        .mount(&server)
        .await;
    // Translation: echo every segment back with a prefix.
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(body_string_contains("Translate each input segment"))
        .respond_with(|req: &wiremock::Request| {
            ResponseTemplate::new(200).set_body_json(
                json!({"choices": [{"message": {"content": echo_translation(&requested_segments(req))}}]}),
            )
        })
        .mount(&server)
        .await;
    server
}

/// The segments a translation request carries, `(id, text)`, read from
/// its marker lines.
fn requested_segments(req: &wiremock::Request) -> Vec<(String, String)> {
    let body: serde_json::Value = serde_json::from_slice(&req.body).unwrap();
    let user = body["messages"][1]["content"].as_str().unwrap();
    let mut out: Vec<(String, String)> = Vec::new();
    for line in user.lines() {
        if let Some(id) = line.strip_prefix("<<<").and_then(|r| r.strip_suffix(">>>")) {
            out.push((id.to_string(), String::new()));
        } else if let Some(last) = out.last_mut() {
            last.1.push_str(line);
        }
    }
    out
}

/// A model reply translating each segment as "译：" plus the source.
fn echo_translation(segments: &[(String, String)]) -> String {
    segments
        .iter()
        .map(|(id, text)| format!("<<<{id}>>>\n译：{text}\n"))
        .collect()
}

fn configure_ai(engine: &Engine, llm: &MockServer, rules: Vec<AutoRule>) {
    configure_ai_with(engine, llm, rules, 1);
}

fn configure_ai_with(engine: &Engine, llm: &MockServer, rules: Vec<AutoRule>, concurrency: u32) {
    let provider = ProviderSettings {
        protocol: crate::AiProtocol::Auto,
        base_url: llm.uri(),
        model: "test-model".into(),
        max_concurrency: concurrency,
    };
    engine
        .set_ai_settings(AiSettings {
            local_translation_enabled: true,
            local_summary_enabled: true,
            translation_provider: Some(provider.clone()),
            summary_provider: Some(provider),
            rules,
            ..Default::default()
        })
        .unwrap();
    engine.set_ai_key(Some("sk-test-secret-key")).unwrap();
}

#[tokio::test]
async fn cancelled_translation_keeps_what_is_done_and_resumes() {
    let pages = mock_pages().await;
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let id = row.item.id.clone();

    // Cancelled while the first batch is being handed over.
    let stopper = engine.clone();
    let stop_id = id.clone();
    let cancel: BatchCallback = Arc::new(move |_| stopper.cancel_translation(&stop_id));
    let partial = engine.translate(&id, false, Some(cancel)).await.unwrap();
    assert!(!partial.complete);
    assert!(!partial.segments.is_empty());
    assert_eq!(llm.received_requests().await.unwrap().len(), 1);

    let cached = engine.cached_translation(&id).unwrap().unwrap();
    assert!(!cached.complete);
    assert_eq!(cached.segments, partial.segments);

    let mut settings = engine.ai_settings().unwrap();
    settings.translation_provider.as_mut().unwrap().model = "replacement".to_string();
    engine.set_ai_settings(settings.clone()).unwrap();
    let error = engine.translate(&id, false, None).await.unwrap_err();
    assert!(matches!(
        error,
        EngineError::ProviderChanged {
            target_server: false,
            ..
        }
    ));
    assert_eq!(llm.received_requests().await.unwrap().len(), 1);
    engine
        .remember_mode(&id, &cached.content_hash, "Original")
        .unwrap();
    let automatic = crate::RunOptions {
        automatic: true,
        ..Default::default()
    };
    assert!(engine.translate_routed(&id, automatic, None).await.is_err());
    // Resuming asks only for the batches still missing.
    let batches = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let counter = batches.clone();
    let count: BatchCallback = Arc::new(move |_| {
        counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    });
    let full = engine
        .translate_routed(
            &id,
            crate::RunOptions {
                accept_change: true,
                ..Default::default()
            },
            Some(count),
        )
        .await
        .unwrap();
    assert!(full.complete);
    let total = batches.load(std::sync::atomic::Ordering::SeqCst);
    assert!(total >= 3);
    assert_eq!(llm.received_requests().await.unwrap().len(), total);
    assert!(full.segments.len() > partial.segments.len());
    settings.translation_provider.as_mut().unwrap().model = "replacement-again".to_string();
    engine.set_ai_settings(settings.clone()).unwrap();
    assert!(engine.translate(&id, false, None).await.unwrap().cached);
    settings.glossary = "render = 渲染".to_string();
    engine.set_ai_settings(settings).unwrap();
    assert!(engine.cached_translation(&id).unwrap().is_none());
}

/// A translating model that answers after `delay`, recording the segment
/// IDs of each request in arrival order and the most requests it has seen
/// unanswered at once (requests arrived minus batches handed over).
#[derive(Clone, Default)]
struct SlowTranslator {
    delay_ms: u64,
    arrivals: Arc<parking_lot::Mutex<Vec<Vec<String>>>>,
    delivered: Arc<std::sync::atomic::AtomicUsize>,
    peak: Arc<std::sync::atomic::AtomicUsize>,
}

impl wiremock::Respond for SlowTranslator {
    fn respond(&self, req: &wiremock::Request) -> ResponseTemplate {
        let segments = requested_segments(req);
        let mut arrivals = self.arrivals.lock();
        arrivals.push(segments.iter().map(|(id, _)| id.clone()).collect());
        let open = arrivals.len() - self.delivered.load(std::sync::atomic::Ordering::SeqCst);
        self.peak
            .fetch_max(open, std::sync::atomic::Ordering::SeqCst);
        ResponseTemplate::new(200)
            .set_delay(std::time::Duration::from_millis(self.delay_ms))
            .set_body_json(
                json!({"choices": [{"message": {"content": echo_translation(&segments)}}]}),
            )
    }
}

impl SlowTranslator {
    async fn serve(delay_ms: u64) -> (MockServer, SlowTranslator) {
        let server = MockServer::start().await;
        let model = SlowTranslator {
            delay_ms,
            ..Default::default()
        };
        Mock::given(method("POST"))
            .and(path("/v1/chat/completions"))
            .respond_with(model.clone())
            .mount(&server)
            .await;
        (server, model)
    }

    fn on_batch(&self) -> BatchCallback {
        let delivered = self.delivered.clone();
        Arc::new(move |_| {
            delivered.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        })
    }
}

async fn essay_paragraphs(engine: &Engine, id: &str) -> Vec<String> {
    engine
        .document(id)
        .await
        .unwrap()
        .unwrap()
        .document
        .blocks
        .iter()
        .filter(|b| matches!(b.kind, BlockKind::Paragraph { .. }))
        .map(|b| b.id.clone())
        .collect()
}

#[tokio::test]
async fn translation_starts_where_the_reader_is_and_follows_scrolling() {
    let pages = mock_pages().await;
    let (llm, model) = SlowTranslator::serve(0).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    let id = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap()
        .item
        .id;
    let paragraphs = essay_paragraphs(&engine, &id).await;
    let last = paragraphs.last().unwrap().clone();
    let first = paragraphs[0].clone();

    // Reading the end: its batch goes first. After it, the reader scrolls
    // back to the top, which goes next.
    engine.set_translation_focus(&id, &last);
    let mover = engine.clone();
    let (move_id, move_to) = (id.clone(), first.clone());
    let delivered = model.on_batch();
    let callback: BatchCallback = Arc::new(move |batch| {
        delivered(batch);
        mover.set_translation_focus(&move_id, &move_to);
    });
    let t = engine.translate(&id, false, Some(callback)).await.unwrap();
    assert!(t.complete);
    let arrivals = model.arrivals.lock().clone();
    assert!(arrivals.len() >= 3);
    assert!(arrivals[0].contains(&last));
    assert!(arrivals[1].contains(&first) && arrivals[1].contains(&"title".to_string()));
    // Every batch was asked for once.
    let asked: usize = arrivals.iter().map(Vec::len).sum();
    assert_eq!(asked, t.segments.len());
}

#[tokio::test]
async fn translation_runs_batches_concurrently_within_the_limit() {
    let pages = mock_pages().await;
    let (llm, model) = SlowTranslator::serve(150).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai_with(&engine, &llm, vec![], 2);
    let id = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap()
        .item
        .id;
    let t = engine
        .translate(&id, false, Some(model.on_batch()))
        .await
        .unwrap();
    assert!(t.complete);
    assert!(model.arrivals.lock().len() >= 3);
    assert_eq!(model.peak.load(std::sync::atomic::Ordering::SeqCst), 2);

    // Done batches are reused, whatever order they were done in.
    let again = engine.translate(&id, true, None).await.unwrap();
    assert_eq!(again.segments, t.segments);
    let before = model.arrivals.lock().len();
    engine.translate(&id, false, None).await.unwrap();
    assert_eq!(model.arrivals.lock().len(), before);

    // Settings never go above the cap.
    configure_ai_with(&engine, &llm, vec![], 50);
    assert_eq!(
        engine
            .ai_settings()
            .unwrap()
            .translation_provider
            .unwrap()
            .max_concurrency,
        crate::MAX_CONCURRENCY
    );
}

#[tokio::test]
async fn cancelling_with_requests_in_flight_keeps_what_they_return() {
    let pages = mock_pages().await;
    let (llm, model) = SlowTranslator::serve(150).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai_with(&engine, &llm, vec![], 2);
    let id = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap()
        .item
        .id;
    let stopper = engine.clone();
    let stop_id = id.clone();
    let delivered = model.on_batch();
    let cancel: BatchCallback = Arc::new(move |batch| {
        delivered(batch);
        stopper.cancel_translation(&stop_id);
    });
    let partial = engine.translate(&id, false, Some(cancel)).await.unwrap();
    assert!(!partial.complete);
    // Both requests sent before the cancel came back and were kept.
    let arrivals = model.arrivals.lock().clone();
    assert_eq!(arrivals.len(), 2);
    let asked: usize = arrivals.iter().map(Vec::len).sum();
    assert_eq!(partial.segments.len(), asked);
    assert_eq!(
        engine.cached_translation(&id).unwrap().unwrap().segments,
        partial.segments
    );
}

#[tokio::test]
async fn provider_test_sends_the_configured_requests_at_once() {
    let (llm, model) = SlowTranslator::serve(150).await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let provider = ProviderSettings {
        protocol: crate::AiProtocol::Auto,
        base_url: llm.uri(),
        model: "test-model".into(),
        max_concurrency: 3,
    };
    let r = engine
        .test_ai_provider(provider.clone(), Some("sk-test"), "简体中文")
        .await
        .unwrap();
    assert_eq!((r.total, r.passed, r.error), (3, 3, None));
    assert_eq!(model.peak.load(std::sync::atomic::Ordering::SeqCst), 3);
    // Without a key given or saved, it says so.
    assert!(
        engine
            .test_ai_provider(provider, None, "简体中文")
            .await
            .is_err()
    );

    // A rate-limited service fails the test with the reason.
    let limited = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(429).set_body_string("slow down"))
        .mount(&limited)
        .await;
    let r = engine
        .test_ai_provider(
            ProviderSettings {
                protocol: crate::AiProtocol::Auto,
                base_url: limited.uri(),
                model: "m".into(),
                max_concurrency: 2,
            },
            Some("sk-test"),
            "简体中文",
        )
        .await
        .unwrap();
    assert_eq!(r.passed, 0);
    assert!(r.error.unwrap().contains("429"));
}

#[tokio::test]
async fn translation_summary_and_tags_with_caching() {
    let pages = mock_pages().await;
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    assert!(
        engine
            .ai_settings()
            .unwrap()
            .translation_provider
            .unwrap()
            .base_url
            .ends_with("/v1")
    );
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();

    let batches = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let counter = batches.clone();
    let callback: BatchCallback = Arc::new(move |_| {
        counter.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
    });
    let t = engine
        .translate(&row.item.id, false, Some(callback))
        .await
        .unwrap();
    assert!(!t.cached);
    assert_eq!(t.segments["title"], "译：An Essay");
    let doc = engine
        .document(&row.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    let first_para = doc
        .blocks
        .iter()
        .find(|b| matches!(b.kind, BlockKind::Paragraph { .. }))
        .unwrap();
    assert!(t.segments[&first_para.id].starts_with("译：Paragraph 0"));
    assert!(batches.load(std::sync::atomic::Ordering::SeqCst) >= 3);
    let requests_after_first = llm.received_requests().await.unwrap().len();

    let again = engine.translate(&row.item.id, false, None).await.unwrap();
    assert!(again.cached);
    assert_eq!(
        llm.received_requests().await.unwrap().len(),
        requests_after_first
    );
    assert_eq!(
        engine
            .cached_translation(&row.item.id)
            .unwrap()
            .unwrap()
            .segments,
        t.segments
    );

    let s = engine.summarize(&row.item.id, false).await.unwrap();
    assert_eq!(s.summary.tldr, "一句话");
    assert!(engine.summarize(&row.item.id, false).await.unwrap().cached);

    // A page a link opened is summarized from its HTML, and not stored.
    let paragraphs: String = (0..8)
        .map(|i| format!("<p>Paragraph {i} with enough words to read as an article body.</p>"))
        .collect();
    let page = format!(
        "<html><head><title>Linked</title></head><body><article><h1>Linked</h1>{paragraphs}</article></body></html>"
    );
    let items_before = engine.items(&ItemQuery::default()).unwrap().len();
    let linked = engine
        .summarize_page("https://example.com/linked", &page)
        .await
        .unwrap();
    assert_eq!(linked.tldr, "一句话");
    assert_eq!(
        engine.items(&ItemQuery::default()).unwrap().len(),
        items_before
    );

    let rendering = engine.create_tag("Rendering").unwrap();
    assert_eq!(engine.create_tag(" rendering ").unwrap(), rendering);
    let tags = engine.suggest_tags(&row.item.id).await.unwrap();
    assert_eq!(
        tags.tags
            .iter()
            .map(|t| t.name.as_str())
            .collect::<Vec<_>>(),
        ["Rendering"]
    );
    assert_eq!(tags.suggestions, ["Rust", "Sampling"]);
    engine
        .accept_tag_suggestion(&row.item.id, "Sampling")
        .unwrap();
    engine
        .set_item_tag(&row.item.id, &rendering, false)
        .unwrap();
    let after = engine.suggest_tags(&row.item.id).await.unwrap();
    assert_eq!(
        after
            .tags
            .iter()
            .map(|t| t.name.as_str())
            .collect::<Vec<_>>(),
        ["Sampling"]
    );
    assert_eq!(
        engine
            .items(&ItemQuery {
                filter: ItemFilter::Tag(eddy_model::ids::tag_id("sampling")),
                ..Default::default()
            })
            .unwrap()
            .len(),
        1
    );

    // The key lives in the keychain, never in the database.
    let db = std::fs::read(dir.path().join("eddy.sqlite3")).unwrap();
    let wal = std::fs::read(dir.path().join("eddy.sqlite3-wal")).unwrap_or_default();
    let needle = b"sk-test-secret-key";
    assert!(
        !db.windows(needle.len()).any(|w| w == needle)
            && !wal.windows(needle.len()).any(|w| w == needle)
    );
}

#[tokio::test]
async fn automatic_rules_run_on_new_items() {
    let pages = mock_pages().await;
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(
        &engine,
        &llm,
        vec![AutoRule {
            scope: RuleScope::All,
            action: AutoAction::Summarize,
            min_chars: 100,
            only_foreign: true,
        }],
    );
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let mut summary = None;
    for _ in 0..50 {
        summary = engine.cached_summary(&row.item.id).unwrap();
        if summary.is_some() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(summary.unwrap().tldr, "一句话");
    assert_eq!(engine.ai_usage_today().unwrap(), 1);
}

#[tokio::test]
async fn rules_added_later_apply_to_items_as_they_are_opened() {
    use eddy_model::{ContentOrigin, FullTextMode as M, FullTextRule, FullTextScope as S};
    let pages = mock_pages().await;
    let server = mock_freshrss_linking(&pages.uri()).await;
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let rule = |engine: &Engine, mode| {
        engine
            .set_full_text_rules(vec![FullTextRule {
                scope: S::All,
                mode,
            }])
            .unwrap()
    };
    rule(&engine, M::Never);
    configure_ai(&engine, &llm, vec![]);
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let id_of = |title: &str| {
        engine
            .items(&ItemQuery::default())
            .unwrap()
            .into_iter()
            .find(|r| r.item.title == title)
            .unwrap()
            .item
            .id
    };
    let (new_post, old_post) = (id_of("New post"), id_of("Old post"));
    assert!(!engine.full_text_on_open(&new_post).unwrap());
    let nothing = engine.apply_rules(&new_post).await.unwrap();
    assert!(nothing.document.is_none() && !nothing.summarize);

    // The rules change after the items arrived.
    rule(&engine, M::Always);
    configure_ai(
        &engine,
        &llm,
        vec![
            AutoRule {
                scope: RuleScope::All,
                action: AutoAction::Summarize,
                min_chars: 0,
                only_foreign: false,
            },
            AutoRule {
                scope: RuleScope::All,
                action: AutoAction::Tag,
                min_chars: 0,
                only_foreign: false,
            },
        ],
    );
    engine.create_tag("Rust").unwrap();
    assert!(engine.full_text_on_open(&new_post).unwrap());
    let applied = engine.apply_rules(&new_post).await.unwrap();
    let full = applied.document.unwrap();
    assert_eq!(full.version.origin, ContentOrigin::Extracted);
    assert_eq!(
        engine
            .document(&new_post)
            .await
            .unwrap()
            .unwrap()
            .version
            .hash,
        full.version.hash
    );
    // The summary is the reader's to show; tags come in the background.
    assert!(applied.summarize && !applied.translate);
    assert!(engine.cached_summary(&new_post).unwrap().is_none());
    for _ in 0..50 {
        if engine.inner.tagged(&new_post).unwrap() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(engine.item_tags(&new_post).unwrap().tags.len(), 1);
    engine.summarize(&new_post, false).await.unwrap();
    let summarized = engine
        .inner
        .store
        .latest_ai_artifact(&new_post, "summary")
        .unwrap()
        .unwrap();
    assert_eq!(summarized.0, full.version.hash);

    // Opening again: the summary still shows, from the cache; tagging
    // isn't repeated, the page isn't fetched again.
    let requests = llm.received_requests().await.unwrap().len();
    let fetched = pages.received_requests().await.unwrap().len();
    assert!(!engine.full_text_on_open(&new_post).unwrap());
    let again = engine.apply_rules(&new_post).await.unwrap();
    assert!(again.document.is_none() && again.summarize);
    assert!(engine.summarize(&new_post, false).await.unwrap().cached);
    tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    assert_eq!(llm.received_requests().await.unwrap().len(), requests);
    assert_eq!(pages.received_requests().await.unwrap().len(), fetched);

    // Switched back to the feed's version, it stays there.
    engine.set_full_text(&old_post, true).await.unwrap();
    engine.set_full_text(&old_post, false).await.unwrap();
    assert!(!engine.full_text_on_open(&old_post).unwrap());
    assert!(
        engine
            .apply_rules(&old_post)
            .await
            .unwrap()
            .document
            .is_none()
    );
    assert_eq!(
        engine
            .document(&old_post)
            .await
            .unwrap()
            .unwrap()
            .version
            .origin,
        ContentOrigin::Feed
    );
}

#[tokio::test]
async fn the_same_summary_asked_twice_at_once_is_one_request() {
    let pages = mock_pages().await;
    let llm = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(std::time::Duration::from_millis(150))
                .set_body_json(json!({"choices": [{"message": {"content":
                    json!({"tldr": "一句话", "points": []}).to_string()}}]})),
        )
        .mount(&llm)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai_with(&engine, &llm, vec![], 2);
    let id = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap()
        .item
        .id;
    let (a, b) = tokio::join!(engine.summarize(&id, false), engine.summarize(&id, false));
    assert!(!a.unwrap().cached);
    assert!(b.unwrap().cached);
    assert_eq!(llm.received_requests().await.unwrap().len(), 1);
}

fn para_ids(doc: &eddy_model::Document) -> Vec<String> {
    doc.blocks
        .iter()
        .filter(|b| matches!(b.kind, BlockKind::Paragraph { .. }))
        .map(|b| b.id.clone())
        .collect()
}

#[tokio::test]
async fn single_block_progress_has_no_gaps_from_first_scroll_to_completion() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let id = engine
        .save_text(
            Some("One block"),
            &"x".repeat(100),
            TextFormat::Markdown,
            None,
        )
        .await
        .unwrap()
        .item
        .id;
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    assert_eq!(doc.blocks.len(), 1);
    for (offset, state, progress) in [
        (0, ReadingState::Unread, 0.0),
        (1, ReadingState::Reading, 0.01),
        (97, ReadingState::Reading, 0.97),
        (98, ReadingState::Read, 1.0),
        (0, ReadingState::Read, 1.0),
    ] {
        engine
            .record_progress(&id, &doc.blocks[0].id, offset, false, false)
            .unwrap();
        let row = engine.item(&id).unwrap().unwrap().item;
        assert_eq!((row.reading_state, row.progress), (state, progress));
        assert_eq!(row.read, state == ReadingState::Read);
        assert_eq!(row.finished, row.read);
        assert_eq!(row.last_read_at.is_none(), state == ReadingState::Unread);
        assert_eq!(
            engine
                .item_count(&ItemQuery {
                    filter: ItemFilter::ContinueReading,
                    ..Default::default()
                })
                .unwrap(),
            u32::from(state == ReadingState::Reading)
        );
    }
    engine.set_finished(&id, false).unwrap();
    assert_eq!(
        engine.item(&id).unwrap().unwrap().item.reading_state,
        ReadingState::Unread
    );
}

#[tokio::test]
async fn progress_is_throttled_finishes_and_feeds_continue_reading() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let doc = engine
        .document(&row.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    let paras = para_ids(&doc);
    let locator_ops = |e: &Engine| -> Vec<i64> {
        e.inner
            .store
            .unuploaded_ops(10_000)
            .unwrap()
            .into_iter()
            .filter(|o| o.op.field == "locator")
            .map(|o| o.seq)
            .collect()
    };

    let mid = engine
        .record_progress(&row.item.id, &paras[paras.len() / 2], 3, false, false)
        .unwrap()
        .unwrap();
    assert!(
        mid.progression > 0.3 && mid.progression < 0.7,
        "{}",
        mid.progression
    );
    let first = locator_ops(&engine);
    assert_eq!(first.len(), 1);
    engine
        .record_progress(&row.item.id, &paras[paras.len() / 2 + 1], 0, false, false)
        .unwrap();
    assert_eq!(
        locator_ops(&engine),
        first,
        "scrolling within the interval is throttled"
    );
    engine
        .record_progress(&row.item.id, &paras[paras.len() / 2 + 1], 0, false, true)
        .unwrap();
    let forced = locator_ops(&engine);
    assert_eq!(
        forced.len(),
        1,
        "forced progress replaces the older locator op in place"
    );
    assert!(forced[0] > first[0]);
    let shelf = engine
        .items(&ItemQuery {
            filter: ItemFilter::ContinueReading,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(shelf.len(), 1);

    let resume = engine.resume_point(&row.item.id).unwrap().unwrap();
    assert_eq!(
        resume.block_id.as_deref(),
        Some(paras[paras.len() / 2 + 1].as_str())
    );
    assert!(!resume.from_other_device);

    let last = doc.blocks.last().unwrap().id.clone();
    engine
        .record_progress(&row.item.id, &last, 0, true, true)
        .unwrap();
    assert!(engine.item(&row.item.id).unwrap().unwrap().item.finished);
    assert!(
        engine
            .items(&ItemQuery {
                filter: ItemFilter::ContinueReading,
                ..Default::default()
            })
            .unwrap()
            .is_empty()
    );
}

#[tokio::test]
async fn end_on_screen_finishes_without_waiting_for_the_last_block() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let doc = engine
        .document(&row.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    let paras = para_ids(&doc);
    let top = &paras[paras.len() / 2];
    engine
        .record_progress(&row.item.id, top, 0, false, false)
        .unwrap();
    assert!(!engine.item(&row.item.id).unwrap().unwrap().item.finished);

    // Within the throttle interval: finishing is never held back.
    let locator = engine
        .record_progress(&row.item.id, top, 0, true, false)
        .unwrap()
        .unwrap();
    assert!(locator.progression >= 0.98);
    assert!(engine.item(&row.item.id).unwrap().unwrap().item.finished);
    assert!(
        engine
            .items(&ItemQuery {
                filter: ItemFilter::ContinueReading,
                ..Default::default()
            })
            .unwrap()
            .is_empty()
    );
    // Reading resumes where the text was, not at the end.
    let resume = engine.resume_point(&row.item.id).unwrap().unwrap();
    assert_eq!(resume.block_id.as_deref(), Some(top.as_str()));
}

#[tokio::test]
async fn opening_at_the_top_stays_unread_and_manual_marks_reset_or_complete() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let id = row.item.id.clone();
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    let paras = para_ids(&doc);
    let continue_reading = |e: &Engine| {
        e.items(&ItemQuery {
            filter: ItemFilter::ContinueReading,
            ..Default::default()
        })
        .unwrap()
        .len()
    };

    // Opening a long article at the top leaves it unstarted.
    engine
        .record_progress(&id, &doc.blocks[0].id, 0, false, true)
        .unwrap();
    let initial = engine.item(&id).unwrap().unwrap().item;
    assert_eq!(initial.reading_state, ReadingState::Unread);
    assert_eq!((initial.progress, initial.last_read_at), (0.0, None));
    assert!(engine.resume_point(&id).unwrap().is_none());
    engine.set_read(&id, true).await.unwrap();
    let done = engine.item(&id).unwrap().unwrap().item;
    assert_eq!(done.reading_state, ReadingState::Read);
    assert!(done.read && done.finished && done.progress == 1.0);
    engine
        .record_progress(&id, &paras[paras.len() / 2], 0, false, true)
        .unwrap();
    let review = engine.item(&id).unwrap().unwrap().item;
    assert_eq!(review.reading_state, ReadingState::Read);
    assert!(review.read && review.finished && review.progress == 1.0);
    assert!(
        engine
            .resume_point(&id)
            .unwrap()
            .unwrap()
            .locator
            .progression
            < 1.0
    );
    engine.set_finished(&id, true).unwrap();
    engine.set_finished(&id, false).unwrap();
    assert_eq!(continue_reading(&engine), 1);

    engine.mark_unread(std::slice::from_ref(&id)).unwrap();
    let item = engine.item(&id).unwrap().unwrap().item;
    assert!(!item.read);
    assert!(!item.finished);
    assert_eq!(item.progress, 0.0);
    assert!(item.last_read_at.is_none());
    assert!(engine.resume_point(&id).unwrap().is_none());
    assert_eq!(continue_reading(&engine), 0);
}

#[tokio::test]
async fn mark_read_finishes_and_continue_reading_keeps_what_is_asked() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let id = row.item.id.clone();
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    let paras = para_ids(&doc);
    let continue_reading = |e: &Engine, keep: &[String]| {
        e.items(&ItemQuery {
            filter: ItemFilter::ContinueReading,
            keep: keep.to_vec(),
            ..Default::default()
        })
        .unwrap()
        .len()
    };

    let mid = &paras[paras.len() / 2];
    engine.record_progress(&id, mid, 0, false, true).unwrap();
    assert_eq!(continue_reading(&engine, &[]), 1);

    engine.mark_read(std::slice::from_ref(&id)).unwrap();
    let item = engine.item(&id).unwrap().unwrap().item;
    assert!(item.read);
    assert!(item.finished);
    assert_eq!(continue_reading(&engine, &[]), 0);
    // The list on screen holds on to the one being read.
    assert_eq!(continue_reading(&engine, std::slice::from_ref(&id)), 1);
    // The position is where it was.
    let resume = engine.resume_point(&id).unwrap().unwrap();
    assert_eq!(resume.block_id.as_deref(), Some(mid.as_str()));

    // A second time records nothing.
    let ops = engine.inner.store.unuploaded_ops(10_000).unwrap().len();
    engine.mark_read(std::slice::from_ref(&id)).unwrap();
    assert_eq!(
        engine.inner.store.unuploaded_ops(10_000).unwrap().len(),
        ops
    );

    engine.mark_unread(std::slice::from_ref(&id)).unwrap();
    let item = engine.item(&id).unwrap().unwrap().item;
    assert!(!item.read && !item.finished);
}

#[tokio::test]
async fn resume_point_follows_the_switch_to_full_text() {
    let pages = MockServer::start().await;
    // Feed excerpt and full page share the second paragraph.
    let shared =
        "The shared paragraph describes multiple importance sampling in detail for the reader.";
    let body: String = (0..25)
        .map(|i| {
            format!("<p>Full paragraph {i} adds detail about light transport and variance.</p>")
        })
        .collect();
    Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "text/html").set_body_string(format!(
            "<html><head><title>New post</title></head><body><article><p>Intro only in the full text.</p><p>{shared}</p>{body}</article></body></html>"
        )))
        .mount(&pages)
        .await;
    let server = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/api/greader.php/accounts/ClientLogin"))
        .respond_with(ResponseTemplate::new(200).set_body_string("Auth=t"))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/subscription/list"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"subscriptions": []})))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/greader.php/reader/api/0/stream/items/ids"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"itemRefs": [{"id": "2"}]})))
        .mount(&server)
        .await;
    Mock::given(method("GET"))
        .and(path_regex("^/api/greader.php/reader/api/0/stream/contents/.*"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"items": [{
            "id": "tag:google.com,2005:reader/item/0000000000000002", "title": "New post", "published": 1_700_000_000,
            "categories": [], "alternate": [{"href": format!("{}/2", pages.uri())}],
            "summary": {"content": format!("<p>Teaser line.</p><p>{shared}</p>")}, "origin": {"streamId": "feed/1"}
        }]})))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/greader.php/reader/api/0/stream/items/contents"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"items": []})))
        .mount(&server)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "pw")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let item = engine.items(&ItemQuery::default()).unwrap().remove(0);
    let feed_doc = engine
        .document(&item.item.id)
        .await
        .unwrap()
        .unwrap()
        .document;
    let shared_id = para_ids(&feed_doc)[1].clone();
    engine
        .record_progress(&item.item.id, &shared_id, 13, true, true)
        .unwrap();

    let full = engine.fetch_full_text(&item.item.id).await.unwrap();
    // The shared paragraph was the last one in the teaser, so the
    // original callback already finished it. Reopen the full article.
    engine.set_finished(&item.item.id, false).unwrap();
    let old = item.item.current_version.as_deref().unwrap();
    assert_ne!(old, full.version.hash);
    assert!(
        engine
            .record_progress_for_version(&item.item.id, Some(old), &shared_id, 0, true, true)
            .unwrap()
            .is_none()
    );
    assert!(!engine.item(&item.item.id).unwrap().unwrap().item.finished);
    let resume = engine.resume_point(&item.item.id).unwrap().unwrap();
    assert_eq!(resume.locator.content_hash, full.version.hash);
    assert_eq!(
        resume.block_id.as_deref(),
        Some(shared_id.as_str()),
        "same paragraph keeps its ID across versions"
    );
    assert_eq!(resume.offset, 13);
}

#[tokio::test]
async fn series_from_a_table_of_contents() {
    let site = MockServer::start().await;
    let toc: String = (1..=4)
        .map(|i| format!("<li><a href=\"/book/ch{i}.html\">Chapter {i}</a></li>"))
        .collect();
    Mock::given(method("GET"))
        .and(path("/book/index.html"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "text/html").set_body_string(format!(
            "<html><head><title>Ray Tracing Book</title></head><body><nav class='toc'><ol>{toc}</ol></nav><main><p>Welcome.</p></main></body></html>"
        )))
        .mount(&site)
        .await;
    for i in 1..=4 {
        Mock::given(method("GET"))
            .and(path(format!("/book/ch{i}.html")))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("content-type", "text/html")
                    .set_body_string(article_html(&format!("Chapter {i}"), 12)),
            )
            .mount(&site)
            .await;
    }
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let proposal = engine
        .detect_series_at(&format!("{}/book/index.html", site.uri()))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(proposal.title, "Ray Tracing Book");
    assert_eq!(proposal.chapters.len(), 4);
    let series_id = engine
        .create_series(&proposal.title, Some(&proposal.toc_url), &proposal.chapters)
        .unwrap();

    let info = engine.series_info(&series_id).unwrap().unwrap();
    assert_eq!((info.chapters, info.finished), (4, 0));
    let first = info.next_item_id.clone().unwrap();
    assert!(
        engine.items(&ItemQuery::default()).unwrap().is_empty(),
        "chapters stay out of the main list"
    );

    // Opening a chapter fetches its content on demand.
    let doc = engine.document(&first).await.unwrap().unwrap().document;
    let last = doc.blocks.last().unwrap().id.clone();
    engine
        .record_progress(&first, &last, 0, true, true)
        .unwrap();
    let second = engine
        .items(&ItemQuery {
            filter: ItemFilter::Series(series_id.clone()),
            ..Default::default()
        })
        .unwrap()[1]
        .item
        .id
        .clone();
    let mid = para_ids(&engine.document(&second).await.unwrap().unwrap().document)[5].clone();
    engine
        .record_progress(&second, &mid, 0, false, true)
        .unwrap();

    let info = engine.series_info(&series_id).unwrap().unwrap();
    assert_eq!(info.finished, 1);
    assert!(
        info.progress > 0.3 && info.progress < 0.5,
        "{}",
        info.progress
    );
    assert_eq!(info.next_item_id.as_deref(), Some(second.as_str()));
    assert_eq!(engine.series_list().unwrap().len(), 1);
}

#[tokio::test]
async fn local_search_covers_feed_and_saved_items() {
    let pages = mock_pages().await;
    let server = mock_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();

    let feed_hits = engine.search("Unread elsewhere", 10).unwrap();
    assert_eq!(feed_hits[0].item.item.title, "Unread elsewhere");
    let saved_hits = engine.search("importance sampling", 10).unwrap();
    assert_eq!(saved_hits[0].item.item.title, "An Essay");
    assert!(!saved_hits[0].highlights.is_empty());
    assert!(
        engine.search("graphics blog", 10).unwrap().len() >= 3,
        "source names are searchable"
    );

    assert_eq!(engine.rebuild_search_index().unwrap(), 4);
    assert_eq!(engine.search("importance sampling", 10).unwrap().len(), 1);
}

fn epub_bytes(files: &[(&str, &[u8])]) -> Vec<u8> {
    use std::io::Write;
    let mut zip = zip::ZipWriter::new(std::io::Cursor::new(Vec::new()));
    let options = zip::write::SimpleFileOptions::default();
    zip.start_file(
        "mimetype",
        options.compression_method(zip::CompressionMethod::Stored),
    )
    .unwrap();
    zip.write_all(b"application/epub+zip").unwrap();
    for (name, body) in files {
        zip.start_file(*name, options).unwrap();
        zip.write_all(body).unwrap();
    }
    zip.finish().unwrap().into_inner()
}

const PNG: &[u8] = b"\x89PNG\r\n\x1a\nfake";

pub(crate) fn sample_epub() -> Vec<u8> {
    epub_bytes(&[
        (
            "META-INF/container.xml",
            br#"<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"#,
        ),
        (
            "OEBPS/content.opf",
            br#"<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Sampling Book</dc:title><dc:creator>Ada</dc:creator></metadata>
<manifest>
  <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
  <item id="cover" href="text/cover.xhtml" media-type="application/xhtml+xml"/>
  <item id="c1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
  <item id="c1b" href="text/ch1b.xhtml" media-type="application/xhtml+xml"/>
  <item id="c2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
  <item id="img" href="images/cover.png" media-type="image/png" properties="cover-image"/>
  <item id="fig" href="images/fig.png" media-type="image/png"/>
</manifest>
<spine><itemref idref="cover"/><itemref idref="c1"/><itemref idref="c1b"/><itemref idref="c2"/></spine>
</package>"#,
        ),
        (
            "OEBPS/nav.xhtml",
            br#"<html><body><nav epub:type="toc"><ol><li><a href="text/ch1.xhtml">Chapter One</a></li><li><a href="text/ch2.xhtml">Chapter Two</a></li></ol></nav></body></html>"#,
        ),
        (
            "OEBPS/text/cover.xhtml",
            br#"<html><body><img src="../images/cover.png" alt="Cover"/></body></html>"#,
        ),
        (
            "OEBPS/text/ch1.xhtml",
            br#"<html><head><title/></head><body><h1>Chapter One</h1><p>Importance sampling draws samples where the integrand is large. See <a href="ch2.xhtml#n1">the note</a>.</p><img src="../images/fig.png" alt="Figure"/></body></html>"#,
        ),
        (
            "OEBPS/text/ch1b.xhtml",
            br#"<html><body><p>The estimator stays unbiased.</p></body></html>"#,
        ),
        (
            "OEBPS/text/ch2.xhtml",
            br#"<html><body><h1>Chapter Two</h1><p id="n1">Multiple importance sampling combines strategies.</p></body></html>"#,
        ),
        ("OEBPS/images/cover.png", PNG),
        ("OEBPS/images/fig.png", PNG),
    ])
}

#[tokio::test]
async fn epub_import_creates_a_publication_of_readable_chapters() {
    use eddy_model::{ContentFormat, ContentOrigin, ItemKind};
    let dir = tempfile::tempdir().unwrap();
    let engine = open(&dir.path().join("data"));
    let file = dir.path().join("sampling.epub");
    std::fs::write(&file, sample_epub()).unwrap();

    let imported = engine.import_file(&file).await.unwrap();
    assert!(!imported.existing);
    assert_eq!(imported.title, "Sampling Book");
    let series_id = imported.series_id.clone().unwrap();
    let info = engine.series_info(&series_id).unwrap().unwrap();
    assert_eq!(info.author.as_deref(), Some("Ada"));
    assert_eq!(info.chapters, 3);
    let cover = info.cover.clone().unwrap();
    assert!(
        cover.starts_with("epub://") && cover.ends_with("/OEBPS/images/cover.png"),
        "{cover}"
    );
    assert_eq!(
        engine.image(&cover, None).await.unwrap(),
        (PNG.to_vec(), "image/png".to_string())
    );

    let chapters = engine
        .items(&ItemQuery {
            filter: ItemFilter::Series(series_id.clone()),
            ..Default::default()
        })
        .unwrap();
    let titles: Vec<_> = chapters.iter().map(|r| r.item.title.as_str()).collect();
    assert_eq!(
        titles,
        ["Sampling Book", "Chapter One", "Chapter Two"],
        "an untitled cover takes the book title; split files join their chapter"
    );
    assert!(chapters.iter().all(|r| r.item.kind == ItemKind::Chapter
        && r.format == ContentFormat::Article
        && r.item.author.as_deref() == Some("Ada")));
    assert_eq!(imported.item_id, chapters[0].item.id);
    assert!(
        engine.items(&ItemQuery::default()).unwrap().is_empty(),
        "chapters live in their book"
    );

    let one = chapters[1].item.id.clone();
    let doc = engine.document(&one).await.unwrap().unwrap();
    assert_eq!(doc.version.origin, ContentOrigin::Imported);
    let text = doc.document.plain_text();
    assert!(
        !text.starts_with("Chapter One"),
        "the title heading is dropped"
    );
    assert!(
        text.contains("integrand") && text.contains("stays unbiased"),
        "{text}"
    );
    let image = doc
        .document
        .blocks
        .iter()
        .find_map(|b| match &b.kind {
            BlockKind::Image { src, .. } => Some(src.clone()),
            _ => None,
        })
        .unwrap();
    assert!(image.ends_with("/OEBPS/images/fig.png"), "{image}");
    assert_eq!(engine.image(&image, None).await.unwrap().1, "image/png");
    let link = doc
        .document
        .blocks
        .iter()
        .flat_map(|b| b.kind.runs().unwrap_or_default())
        .find_map(|r| r.link.clone())
        .unwrap();
    assert_eq!(
        engine.item_for_link(&link).unwrap().as_deref(),
        Some(chapters[2].item.id.as_str())
    );
    let continuation = link.replace("ch2.xhtml#n1", "ch1b.xhtml");
    assert_eq!(
        engine.item_for_link(&continuation).unwrap().as_deref(),
        Some(one.as_str()),
        "a continuation file belongs to its chapter"
    );
    assert_eq!(
        engine.search("combines strategies", 10).unwrap()[0]
            .item
            .item
            .id,
        chapters[2].item.id
    );

    // Documents regenerate from the stored book.
    engine
        .inner
        .store
        .set_doc_blob(
            &doc.version.hash,
            doc.version.doc_blob.as_deref().unwrap(),
            0,
            0,
        )
        .unwrap();
    let regenerated = engine.document(&one).await.unwrap().unwrap();
    assert_eq!(regenerated.document, doc.document);

    let again = engine.import_file(&file).await.unwrap();
    assert!(again.existing);
    assert_eq!(again.series_id, Some(series_id));
    assert_eq!(engine.series_list().unwrap().len(), 1);
}

struct FakePdfReader;

impl PdfReader for FakePdfReader {
    fn read(&self, path: &std::path::Path) -> Option<PdfText> {
        use crate::{PdfLine, PdfPage};
        // Full-width 10 pt body lines stacked 12 pt apart from `top`.
        let lines = |texts: &[&str], top: f32| -> Vec<PdfLine> {
            texts
                .iter()
                .enumerate()
                .map(|(i, t)| PdfLine {
                    text: t.to_string(),
                    x: 72.0,
                    y: top - 12.0 * i as f32,
                    width: 468.0,
                    height: 11.5,
                    font_size: 10.0,
                    bold: false,
                    runs: Vec::new(),
                })
                .collect()
        };
        let page = |lines: Vec<PdfLine>| PdfPage {
            width: 612.0,
            height: 792.0,
            lines,
            images: Vec::new(),
            frames: Vec::new(),
            rules: Vec::new(),
            boxes: Vec::new(),
        };
        let bytes = std::fs::read(path).ok()?;
        bytes.starts_with(b"%PDF-").then(|| {
            let mut first = lines(
                &[
                    "Importance sampling draws more samples where the inte-",
                    "grand is large and so reduces the variance of Monte",
                    "Carlo estimates without adding any bias at all.",
                ],
                700.0,
            );
            first.push(PdfLine {
                text: "A Short Heading".into(),
                x: 72.0,
                y: 660.0,
                width: 90.0,
                height: 16.0,
                font_size: 14.0,
                bold: true,
                runs: Vec::new(),
            });
            first.push(PdfLine {
                text: "Next paragraph.".into(),
                x: 72.0,
                y: 640.0,
                width: 80.0,
                height: 11.5,
                font_size: 10.0,
                bold: false,
                runs: Vec::new(),
            });
            let mut second = page(lines(&["第二页的内容比较长一些", "继续"], 700.0));
            second.images.push(crate::PdfImage {
                index: 4,
                x: 72.0,
                y: 300.0,
                width: 300.0,
                height: 200.0,
                pixel_width: 900,
                pixel_height: 600,
                fingerprint: 1,
            });
            PdfText {
                title: Some("Microsoft Word - draft.docx".into()),
                author: Some("Ada".into()),
                pages: vec![page(first), second],
            }
        })
    }

    fn image(
        &self,
        path: &std::path::Path,
        page: u32,
        index: u32,
    ) -> Option<(Vec<u8>, &'static str)> {
        std::fs::read(path)
            .ok()?
            .starts_with(b"%PDF-")
            .then_some(())?;
        (page == 1 && index == 4).then(|| (b"\x89PNG\r\n\x1a\n figure".to_vec(), "image/png"))
    }
}

#[tokio::test]
async fn pdf_import_reads_text_through_the_platform_and_tracks_pages() {
    use eddy_model::{ContentFormat, ItemKind};
    let dir = tempfile::tempdir().unwrap();
    let engine = open(&dir.path().join("data"));
    engine.set_pdf_reader(Some(Arc::new(FakePdfReader)));
    let pdf = b"%PDF-1.7\n1 0 obj<<>>endobj\n%%EOF\n".to_vec();
    let file = dir.path().join("Paper Draft.pdf");
    std::fs::write(&file, &pdf).unwrap();

    let imported = engine.import_file(&file).await.unwrap();
    assert_eq!(
        imported.title, "Paper Draft",
        "authoring-tool titles are ignored"
    );
    assert_eq!(imported.series_id, None);
    let row = engine.item(&imported.item_id).unwrap().unwrap();
    assert_eq!(
        (row.item.kind, row.format),
        (ItemKind::Saved, ContentFormat::Pdf)
    );
    assert_eq!(row.item.author.as_deref(), Some("Ada"));
    assert!(row.item.url.is_none());
    assert!(row.item.excerpt.unwrap().starts_with("Importance sampling"));

    let doc = engine
        .document(&imported.item_id)
        .await
        .unwrap()
        .unwrap()
        .document;
    let paragraphs: Vec<String> = doc.blocks.iter().map(|b| b.plain_text()).collect();
    assert_eq!(
        paragraphs,
        [
            "Importance sampling draws more samples where the integrand is large and so reduces the variance of Monte Carlo estimates without adding any bias at all.",
            "A Short Heading",
            "Next paragraph.",
            "第二页的内容比较长一些继续",
            "",
        ]
    );
    let figure = doc
        .blocks
        .iter()
        .find_map(|b| match &b.kind {
            eddy_model::BlockKind::Image { src, .. } => Some(src.clone()),
            _ => None,
        })
        .expect("the figure on page 2");
    assert!(
        figure.starts_with("pdf://") && figure.ends_with("/1/4"),
        "{figure}"
    );
    // Importing started rendering the figure into the image cache.
    let cached = crate::images::image_blob_key(&figure);
    for _ in 0..200 {
        if engine.inner.store.has_blob(&cached).unwrap() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(10)).await;
    }
    assert!(
        engine.inner.store.has_blob(&cached).unwrap(),
        "figure warmed on import"
    );
    let (bytes, mime) = engine.image(&figure, None).await.unwrap();
    assert_eq!(
        (bytes.as_slice(), mime.as_str()),
        (&b"\x89PNG\r\n\x1a\n figure"[..], "image/png")
    );
    assert!(
        engine
            .image(&figure.replace("/1/4", "/1/5"), None)
            .await
            .is_err()
    );
    assert_eq!(
        engine.search("integrand", 5).unwrap()[0].item.item.id,
        imported.item_id
    );

    let path = engine
        .content_file(&imported.item_id)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(std::fs::read(path).unwrap(), pdf);

    engine
        .record_page_progress(&imported.item_id, 1, 4, true)
        .unwrap();
    let first_block = doc.blocks[0].id.clone();
    assert_eq!(
        engine
            .record_progress(&imported.item_id, &first_block, 0, false, true)
            .unwrap(),
        None,
        "the text view does not replace the page"
    );
    let resume = engine.resume_point(&imported.item_id).unwrap().unwrap();
    assert_eq!((resume.page, resume.block_id), (Some(1), None));
    assert!((resume.locator.progression - 0.25).abs() < 1e-9);
    assert!(
        !engine
            .item(&imported.item_id)
            .unwrap()
            .unwrap()
            .item
            .finished
    );
    engine
        .record_page_progress(&imported.item_id, 3, 4, true)
        .unwrap();
    assert!(
        engine
            .item(&imported.item_id)
            .unwrap()
            .unwrap()
            .item
            .finished
    );

    engine.set_read(&imported.item_id, false).await.unwrap();
    let only_page = engine
        .record_page_progress(&imported.item_id, 0, 1, false)
        .unwrap()
        .unwrap();
    assert_eq!(only_page.progression, 1.0);
    let complete = engine.item(&imported.item_id).unwrap().unwrap().item;
    assert_eq!(complete.reading_state, ReadingState::Read);
    assert!(complete.read && complete.finished && complete.progress == 1.0);
    assert!(engine.import_file(&file).await.unwrap().existing);
    let saved = engine
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(saved.len(), 1);
}

#[tokio::test]
async fn imports_without_text_and_unsupported_files() {
    use eddy_model::ContentFormat;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(&dir.path().join("data"));

    let scan = dir.path().join("scan.pdf");
    std::fs::write(&scan, b"%PDF-1.4\n%%EOF\n").unwrap();
    let imported = engine.import_file(&scan).await.unwrap();
    assert_eq!(imported.title, "scan");
    let doc = engine.document(&imported.item_id).await.unwrap().unwrap();
    assert!(
        doc.document.blocks.is_empty(),
        "without a PDF reader there is no text, but the file opens"
    );
    assert_eq!(
        engine.item(&imported.item_id).unwrap().unwrap().format,
        ContentFormat::Pdf
    );

    let notes = dir.path().join("notes.txt");
    std::fs::write(&notes, "plain text").unwrap();
    assert!(matches!(
        engine.import_file(&notes).await,
        Err(EngineError::Invalid(_))
    ));

    let locked = dir.path().join("locked.epub");
    std::fs::write(
        &locked,
        epub_bytes(&[(
            "META-INF/encryption.xml",
            br#"<encryption><EncryptedData><EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/></EncryptedData></encryption>"#,
        )]),
    )
    .unwrap();
    let err = engine.import_file(&locked).await.unwrap_err().to_string();
    assert!(err.contains("DRM"), "{err}");
    assert!(engine.series_list().unwrap().is_empty());
}

fn entry<'a>(entries: &'a [CollectionEntry], title: &str) -> &'a CollectionEntry {
    entries
        .iter()
        .find(|e| e.title == title)
        .unwrap_or_else(|| panic!("no entry {title}"))
}

#[tokio::test]
async fn the_collection_holds_books_pdfs_pages_and_series_and_deletes_them() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(&dir.path().join("data"));
    engine.set_pdf_reader(Some(Arc::new(FakePdfReader)));
    let epub = dir.path().join("sampling.epub");
    std::fs::write(&epub, sample_epub()).unwrap();
    let book = engine.import_file(&epub).await.unwrap();
    let pdf = dir.path().join("Paper Draft.pdf");
    std::fs::write(&pdf, b"%PDF-1.7\n1 0 obj<<>>endobj\n%%EOF\n").unwrap();
    let paper = engine.import_file(&pdf).await.unwrap();
    let essay = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let adopted = engine
        .save_url(&format!("{}/1", pages.uri()))
        .await
        .unwrap();
    let contents = engine
        .save_url(&format!("{}/3", pages.uri()))
        .await
        .unwrap();
    let series_id = engine
        .create_series(
            "Notes",
            Some(&format!("{}/3", pages.uri())),
            &[
                chapter("One", format!("{}/1", pages.uri())),
                chapter("Two", format!("{}/2", pages.uri())),
            ],
        )
        .unwrap();

    let entries = engine.collection().unwrap();
    assert_eq!(
        entries.len(),
        4,
        "neither a page that joined a series nor its table of contents is listed on its own"
    );
    let sampling = entry(&entries, "Sampling Book");
    assert_eq!(
        (
            sampling.kind,
            sampling.chapters,
            sampling.series_id.as_deref()
        ),
        (CollectionKind::Book, 3, book.series_id.as_deref())
    );
    assert_eq!(
        sampling.resume_item_id.as_deref(),
        Some(book.item_id.as_str()),
        "an unread book opens at its first chapter"
    );
    assert!(sampling.text_len > 0 && sampling.cover.is_some());
    let draft = entry(&entries, "Paper Draft");
    assert_eq!((draft.kind, draft.chapters), (CollectionKind::Pdf, 1));
    assert_eq!(draft.id, paper.item_id);
    assert_eq!(
        draft.resume_item_id.as_deref(),
        Some(paper.item_id.as_str())
    );
    let page = entry(&entries, "An Essay");
    assert_eq!(
        (page.kind, page.id.as_str()),
        (CollectionKind::WebPage, essay.item.id.as_str())
    );
    assert!(page.url.as_deref().unwrap().ends_with("/essay"));
    let notes = entry(&entries, "Notes");
    assert_eq!((notes.kind, notes.chapters), (CollectionKind::WebSeries, 2));

    // Reading part of the book resumes there.
    let chapters = engine
        .items(&ItemQuery {
            filter: ItemFilter::Series(book.series_id.clone().unwrap()),
            ..Default::default()
        })
        .unwrap();
    let second = &chapters[1].item.id;
    let doc = engine.document(second).await.unwrap().unwrap().document;
    engine
        .record_progress(second, &doc.blocks[0].id, 1, false, true)
        .unwrap();
    let entries = engine.collection().unwrap();
    let sampling = entry(&entries, "Sampling Book");
    assert_eq!(sampling.resume_item_id.as_deref(), Some(second.as_str()));
    assert!(sampling.last_read_at.is_some());

    // Deleting a book removes its chapters, their search entries and the file.
    let book_blob = engine
        .document(&book.item_id)
        .await
        .unwrap()
        .unwrap()
        .version
        .raw_blob;
    assert!(!engine.search("combines strategies", 10).unwrap().is_empty());
    engine.delete_entry(&sampling.id).await.unwrap();
    assert!(engine.series_info(&sampling.id).unwrap().is_none());
    assert!(
        engine
            .items(&ItemQuery {
                filter: ItemFilter::Series(sampling.id.clone()),
                ..Default::default()
            })
            .unwrap()
            .is_empty()
    );
    assert!(engine.search("combines strategies", 10).unwrap().is_empty());
    assert!(!engine.inner.store.has_blob(&book_blob).unwrap());
    let reimported = engine.import_file(&epub).await.unwrap();
    assert!(!reimported.existing, "a deleted book imports afresh");
    assert_ne!(reimported.series_id, book.series_id);

    // A web series takes the pages that joined it and its table of contents along.
    engine.delete_series(&series_id).unwrap();
    let saved = engine
        .items(&ItemQuery {
            filter: ItemFilter::Saved,
            ..Default::default()
        })
        .unwrap();
    assert!(
        saved
            .iter()
            .all(|r| r.item.id != adopted.item.id && r.item.id != contents.item.id)
    );

    engine.delete_entry(&paper.item_id).await.unwrap();
    assert!(engine.content_file(&paper.item_id).await.unwrap().is_none());
    engine.delete_entry(&essay.item.id).await.unwrap();
    let left: Vec<_> = engine
        .collection()
        .unwrap()
        .into_iter()
        .map(|e| e.title)
        .collect();
    assert_eq!(left, ["Sampling Book"]);
    assert!(matches!(
        engine.delete_entry("missing").await,
        Err(EngineError::NotFound)
    ));
}

#[tokio::test]
async fn subscription_articles_cannot_be_deleted() {
    let server = mock_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let article = engine.items(&ItemQuery::default()).unwrap()[0]
        .item
        .id
        .clone();
    assert!(matches!(
        engine.delete_entry(&article).await,
        Err(EngineError::Invalid(_))
    ));
    assert!(engine.collection().unwrap().is_empty());
}

#[tokio::test]
async fn a_code_block_keeps_the_language_picked_for_it() {
    let pages = MockServer::start().await;
    let code = "<pre><code class=\"language-rust\">let x = 1;\nlet y = x + 2;</code></pre>";
    let body: String = (0..20)
        .map(|i| {
            format!("<p>Paragraph {i} of a post about numbers and how the compiler sees them.</p>")
        })
        .collect();
    Mock::given(method("GET"))
        .and(path("/post"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(format!(
                    "<html><head><title>Post</title></head><body><article><h1>Post</h1>{body}{code}</article></body></html>"
                )),
        )
        .mount(&pages)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let saved = engine
        .save_url(&format!("{}/post", pages.uri()))
        .await
        .unwrap();
    let id = saved.item.id.clone();

    let code_block = |doc: &eddy_model::Document| {
        doc.blocks
            .iter()
            .find_map(|b| match &b.kind {
                BlockKind::Code {
                    language,
                    highlights,
                    ..
                } => Some((b.id.to_string(), language.clone(), highlights.len())),
                _ => None,
            })
            .unwrap()
    };
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    let (block, language, spans) = code_block(&doc);
    assert_eq!(language.as_deref(), Some("rust"));
    assert!(spans > 0);

    // Plain text: the label changes and the colors go.
    engine
        .set_code_language(&id, &block, Some("plaintext"))
        .unwrap();
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    assert_eq!(
        code_block(&doc),
        (block.clone(), Some("plaintext".into()), 0)
    );

    // Another grammar.
    engine
        .set_code_language(&id, &block, Some("JavaScript"))
        .unwrap();
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    let (_, language, spans) = code_block(&doc);
    assert_eq!(language.as_deref(), Some("javascript"));
    assert!(spans > 0);

    // Back to what the page said.
    engine.set_code_language(&id, &block, None).unwrap();
    let doc = engine.document(&id).await.unwrap().unwrap().document;
    assert_eq!(code_block(&doc).1.as_deref(), Some("rust"));
    assert!(engine.inner.code_languages(&id).unwrap().is_empty());
}

#[test]
fn paragraphs_already_in_target_language_are_skipped() {
    use crate::ai::in_target_language;
    let zh = Some("cmn");
    assert!(in_target_language(
        "这是一段已经是简体中文的文字，不需要再翻译。",
        zh
    ));
    assert!(in_target_language("短句", zh));
    assert!(!in_target_language(
        "This paragraph is English and needs translating.",
        zh
    ));
    // Mostly English with a few Chinese words still goes to the model.
    assert!(!in_target_language(
        "Rust 的 borrow checker is the compiler's ownership model",
        zh
    ));
    // Chinese with a sprinkling of Latin terms (≥ 80% Han) stays.
    assert!(in_target_language(
        "我们用 Rust 重写了内核，性能提升明显，内存占用也下降了很多。",
        zh
    ));

    let ja = Some("jpn");
    assert!(in_target_language(
        "これは日本語の段落です。翻訳の必要はありません。",
        ja
    ));
    assert!(!in_target_language("这是一段中文。", Some("kor")));
    assert!(in_target_language("이것은 한국어 문단입니다.", Some("kor")));

    let en = Some("eng");
    assert!(in_target_language(
        "This is a reasonably long English paragraph that language detection can identify with confidence.",
        en
    ));
    // Too short to trust statistical detection.
    assert!(!in_target_language("Hello world again", en));
    assert!(!in_target_language(
        "这是一段已经是简体中文的文字，不需要再翻译，所以应该翻译成英文。",
        en
    ));

    // Unknown target language: translate everything.
    assert!(!in_target_language("这是一段中文。", None));
}

#[tokio::test]
async fn segments_already_in_target_language_are_not_sent_to_the_model() {
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    let seg = |id: &str, text: &str| eddy_doc::Segment {
        id: id.into(),
        text: text.into(),
    };
    let segments = vec![
        seg("a", "这一段已经是中文了，不需要翻译。"),
        seg("b", "This one is English and needs translating."),
        seg("c", "另一段中文。"),
    ];
    let all = engine.translate_text("page", segments, None).await.unwrap();
    // Every segment gets an answer; the Chinese ones are their own.
    assert_eq!(all.len(), 3);
    assert_eq!(all["a"], "这一段已经是中文了，不需要翻译。");
    assert_eq!(all["c"], "另一段中文。");
    assert_eq!(all["b"], "译：This one is English and needs translating.");
    let sent = requested_segments(&llm.received_requests().await.unwrap()[0]);
    assert_eq!(sent.len(), 1);
    assert_eq!(sent[0].0, "b");

    // Nothing to translate: no request at all.
    let all = engine
        .translate_text("page2", vec![seg("x", "全是中文。")], None)
        .await
        .unwrap();
    assert_eq!(all.len(), 1);
    assert_eq!(llm.received_requests().await.unwrap().len(), 1);
}

#[test]
fn video_settings_persist_across_reopen_and_normalize_filetrans_slug() {
    let dir = tempfile::tempdir().unwrap();
    let platform = std::sync::Arc::new(crate::MemoryPlatform::default());
    let engine = Engine::open(dir.path(), platform.clone(), EngineOptions::default()).unwrap();

    let vs = crate::VideoSettings {
        transcript_policy: crate::TranscriptPolicy::AlwaysAsr,
        asr: crate::StageEndpointSettings {
            protocol: crate::ProtocolKind::Auto,
            url: "https://dashscope.aliyuncs.com/compatible-mode/v1".into(),
            model: "qwen-audio-3.0-asr-flash-filetrans".into(),
        },
        stage1: crate::StageEndpointSettings {
            protocol: crate::ProtocolKind::Auto,
            url: "https://token.example.com/v1beta".into(),
            model: "gemini-3.8-flash".into(),
        },
        stage2: crate::StageEndpointSettings {
            protocol: crate::ProtocolKind::Auto,
            url: "https://token.example.com/v1".into(),
            model: "claude-opus-5-5".into(),
        },
        ..Default::default()
    };
    engine.set_video_settings(vs).unwrap();
    engine
        .set_video_stage_key(crate::VideoStageRole::Asr, "sk-asr-test")
        .unwrap();

    drop(engine);

    let reopened = Engine::open(dir.path(), platform, EngineOptions::default()).unwrap();
    let loaded = reopened.video_settings().unwrap();
    assert_eq!(loaded.transcript_policy, crate::TranscriptPolicy::AlwaysAsr);
    assert_eq!(loaded.asr.model, "qwen3-asr-flash");
    assert_eq!(loaded.stage1.model, "gemini-3.8-flash");
    assert_eq!(loaded.stage2.model, "claude-opus-5-5");
    assert!(reopened.has_video_stage_key(crate::VideoStageRole::Asr));
}

#[tokio::test]
async fn split_translation_and_summary_providers_use_independent_keys_quotas_and_video_fallback() {
    let pages = mock_pages().await;
    let trans_llm = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(wiremock::matchers::header(
            "authorization",
            "Bearer sk-trans-only",
        ))
        .respond_with(|req: &wiremock::Request| {
            let segs = requested_segments(req);
            ResponseTemplate::new(200).set_body_json(
                json!({"choices": [{"message": {"content": echo_translation(&segs)}}]}),
            )
        })
        .mount(&trans_llm)
        .await;

    let sum_llm = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1beta/models/gemini-2.5-pro:generateContent"))
        .and(wiremock::matchers::header(
            "x-goog-api-key",
            "AIzaSySummarySecretKey0000000000",
        ))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "candidates": [{
                "content": {
                    "parts": [{ "text": "{\"tldr\":\"独立摘要模型\",\"points\":[\"要点A\"]}" }]
                }
            }]
        })))
        .mount(&sum_llm)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let platform = Arc::new(crate::MemoryPlatform::default());
    // Seed legacy key before first open to verify one-time migration & deletion.
    platform.secret_set("ai:api-key", "sk-legacy-migrated");
    let engine = Engine::open(dir.path(), platform.clone(), EngineOptions::default()).unwrap();
    assert!(engine.has_ai_role_key(crate::AiRole::Translation));
    assert!(engine.has_ai_role_key(crate::AiRole::Summary));
    assert!(platform.secret_get("ai:api-key").is_none());

    // Removing translation key does not resurrect on reopen, while summary key stays.
    engine
        .set_ai_role_key(crate::AiRole::Translation, None)
        .unwrap();
    drop(engine);
    let engine = Engine::open(dir.path(), platform.clone(), EngineOptions::default()).unwrap();
    assert!(!engine.has_ai_role_key(crate::AiRole::Translation));
    assert!(engine.has_ai_role_key(crate::AiRole::Summary));

    // Configure distinct OpenAI translation endpoint and Gemini summary endpoint.
    engine
        .set_ai_settings(AiSettings {
            local_translation_enabled: true,
            local_summary_enabled: true,
            translation_provider: Some(ProviderSettings {
                protocol: crate::AiProtocol::OpenAi,
                base_url: trans_llm.uri(),
                model: "trans-mini".into(),
                max_concurrency: 2,
            }),
            target_language: "日本語".into(),
            translation_daily_limit: Some(50),
            summary_provider: Some(ProviderSettings {
                protocol: crate::AiProtocol::Gemini,
                base_url: format!("{}/v1beta", sum_llm.uri()),
                model: "gemini-2.5-pro".into(),
                max_concurrency: 1,
            }),
            summary_language: "简体中文".into(),
            summary_daily_limit: Some(10),
            ..Default::default()
        })
        .unwrap();
    engine
        .set_ai_role_key(crate::AiRole::Translation, Some("sk-trans-only"))
        .unwrap();
    engine
        .set_ai_role_key(
            crate::AiRole::Summary,
            Some("AIzaSySummarySecretKey0000000000"),
        )
        .unwrap();

    let row = engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    let tr = engine.translate(&row.item.id, false, None).await.unwrap();
    assert!(tr.complete);
    let sum = engine.summarize(&row.item.id, false).await.unwrap();
    assert_eq!(sum.summary.tldr, "独立摘要模型");

    let trans_used = engine
        .ai_role_usage_today(crate::AiRole::Translation)
        .unwrap();
    let sum_used = engine.ai_role_usage_today(crate::AiRole::Summary).unwrap();
    assert!(trans_used >= 3);
    assert_eq!(sum_used, 1);
    assert_eq!(engine.ai_usage_today().unwrap(), trans_used + sum_used);

    // Video blank stage2 inherits from Summaries provider, protocol, key, and language.
    let runtime_video = engine
        .inner
        .resolve_runtime_video_config(None, None, None, None)
        .unwrap();
    assert!(runtime_video.stage2.url.ends_with("/v1beta"));
    assert_eq!(runtime_video.stage2.model, "gemini-2.5-pro");
    assert_eq!(
        runtime_video.stage2.protocol,
        eddy_video::ProtocolKind::Gemini
    );
    assert_eq!(runtime_video.target_language, "简体中文");
}

#[tokio::test]
async fn export_handles_eligibility_passthrough_bilingual_epub_and_unfetched_web_series() {
    let pages = mock_pages().await;
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(&dir.path().join("data"));
    engine.set_pdf_reader(Some(Arc::new(FakePdfReader)));
    configure_ai(&engine, &llm, vec![]);

    // 1. Saved Media URL is excluded from Reader export.
    Mock::given(method("GET"))
        .and(path("/clip.mp4"))
        .respond_with(ResponseTemplate::new(200).insert_header("content-type", "video/mp4"))
        .mount(&pages)
        .await;
    let media_row = engine
        .save_url(&format!("{}/clip.mp4", pages.uri()))
        .await
        .unwrap();
    assert!(
        !engine
            .export_options(&media_row.item.id, true)
            .unwrap()
            .exportable
    );

    // 2. Book -> EPUB passthrough in Original mode copies exact original bytes,
    //    while Bilingual mode builds a translated EPUB 3 that re-imports cleanly.
    let orig_epub_bytes = sample_epub();
    let epub_src = dir.path().join("sampling.epub");
    std::fs::write(&epub_src, &orig_epub_bytes).unwrap();
    let book = engine.import_file(&epub_src).await.unwrap();
    let series_id = book.series_id.clone().unwrap();

    // From Reader on a chapter, scope choice is offered; from list on series_id, it is Whole.
    let reader_opts = engine.export_options(&book.item_id, true).unwrap();
    assert!(reader_opts.exportable && reader_opts.can_choose_scope && reader_opts.is_book);
    let list_opts = engine.export_options(&series_id, false).unwrap();
    assert!(list_opts.exportable && !list_opts.can_choose_scope && list_opts.can_passthrough_epub);

    let passthrough_epub = dir.path().join("passthrough.epub");
    engine
        .export_epub(
            crate::ExportRequest {
                job_id: "job-pass-epub".into(),
                target_id: book.item_id.clone(),
                destination_path: passthrough_epub.to_string_lossy().into_owned(),
                scope: crate::ExportScope::Whole,
                mode: crate::ExportContentMode::Original,
                include_summary: false,
            },
            None,
        )
        .await
        .unwrap();
    assert_eq!(std::fs::read(&passthrough_epub).unwrap(), orig_epub_bytes);

    let bilingual_epub = dir.path().join("bilingual.epub");
    engine
        .export_epub(
            crate::ExportRequest {
                job_id: "job-bi-epub".into(),
                target_id: book.item_id.clone(),
                destination_path: bilingual_epub.to_string_lossy().into_owned(),
                scope: crate::ExportScope::Whole,
                mode: crate::ExportContentMode::Bilingual,
                include_summary: false,
            },
            None,
        )
        .await
        .unwrap();
    let built_bytes = std::fs::read(&bilingual_epub).unwrap();
    assert_ne!(built_bytes, orig_epub_bytes);

    // Round-trip import the exported bilingual EPUB into a fresh engine to verify valid EPUB 3.
    let verify_engine = open(&dir.path().join("verify"));
    let reimported = verify_engine.import_file(&bilingual_epub).await.unwrap();
    let first_doc = verify_engine
        .document(&reimported.item_id)
        .await
        .unwrap()
        .unwrap();
    assert!(first_doc.document.plain_text().contains("译："));

    // 3. Pdf -> PDF passthrough in Original mode vs Prepared payload in Bilingual mode.
    let raw_pdf_bytes = b"%PDF-1.7\n1 0 obj<<>>endobj\n%%EOF\n";
    let pdf_src = dir.path().join("paper.pdf");
    std::fs::write(&pdf_src, raw_pdf_bytes).unwrap();
    let paper = engine.import_file(&pdf_src).await.unwrap();

    let passthrough_pdf = dir.path().join("passthrough.pdf");
    let pdf_outcome = engine
        .export_or_prepare_pdf(
            crate::ExportRequest {
                job_id: "job-pass-pdf".into(),
                target_id: paper.item_id.clone(),
                destination_path: passthrough_pdf.to_string_lossy().into_owned(),
                scope: crate::ExportScope::Whole,
                mode: crate::ExportContentMode::Original,
                include_summary: false,
            },
            None,
        )
        .await
        .unwrap();
    assert!(matches!(
        pdf_outcome,
        crate::PdfExportOutcome::CopiedOriginal
    ));
    assert_eq!(std::fs::read(&passthrough_pdf).unwrap(), raw_pdf_bytes);

    let bi_pdf_outcome = engine
        .export_or_prepare_pdf(
            crate::ExportRequest {
                job_id: "job-bi-pdf".into(),
                target_id: paper.item_id.clone(),
                destination_path: dir.path().join("bi.pdf").to_string_lossy().into_owned(),
                scope: crate::ExportScope::Whole,
                mode: crate::ExportContentMode::Bilingual,
                include_summary: false,
            },
            None,
        )
        .await
        .unwrap();
    match bi_pdf_outcome {
        crate::PdfExportOutcome::Prepared(payload) => {
            assert_eq!(payload.chapters.len(), 1);
            assert!(!payload.chapters[0].translations.is_empty());
        }
        crate::PdfExportOutcome::CopiedOriginal => panic!("expected prepared bilingual PDF"),
    }

    // 4. WebSeries with unfetched chapters automatically fetches and exports all chapters.
    let ws_id = engine
        .create_series(
            "Online Guide",
            Some(&format!("{}/toc", pages.uri())),
            &[
                chapter("Part One", format!("{}/1", pages.uri())),
                chapter("Part Two", format!("{}/2", pages.uri())),
            ],
        )
        .unwrap();
    let ws_chapters_before = engine.inner.chapters(&ws_id).unwrap();
    assert!(
        ws_chapters_before
            .iter()
            .all(|r| r.item.current_version.is_none())
    );

    let ws_pdf_outcome = engine
        .export_or_prepare_pdf(
            crate::ExportRequest {
                job_id: "job-ws-pdf".into(),
                target_id: ws_id.clone(),
                destination_path: dir.path().join("guide.pdf").to_string_lossy().into_owned(),
                scope: crate::ExportScope::Whole,
                mode: crate::ExportContentMode::Translation,
                include_summary: false,
            },
            None,
        )
        .await
        .unwrap();
    match ws_pdf_outcome {
        crate::PdfExportOutcome::Prepared(payload) => {
            assert_eq!(payload.chapters.len(), 2);
            assert!(
                payload
                    .chapters
                    .iter()
                    .all(|c| !c.document.blocks.is_empty())
            );
            assert!(payload.chapters.iter().all(|c| !c.translations.is_empty()));
        }
        crate::PdfExportOutcome::CopiedOriginal => panic!("expected prepared WebSeries PDF"),
    }
}

#[tokio::test]
async fn images_refused_without_a_referer_are_asked_for_again_with_one() {
    // A host that guards against hotlinking the way sspai's CDN does.
    let cdn = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path_regex("^/img/"))
        .respond_with(|req: &wiremock::Request| {
            if req.headers.contains_key("referer") {
                ResponseTemplate::new(200)
                    .insert_header("content-type", "image/png")
                    .set_body_bytes(b"\x89PNG\r\n\x1a\n".to_vec())
            } else {
                ResponseTemplate::new(403)
            }
        })
        .mount(&cdn)
        .await;
    Mock::given(method("GET"))
        .and(path("/gone.png"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&cdn)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let referers = |requests: &[wiremock::Request]| -> Vec<Option<String>> {
        requests
            .iter()
            .map(|r| {
                r.headers
                    .get("referer")
                    .map(|v| v.to_str().unwrap().to_string())
            })
            .collect()
    };

    // Asked plainly first, then as a browser on the article would.
    let first = format!("{}/img/1.png", cdn.uri());
    let (bytes, mime) = engine
        .image(&first, Some("https://example.com/post/1?from=feed"))
        .await
        .unwrap();
    assert_eq!(
        (bytes.as_slice(), mime.as_str()),
        (&b"\x89PNG\r\n\x1a\n"[..], "image/png")
    );
    assert_eq!(
        referers(&cdn.received_requests().await.unwrap()),
        [None, Some("https://example.com/".to_string())]
    );

    // The host is remembered: its next image costs one request. With no
    // article to name, the image's own site stands in.
    engine
        .image(&format!("{}/img/2.png", cdn.uri()), None)
        .await
        .unwrap();
    assert_eq!(
        referers(&cdn.received_requests().await.unwrap())[2..],
        [Some(format!("{}/", cdn.uri()))]
    );

    // Cached: nothing is asked again.
    engine.image(&first, None).await.unwrap();
    assert_eq!(cdn.received_requests().await.unwrap().len(), 3);

    // Other failures are not retried.
    let other = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(404))
        .mount(&other)
        .await;
    assert!(
        engine
            .image(&format!("{}/gone.png", other.uri()), None)
            .await
            .is_err()
    );
    assert_eq!(other.received_requests().await.unwrap().len(), 1);
}

#[tokio::test]
async fn an_overview_read_aside_matches_the_library() {
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    engine
        .save_url(&format!("{}/essay", pages.uri()))
        .await
        .unwrap();
    engine.create_tag("later").unwrap();

    let unread = |sources: Vec<SourceInfo>| -> Vec<(String, u32)> {
        sources
            .into_iter()
            .map(|s| (s.source.id, s.unread))
            .collect()
    };
    let (sources, stats, collection, tags, status) = engine.read_aside(|| {
        (
            engine.sources().unwrap(),
            engine.source_overview().unwrap(),
            engine.collection().unwrap(),
            engine.tags().unwrap(),
            engine.status().unwrap(),
        )
    });
    assert_eq!(unread(sources), unread(engine.sources().unwrap()));
    assert_eq!(stats, engine.source_overview().unwrap());
    assert_eq!(collection, engine.collection().unwrap());
    assert_eq!(collection.len(), 1);
    assert_eq!(tags.len(), engine.tags().unwrap().len());
    assert_eq!(
        status.pending_uploads,
        engine.status().unwrap().pending_uploads
    );
}

fn feed_at(engine: &Engine, id: &str, site: Option<String>) {
    engine
        .inner
        .store
        .upsert_source(&eddy_model::Source {
            id: id.into(),
            account_id: None,
            upstream_id: None,
            kind: eddy_model::SourceKind::Feed,
            title: id.into(),
            category: None,
            site_url: site,
            full_text: eddy_model::FullTextMode::Auto,
            truncated: false,
            gallery: false,
        })
        .unwrap();
}

#[tokio::test]
async fn a_feeds_icon_is_its_sites_favicon_found_once_and_kept() {
    const PNG: &[u8] = b"\x89PNG\r\n\x1a\nicon";
    const ICO: &[u8] = &[0, 0, 1, 0, 1, 0, 16, 16];
    let page = |body: &str| {
        ResponseTemplate::new(200)
            .insert_header("content-type", "text/html")
            .set_body_string(body.to_string())
    };
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());

    // A site that names its icon: the first named one is not an image (a
    // page served for a missing file), so the next is taken.
    let named = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/blog/"))
        .respond_with(page(
            r#"<html><head><link rel="icon" sizes="32x32" href="/gone.png">
               <link rel="icon" href="../static/icon.png"></head></html>"#,
        ))
        .mount(&named)
        .await;
    Mock::given(method("GET"))
        .and(path("/gone.png"))
        .respond_with(page("<html>Not found</html>"))
        .mount(&named)
        .await;
    Mock::given(method("GET"))
        .and(path("/static/icon.png"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(PNG))
        .mount(&named)
        .await;
    feed_at(&engine, "named", Some(format!("{}/blog/", named.uri())));
    let (bytes, mime) = engine.feed_icon("named").await.unwrap().unwrap();
    assert_eq!((bytes.as_slice(), mime.as_str()), (PNG, "image/png"));
    // Kept: asking again asks the site nothing.
    let asked = named.received_requests().await.unwrap().len();
    assert_eq!(asked, 3);
    assert_eq!(engine.feed_icon("named").await.unwrap().unwrap().0, PNG);
    assert_eq!(named.received_requests().await.unwrap().len(), asked);

    // A site that names none, and one that turns the page request away:
    // /favicon.ico at the site's root.
    let plain = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/"))
        .respond_with(page("<html><head><title>Plain</title></head></html>"))
        .mount(&plain)
        .await;
    Mock::given(method("GET"))
        .and(path("/feeds/"))
        .respond_with(ResponseTemplate::new(403))
        .mount(&plain)
        .await;
    Mock::given(method("GET"))
        .and(path("/favicon.ico"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(ICO))
        .mount(&plain)
        .await;
    feed_at(&engine, "plain", Some(plain.uri()));
    feed_at(&engine, "guarded", Some(format!("{}/feeds/", plain.uri())));
    for id in ["plain", "guarded"] {
        let (bytes, mime) = engine.feed_icon(id).await.unwrap().unwrap();
        assert_eq!(
            (bytes.as_slice(), mime.as_str()),
            (ICO, "image/x-icon"),
            "{id}"
        );
    }

    // A feed that gives its own address as its site's (少数派 does): the
    // icon is the one the site's front page names.
    let fronted = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/feed"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "application/xml")
                .set_body_string("<?xml version=\"1.0\"?><rss><channel/></rss>"),
        )
        .mount(&fronted)
        .await;
    Mock::given(method("GET"))
        .and(path("/"))
        .respond_with(page(
            r#"<html><head><link rel="shortcut icon" href="/assets/site.ico"></head></html>"#,
        ))
        .mount(&fronted)
        .await;
    Mock::given(method("GET"))
        .and(path("/assets/site.ico"))
        .respond_with(ResponseTemplate::new(200).set_body_bytes(ICO))
        .mount(&fronted)
        .await;
    feed_at(&engine, "fronted", Some(format!("{}/feed", fronted.uri())));
    assert_eq!(engine.feed_icon("fronted").await.unwrap().unwrap().0, ICO);

    // A site with no icon at all is remembered as having none.
    let bare = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/"))
        .respond_with(page("<html></html>"))
        .mount(&bare)
        .await;
    Mock::given(method("GET"))
        .and(path("/favicon.ico"))
        .respond_with(page("<html>Not found</html>"))
        .mount(&bare)
        .await;
    feed_at(&engine, "bare", Some(bare.uri()));
    assert!(engine.feed_icon("bare").await.unwrap().is_none());
    assert_eq!(bare.received_requests().await.unwrap().len(), 2);
    assert!(engine.feed_icon("bare").await.unwrap().is_none());
    assert_eq!(bare.received_requests().await.unwrap().len(), 2);
    // After a week it is asked again.
    engine
        .inner
        .store
        .set_source_icon("bare", None, eddy_model::now_ms() - 8 * 24 * 60 * 60 * 1000)
        .unwrap();
    assert!(engine.feed_icon("bare").await.unwrap().is_none());
    assert_eq!(bare.received_requests().await.unwrap().len(), 4);

    // A site that can't be reached is not written off: asked again next time.
    // (A port nothing listens on any more.)
    let down = {
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        format!("http://{}", listener.local_addr().unwrap())
    };
    feed_at(&engine, "down", Some(down));
    assert!(engine.feed_icon("down").await.unwrap().is_none());
    assert!(engine.inner.store.source_icon("down").unwrap().is_none());

    // No site, no feed: nothing, and no error.
    feed_at(&engine, "siteless", None);
    assert!(engine.feed_icon("siteless").await.unwrap().is_none());
    assert!(engine.feed_icon("unknown").await.unwrap().is_none());

    // An icon dropped from the cache is fetched again.
    let key = engine
        .inner
        .store
        .source_icon("named")
        .unwrap()
        .unwrap()
        .0
        .unwrap();
    std::fs::remove_file(engine.inner.store.blob_file(&key).unwrap().unwrap()).unwrap();
    assert_eq!(engine.feed_icon("named").await.unwrap().unwrap().0, PNG);
}

#[tokio::test]
async fn video_cache_reports_capabilities_and_clears_inactive_jobs_only() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let jobs_dir = engine.video_jobs_dir();

    // Seed one succeeded job with full checkpoints and one running job.
    let done_id = "job-done";
    let active_id = "job-running";
    let done_dir = jobs_dir.join(done_id);
    let active_dir = jobs_dir.join(active_id);
    std::fs::create_dir_all(done_dir.join("gemini_captures")).unwrap();
    std::fs::create_dir_all(&active_dir).unwrap();

    let frame = done_dir.join("gemini_captures/hs001.jpg");
    std::fs::write(&frame, vec![0xAAu8; 4096]).unwrap();
    std::fs::write(done_dir.join("checkpoint_transcript.json"), b"{}").unwrap();
    let plan = json!({
        "plan": {
            "article_title": "Talk",
            "subtitle": "Sub",
            "executive_summary": "Sum",
            "key_takeaways": ["A: B"],
            "chapters": [{
                "chapter_index": 1,
                "title": "Ch 1",
                "start_ms": 0,
                "end_ms": 60000,
                "brief": "",
                "summary_goal": "Goal",
                "key_terms": [],
                "selected_slides": [{
                    "frame_id": "hs001",
                    "timestamp_ms": 1000,
                    "role": "slide",
                    "draft_caption": "Slide"
                }]
            }]
        },
        "frames": [{
            "frame_id": "hs001",
            "timestamp_ms": 1000,
            "image_path": frame.to_string_lossy(),
            "thumb_path": null,
            "dhash": 0,
            "sharpness": 10.0
        }]
    });
    std::fs::write(
        done_dir.join("checkpoint_plan.json"),
        serde_json::to_vec(&plan).unwrap(),
    )
    .unwrap();
    std::fs::write(active_dir.join("video.mp4"), vec![0xBBu8; 8192]).unwrap();

    let now = eddy_model::now_ms();
    for (id, status) in [(done_id, "succeeded"), (active_id, "running")] {
        engine
            .inner
            .store
            .upsert_video_job(&eddy_store::VideoJobRecord {
                id: id.into(),
                source: "https://www.youtube.com/watch?v=test".into(),
                title: id.into(),
                pipeline: "gemini_two_stage".into(),
                transcript_policy: "prefer_any_subtitles".into(),
                target_language: "English".into(),
                phase: "completed".into(),
                status: status.into(),
                completed_chapters: 1,
                total_chapters: 1,
                detail: "Imported 2 chapters".into(),
                error: None,
                result_series_id: Some("ser-1".into()),
                result_item_id: Some("item-1".into()),
                created_at: now,
                updated_at: now,
            })
            .unwrap();
    }

    let jobs = engine.video_jobs().await.unwrap();
    let done_job = jobs.iter().find(|j| j.id == done_id).unwrap();
    let active_job = jobs.iter().find(|j| j.id == active_id).unwrap();
    assert!(done_job.can_rewrite_chapters);
    assert!(done_job.can_replan_visuals);
    assert!(done_job.cache_bytes >= 4096);
    assert!(!active_job.can_rewrite_chapters);
    assert!(!active_job.can_replan_visuals);

    // Cache usage counts inactive job only, not the running job.
    let usage = engine.video_cache_usage().unwrap();
    assert_eq!(usage, done_job.cache_bytes);

    // Clearing cache removes done_dir while leaving running job dir and DB row intact.
    let freed = engine.clear_video_cache().unwrap();
    assert_eq!(freed, usage);
    assert!(!done_dir.exists());
    assert!(active_dir.join("video.mp4").is_file());
    assert_eq!(engine.video_cache_usage().unwrap(), 0);

    let after = engine.video_jobs().await.unwrap();
    let done_after = after.iter().find(|j| j.id == done_id).unwrap();
    assert!(!done_after.can_rewrite_chapters);
    assert!(!done_after.can_replan_visuals);
    assert_eq!(done_after.cache_bytes, 0);
    assert_eq!(done_after.result_item_id.as_deref(), Some("item-1"));
}

#[tokio::test]
async fn inline_svg_data_uri_image_decodes_without_network() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let svg = r#"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80"><path d="M0 0 L10 10"/></svg>"#;
    let encoded =
        base64::Engine::encode(&base64::engine::general_purpose::STANDARD, svg.as_bytes());
    let uri = format!("data:image/svg+xml;base64,{encoded}");
    let (bytes, mime) = engine.image(&uri, None).await.unwrap();
    assert_eq!(mime, "image/svg+xml");
    assert_eq!(bytes, svg.as_bytes());
}

/// Import the actual feed bodies before enabling a source rule, so only the
/// test starts the page fetch. Returns the posts linking to /2 and /1.
async fn posts_for_full_text_rule(
    engine: &Engine,
    pages: &MockServer,
    body: &str,
    mode: eddy_model::FullTextMode,
) -> (eddy_model::Item, eddy_model::Item) {
    use eddy_model::{FullTextMode, FullTextRule, FullTextScope};
    let server = mock_freshrss_linking(&pages.uri()).await;
    let post = |n, title, read| {
        let mut item = item_at(&pages.uri(), n, title, read);
        item["summary"]["content"] = json!(body);
        item
    };
    Mock::given(method("GET"))
        .and(path_regex(
            "^/api/greader.php/reader/api/0/stream/contents/.*",
        ))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "items": [post(1, "Old post", true), post(2, "New post", false)]
        })))
        .with_priority(1)
        .mount(&server)
        .await;
    engine
        .set_full_text_rules(vec![FullTextRule {
            scope: FullTextScope::All,
            mode: FullTextMode::Never,
        }])
        .unwrap();
    engine
        .configure_freshrss(&server.uri(), "me", "secret")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let items = engine.items(&ItemQuery::default()).unwrap();
    let find = |title: &str| {
        items
            .iter()
            .find(|r| r.item.title == title)
            .unwrap()
            .item
            .clone()
    };
    let new = find("New post");
    engine
        .set_source_full_text_rule(new.source_id.as_deref().unwrap(), Some(mode))
        .unwrap();
    (new, find("Old post"))
}

#[tokio::test]
async fn always_full_text_fetches_even_when_not_truncated_and_after_earlier_skip() {
    use eddy_model::{ContentOrigin, FullTextMode as M};
    let pages = MockServer::start().await;
    // Page is only slightly longer than the feed excerpt (fails `is_truncated`
    // under Auto, but must succeed under Always).
    let similar_page = format!(
        "<html><head><title>New post</title></head><body><article><h1>New post</h1><p>{}</p></article></body></html>",
        "Body of New post with clear details. ".repeat(18)
    );
    // Short page (< feed_len / 2): must be rejected without leaving an
    // Extracted content_version behind.
    let too_short_page = "<html><body><article><p>Oops</p></article></body></html>";
    Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(similar_page),
        )
        .mount(&pages)
        .await;
    Mock::given(method("GET"))
        .and(path("/1"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(too_short_page),
        )
        .mount(&pages)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let feed_html = format!(
        "<p>{} Read more</p>",
        "Body of New post with details. ".repeat(18)
    );
    let (new_item, old_item) = posts_for_full_text_rule(&engine, &pages, &feed_html, M::Auto).await;

    // The trailing marker prompts a real fetch under Auto, but the original
    // page doesn't add enough text to replace the feed's ~600 characters.
    assert!(engine.full_text_on_open(&new_item.id).unwrap());
    let skipped = engine.apply_rules(&new_item.id).await.unwrap();
    assert!(skipped.document.is_none() && skipped.full_text_error.is_some());
    assert_eq!(pages.received_requests().await.unwrap().len(), 1);

    // Always accepts the same page.
    engine
        .set_source_full_text_rule(new_item.source_id.as_deref().unwrap(), Some(M::Always))
        .unwrap();
    assert!(engine.full_text_on_open(&new_item.id).unwrap());
    let applied = engine.apply_rules(&new_item.id).await.unwrap();
    let full = applied
        .document
        .expect("Always rule should fetch full text");
    assert_eq!(full.version.origin, ContentOrigin::Extracted);
    assert_eq!(pages.received_requests().await.unwrap().len(), 2);

    // A rejected `< feed_len / 2` extraction must not persist a stray Extracted
    // content_version row.
    let rejected = engine.apply_rules(&old_item.id).await.unwrap();
    assert!(rejected.document.is_none());
    assert!(rejected.full_text_error.is_some());
    assert!(
        !engine
            .inner
            .store
            .content_versions(&old_item.id)
            .unwrap()
            .iter()
            .any(|v| v.origin == ContentOrigin::Extracted)
    );
}

#[tokio::test]
async fn opening_joins_the_background_fetch_and_matches_translation_on_the_full_text() {
    use eddy_model::{ContentOrigin, FullTextMode};
    use std::time::Duration;

    let pages = MockServer::start().await;
    let fetch = Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(article_html("Full 2", 30))
                .set_delay(Duration::from_millis(200)),
        )
        .expect(1)
        .mount_as_scoped(&pages)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let (post, _) = posts_for_full_text_rule(&engine, &pages, "", FullTextMode::Always).await;
    assert_eq!(post.text_len, 0);
    let llm = mock_llm().await;
    configure_ai(
        &engine,
        &llm,
        vec![AutoRule {
            scope: RuleScope::Source {
                id: post.source_id.unwrap(),
            },
            action: AutoAction::Translate,
            min_chars: 1000,
            only_foreign: true,
        }],
    );
    assert!(!engine.inner.auto_ai_on_open(&post.id).1);
    let ids = std::slice::from_ref(&post.id);
    assert_eq!(engine.inner.auto_full_text(ids), ids);
    tokio::time::timeout(Duration::from_secs(5), fetch.wait_until_satisfied())
        .await
        .expect("background page request");
    assert!(engine.full_text_on_open(&post.id).unwrap());
    let applied = engine.apply_rules(&post.id).await.unwrap();
    let full = applied.document.unwrap();
    assert_eq!(full.version.origin, ContentOrigin::Extracted);
    assert!(full.document.text_len() >= 1000);
    assert!(applied.translate);
    assert!(!engine.full_text_on_open(&post.id).unwrap());

    // A second reader loaded the same empty feed before the fetch, but
    // applies its rules only after the full text became current.
    let late = engine
        .apply_reader_rules(&post.id, post.current_version)
        .await
        .unwrap();
    assert_eq!(late.document.unwrap().version.hash, full.version.hash);
    assert!(late.translate);
}

#[tokio::test]
async fn changing_to_never_during_a_download_keeps_the_feed_version() {
    use eddy_model::FullTextMode;
    use std::time::Duration;
    let pages = MockServer::start().await;
    let fetch = Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(article_html("Full 2", 30))
                .set_delay(Duration::from_millis(200)),
        )
        .expect(1)
        .mount_as_scoped(&pages)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let (post, _) =
        posts_for_full_text_rule(&engine, &pages, "<p>Excerpt</p>", FullTextMode::Always).await;
    let change_rule = async {
        tokio::time::timeout(Duration::from_secs(5), fetch.wait_until_satisfied())
            .await
            .expect("page request");
        engine
            .set_source_full_text_rule(
                post.source_id.as_deref().unwrap(),
                Some(FullTextMode::Never),
            )
            .unwrap();
    };
    let (applied, ()) = tokio::join!(engine.apply_rules(&post.id), change_rule);
    let applied = applied.unwrap();
    assert!(applied.document.is_none() && applied.full_text_error.is_none());
    assert_eq!(
        engine
            .inner
            .store
            .item(&post.id)
            .unwrap()
            .unwrap()
            .item
            .current_version,
        post.current_version
    );
}

#[tokio::test]
async fn always_full_text_retries_a_failed_open_in_the_same_session() {
    use eddy_model::{ContentOrigin, FullTextMode};
    let pages = MockServer::start().await;
    Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&pages)
        .await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let (post, _) = posts_for_full_text_rule(&engine, &pages, "", FullTextMode::Always).await;
    let failed = engine.apply_rules(&post.id).await.unwrap();
    assert!(failed.document.is_none() && failed.full_text_error.is_some());
    pages.reset().await;
    Mock::given(method("GET"))
        .and(path("/2"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(article_html("Full 2", 30)),
        )
        .mount(&pages)
        .await;

    assert!(engine.full_text_on_open(&post.id).unwrap());
    let retried = engine.apply_rules(&post.id).await.unwrap();
    assert_eq!(retried.full_text_error, None);
    assert_eq!(
        retried.document.unwrap().version.origin,
        ContentOrigin::Extracted
    );
    assert!(!engine.full_text_on_open(&post.id).unwrap());
}

#[tokio::test]
async fn always_recovers_a_link_only_feed_from_cache_then_refetches_after_eviction() {
    use eddy_model::{ContentOrigin, FullTextMode};
    let pages = mock_pages().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let (post, _) = posts_for_full_text_rule(&engine, &pages, "", FullTextMode::Always).await;
    let id = &post.id;
    let full = engine.set_full_text(id, true).await.unwrap();
    assert!(!engine.has_feed_content(id).unwrap());
    assert_eq!(
        engine
            .inner
            .current_document(id)
            .unwrap()
            .unwrap()
            .version
            .hash,
        full.version.hash
    );
    let empty = engine.set_full_text(id, false).await.unwrap();
    assert!(empty.document.blocks.is_empty());
    assert!(engine.full_text_on_open(id).unwrap());
    let restored = engine.apply_rules(id).await.unwrap().document.unwrap();
    assert_eq!(restored.version.hash, full.version.hash);
    assert_eq!(pages.received_requests().await.unwrap().len(), 1);
    assert!(!engine.full_text_on_open(id).unwrap());

    // A read item may retain the version metadata after losing both blobs.
    engine.mark_read(std::slice::from_ref(id)).unwrap();
    engine.inner.store.evict(0).unwrap();
    assert!(engine.inner.current_document(id).unwrap().is_none());
    assert!(engine.full_text_on_open(id).unwrap());
    let fetched = engine
        .apply_reader_rules(id, None)
        .await
        .unwrap()
        .document
        .unwrap();
    assert_eq!(fetched.version.origin, ContentOrigin::Extracted);
    assert_eq!(pages.received_requests().await.unwrap().len(), 2);
    assert!(engine.inner.current_document(id).unwrap().is_some());
}

#[tokio::test]
async fn cached_translation_removes_source_echoes_offline_and_on_resume() {
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    let row = engine
        .save_text(
            Some("Travel"),
            "The train is late.",
            TextFormat::Markdown,
            None,
        )
        .await
        .unwrap();
    let id = &row.item.id;
    let plan = engine.ai_plan(id, false).unwrap();
    let doc = engine.document(id).await.unwrap().unwrap().document;
    let block = &doc.blocks[0].id;
    let payload = json!({
        "title": "出行\nTravel",
        (block): "Original: The train is late.\nTranslation: 列车晚点了。"
    })
    .to_string();
    let partial = format!("{}.partial", plan.key);
    engine
        .inner
        .store
        .put_ai_artifact(
            &partial,
            id,
            "translation_partial",
            &plan.hash,
            Some(&plan.language),
            Some("test-model"),
            &payload,
            false,
        )
        .unwrap();

    let cached = engine.cached_translation(id).unwrap().unwrap();
    assert!(!cached.complete);
    assert_eq!(cached.segments["title"], "出行");
    assert_eq!(cached.segments[block], "列车晚点了。");
    assert_eq!(
        engine.inner.store.ai_artifact(&partial).unwrap().unwrap(),
        payload
    );
    let resumed = engine.translate(id, false, None).await.unwrap();
    assert!(resumed.complete);
    assert_eq!(resumed.segments, cached.segments);

    // An old complete result arriving through sync gets the same treatment.
    engine
        .inner
        .store
        .put_ai_artifact(
            &plan.key,
            id,
            "translation",
            &plan.hash,
            Some(&plan.language),
            Some("test-model"),
            &payload,
            false,
        )
        .unwrap();
    let complete = engine.translate(id, false, None).await.unwrap();
    assert!(complete.complete && complete.cached);
    assert_eq!(complete.segments, cached.segments);
    assert!(llm.received_requests().await.unwrap().is_empty());
}

#[tokio::test]
async fn force_translate_clears_cached_batches_and_retranslates() {
    let llm = mock_llm().await;
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    configure_ai(&engine, &llm, vec![]);
    let row = engine
        .save_text(
            Some("Physics"),
            "The parameter $\\alpha_g$ controls surface roughness.",
            TextFormat::Markdown,
            None,
        )
        .await
        .unwrap();

    let first = engine.translate(&row.item.id, false, None).await.unwrap();
    assert!(!first.cached);
    assert!(first.complete);
    let calls_after_first = llm.received_requests().await.unwrap().len();
    assert!(calls_after_first >= 1);

    let second = engine.translate(&row.item.id, false, None).await.unwrap();
    assert!(second.cached);
    assert_eq!(
        llm.received_requests().await.unwrap().len(),
        calls_after_first
    );

    let retried = engine.translate(&row.item.id, true, None).await.unwrap();
    assert!(!retried.cached);
    assert!(retried.complete);
    assert!(llm.received_requests().await.unwrap().len() > calls_after_first);
}

fn attach_mock_hub(engine: &Engine, server: &MockServer) {
    engine
        .inner
        .store
        .meta_set("server_url", &server.uri())
        .unwrap();
    assert!(engine.inner.platform.secret_set("server:token", "test"));
    assert!(engine.inner.restore_hub().unwrap());
}

#[tokio::test]
async fn sync_blocks_are_distinct_from_reachability_and_clear_after_sync() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let hub = MockServer::start().await;
    attach_mock_hub(&engine, &hub);
    for (status, error) in [
        (
            426,
            "Waiting for all paired devices to upgrade. Check Devices in the server admin page. Local changes are kept.",
        ),
        (426, "Update the client."),
        (401, "Unauthorized"),
        (503, "Server offline"),
    ] {
        hub.reset().await;
        Mock::given(path("/v1/info"))
            .respond_with(ResponseTemplate::new(status).set_body_json(json!({"error":error})))
            .mount(&hub)
            .await;
        assert!(engine.refresh().await.is_err());
        let state = engine.status().unwrap();
        assert_eq!(state.server_online, status != 503);
        match state.sync_block.unwrap() {
            SyncBlock::UpgradeRequired { message } => {
                assert_eq!(status, 426);
                assert_eq!(message, error);
            }
            SyncBlock::Revoked { .. } => assert_eq!(status, 401),
            SyncBlock::Offline { .. } => assert_eq!(status, 503),
        }
    }
    hub.reset().await;
    for (route, body) in [
        (
            "info",
            json!({"protocol":eddy_sync::PROTOCOL_VERSION,"server_id":"hub","cursor":0}),
        ),
        ("ops", json!({"ops":[],"cursor":0,"more":false,"applied":0})),
        ("refresh", json!({})),
        ("config", json!([])),
    ] {
        Mock::given(path(format!("/v1/{route}")))
            .respond_with(ResponseTemplate::new(200).set_body_json(body))
            .mount(&hub)
            .await;
    }
    engine.refresh().await.unwrap();
    let status = engine.status().unwrap();
    assert!(status.server_online && status.sync_block.is_none());
}

#[tokio::test]
async fn forced_translation_preserves_other_language() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let llm = mock_llm().await;
    configure_ai(&engine, &llm, vec![]);
    let id = engine
        .save_text(
            None,
            "A paragraph of text for both translations.",
            TextFormat::Markdown,
            None,
        )
        .await
        .unwrap()
        .item
        .id;
    let original = engine.ai_settings().unwrap();
    let first = engine.translate(&id, false, None).await.unwrap();
    let mut french = original.clone();
    french.target_language = "French".into();
    engine.set_ai_settings(french).unwrap();
    let second = engine.translate(&id, true, None).await.unwrap();
    assert_ne!(first.target_language, second.target_language);
    engine.set_ai_settings(original).unwrap();
    let cached = engine.cached_translation(&id).unwrap().unwrap();
    assert!(cached.complete);
    assert_eq!(cached.segments, first.segments);
}

async fn mock_reader_ai(
    hub: &MockServer,
    respond: impl Fn(eddy_sync::AiRequest) -> eddy_sync::AiReply + Send + Sync + 'static,
) {
    Mock::given(path("/v1/reader-ai"))
        .respond_with(move |req: &wiremock::Request| {
            ResponseTemplate::new(200)
                .set_body_json(respond(serde_json::from_slice(&req.body).unwrap()))
        })
        .mount(hub)
        .await;
}

#[tokio::test]
async fn remote_provider_changed_is_typed_even_with_a_localized_message() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let id = engine
        .save_text(None, "A paragraph of text.", TextFormat::Markdown, None)
        .await
        .unwrap()
        .item
        .id;
    let hub = MockServer::start().await;
    mock_reader_ai(&hub, |req| match req.action {
        eddy_sync::AiAction::Probe => eddy_sync::AiReply {
            ready: true,
            matched: true,
            ..Default::default()
        },
        _ => eddy_sync::AiReply {
            finished: true,
            provider_changed: true,
            error: Some("需要确认".into()),
            ..Default::default()
        },
    })
    .await;
    attach_mock_hub(&engine, &hub);
    assert!(matches!(engine.translate(&id,false,None).await,
        Err(EngineError::ProviderChanged { target_server: true, message }) if message == "需要确认"));
}

async fn model_calls(llm: &MockServer) -> usize {
    llm.received_requests()
        .await
        .unwrap()
        .iter()
        .filter(|r| r.url.path() == "/v1/chat/completions")
        .count()
}

async fn long_article(engine: &Engine, label: &str) -> String {
    let body = (0..32)
        .map(|n| format!("This is paragraph {n} of the article about {label}."))
        .collect::<Vec<_>>()
        .join("\n\n");
    engine
        .save_text(None, &body, TextFormat::Markdown, None)
        .await
        .unwrap()
        .item
        .id
}

fn automatic_ai() -> RunOptions {
    RunOptions {
        automatic: true,
        ..Default::default()
    }
}

fn reading_rules() -> Vec<AutoRule> {
    [AutoAction::Translate, AutoAction::Summarize]
        .into_iter()
        .map(|action| AutoRule {
            scope: RuleScope::All,
            action,
            min_chars: 0,
            only_foreign: false,
        })
        .collect()
}

#[tokio::test]
async fn execution_settings_migrate_locally_and_never_enter_shared_ops() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let store = &engine.inner.store;
    let legacy = json!({
        "translation_provider":{"base_url":"https://example.org/v1","model":"local","max_concurrency":3},
        "summary_provider":null, "translation_daily_limit":100, "summary_daily_limit":0
    });
    store
        .meta_set("ai.execution.v4", &legacy.to_string())
        .unwrap();
    let mut settings = engine.ai_settings().unwrap();
    assert!(settings.local_translation_enabled && !settings.local_summary_enabled);
    assert_eq!(
        (
            settings.translation_daily_limit,
            settings.summary_daily_limit
        ),
        (Some(100), Some(0))
    );
    settings.rules = reading_rules();
    engine.set_ai_settings(settings.clone()).unwrap();
    let op = store
        .unuploaded_ops(100)
        .unwrap()
        .into_iter()
        .find(|r| r.op.entity == eddy_model::Entity::Setting && r.op.entity_id == "ai")
        .unwrap()
        .op;
    let shared = op.value.as_object().unwrap();
    assert_eq!(shared["rules"], json!(settings.rules));
    for field in [
        "translation_provider",
        "summary_provider",
        "local_translation_enabled",
        "local_summary_enabled",
        "translation_daily_limit",
        "summary_daily_limit",
    ] {
        assert!(!shared.contains_key(field), "{field}");
    }
    let cursor = engine.server_cursor().unwrap();
    settings.local_translation_enabled = false;
    settings.translation_daily_limit = None;
    settings.summary_daily_limit = Some(12);
    engine.set_ai_settings(settings.clone()).unwrap();
    assert_eq!(engine.server_cursor().unwrap(), cursor);
    drop(engine);
    assert_eq!(open(dir.path()).ai_settings().unwrap(), settings);
}

#[tokio::test]
async fn local_switches_keep_credentials_and_only_block_the_selected_roles() {
    let dir = tempfile::tempdir().unwrap();
    let platform = Arc::new(MemoryPlatform::default());
    let engine = open_with(dir.path(), platform.clone());
    let id = long_article(&engine, "forests").await;
    let llm = mock_llm().await;
    configure_ai_with(&engine, &llm, reading_rules(), 2);
    let original = engine.ai_settings().unwrap();
    let mut disabled = original.clone();
    disabled.local_translation_enabled = false;
    engine.set_ai_settings(disabled.clone()).unwrap();
    assert_eq!(engine.reader_rules(&id).unwrap(), (false, true));
    assert!(!engine.ai_plan(&id, false).unwrap().ready);
    assert!(engine.ai_plan(&id, true).unwrap().ready);
    disabled.local_summary_enabled = false;
    engine.set_ai_settings(disabled.clone()).unwrap();
    drop(engine);

    let engine = open_with(dir.path(), platform);
    let snapshot = engine.ai_settings_snapshot().unwrap();
    assert_eq!(snapshot.settings, disabled);
    assert!(snapshot.has_translation_key && snapshot.has_summary_key);
    assert_eq!(engine.reader_rules(&id).unwrap(), (false, false));
    for error in [
        engine.translate(&id, false, None).await.unwrap_err(),
        engine
            .translate_text("live", vec![], None)
            .await
            .unwrap_err(),
    ] {
        assert!(
            matches!(error, EngineError::Invalid(m) if m.contains("Local translation provider is disabled"))
        );
    }
    for error in [
        engine.summarize(&id, false).await.unwrap_err(),
        engine
            .summarize_page("https://example.org", "<p>Text</p>")
            .await
            .unwrap_err(),
    ] {
        assert!(
            matches!(error, EngineError::Invalid(m) if m.contains("Local summary provider is disabled"))
        );
    }
    assert_eq!(model_calls(&llm).await, 0);
    for role in [AiRole::Translation, AiRole::Summary] {
        let result = engine
            .test_provider_connection(
                role,
                role.provider(&disabled).unwrap().clone(),
                None,
                "Chinese",
                false,
            )
            .await
            .unwrap();
        assert_eq!((result.passed, result.total), (2, 2));
    }
    assert_eq!(engine.ai_usage_today().unwrap(), 0);
    engine.set_ai_settings(original).unwrap();
    assert!(engine.translate(&id, false, None).await.unwrap().complete);
    assert_eq!(
        engine.summarize(&id, false).await.unwrap().summary.tldr,
        "一句话"
    );
}

#[tokio::test]
async fn disabled_local_providers_route_to_the_paired_server() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let id = long_article(&engine, "forests").await;
    let llm = mock_llm().await;
    configure_ai(&engine, &llm, reading_rules());
    let mut settings = engine.ai_settings().unwrap();
    settings.local_translation_enabled = false;
    settings.local_summary_enabled = false;
    engine.set_ai_settings(settings).unwrap();
    let hub = MockServer::start().await;
    mock_reader_ai(&hub, |req| eddy_sync::AiReply {
        matched: true,
        ready: true,
        complete: true,
        finished: true,
        provider: "remote".into(),
        summary: req.summary.then(|| json!({"tldr":"Remote","points":[]})),
        segments: [("p".into(), "Remote".into())].into(),
        ..Default::default()
    })
    .await;
    attach_mock_hub(&engine, &hub);
    assert_eq!(engine.reader_rules(&id).unwrap(), (true, true));
    assert_eq!(
        engine
            .translate_routed(&id, automatic_ai(), None)
            .await
            .unwrap()
            .segments["p"],
        "Remote"
    );
    assert_eq!(
        engine.summarize(&id, false).await.unwrap().summary.tldr,
        "Remote"
    );
    assert_eq!(model_calls(&llm).await, 0);
    assert_eq!(engine.ai_usage_today().unwrap(), 0);
}

#[tokio::test]
async fn disabling_or_changing_a_provider_stops_the_next_batch_before_charging() {
    for disable in [true, false] {
        let dir = tempfile::tempdir().unwrap();
        let engine = open(dir.path());
        let llm = mock_llm().await;
        configure_ai(&engine, &llm, vec![]);
        let id = long_article(&engine, "forests").await;
        let editor = engine.clone();
        let update: BatchCallback = Arc::new(move |_| {
            let mut settings = editor.ai_settings().unwrap();
            if disable {
                settings.local_translation_enabled = false;
            } else {
                settings.translation_provider.as_mut().unwrap().model = "new".into();
            }
            editor.set_ai_settings(settings).unwrap();
        });
        assert!(matches!(
            engine.translate(&id, false, Some(update)).await,
            Err(EngineError::Invalid(_))
        ));
        assert_eq!(model_calls(&llm).await, 1);
        assert_eq!(engine.ai_usage_today().unwrap(), 1);
        assert!(!engine.cached_translation(&id).unwrap().unwrap().complete);
    }
}

#[tokio::test]
async fn zero_pauses_only_automatic_work_and_unlimited_still_counts_usage() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let id = long_article(&engine, "forests").await;
    let next = long_article(&engine, "rivers").await;
    let llm = mock_llm().await;
    configure_ai(&engine, &llm, reading_rules());
    let unlimited = engine.ai_settings().unwrap();
    let mut paused = unlimited.clone();
    paused.translation_daily_limit = Some(0);
    paused.summary_daily_limit = Some(0);
    engine.set_ai_settings(paused).unwrap();
    assert_eq!(engine.inner.auto_ai_on_open(&id), (false, false));
    assert!(
        engine
            .translate_routed(&id, automatic_ai(), None)
            .await
            .is_err()
    );
    assert!(engine.summarize_routed(&id, automatic_ai()).await.is_err());
    assert_eq!(model_calls(&llm).await, 0);
    assert!(engine.translate(&id, false, None).await.unwrap().complete);
    engine.summarize(&id, false).await.unwrap();
    let before = engine.ai_usage_today().unwrap();
    engine.set_ai_settings(unlimited).unwrap();
    assert_eq!(engine.inner.auto_ai_on_open(&next), (true, true));
    assert!(
        engine
            .translate_routed(&next, automatic_ai(), None)
            .await
            .unwrap()
            .complete
    );
    engine
        .summarize_routed(&next, automatic_ai())
        .await
        .unwrap();
    assert!(engine.ai_usage_today().unwrap() > before);
    assert_eq!(
        engine.ai_usage_today().unwrap() as usize,
        model_calls(&llm).await
    );
}

#[tokio::test]
async fn cancellation_during_probe_or_claim_stops_before_local_dispatch() {
    use eddy_sync::{AiAction::*, AiReply};
    for cancel_at in [Probe, Claim] {
        let dir = tempfile::tempdir().unwrap();
        let engine = open(dir.path());
        let llm = mock_llm().await;
        configure_ai(&engine, &llm, vec![]);
        let id = long_article(&engine, "forests").await;
        let hub = MockServer::start().await;
        let stopper = engine.clone();
        let actions = Arc::new(parking_lot::Mutex::new(Vec::new()));
        let log = actions.clone();
        let expected = if cancel_at == Claim {
            vec![Probe, Claim, Release]
        } else {
            vec![Probe]
        };
        mock_reader_ai(&hub, move |req| {
            if req.action == cancel_at {
                stopper.cancel_translation(&req.item_id);
            }
            if req.action == Release {
                assert_eq!(req.job, "local-claim");
                assert_eq!(req.revision, 0);
            }
            log.lock().push(req.action.clone());
            AiReply {
                matched: true,
                ready: req.action == Claim,
                job: "local-claim".into(),
                ..Default::default()
            }
        })
        .await;
        attach_mock_hub(&engine, &hub);
        let result = engine
            .translate_routed(&id, automatic_ai(), None)
            .await
            .unwrap();
        assert!(!result.complete && result.segments.is_empty());
        assert_eq!(model_calls(&llm).await, 0);
        assert_eq!(*actions.lock(), expected);
        assert_eq!(engine.ai_usage_today().unwrap(), 0);
    }
}

#[tokio::test]
async fn leaving_local_keeps_completed_batches_and_releases_claim() {
    use eddy_sync::{AiAction::*, AiReply};
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let llm = mock_llm().await;
    configure_ai(&engine, &llm, vec![]);
    let id = long_article(&engine, "forests").await;
    let hub = MockServer::start().await;
    let actions = Arc::new(parking_lot::Mutex::new(Vec::new()));
    let log = actions.clone();
    mock_reader_ai(&hub, move |req| {
        log.lock().push(req.action.clone());
        AiReply {
            matched: true,
            ready: true,
            limited: true,
            job: "lease".into(),
            ..Default::default()
        }
    })
    .await;
    attach_mock_hub(&engine, &hub);
    engine.set_server_first(AiRole::Translation, true).unwrap();
    let reader = engine.clone();
    let item = id.clone();
    let result = engine
        .translate_routed(
            &id,
            automatic_ai(),
            Some(Arc::new(move |_| reader.leave_translation(&item))),
        )
        .await
        .unwrap();
    assert!(!result.complete && !result.segments.is_empty());
    assert_eq!(
        engine.cached_translation(&id).unwrap().unwrap().segments,
        result.segments
    );
    assert_eq!(model_calls(&llm).await, 1);
    assert_eq!(*actions.lock(), vec![Probe, Claim, Release]);
    assert!(
        engine
            .translate_routed(
                &id,
                RunOptions {
                    server: Some(false),
                    ..Default::default()
                },
                None
            )
            .await
            .unwrap()
            .complete
    );
}

#[tokio::test]
async fn zero_local_budget_routes_to_server_and_leave_only_detaches() {
    use eddy_sync::{AiAction::*, AiReply};
    for leave in [true, false] {
        let dir = tempfile::tempdir().unwrap();
        let engine = open(dir.path());
        let llm = mock_llm().await;
        configure_ai(&engine, &llm, vec![]);
        let mut settings = engine.ai_settings().unwrap();
        settings.translation_daily_limit = Some(0);
        engine.set_ai_settings(settings).unwrap();
        let id = long_article(&engine, "forests").await;
        let hub = MockServer::start().await;
        let actions = Arc::new(parking_lot::Mutex::new(Vec::new()));
        let log = actions.clone();
        let reader = engine.clone();
        mock_reader_ai(&hub, move |req| {
            log.lock().push(req.action.clone());
            if req.action == Start {
                assert!(req.automatic);
                if leave {
                    reader.leave_translation(&req.item_id);
                } else {
                    reader.cancel_translation(&req.item_id);
                }
            }
            if req.action == Stop {
                assert_eq!(req.job, "server-job");
            }
            AiReply {
                matched: true,
                ready: true,
                job: "server-job".into(),
                finished: matches!(req.action, Stop | Poll),
                ..Default::default()
            }
        })
        .await;
        attach_mock_hub(&engine, &hub);
        assert!(
            !engine
                .translate_routed(&id, automatic_ai(), None)
                .await
                .unwrap()
                .complete
        );
        let expected = if leave {
            vec![Probe, Start]
        } else {
            vec![Probe, Start, Stop]
        };
        assert_eq!(*actions.lock(), expected);
        assert_eq!(model_calls(&llm).await, 0);
    }
}

#[tokio::test]
async fn automatic_quota_pauses_mid_article_and_manual_resume_works() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let llm = mock_llm().await;
    configure_ai_with(&engine, &llm, vec![], 3);
    let mut settings = engine.ai_settings().unwrap();
    settings.translation_daily_limit = Some(1);
    engine.set_ai_settings(settings).unwrap();
    let id = long_article(&engine, "forests").await;
    let partial = engine
        .translate_routed(&id, automatic_ai(), None)
        .await
        .unwrap();
    assert!(!partial.complete && !partial.segments.is_empty());
    assert_eq!(
        engine.cached_translation(&id).unwrap().unwrap().segments,
        partial.segments
    );
    assert_eq!(model_calls(&llm).await, 1);
    assert_eq!(engine.ai_role_usage_today(AiRole::Translation).unwrap(), 1);
    let full = engine.translate(&id, false, None).await.unwrap();
    assert!(full.complete && full.segments.len() > partial.segments.len());
    assert_eq!(model_calls(&llm).await, full.segments.len().div_ceil(8));
}

#[tokio::test]
async fn concurrent_automatic_articles_share_a_hard_per_role_limit() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let llm = mock_llm().await;
    configure_ai(&engine, &llm, vec![]);
    let mut settings = engine.ai_settings().unwrap();
    settings.translation_daily_limit = Some(2);
    settings.summary_daily_limit = Some(1);
    engine.set_ai_settings(settings).unwrap();
    let a = long_article(&engine, "forests").await;
    let b = long_article(&engine, "rivers").await;
    let opts = automatic_ai();
    let (one, two) = tokio::join!(
        engine.translate_routed(&a, opts, None),
        engine.translate_routed(&b, opts, None)
    );
    assert!(!one.unwrap().complete && !two.unwrap().complete);
    assert_eq!(model_calls(&llm).await, 2);
    let (one, two) = tokio::join!(
        engine.summarize_routed(&a, opts),
        engine.summarize_routed(&b, opts)
    );
    assert_ne!(one.is_ok(), two.is_ok());
    assert_eq!(model_calls(&llm).await, 3);
    assert_eq!(engine.ai_role_usage_today(AiRole::Summary).unwrap(), 1);
}

#[tokio::test]
async fn automatic_format_retry_cannot_bypass_limit() {
    let dir = tempfile::tempdir().unwrap();
    let engine = open(dir.path());
    let llm = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(
            ResponseTemplate::new(200).set_body_json(
                json!({"choices":[{"message":{"content":"malformed translation"}}]}),
            ),
        )
        .mount(&llm)
        .await;
    configure_ai(&engine, &llm, vec![]);
    let mut settings = engine.ai_settings().unwrap();
    settings.translation_daily_limit = Some(1);
    engine.set_ai_settings(settings).unwrap();
    let id = long_article(&engine, "forests").await;
    let partial = engine
        .translate_routed(&id, automatic_ai(), None)
        .await
        .unwrap();
    assert!(!partial.complete);
    assert_eq!(model_calls(&llm).await, 1);
}

#[tokio::test]
async fn switching_version_or_language_during_probe_invalidates_the_local_plan() {
    for change_version in [true, false] {
        let dir = tempfile::tempdir().unwrap();
        let engine = open(dir.path());
        let llm = mock_llm().await;
        configure_ai(&engine, &llm, vec![]);
        let id = long_article(&engine, "forests").await;
        let old = engine.ai_plan(&id, false).unwrap();
        let next = long_article(&engine, "rivers").await;
        let hash = engine.ai_plan(&next, false).unwrap().hash;
        let editor = engine.clone();
        let hub = MockServer::start().await;
        mock_reader_ai(&hub, move |req| {
            if change_version {
                editor
                    .inner
                    .store
                    .set_current_version(&req.item_id, &hash, "new version", 100, None)
                    .unwrap();
            } else {
                let mut settings = editor.ai_settings().unwrap();
                settings.target_language = "French".into();
                editor.set_ai_settings(settings).unwrap();
            }
            eddy_sync::AiReply::default()
        })
        .await;
        attach_mock_hub(&engine, &hub);
        assert!(matches!(
            engine
                .translate_routed(&id, RunOptions::default(), None)
                .await,
            Err(EngineError::Invalid(_))
        ));
        assert_ne!(engine.ai_plan(&id, false).unwrap().key, old.key);
        assert!(engine.inner.store.ai_artifact(&old.key).unwrap().is_none());
        assert_eq!(model_calls(&llm).await, 0);
    }
}
