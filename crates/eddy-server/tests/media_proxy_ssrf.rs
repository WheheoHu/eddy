//! Exercise the paired web routes, including favicon page and link traversal.
mod common;

use std::convert::Infallible;
use std::time::Duration;

use axum::body::{Body, Bytes};
use axum::routing::get;
use common::{TestServer, stateful_freshrss};
use eddy_model::{FullTextMode, Source, SourceKind, ids::sha256_hex};
use eddy_server::web::WEB_HEADER;
use futures::{StreamExt, stream};
use reqwest::{Client, Response, StatusCode};
use serde_json::json;
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

const PNG: &[u8] = include_bytes!("../assets/admin/icon-32.png");

async fn browser(server: &TestServer) -> Client {
    let client = Client::builder()
        .no_proxy()
        .cookie_store(true)
        .build()
        .unwrap();
    let response = client
        .post(format!("{}/api/pair", server.url))
        .header(WEB_HEADER, "5")
        .json(&json!({"code": server.code(), "device_name": "media test"}))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    client
}

async fn image(server: &TestServer, browser: &Client, url: &str) -> Response {
    browser
        .get(format!("{}/api/image", server.url))
        .query(&[("u", url)])
        .send()
        .await
        .unwrap()
}

async fn icon(server: &TestServer, browser: &Client, id: &str, site: &str) -> Response {
    server
        .state
        .store
        .upsert_source(&Source {
            id: id.into(),
            account_id: None,
            upstream_id: None,
            kind: SourceKind::Feed,
            title: id.into(),
            category: None,
            site_url: Some(site.into()),
            full_text: FullTextMode::Auto,
            truncated: false,
            gallery: false,
        })
        .unwrap();
    browser
        .get(format!("{}/api/feeds/{id}/icon", server.url))
        .send()
        .await
        .unwrap()
}

async fn serve(site: &MockServer, route: &str, response: ResponseTemplate) {
    Mock::given(method("GET"))
        .and(path(route))
        .respond_with(response)
        .mount(site)
        .await;
}

#[tokio::test]
async fn private_targets_are_blocked_even_for_the_configured_freshrss_host() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let client = browser(&server).await;
    let (fresh, _) = stateful_freshrss().await;
    server
        .state
        .engine
        .configure_freshrss(&fresh.uri(), "reader", "test")
        .await
        .unwrap();
    let start = fresh.received_requests().await.unwrap().len();
    assert!(start > 0);
    for (i, host) in [
        "127.0.0.1",
        "[::1]",
        "[::ffff:127.0.0.1]",
        "169.254.169.254",
        "[fe80::1]",
        "[fd00:ec2::254]",
        "10.0.0.1",
        "172.16.0.1",
        "192.168.1.1",
        "100.64.0.1",
        "localhost",
        "2130706433",
    ]
    .iter()
    .enumerate()
    {
        let url = format!("http://{host}/");
        assert_eq!(
            image(&server, &client, &url).await.status(),
            StatusCode::BAD_REQUEST,
            "{host}"
        );
        assert_eq!(
            icon(&server, &client, &format!("blocked-{i}"), &url)
                .await
                .status(),
            StatusCode::NOT_FOUND,
            "{host}"
        );
    }
    assert_eq!(
        image(&server, &client, &fresh.uri()).await.status(),
        StatusCode::BAD_REQUEST
    );
    assert_eq!(
        icon(&server, &client, "fresh", &fresh.uri()).await.status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(fresh.received_requests().await.unwrap().len(), start);
    server.stop().await;
}

#[tokio::test]
async fn only_the_exact_origin_is_allowed_on_each_hop_and_icon_candidate() {
    let allowed = MockServer::start().await;
    let blocked = MockServer::start().await;
    let dir = tempfile::tempdir().unwrap();
    let origins = format!(
        "{},http://169.254.169.254,http://[fd00:ec2::254],http://[fe80::1]",
        allowed.uri()
    );
    let server = TestServer::start_with_media_origins(dir.path(), &origins).await;
    let client = browser(&server).await;
    let dest = format!("{}/blocked", blocked.uri());
    serve(
        &allowed,
        "/img",
        ResponseTemplate::new(200)
            .set_body_bytes(PNG)
            .insert_header("content-type", "text/html"),
    )
    .await;
    serve(
        &allowed,
        "/relative",
        ResponseTemplate::new(301).insert_header("location", "/img"),
    )
    .await;
    serve(
        &allowed,
        "/redirect",
        ResponseTemplate::new(302).insert_header("location", dest.as_str()),
    )
    .await;
    serve(
        &allowed,
        "/loop",
        ResponseTemplate::new(307).insert_header("location", "/loop"),
    )
    .await;
    serve(
        &allowed,
        "/",
        ResponseTemplate::new(200).set_body_string(format!(
            r#"<link rel="icon" href="{dest}"><link rel="icon" href="/redirect">"#
        )),
    )
    .await;
    serve(
        &allowed,
        "/favicon.ico",
        ResponseTemplate::new(308).insert_header("location", dest.as_str()),
    )
    .await;

    let ok = image(&server, &client, &format!("{}/relative", allowed.uri())).await;
    assert_eq!(ok.status(), StatusCode::OK);
    assert_eq!(ok.headers()["content-type"], "image/png");
    assert_eq!(ok.bytes().await.unwrap().as_ref(), PNG);
    for url in [
        dest,
        format!("{}/redirect", allowed.uri()),
        format!("{}/loop", allowed.uri()),
        allowed.uri().replace("127.0.0.1", "localhost"),
        allowed.uri().replace("http:", "https:"),
        "http://169.254.169.254/".into(),
        "http://[fd00:ec2::254]/".into(),
        "http://[fe80::1]/".into(),
    ] {
        assert_eq!(
            image(&server, &client, &url).await.status(),
            StatusCode::BAD_REQUEST,
            "{url}"
        );
    }
    assert_eq!(
        icon(&server, &client, "linked", &allowed.uri())
            .await
            .status(),
        StatusCode::NOT_FOUND
    );
    assert_eq!(
        icon(
            &server,
            &client,
            "redirect",
            &format!("{}/redirect", allowed.uri())
        )
        .await
        .status(),
        StatusCode::NOT_FOUND
    );
    let requests = allowed.received_requests().await.unwrap();
    assert_eq!(
        requests.iter().filter(|r| r.url.path() == "/loop").count(),
        6
    );
    assert!(
        requests
            .iter()
            .filter(|r| r.url.path() == "/redirect")
            .count()
            >= 3
    );
    assert!(blocked.received_requests().await.unwrap().is_empty());
    server.stop().await;
}

fn check_headers(response: &Response) {
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(response.headers()["content-type"], "image/svg+xml");
    assert_eq!(response.headers()["x-content-type-options"], "nosniff");
    let csp = response.headers()["content-security-policy"]
        .to_str()
        .unwrap();
    assert!(csp.contains("sandbox") && csp.contains("default-src 'none'"));
}

#[tokio::test]
async fn sniff_and_sanitize_before_caching_or_serving() {
    let site = MockServer::start().await;
    let dir = tempfile::tempdir().unwrap();
    // Exercise actual name resolution and pinning, including any IPv6 answer.
    let origin = site.uri().replace("127.0.0.1", "localhost");
    let server = TestServer::start_with_media_origins(dir.path(), &origin).await;
    let client = browser(&server).await;
    for (path, body) in [
        ("/json", r#"{"result":1}"#),
        ("/html", "<html>error</html>"),
        ("/bad", "<svg><a></svg>"),
    ] {
        serve(
            &site,
            path,
            ResponseTemplate::new(200)
                .set_body_string(body)
                .insert_header("content-type", "image/gif"),
        )
        .await;
        let url = format!("{origin}{path}");
        assert_eq!(
            image(&server, &client, &url).await.status(),
            StatusCode::BAD_REQUEST
        );
        let key = format!("img{}", &sha256_hex(url.as_bytes())[..40]);
        assert!(!server.state.store.has_blob(&key).unwrap());
    }
    let svg = r#"<svg xmlns="http://www.w3.org/2000/svg" onload="run()"><script>run()</script><path d="M0 0"/></svg>"#;
    serve(
        &site,
        "/",
        ResponseTemplate::new(200).set_body_string(r#"<link rel="icon" href="/svg">"#),
    )
    .await;
    serve(
        &site,
        "/svg",
        ResponseTemplate::new(200).set_body_string(svg),
    )
    .await;
    let url = format!("{origin}/svg");
    let img_key = format!("img{}", &sha256_hex(url.as_bytes())[..40]);
    let ico_key = format!("ico{}", &sha256_hex(b"svg")[..40]);
    for _ in 0..2 {
        for (response, key) in [
            (image(&server, &client, &url).await, &img_key),
            (icon(&server, &client, "svg", &origin).await, &ico_key),
        ] {
            check_headers(&response);
            let body = response.text().await.unwrap();
            assert!(
                !body.contains("script") && !body.contains("onload") && !body.contains("run()")
            );
            assert!(body.contains("<path"));
            assert_eq!(
                server.state.store.get_blob(key).unwrap().unwrap(),
                body.as_bytes()
            );
        }
    }
    assert_eq!(
        site.received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|r| r.url.path() == "/svg")
            .count(),
        2
    );
    // Older caches could contain a non-image with a forged MIME type.
    server
        .state
        .store
        .put_blob_keyed(&img_key, b"{}", "image/png", false)
        .unwrap();
    assert_eq!(
        image(&server, &client, &url).await.status(),
        StatusCode::BAD_REQUEST
    );
    server.stop().await;
}

// The stream delivers one byte beyond its budget, then never sends EOF.
// Waiting for the full response or trusting image/gif would time out.
fn oversize(mebibytes: usize) -> Body {
    let chunk = Bytes::from(vec![b'x'; 64 * 1024]);
    let chunks = stream::iter((0..mebibytes * 16).map(move |_| Ok::<_, Infallible>(chunk.clone())))
        .chain(stream::iter([Ok(Bytes::from_static(b"x"))]))
        .chain(stream::pending());
    Body::from_stream(chunks)
}

#[tokio::test]
async fn chunked_downloads_stop_at_the_decoded_limit_without_eof() {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let origin = format!("http://{}", listener.local_addr().unwrap());
    let app = axum::Router::new()
        .route("/", get(|| async { oversize(1) }))
        .route("/favicon.ico", get(|| async { oversize(1) }))
        .route(
            "/img",
            get(|| async { ([("content-type", "image/gif")], oversize(25)) }),
        );
    let task = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_media_origins(dir.path(), &origin).await;
    let client = browser(&server).await;
    let timeout = Duration::from_secs(8);
    let img = format!("{origin}/img");
    let response = tokio::time::timeout(timeout, image(&server, &client, &img))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let response = tokio::time::timeout(timeout, icon(&server, &client, "large", &origin))
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::NOT_FOUND);
    server.stop().await;
    task.abort();
}
