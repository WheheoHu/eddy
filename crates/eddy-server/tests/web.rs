//! Built-in web reader client: pairing session, CSRF/lockout/revocation,
//! full reading & management RPC loop, bidirectional sync with a native Engine,
//! EPUB/PDF serving, and pure JS module checks.

mod common;

use std::io::Write;
use std::path::Path;
use std::process::Command;

use common::*;
use eddy_server::web::WEB_HEADER;
use reqwest::StatusCode;
use serde_json::{Value, json};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use wiremock::matchers::{method, path};
use wiremock::{Mock, MockServer, ResponseTemplate};

/// A browser paired with `/api/pair`: holds cookies and sends `x-eddy-web`.
struct WebBrowser {
    http: reqwest::Client,
    base: String,
    cookie_header: Option<String>,
}

impl WebBrowser {
    fn new(server: &TestServer) -> WebBrowser {
        WebBrowser {
            http: reqwest::Client::builder()
                .cookie_store(true)
                .build()
                .unwrap(),
            base: server.url.clone(),
            cookie_header: None,
        }
    }

    async fn pair(&mut self, code: &str, name: &str) -> reqwest::Response {
        let res = self
            .http
            .post(format!("{}/api/pair", self.base))
            .header(WEB_HEADER, "5")
            .json(&json!({ "code": code, "device_name": name }))
            .send()
            .await
            .unwrap();
        if let Some(sc) = res.headers().get(reqwest::header::SET_COOKIE) {
            let s = sc.to_str().unwrap();
            if let Some(pair) = s.split(';').next() {
                self.cookie_header = Some(pair.to_string());
            }
        }
        res
    }

    async fn get(&self, path: &str) -> reqwest::Response {
        self.http
            .get(format!("{}/api/{path}", self.base))
            .send()
            .await
            .unwrap()
    }

    async fn post(&self, path: &str, body: Value) -> reqwest::Response {
        self.http
            .post(format!("{}/api/{path}", self.base))
            .header(WEB_HEADER, "5")
            .json(&body)
            .send()
            .await
            .unwrap()
    }

    async fn post_json(&self, path: &str, body: Value) -> Value {
        let response = self.post(path, body).await;
        assert_eq!(response.status(), StatusCode::OK, "POST {path}");
        response.json().await.unwrap()
    }

    async fn rpc(&self, cmd: &str, args: Option<Value>) -> Value {
        let payload = match args {
            Some(a) => json!({ "cmd": cmd, "args": a }),
            None => json!({ "cmd": cmd }),
        };
        let res = self.post("rpc", payload).await;
        let status = res.status();
        let text = res.text().await.unwrap();
        assert_eq!(status, StatusCode::OK, "rpc {cmd} failed: {text}");
        serde_json::from_str(&text).unwrap()
    }
}

/// Opens a raw RFC 6455 WebSocket to `/api/ws` with cookie and optional Origin.
async fn connect_ws(
    addr: std::net::SocketAddr,
    cookie: &str,
    origin: Option<&str>,
) -> Result<tokio::net::TcpStream, String> {
    let mut stream = tokio::net::TcpStream::connect(addr).await.unwrap();
    let mut req = format!(
        "GET /api/ws HTTP/1.1\r\n\
         Host: {addr}\r\n\
         Upgrade: websocket\r\n\
         Connection: Upgrade\r\n\
         Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\
         Sec-WebSocket-Version: 13\r\n\
         Cookie: {cookie}\r\n"
    );
    if let Some(o) = origin {
        req.push_str(&format!("Origin: {o}\r\n"));
    }
    req.push_str("\r\n");
    stream.write_all(req.as_bytes()).await.unwrap();

    let mut buf = Vec::new();
    let mut b = [0u8; 1];
    while !buf.ends_with(b"\r\n\r\n") {
        let n = stream.read(&mut b).await.unwrap();
        if n == 0 {
            return Err("EOF during handshake".into());
        }
        buf.push(b[0]);
    }
    let header_str = String::from_utf8_lossy(&buf).to_string();
    if header_str.starts_with("HTTP/1.1 101") {
        Ok(stream)
    } else {
        Err(header_str)
    }
}

/// Reads the next text frame from an unmasked server->client WebSocket stream.
/// Returns `None` on close frame or EOF.
async fn read_ws_text(stream: &mut tokio::net::TcpStream) -> Option<String> {
    let mut hdr = [0u8; 2];
    if stream.read_exact(&mut hdr).await.is_err() {
        return None;
    }
    let opcode = hdr[0] & 0x0f;
    let mut len = (hdr[1] & 0x7f) as usize;
    if len == 126 {
        let mut ext = [0u8; 2];
        stream.read_exact(&mut ext).await.ok()?;
        len = u16::from_be_bytes(ext) as usize;
    } else if len == 127 {
        let mut ext = [0u8; 8];
        stream.read_exact(&mut ext).await.ok()?;
        len = u64::from_be_bytes(ext) as usize;
    }
    let mut payload = vec![0u8; len];
    if len > 0 {
        stream.read_exact(&mut payload).await.ok()?;
    }
    if opcode == 0x8 {
        return None;
    }
    if opcode == 0x1 {
        return String::from_utf8(payload).ok();
    }
    None
}

/// Two-chapter EPUB with an embedded PNG and a cross-chapter internal link.
fn two_chapter_epub() -> Vec<u8> {
    let files: [(&str, &[u8]); 6] = [
        (
            "META-INF/container.xml",
            br#"<container><rootfiles><rootfile full-path="content.opf"/></rootfiles></container>"#,
        ),
        (
            "content.opf",
            br#"<package><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>Web Test Book</dc:title><dc:creator>Eddy Author</dc:creator></metadata>
<manifest>
  <item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>
  <item id="c2" href="c2.xhtml" media-type="application/xhtml+xml"/>
  <item id="img" href="fig.png" media-type="image/png"/>
</manifest>
<spine><itemref idref="c1"/><itemref idref="c2"/></spine></package>"#,
        ),
        (
            "c1.xhtml",
            br#"<html><body><h1>Chapter One</h1><p>Opening paragraph with a <a href="c2.xhtml">jump to chapter two</a>.</p><img src="fig.png" alt="Figure"/></body></html>"#,
        ),
        (
            "c2.xhtml",
            br#"<html><body><h1>Chapter Two</h1><p>Second chapter content.</p></body></html>"#,
        ),
        ("fig.png", b"\x89PNG\r\n\x1a\nfake-epub-png"),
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

#[test]
fn web_js_modules_pass() {
    let manifest_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
    let script = manifest_dir.join("tests/web_modules.test.mjs");
    let jsc =
        Path::new("/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc");
    let output = if jsc.exists() {
        Command::new(jsc)
            .arg("-m")
            .arg(&script)
            .output()
            .expect("failed to execute jsc")
    } else if let Ok(out) = Command::new("node").arg(&script).output() {
        out
    } else {
        eprintln!("skipping web_js_modules_pass: neither jsc nor node found");
        return;
    };
    assert!(
        output.status.success(),
        "JS module tests failed:\nstdout: {}\nstderr: {}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn web_shell_auth_csrf_lockout_and_revocation() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let mut browser = WebBrowser::new(&server);

    // 1. Shell & assets are public with strict security headers; API requires auth.
    let page = browser
        .http
        .get(format!("{}/", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(page.status(), StatusCode::OK);
    assert_eq!(page.headers()["x-content-type-options"], "nosniff");
    assert_eq!(page.headers()["x-frame-options"], "SAMEORIGIN");
    let csp = page.headers()["content-security-policy"].to_str().unwrap();
    assert!(csp.contains("script-src 'self'"));
    assert!(csp.contains("style-src 'self'"));
    assert!(csp.contains("font-src 'self'"));
    assert!(csp.contains("manifest-src 'self'"));
    assert!(csp.contains("worker-src 'self'"));
    assert!(!csp.contains("unsafe-inline"));
    let version = page.headers()["x-eddy-shell"].to_str().unwrap().to_owned();
    assert!(!version.is_empty());
    let html = page.text().await.unwrap();
    assert!(!html.contains("__EDDY_SW_VERSION__"));
    for path in ["app.mjs", "web.css"] {
        assert!(html.contains(&format!("/assets/{version}/{path}")));
    }
    assert!(html.contains("Pair This Browser"));
    let filters: Vec<_> = html
        .split(r#"data-filter=""#)
        .skip(1)
        .map(|segment| segment.split('"').next().unwrap())
        .collect();
    assert_eq!(filters, ["starred", "unread", "reading", "all"]);
    assert_eq!(html.matches(r#"data-appearance="comfort""#).count(), 2);
    for id in [
        "lightbox",
        "lightbox-img",
        "lightbox-count",
        "lightbox-caption",
        "lightbox-prev",
        "lightbox-next",
        "lightbox-minus",
        "lightbox-reset",
        "lightbox-plus",
        "lightbox-close",
        "more-back-local",
    ] {
        assert!(html.contains(&format!(r#"id="{id}""#)), "missing {id}");
    }
    let css = browser
        .http
        .get(format!("{}/assets/{version}/web.css", server.url))
        .send()
        .await
        .unwrap()
        .text()
        .await
        .unwrap();
    assert_eq!(
        css.matches(r#"#reader-pane[data-appearance="comfort"]"#)
            .count(),
        2
    );
    assert!(css.contains("--page: #EFF0D6") && css.contains("--page: #C8C9AE"));
    assert!(css.contains("background: var(--mark-bg)"));
    assert!(css.contains("#lightbox-stage") && css.contains("touch-action: none"));
    assert!(html.contains(r#"<link rel="manifest" href="/manifest.webmanifest">"#));
    assert!(html.contains(r#"name="theme-color""#));
    assert!(
        !html.contains("style="),
        "index.html must not contain inline style attributes"
    );

    // PWA manifest & icons are public and installable.
    let manifest_res = browser
        .http
        .get(format!("{}/manifest.webmanifest", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(manifest_res.status(), StatusCode::OK);
    assert!(
        manifest_res.headers()["content-type"]
            .to_str()
            .unwrap()
            .contains("application/manifest+json")
    );
    let manifest: Value = manifest_res.json().await.unwrap();
    assert_eq!(manifest["name"], "Eddy");
    assert_eq!(manifest["start_url"], "/");
    assert_eq!(manifest["scope"], "/");
    assert_eq!(manifest["display"], "standalone");
    let icons = manifest["icons"].as_array().unwrap();
    assert!(
        icons
            .iter()
            .any(|i| i["sizes"] == "192x192" && i["purpose"] == "any")
    );
    assert!(
        icons
            .iter()
            .any(|i| i["sizes"] == "512x512" && i["purpose"] == "any")
    );
    assert!(
        icons
            .iter()
            .any(|i| i["sizes"] == "512x512" && i["purpose"] == "maskable")
    );
    for icon in icons {
        let src = icon["src"].as_str().unwrap();
        let icon_res = browser
            .http
            .get(format!("{}{src}", server.url))
            .send()
            .await
            .unwrap();
        assert_eq!(icon_res.status(), StatusCode::OK, "icon {src} missing");
        assert_eq!(icon_res.headers()["content-type"], "image/png");
        let bytes = icon_res.bytes().await.unwrap();
        assert!(
            bytes.starts_with(b"\x89PNG\r\n\x1a\n"),
            "icon {src} not PNG"
        );
    }

    // Apple touch icon is also served.
    let touch_icon = browser
        .http
        .get(format!("{}/assets/icon-180.png", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(touch_icon.status(), StatusCode::OK);
    assert_eq!(touch_icon.headers()["content-type"], "image/png");

    // Service worker is served at root scope with injected version hash.
    let sw_res = browser
        .http
        .get(format!("{}/sw.js", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(sw_res.status(), StatusCode::OK);
    assert!(
        sw_res.headers()["content-type"]
            .to_str()
            .unwrap()
            .contains("javascript")
    );
    assert_eq!(sw_res.headers()["service-worker-allowed"], "/");
    assert_eq!(sw_res.headers()["cache-control"], "no-cache");
    let sw_body = sw_res.text().await.unwrap();
    assert!(!sw_body.contains("__EDDY_SW_VERSION__"));
    assert!(sw_body.contains("eddy-shell-"));
    assert!(sw_body.contains("eddy-media-v1"));

    assert!(sw_body.contains(&format!("/assets/{version}/web.css")));
    for path in ["v3/app.mjs", "app.mjs", "wrong/api.mjs"] {
        let response = browser
            .http
            .get(format!("{}/assets/{path}", server.url))
            .send()
            .await
            .unwrap();
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
    }
    for asset_name in [
        "app.mjs",
        "format.mjs",
        "math.mjs",
        "doc-render.mjs",
        "api.mjs",
        "layout.mjs",
        "reading.mjs",
        "offline.mjs",
        "pwa.mjs",
    ] {
        assert!(sw_body.contains(&format!("/assets/{version}/{asset_name}")));
        let asset = browser
            .http
            .get(format!("{}/assets/{version}/{asset_name}", server.url))
            .send()
            .await
            .unwrap();
        assert_eq!(asset.status(), StatusCode::OK);
        assert!(
            asset.headers()["cache-control"]
                .to_str()
                .unwrap()
                .contains("immutable")
        );
        assert_eq!(asset.headers()["x-content-type-options"], "nosniff");
        assert!(
            asset.headers()["content-type"]
                .to_str()
                .unwrap()
                .contains("javascript")
        );
    }

    for subset in ["cjk", "ext"] {
        let font = browser
            .http
            .get(format!("{}/assets/wenkai-1.530-{subset}.woff2", server.url))
            .send()
            .await
            .unwrap();
        assert_eq!(font.headers()["content-type"], "font/woff2");
        assert!(
            font.headers()["cache-control"]
                .to_str()
                .unwrap()
                .contains("immutable")
        );
        assert!(font.bytes().await.unwrap().starts_with(b"wOF2"));
    }
    let license = browser
        .http
        .get(format!("{}/assets/wenkai-OFL.txt", server.url))
        .send()
        .await
        .unwrap()
        .text()
        .await
        .unwrap();
    assert!(license.contains("SIL OPEN FONT LICENSE"));

    assert_eq!(
        browser.get("session").await.status(),
        StatusCode::UNAUTHORIZED
    );

    // 2. Missing x-eddy-web CSRF header is rejected with 403.
    let no_hdr = browser
        .http
        .post(format!("{}/api/pair", server.url))
        .json(&json!({ "code": "WRONG" }))
        .send()
        .await
        .unwrap();
    assert_eq!(no_hdr.status(), StatusCode::FORBIDDEN);

    // 3. Five wrong pairing codes trigger exponential lockout (429 on 6th).
    for _ in 0..5 {
        let res = browser.pair("WRONG-CODE", "Web").await;
        assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    }
    let locked = browser.pair("WRONG-CODE", "Web").await;
    assert_eq!(locked.status(), StatusCode::TOO_MANY_REQUESTS);
    server.stop().await;

    // 4. Fresh server: pair cleanly, check cookie & device registration, test CSRF + WS + revocation.
    let dir2 = tempfile::tempdir().unwrap();
    let server2 = TestServer::start(dir2.path()).await;
    let mut browser2 = WebBrowser::new(&server2);
    let code = server2.code();
    // An older shell cannot spend a pairing code before refreshing.
    let old_pair = browser2
        .http
        .post(format!("{}/api/pair", server2.url))
        .header(WEB_HEADER, "4")
        .json(&json!({"code":code}))
        .send()
        .await
        .unwrap();
    assert_eq!(old_pair.status(), StatusCode::SERVICE_UNAVAILABLE);
    let paired = browser2.pair(&code, "Safari on Mac").await;
    assert_eq!(paired.status(), StatusCode::OK);
    let sc = paired.headers()[reqwest::header::SET_COOKIE]
        .to_str()
        .unwrap();
    assert!(sc.contains("eddy_web="));
    assert!(sc.contains("HttpOnly"));
    assert!(sc.contains("SameSite=Strict"));
    let session_body: Value = paired.json().await.unwrap();
    let device_id = session_body["device_id"].as_str().unwrap().to_string();
    assert_eq!(session_body["device_name"], "Safari on Mac");

    // Device appears in server's standard devices table.
    let devices = server2.state.store.devices().unwrap();
    assert!(
        devices
            .iter()
            .any(|d| d.id == device_id && d.name == "Safari on Mac")
    );

    // State-changing RPC without x-eddy-web fails with 403 even with valid cookie.
    let csrf_fail = browser2
        .http
        .post(format!("{}/api/rpc", server2.url))
        .json(&json!({ "cmd": "feeds.list" }))
        .send()
        .await
        .unwrap();
    assert_eq!(csrf_fail.status(), StatusCode::FORBIDDEN);

    // Cross-origin WebSocket upgrade is rejected with 403.
    let cookie = browser2.cookie_header.as_deref().unwrap();
    let cross_origin = connect_ws(server2.addr, cookie, Some("https://evil.example")).await;
    assert!(
        cross_origin
            .as_ref()
            .err()
            .is_some_and(|e| e.starts_with("HTTP/1.1 403")),
        "expected 403 for cross-origin ws, got: {cross_origin:?}"
    );

    // Same-origin WebSocket connects and emits initial cursor frame.
    let mut ws = connect_ws(
        server2.addr,
        cookie,
        Some(&format!("http://{}", server2.addr)),
    )
    .await
    .expect("same-origin ws should connect");
    let first = tokio::time::timeout(std::time::Duration::from_secs(2), read_ws_text(&mut ws))
        .await
        .unwrap()
        .expect("initial cursor frame");
    let first_json: Value = serde_json::from_str(&first).unwrap();
    assert!(first_json["cursor"].is_i64());

    // Revoking the device immediately disconnects its WS and invalidates its cookie.
    server2.state.revoke_device(&device_id).unwrap();
    let closed = tokio::time::timeout(std::time::Duration::from_secs(2), read_ws_text(&mut ws))
        .await
        .unwrap();
    assert!(closed.is_none(), "revoked web device socket must close");
    assert_eq!(
        browser2.get("session").await.status(),
        StatusCode::UNAUTHORIZED
    );

    // Pairing a second time and calling /api/logout revokes cleanly too.
    let code2 = server2.code();
    assert_eq!(
        browser2.pair(&code2, "Chrome").await.status(),
        StatusCode::OK
    );
    let out = browser2.post("logout", json!({})).await;
    assert_eq!(out.status(), StatusCode::NO_CONTENT);
    assert_eq!(
        browser2.get("session").await.status(),
        StatusCode::UNAUTHORIZED
    );

    server2.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn cli_revocation_closes_idle_websocket() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    for via_cli in [true, false] {
        let mut web = WebBrowser::new(&server);
        let session: Value = web
            .pair(&server.code(), "Browser")
            .await
            .json()
            .await
            .unwrap();
        let id = session["device_id"].as_str().unwrap();
        let mut socket = connect_ws(server.addr, web.cookie_header.as_deref().unwrap(), None)
            .await
            .unwrap();
        assert!(read_ws_text(&mut socket).await.is_some());
        if via_cli {
            assert!(
                Command::new(env!("CARGO_BIN_EXE_eddy-server"))
                    .env("EDDY_DATA_DIR", dir.path())
                    .args(["remove-device", id])
                    .status()
                    .unwrap()
                    .success()
            );
        } else {
            eddy_store::Store::open(dir.path())
                .unwrap()
                .remove_device(id)
                .unwrap();
        }
        let end =
            tokio::time::timeout(std::time::Duration::from_secs(2), read_ws_text(&mut socket))
                .await
                .unwrap();
        assert!(end.is_none());
        assert_eq!(web.get("session").await.status(), StatusCode::UNAUTHORIZED);
    }
    server.stop().await;
}

#[tokio::test]
async fn web_ai_settings_distinguish_omitted_limits_from_null_and_validate_rule_scopes() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let mut web = WebBrowser::new(&server);
    web.pair(&server.code(), "Browser").await;
    let initial: Value = web.get("ai/settings").await.json().await.unwrap();
    for field in ["translation_daily_limit", "summary_daily_limit"] {
        assert_eq!(initial["settings"].get(field), Some(&Value::Null));
    }
    assert_eq!(initial["translation_usage_today"], 0);
    assert_eq!(initial["summary_usage_today"], 0);
    let rules = json!([
        {"scope":{"type":"source","id":"feed/1"},"action":"translate","min_chars":90,"only_foreign":true},
        {"scope":{"type":"category","name":"Tech"},"action":"summarize","min_chars":1,"only_foreign":false},
        {"scope":{"type":"all"},"action":"tag","min_chars":0,"only_foreign":false}
    ]);
    let legacy = json!({"target_language":"French","summary_language":"English"});
    let mut draft = legacy.clone();
    draft["rules"] = rules.clone();
    draft["translation_daily_limit"] = json!(0);
    draft["summary_daily_limit"] = json!(42);
    let saved = web.post_json("ai/settings", draft.clone()).await;
    assert_eq!(saved["settings"]["rules"], rules);
    assert_eq!(saved["settings"]["translation_daily_limit"], 0);
    assert_eq!(saved["settings"]["summary_daily_limit"], 42);
    let unchanged = web.post_json("ai/settings", legacy.clone()).await;
    assert_eq!(unchanged, saved);
    let cursor = server.state.engine.server_cursor().unwrap();
    for scope in [
        json!({"type":"source","id":" "}),
        json!({"type":"category","name":""}),
    ] {
        let mut invalid = draft.clone();
        invalid["rules"][0]["scope"] = scope;
        invalid["translation_daily_limit"] = Value::Null;
        assert_eq!(
            web.post("ai/settings", invalid).await.status(),
            StatusCode::BAD_REQUEST
        );
    }
    for invalid in [json!(-1), json!(1.5), json!(4294967296_u64)] {
        let mut body = legacy.clone();
        body["summary_daily_limit"] = invalid;
        assert_eq!(
            web.post("ai/settings", body).await.status(),
            StatusCode::UNPROCESSABLE_ENTITY
        );
    }
    assert_eq!(
        web.get("ai/settings").await.json::<Value>().await.unwrap(),
        saved
    );
    draft["translation_daily_limit"] = Value::Null;
    draft["summary_daily_limit"] = json!(0);
    let updated = web.post_json("ai/settings", draft.clone()).await;
    assert_eq!(updated["settings"]["translation_daily_limit"], Value::Null);
    assert_eq!(updated["settings"]["summary_daily_limit"], 0);
    assert_eq!(
        web.get("ai/settings").await.json::<Value>().await.unwrap(),
        updated
    );
    assert_eq!(server.state.engine.server_cursor().unwrap(), cursor);
    draft["translation_daily_limit"] = json!(12);
    draft["summary_daily_limit"] = Value::Null;
    draft["rules"] = json!([]);
    web.post_json("ai/settings", draft).await;
    let final_settings = web.get("ai/settings").await.json::<Value>().await.unwrap();
    assert_eq!(final_settings["settings"]["translation_daily_limit"], 12);
    assert_eq!(
        final_settings["settings"]["summary_daily_limit"],
        Value::Null
    );
    assert_eq!(final_settings["settings"]["rules"], json!([]));
    assert!(server.state.engine.server_cursor().unwrap() > cursor);
    server.stop().await;
}

#[tokio::test]
async fn web_ai_keys_are_origin_bound_and_saved_together() {
    use eddy_core::{AiRole, Platform};
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let mut web = WebBrowser::new(&server);
    web.pair(&server.code(), "Browser").await;
    let other = MockServer::start().await;
    let mut draft = json!({
        "translation_provider":{"base_url":"https://example.org/v1","model":"mock","max_concurrency":2},
        "summary_provider":{"base_url":"https://example.org/v1","model":"mock","max_concurrency":5},
        "target_language":"English", "share_translation_key":false
    });
    let mut initial = draft.clone();
    initial["translation_key"] = json!("first");
    initial["summary_key"] = json!("second");
    web.post_json("ai/settings", initial).await;
    let keys = || {
        [AiRole::Translation, AiRole::Summary]
            .map(|role| server.state.secrets.secret_get(role.secret_key()).unwrap())
    };
    let previous = keys();
    assert!(previous[0] != previous[1]);
    draft["glossary"] = json!("custom spelling");
    let saved = web.post_json("ai/settings", draft.clone()).await;
    assert_eq!(saved["share_translation_key"], false);
    assert_eq!(saved["settings"]["summary_provider"]["max_concurrency"], 5);
    assert!(keys() == previous);
    let mut invalid = draft.clone();
    invalid["translation_key"] = json!("replacement");
    invalid["summary_key"] = json!("");
    invalid["summary_provider"]["base_url"] = json!("bad URL");
    assert_eq!(
        web.post("ai/settings", invalid).await.status(),
        StatusCode::BAD_REQUEST
    );
    assert!(keys() == previous);
    let mut provider = draft["summary_provider"].clone();
    provider["base_url"] = json!(other.uri());
    for (role, share) in [
        ("translation", false),
        ("summary", false),
        ("summary", true),
    ] {
        let test = json!({"role":role,"provider":provider,"language":"English","share_translation_key":share});
        assert_eq!(
            web.post("ai/test", test).await.status(),
            StatusCode::BAD_REQUEST
        );
    }
    assert!(other.received_requests().await.unwrap().is_empty());
    draft["share_translation_key"] = json!(true);
    draft["summary_provider"] = provider;
    assert_eq!(
        web.post("ai/settings", draft.clone()).await.status(),
        StatusCode::BAD_REQUEST
    );
    assert!(keys() == previous);
    draft["summary_provider"] = draft["translation_provider"].clone();
    let saved = web.post_json("ai/settings", draft.clone()).await;
    assert_eq!(saved["share_translation_key"], true);
    assert!(keys()[0] == keys()[1]);
    draft["summary_provider"]["html"] = json!("unexpected");
    assert_eq!(
        web.post("ai/settings", draft).await.status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    for cmd in [
        json!({"cmd":"hello"}),
        json!({"cmd":"status"}),
        json!({"cmd":"sync","args":{"history":true}}),
    ] {
        assert_eq!(web.post("rpc", cmd).await.status(), StatusCode::BAD_REQUEST);
    }
    server.stop().await;
}

#[tokio::test]
async fn chapters_require_a_protected_prepare_and_export_announces_partial_changes() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let engine = &server.state.engine;
    let site = MockServer::start().await;
    let mut web = WebBrowser::new(&server);
    web.pair(&server.code(), "Browser").await;
    let chapters = (1..=4)
        .map(|n| eddy_core::ChapterLink {
            url: format!("{}/chapter-{n}", site.uri()),
            title: format!("Chapter {n}"),
            level: 0,
        })
        .collect::<Vec<_>>();
    for chapter in 1..=3 {
        Mock::given(method("GET"))
            .and(path(format!("/chapter-{chapter}")))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("Content-Type", "text/html")
                    .set_body_string(format!(
                        "<article><h1>Chapter {chapter}</h1><p>{}</p></article>",
                        "The old man walked down to the river in the morning. ".repeat(20)
                    )),
            )
            .mount(&site)
            .await;
    }
    let series = engine
        .create_series("Novel", Some(&site.uri()), &chapters)
        .unwrap();
    let id = engine
        .series_info(&series)
        .unwrap()
        .unwrap()
        .next_item_id
        .unwrap();
    let reader = format!("reader/{id}");
    let prepare = format!("{reader}/prepare");
    let export = format!("export/{series}/epub");
    let before = engine.server_cursor().unwrap();
    let mut rx = server.state.changes.subscribe();
    let placeholder: Value = web.get(&reader).await.json().await.unwrap();
    assert_eq!(placeholder["needs_prepare"], true);
    assert!(placeholder["document"].is_null());
    assert_eq!(
        web.get(&export).await.status(),
        StatusCode::METHOD_NOT_ALLOWED
    );
    assert_eq!(
        web.post(&export, json!({"html":"unexpected"}))
            .await
            .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );
    for route in [&prepare, &export] {
        assert_eq!(
            web.http
                .post(format!("{}/api/{route}", server.url))
                .json(&json!({}))
                .send()
                .await
                .unwrap()
                .status(),
            StatusCode::FORBIDDEN
        );
        assert_eq!(
            web.http
                .post(format!("{}/api/{route}", server.url))
                .header(WEB_HEADER, "4")
                .json(&json!({}))
                .send()
                .await
                .unwrap()
                .status(),
            StatusCode::SERVICE_UNAVAILABLE
        );
    }
    assert!(site.received_requests().await.unwrap().is_empty());
    assert_eq!(engine.server_cursor().unwrap(), before);
    assert!(rx.try_recv().is_err());
    let ready = web.post_json(&prepare, json!({})).await;
    assert_eq!(ready["needs_prepare"], false);
    assert!(ready["document"].is_object());
    assert_eq!(ready["item"]["read"], false);
    assert!(rx.try_recv().unwrap() > before);
    web.post_json(&prepare, json!({})).await;
    assert_eq!(site.received_requests().await.unwrap().len(), 1);
    let second = ready["series"]["next_item_id"].as_str().unwrap();
    let before = engine.server_cursor().unwrap();
    let result = web
        .post(
            &format!("export/{second}/epub"),
            json!({"from_reader":true,"mode":"original","include_summary":false}),
        )
        .await;
    assert_eq!(result.status(), StatusCode::OK);
    assert!(rx.try_recv().unwrap() > before);
    // Chapter three succeeds, then four fails.
    let before = engine.server_cursor().unwrap();
    assert!(!web.post(&export, json!({})).await.status().is_success());
    assert!(rx.try_recv().unwrap() > before);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn web_full_text_rules_apply_to_reader_opens_only() {
    let (fresh, state) = stateful_freshrss().await;
    let site = MockServer::start().await;
    state.lock().unwrap().articles.extend([
        (
            2,
            (
                format!("{}/article", site.uri()),
                "<p>Feed excerpt.</p>".into(),
            ),
        ),
        (3, (format!("{}/link", site.uri()), String::new())),
    ]);
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let engine = &server.state.engine;
    engine
        .configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    engine.refresh().await.unwrap();
    let post = find(engine, "New post").item;
    let link = find(engine, "Unread elsewhere").item;
    let rule = format!("feeds/{}/full-text", post.source_id.unwrap());
    let reader = format!("reader/{}", post.id);
    let mut web = WebBrowser::new(&server);
    assert_eq!(
        web.post(&reader, json!({})).await.status(),
        StatusCode::UNAUTHORIZED
    );
    assert_eq!(
        web.pair(&server.code(), "Web Reader").await.status(),
        StatusCode::OK
    );
    let no_header = web
        .http
        .post(format!("{}/api/{reader}", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(no_header.status(), StatusCode::FORBIDDEN);

    let never = web.post_json(&rule, json!({ "mode": "never" })).await;
    assert_eq!(never["effective"], "never");
    let feed = web.post_json(&reader, json!({})).await;
    assert_eq!(feed["origin"], "feed");
    assert_eq!(feed["full_text_on_open"], false);
    assert_ne!(feed["full_text_failed"], true);

    // Changing the rule and prefetching a reader bundle must not fetch the page.
    let always = web.post_json(&rule, json!({ "mode": "always" })).await;
    assert_eq!(always["effective"], "always");
    let prefetched: Value = web.get(&reader).await.json().await.unwrap();
    assert_eq!(prefetched["document"], feed["document"]);
    assert_eq!(prefetched["full_text_on_open"], true);
    assert!(site.received_requests().await.unwrap().is_empty());

    // An outage keeps the excerpt readable and does not blacklist the item.
    Mock::given(method("GET"))
        .and(path("/article"))
        .respond_with(ResponseTemplate::new(503))
        .mount(&site)
        .await;
    let failed = web.post_json(&reader, json!({})).await;
    assert_eq!(failed["full_text_failed"], true);
    assert_eq!(failed["document"], feed["document"]);
    site.reset().await;

    let html = format!(
        "<html><body><article><p>{}</p></article></body></html>",
        "Full article with the complete discussion of light transport. ".repeat(20)
    );
    for url in ["/article", "/link"] {
        Mock::given(method("GET"))
            .and(path(url))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("content-type", "text/html")
                    .set_body_string(&html)
                    .set_delay(std::time::Duration::from_millis(100)),
            )
            .expect(1)
            .mount(&site)
            .await;
    }
    // Two tabs reopening the item share one extraction. Both bundles include
    // the new version and the change reaches the sync notification channel.
    let before = engine.server_cursor().unwrap();
    let mut changes = server.state.changes.subscribe();
    let explicit_open = format!("{reader}/open");
    let (a, b) = tokio::join!(
        web.post_json(&explicit_open, json!({})),
        web.post_json(&reader, json!({}))
    );
    for full in [a, b] {
        assert_eq!(full["origin"], "extracted");
        assert_eq!(full["full_text_on_open"], false);
        assert_ne!(full["content_hash"], feed["content_hash"]);
        assert_eq!(full["has_extracted_version"], true);
        assert_eq!(full["has_feed_version"], true);
        assert!(full["item"]["text_len"].as_u64().unwrap() > 1000);
        assert_ne!(full["full_text_failed"], true);
    }
    assert!(changes.try_recv().unwrap() > before);

    // A delayed position from the feed cannot finish the newly opened text.
    let latest: Value = web.get(&reader).await.json().await.unwrap();
    let stale = web.post_json(&format!("items/{}/progress",post.id),json!({
        "content_hash":feed["content_hash"], "block_id":latest["document"]["blocks"][0]["id"],
        "force":true,"at_end":true
    })).await;
    assert_eq!(stale["finished"], false);
    assert_eq!(stale["progress"], 0.0);

    // A deliberate switch back to a readable feed version sticks.
    let toggle = format!("items/{}/full-text", post.id);
    let original = web.post_json(&toggle, json!({ "on": false })).await;
    assert_eq!(original["document"], feed["document"]);
    let reopened = web.post_json(&reader, json!({})).await;
    assert_eq!(reopened["origin"], "feed");

    // Link-only subscriptions still go through the rule when opened.
    assert_eq!(link.text_len, 0);
    let opened = web
        .post_json(&format!("reader/{}", link.id), json!({}))
        .await;
    assert_eq!(opened["origin"], "extracted");
    assert!(
        opened["document"]["blocks"]
            .as_array()
            .is_some_and(|b| !b.is_empty())
    );
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn web_reader_and_native_client_sync_roundtrip() {
    let (fresh, fresh_state) = stateful_freshrss().await;
    let site = MockServer::start().await;
    fresh_state.lock().unwrap().articles.insert(
        2,
        (
            format!("{}/feed", site.uri()),
            (1..=10)
                .map(|i| format!("<p>This is paragraph {i} of the long morning news story.</p>"))
                .collect(),
        ),
    );
    let png_bytes = b"\x89PNG\r\n\x1a\nfake-web-image";
    Mock::given(method("GET"))
        .and(path("/pic.png"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "image/png")
                .set_body_bytes(png_bytes.as_slice()),
        )
        .mount(&site)
        .await;
    Mock::given(method("GET"))
        .and(path("/article"))
        .respond_with(
            ResponseTemplate::new(200)
                .insert_header("content-type", "text/html")
                .set_body_string(format!(
                    "<html><head><title>Deep Ray Essay</title></head><body><article>\
                     <h1>Deep Ray Essay</h1>\
                     <p>Opening paragraph explaining Monte Carlo path tracing estimators in detail.</p>\
                     <pre><code class=\"language-rust\">fn trace() {{ let x = 1; }}</code></pre>\
                     <p>Second paragraph with enough length for extraction and progress anchoring.</p>\
                     <img src=\"{}/pic.png\" alt=\"Diagram\"/>\
                     </article></body></html>",
                    site.uri()
                )),
        )
        .mount(&site)
        .await;

    let server_dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_media_origins(server_dir.path(), &site.uri()).await;

    // Pair native client Mac A with FreshRSS account handed over to server.
    let dir_a = tempfile::tempdir().unwrap();
    let mac_a = client(dir_a.path());
    mac_a
        .configure_freshrss(&fresh.uri(), "me", "pw")
        .await
        .unwrap();
    mac_a.refresh().await.unwrap();
    mac_a
        .connect_server(&server.url, &server.code(), "Mac A")
        .await
        .unwrap();
    server.state.refresh().await.unwrap();

    // Pair Web browser and connect live WebSocket.
    let mut web = WebBrowser::new(&server);
    assert_eq!(
        web.pair(&server.code(), "Web Reader").await.status(),
        StatusCode::OK
    );
    let mut ws = connect_ws(server.addr, web.cookie_header.as_deref().unwrap(), None)
        .await
        .unwrap();
    let _initial = read_ws_text(&mut ws).await.unwrap();

    // The old PWA preserves pending writes on 503. Never return a 401
    // that would wipe its local queue while the pairing is still valid.
    let old = web
        .http
        .post(format!("{}/api/rpc", server.url))
        .header(WEB_HEADER, "1")
        .json(&json!({"cmd":"feeds.list"}))
        .send()
        .await
        .unwrap();
    assert_eq!(old.status(), StatusCode::SERVICE_UNAVAILABLE);
    let message = old.json::<Value>().await.unwrap();
    let hint = message["error"].as_str().unwrap();
    assert!(hint.contains("Upgrade pending") && hint.contains("Refresh"));
    assert!(!hint.contains("paired devices"));

    // 1. Web lists feeds, folders, unread items, and opens a feed article.
    let feeds = web.rpc("feeds.list", None).await;
    assert_eq!(feeds["feeds"].as_array().unwrap().len(), 1);
    let folders = web.rpc("folders", None).await;
    assert_eq!(folders["folders"][0]["name"], "Tech");
    let unread = web
        .rpc(
            "items.list",
            Some(json!({ "scope": "all", "unread": true, "limit": 50, "offset": 0 })),
        )
        .await;
    let items = unread["items"].as_array().unwrap();
    assert_eq!(items.len(), 2);
    let new_post_id = items.iter().find(|i| i["title"] == "New post").unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();

    let bundle: Value = web
        .get(&format!("reader/{new_post_id}"))
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(bundle["item"]["title"], "New post");
    assert_eq!(bundle["item"]["reading_state"], "unread");
    assert_eq!(bundle["item"]["progress"], 0.0);
    assert!(!bundle["document"]["blocks"].as_array().unwrap().is_empty());

    web.rpc(
        "items.mark",
        Some(json!({"ids":[&new_post_id],"mark":"opened"})),
    )
    .await;
    let opened = server
        .state
        .engine
        .item(&new_post_id)
        .unwrap()
        .unwrap()
        .item;
    assert_eq!(opened.reading_state, eddy_model::ReadingState::Unread);
    let progress = web
        .post_json(
            &format!("items/{new_post_id}/progress"),
            json!({
                "block_id":bundle["document"]["blocks"][4]["id"],
                "content_hash":bundle["content_hash"], "client_timestamp":100,
                "force":true, "at_end":false
            }),
        )
        .await;
    assert_eq!(progress["reading_state"], "reading");
    assert_eq!(progress["read"], false);
    let filtered = web
        .rpc(
            "items.list",
            Some(json!({
                "scope":"all","reading_state":"reading","limit":50,"offset":0
            })),
        )
        .await;
    assert_eq!(filtered["total"], 1);
    assert_eq!(filtered["items"][0]["id"], new_post_id);
    assert_eq!(filtered["items"][0]["reading_state"], "reading");
    mac_a.refresh().await.unwrap();
    let continuing = mac_a
        .items(&eddy_core::ItemQuery {
            filter: eddy_core::ItemFilter::ContinueReading,
            ..Default::default()
        })
        .unwrap();
    assert!(
        continuing.iter().any(|r| r.item.id == new_post_id
            && r.item.reading_state == eddy_model::ReadingState::Reading)
    );

    for (mark, finished, progress) in [("read", true, 1.0), ("unread", false, 0.0)] {
        web.rpc(
            "items.mark",
            Some(json!({"ids":[&new_post_id], "mark":mark})),
        )
        .await;
        let list = web
            .rpc(
                "items.list",
                Some(json!({"scope":"all", "reading_state":mark, "limit":50, "offset":0})),
            )
            .await;
        let row = list["items"]
            .as_array()
            .unwrap()
            .iter()
            .find(|item| item["id"] == new_post_id)
            .unwrap();
        assert_eq!(row["reading_state"], mark);
        assert_eq!(row["read"], finished);
        assert_eq!(row["finished"], finished);
        assert_eq!(row["progress"], progress);
        let continuing = web
            .rpc(
                "items.list",
                Some(
                    json!({"scope":"continue", "reading_state":"reading", "limit":50, "offset":0}),
                ),
            )
            .await;
        assert_eq!(continuing["total"], 0);
    }
    let short = web
        .post_json(
            &format!("items/{new_post_id}/progress"),
            json!({"block_id":bundle["document"]["blocks"][0]["id"], "at_end":true, "force":true}),
        )
        .await;
    assert_eq!(short["reading_state"], "read");
    assert_eq!(short["progress"], 1.0);

    // 2. Web refuses server filesystem commands on /api/rpc.
    let bad_file = web
        .post(
            "rpc",
            json!({ "cmd": "add.file", "args": { "path": "/etc/passwd" } }),
        )
        .await;
    assert_eq!(bad_file.status(), StatusCode::BAD_REQUEST);
    let bad_export = web
        .post(
            "rpc",
            json!({ "cmd": "export.epub", "args": { "id": new_post_id, "path": "/tmp/out.epub" } }),
        )
        .await;
    assert_eq!(bad_export.status(), StatusCode::BAD_REQUEST);

    // 3. Web saves a URL, fetches its proxied image, tags & stars it, and records block progress.
    let saved = web
        .rpc(
            "add.url",
            Some(json!({ "url": format!("{}/article", site.uri()) })),
        )
        .await;
    let saved_id = saved["id"].as_str().unwrap().to_string();
    assert_eq!(saved["title"], "Deep Ray Essay");

    // WebSocket received a cursor broadcast from add.url.
    let bump = tokio::time::timeout(std::time::Duration::from_secs(2), read_ws_text(&mut ws))
        .await
        .unwrap()
        .expect("cursor broadcast after save");
    assert!(
        serde_json::from_str::<Value>(&bump).unwrap()["cursor"]
            .as_i64()
            .unwrap()
            > 0
    );

    // Proxied image carries sandbox CSP and exact bytes.
    let img_res = web
        .get(&format!(
            "image?u={}",
            url::form_urlencoded::byte_serialize(format!("{}/pic.png", site.uri()).as_bytes())
                .collect::<String>()
        ))
        .await;
    assert_eq!(img_res.status(), StatusCode::OK);
    assert!(
        img_res.headers()["content-security-policy"]
            .to_str()
            .unwrap()
            .contains("sandbox")
    );
    assert_eq!(img_res.bytes().await.unwrap().as_ref(), png_bytes);

    let saved_bundle: Value = web
        .get(&format!("reader/{saved_id}"))
        .await
        .json()
        .await
        .unwrap();
    let blocks = saved_bundle["document"]["blocks"].as_array().unwrap();
    let target_block = blocks
        .iter()
        .find(|b| b["kind"]["type"] == "paragraph")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();

    web.rpc(
        "items.mark",
        Some(json!({ "ids": [&saved_id], "mark": "star" })),
    )
    .await;
    web.rpc(
        "items.tag",
        Some(json!({ "id": &saved_id, "names": ["Rendering"], "on": true })),
    )
    .await;
    let cursor = server.state.engine.server_cursor().unwrap();
    let progress = format!("items/{saved_id}/progress");
    let stale = web
        .post_json(
            &progress,
            json!({
                "block_id":target_block, "content_hash":"old", "force":true, "at_end":true,
                "client_timestamp":100, "progression":1.0
            }),
        )
        .await;
    assert_eq!(stale["finished"], false);
    assert_eq!(stale["progress"], 0.0);
    assert_eq!(server.state.engine.server_cursor().unwrap(), cursor);
    assert_eq!(
        web.post(&progress, json!({"block_id":target_block,"html":"text"}))
            .await
            .status(),
        StatusCode::UNPROCESSABLE_ENTITY
    );

    let prog_res = web
        .post(
            &format!("items/{saved_id}/progress"),
            json!({ "block_id": &target_block, "offset": 7, "at_end": false, "force": true }),
        )
        .await;
    assert_eq!(prog_res.status(), StatusCode::OK);

    // Search hits the saved article through server's Tantivy+Jieba index.
    let hits = web
        .rpc(
            "search",
            Some(json!({ "query": "Monte Carlo", "limit": 20, "local": false })),
        )
        .await;
    assert!(
        hits["hits"]
            .as_array()
            .unwrap()
            .iter()
            .any(|h| h["item"]["id"] == saved_id)
    );

    // 4. Native client Mac A refreshes and receives Web's saved page, star, tag, and exact Locator!
    mac_a.refresh().await.unwrap();
    let synced_item = mac_a
        .item(&saved_id)
        .unwrap()
        .expect("saved page synced to Mac A");
    assert!(synced_item.item.starred);
    let mac_tags = mac_a.item_tags(&saved_id).unwrap();
    assert!(mac_tags.tags.iter().any(|t| t.name == "Rendering"));
    let resume = mac_a
        .resume_point(&saved_id)
        .unwrap()
        .expect("progress synced to Mac A");
    assert_eq!(resume.block_id.as_deref(), Some(target_block.as_str()));
    assert_eq!(resume.offset, 7);
    assert!(resume.from_other_device);

    // 5. Mac A imports a two-chapter EPUB and syncs to server -> Web reads book, TOC, epub:// link & image.
    let epub_path = dir_a.path().join("book.epub");
    std::fs::write(&epub_path, two_chapter_epub()).unwrap();
    let imported = mac_a.import_file(&epub_path).await.unwrap();
    mac_a.refresh().await.unwrap();

    let coll = web.rpc("collection", Some(json!({ "kind": "book" }))).await;
    let books = coll["entries"].as_array().unwrap();
    assert_eq!(books.len(), 1);
    assert_eq!(books[0]["title"], "Web Test Book");
    assert_eq!(books[0]["chapters"], 2);

    let ch1_bundle: Value = web
        .get(&format!("reader/{}", imported.item_id))
        .await
        .json()
        .await
        .unwrap();
    let series = &ch1_bundle["series"];
    assert_eq!(series["title"], "Web Test Book");
    assert_eq!(series["chapters"].as_array().unwrap().len(), 2);
    assert_eq!(series["chapters"][0]["reading_state"], "unread");
    let ch2_id = series["next_item_id"].as_str().unwrap().to_string();

    // Extract epub:// link and epub:// image from chapter 1 blocks.
    let ch1_blocks = ch1_bundle["document"]["blocks"].as_array().unwrap();
    let epub_link = ch1_blocks
        .iter()
        .filter_map(|b| b["kind"]["runs"].as_array())
        .flatten()
        .find_map(|r| r["link"].as_str())
        .expect("chapter 1 epub link");
    let link_res: Value = web
        .get(&format!(
            "link?u={}",
            url::form_urlencoded::byte_serialize(epub_link.as_bytes()).collect::<String>()
        ))
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(link_res["item_id"], ch2_id);

    let epub_img = ch1_blocks
        .iter()
        .find(|b| b["kind"]["type"] == "image")
        .unwrap()["kind"]["src"]
        .as_str()
        .unwrap();
    let epub_img_res = web
        .get(&format!(
            "image?u={}",
            url::form_urlencoded::byte_serialize(epub_img.as_bytes()).collect::<String>()
        ))
        .await;
    assert_eq!(epub_img_res.status(), StatusCode::OK);
    assert_eq!(
        epub_img_res.bytes().await.unwrap().as_ref(),
        b"\x89PNG\r\n\x1a\nfake-epub-png"
    );

    // 6. Verify /api/items/{id}/file refuses raw HTML (XSS protection) and serves PDFs inline.
    assert_eq!(
        web.get(&format!("items/{saved_id}/file")).await.status(),
        StatusCode::NOT_FOUND
    );
    let pdf_path = dir_a.path().join("paper.pdf");
    std::fs::write(&pdf_path, b"%PDF-1.4\n%fake-pdf-body\n%%EOF\n").unwrap();
    let pdf_imported = mac_a.import_file(&pdf_path).await.unwrap();
    mac_a.refresh().await.unwrap();
    let pdf_res = web
        .get(&format!("items/{}/file", pdf_imported.item_id))
        .await;
    assert_eq!(pdf_res.status(), StatusCode::OK);
    assert_eq!(pdf_res.headers()["content-type"], "application/pdf");
    assert_eq!(pdf_res.headers()["x-frame-options"], "SAMEORIGIN");
    assert!(pdf_res.bytes().await.unwrap().starts_with(b"%PDF-1.4"));
    let single_page = web
        .post_json(
            &format!("items/{}/progress", pdf_imported.item_id),
            json!({"page":0, "page_count":1, "force":true}),
        )
        .await;
    assert_eq!(single_page["reading_state"], "read");
    assert_eq!(single_page["progress"], 1.0);

    // 7. Verify session code_languages, code-language override, and streaming EPUB export.
    let session_view: Value = web.get("session").await.json().await.unwrap();
    let langs = session_view["code_languages"].as_array().unwrap();
    assert!(langs.iter().any(|l| l == "rust"));

    let note = web
        .rpc(
            "add.text",
            Some(json!({
                "title": "Code Sample Note",
                "body": "<pre><code>fn main() { println!(\"hi\"); }</code></pre>",
                "html": true,
                "url": null
            })),
        )
        .await;
    let note_id = note["id"].as_str().unwrap().to_string();
    let note_bundle: Value = web
        .get(&format!("reader/{note_id}"))
        .await
        .json()
        .await
        .unwrap();
    let code_block_id = note_bundle["document"]["blocks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|b| b["kind"]["type"] == "code")
        .unwrap()["id"]
        .as_str()
        .unwrap()
        .to_string();

    // CSRF header required for code-language POST.
    let no_hdr_code = web
        .http
        .post(format!("{}/api/items/{note_id}/code-language", web.base))
        .header(
            reqwest::header::COOKIE,
            web.cookie_header.as_deref().unwrap(),
        )
        .json(&json!({ "block_id": &code_block_id, "language": "rust" }))
        .send()
        .await
        .unwrap();
    assert_eq!(no_hdr_code.status(), StatusCode::FORBIDDEN);

    let rehighlighted: Value = web
        .post(
            &format!("items/{note_id}/code-language"),
            json!({ "block_id": &code_block_id, "language": "rust" }),
        )
        .await
        .json()
        .await
        .unwrap();
    let updated_code = rehighlighted["document"]["blocks"]
        .as_array()
        .unwrap()
        .iter()
        .find(|b| b["id"] == code_block_id)
        .unwrap();
    assert_eq!(updated_code["kind"]["language"], "rust");
    assert!(
        !updated_code["kind"]["highlights"]
            .as_array()
            .unwrap()
            .is_empty()
    );

    // Streaming EPUB export returns valid ZIP/EPUB bytes.
    let epub_res = web
        .post(&format!("export/{saved_id}/epub"), json!({}))
        .await;
    assert_eq!(epub_res.status(), StatusCode::OK);
    assert_eq!(epub_res.headers()["content-type"], "application/epub+zip");
    assert!(
        epub_res.headers()["content-disposition"]
            .to_str()
            .unwrap()
            .contains(".epub")
    );
    let epub_bytes = epub_res.bytes().await.unwrap();
    assert!(epub_bytes.len() > 100);
    assert_eq!(&epub_bytes[..2], b"PK");

    // 8. AI settings (encrypted key storage, no key echo), live NDJSON translation & on-demand summary.
    let initial_ai: Value = web.get("ai/settings").await.json().await.unwrap();
    assert_eq!(initial_ai["has_translation_key"], false);
    assert_eq!(initial_ai["translation_configured"], false);

    // Mount a mock OpenAI-compatible /v1/chat/completions responder on `site`.
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .respond_with(|req: &wiremock::Request| {
            let body: Value = serde_json::from_slice(&req.body).unwrap_or_default();
            let sys = body["messages"][0]["content"].as_str().unwrap_or("");
            let usr = body["messages"][1]["content"].as_str().unwrap_or("");
            let content = if sys.contains("summarize articles") {
                json!({
                    "tldr": "Mock one-sentence summary.",
                    "points": ["First point", "Second point"]
                })
                .to_string()
            } else {
                // Echo every <<<ID>>> marker with a translated line.
                let mut out = String::new();
                for line in usr.lines() {
                    if line.starts_with("<<<") && line.ends_with(">>>") {
                        out.push_str(line);
                        out.push_str("\n这是模拟翻译结果。\n");
                    }
                }
                out
            };
            ResponseTemplate::new(200).set_body_json(json!({
                "choices": [{ "message": { "content": content } }]
            }))
        })
        .mount(&site)
        .await;

    let saved_ai_raw = web
        .post(
            "ai/settings",
            json!({
                "translation_provider": {
                    "protocol": "open_ai",
                    "base_url": format!("{}/v1", site.uri()),
                    "model": "mock-gpt",
                    "max_concurrency": 2
                },
                "target_language": "简体中文",
                "glossary": "",
                "sync_translations": true,
                "summary_provider": {
                    "protocol": "open_ai",
                    "base_url": format!("{}/v1", site.uri()),
                    "model": "mock-gpt",
                    "max_concurrency": 1
                },
                "summary_language": "简体中文",
                "sync_summaries": true,
                "translation_key": "sk-test-secret-never-echoed",
                "share_translation_key": true
            }),
        )
        .await
        .text()
        .await
        .unwrap();
    assert!(!saved_ai_raw.contains("sk-test-secret-never-echoed"));
    let saved_ai: Value = serde_json::from_str(&saved_ai_raw).unwrap();
    assert_eq!(saved_ai["has_translation_key"], true);
    assert_eq!(saved_ai["has_summary_key"], true);
    assert_eq!(saved_ai["translation_configured"], true);
    assert_eq!(saved_ai["summary_configured"], true);
    assert_eq!(saved_ai["settings"]["local_translation_enabled"], true);
    assert_eq!(saved_ai["settings"]["local_summary_enabled"], true);

    // The server is the only endpoint with a provider. Native and Web
    // requests for the same edition share results, including after sync.
    mac_a.refresh().await.unwrap();
    mac_a.document(&saved_id).await.unwrap().unwrap();
    assert!(mac_a.ai_settings().unwrap().translation_provider.is_none());
    assert!(!mac_a.has_ai_role_key(eddy_core::AiRole::Summary));
    let plan = mac_a.ai_plan(&saved_id, false).unwrap();
    assert_eq!(
        server.state.engine.ai_plan(&saved_id, false).unwrap().key,
        plan.key
    );
    let stream_path = format!("items/{saved_id}/translate");
    for action in ["translate", "translate/cancel", "summarize"] {
        let path = format!("items/{saved_id}/{action}");
        assert_eq!(
            web.post(&path, json!({"content_hash":"stale", "request_id":"test"}))
                .await
                .status(),
            StatusCode::CONFLICT
        );
        assert_eq!(
            web.post(
                &path,
                json!({"content_hash":plan.hash, "request_id":"test","content":"html"})
            )
            .await
            .status(),
            StatusCode::UNPROCESSABLE_ENTITY
        );
        assert_eq!(
            web.post(&path, json!({"content_hash":plan.hash}))
                .await
                .status(),
            StatusCode::UNPROCESSABLE_ENTITY
        );
    }
    let (native, simultaneous) = tokio::join!(
        mac_a.translate(&saved_id, false, None),
        web.post(
            &stream_path,
            json!({ "force": false, "content_hash": plan.hash, "request_id": "first" })
        )
    );
    assert!(native.unwrap().complete);
    assert!(simultaneous.text().await.unwrap().contains("done"));
    let tr_stream = web
        .post(
            &format!("items/{saved_id}/translate"),
            json!({ "force": false, "focus_block_id": &target_block, "content_hash": plan.hash, "request_id": "second" }),
        )
        .await;
    assert_eq!(tr_stream.status(), StatusCode::OK);
    let ndjson = tr_stream.text().await.unwrap();
    let frames: Vec<Value> = ndjson
        .lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str(l).unwrap())
        .collect();
    let done = frames
        .iter()
        .find(|f| f["type"] == "done")
        .expect("done NDJSON frame");
    assert_eq!(done["complete"], true);
    assert_eq!(done["segments"][&target_block], "这是模拟翻译结果。");

    let mut config = server.state.engine.ai_settings().unwrap();
    config.sync_summaries = false;
    server.state.engine.set_ai_settings(config.clone()).unwrap();
    mac_a.refresh().await.unwrap();
    let private = mac_a.summarize(&saved_id, false).await.unwrap();
    assert_eq!(private.summary.tldr, "Mock one-sentence summary.");
    let reader = format!("reader/{saved_id}");
    let hidden: Value = web.get(&reader).await.json().await.unwrap();
    assert!(hidden["summary"].is_null());
    assert!(hidden["translation"].is_object());
    let summary_path = format!("items/{saved_id}/summarize");
    assert_ne!(
        web.post(
            &summary_path,
            json!({"automatic":true, "content_hash": plan.hash, "request_id": "auto"})
        )
        .await
        .status(),
        StatusCode::OK
    );
    config.sync_summaries = true;
    server.state.engine.set_ai_settings(config).unwrap();
    let hidden: Value = web.get(&reader).await.json().await.unwrap();
    assert!(hidden["summary"].is_null());
    assert_ne!(
        web.post(
            &summary_path,
            json!({"automatic":true, "content_hash": plan.hash, "request_id": "auto"})
        )
        .await
        .status(),
        StatusCode::OK
    );
    let sum_res: Value = web
        .post(
            &format!("items/{saved_id}/summarize"),
            json!({ "force": false, "content_hash": plan.hash, "request_id": "manual" }),
        )
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(sum_res["tldr"], "Mock one-sentence summary.");
    assert_eq!(sum_res["points"].as_array().unwrap().len(), 2);

    let usage: Value = web.get("ai/settings").await.json().await.unwrap();
    assert_eq!(usage["translation_usage_today"], 1);
    assert_eq!(usage["summary_usage_today"], 1);
    let visible: Value = web.get(&reader).await.json().await.unwrap();
    assert_eq!(visible["summary"]["tldr"], "Mock one-sentence summary.");
    assert_eq!(
        site.received_requests()
            .await
            .unwrap()
            .iter()
            .filter(|r| r.url.path() == "/v1/chat/completions")
            .count(),
        2
    );
    // A different target cannot silently reuse a different server edition.
    let mut local = mac_a.ai_settings().unwrap();
    local.target_language = "French".into();
    mac_a.set_ai_settings(local).unwrap();
    assert!(mac_a.cached_translation(&saved_id).unwrap().is_none());
    let cleared: Value = web
        .post(
            "ai/settings",
            json!({
                "translation_provider": null,
                "target_language": "简体中文",
                "summary_provider": null,
                "summary_language": "简体中文",
                "translation_key": "",
                "summary_key": ""
            }),
        )
        .await
        .json()
        .await
        .unwrap();
    assert_eq!(cleared["has_translation_key"], false);
    assert_eq!(cleared["has_summary_key"], false);
    assert_eq!(cleared["translation_configured"], false);
    assert_eq!(cleared["settings"]["local_translation_enabled"], false);
    assert_eq!(cleared["settings"]["local_summary_enabled"], false);
    assert_eq!(cleared["translation_usage_today"], 1);
    assert_eq!(cleared["summary_usage_today"], 1);

    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn web_translation_stream_registers_before_headers_and_detaches_on_disconnect() {
    use std::time::Duration;
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let hub = &server.state.engine;
    let mut web = WebBrowser::new(&server);
    web.pair(&server.code(), "Reader").await;
    let model = MockServer::start().await;
    Mock::given(method("POST"))
        .respond_with(|req: &wiremock::Request| {
            let payload: Value = serde_json::from_slice(&req.body).unwrap();
            let content = payload["messages"][1]["content"]
                .as_str()
                .unwrap()
                .lines()
                .filter(|line| line.starts_with("<<<") && line.ends_with(">>>"))
                .map(|line| format!("{line}\n示例译文\n"))
                .collect::<String>();
            ResponseTemplate::new(200)
                .set_delay(Duration::from_millis(150))
                .set_body_json(json!({"choices":[{"message":{"content":content}}]}))
        })
        .mount(&model)
        .await;
    web.post_json("ai/settings",json!({
        "translation_provider":{"protocol":"open_ai","base_url":model.uri(),"model":"translator","max_concurrency":1},
        "translation_key":"test","target_language":"简体中文"
    })).await;
    let body = (0..64)
        .map(|i| format!("I went walking by the river early in the morning, paragraph {i}."))
        .collect::<Vec<_>>()
        .join("\n\n");
    let id = hub
        .save_text(None, &body, eddy_core::TextFormat::Markdown, None)
        .await
        .unwrap()
        .item
        .id;
    let plan = hub.ai_plan(&id, false).unwrap();
    let start = format!("items/{id}/translate");
    let stop = format!("{start}/cancel");
    let identity = |name: &str| json!({"content_hash":plan.hash,"request_id":name});
    let mut changes = server.state.changes.subscribe();
    let first = web.post(&start, identity("immediate")).await;
    assert_eq!(first.status(), StatusCode::OK);
    web.post_json(&stop, identity("immediate")).await;
    tokio::time::timeout(Duration::from_secs(4), changes.recv())
        .await
        .unwrap()
        .unwrap();
    assert!(model.received_requests().await.unwrap().len() <= 1);
    drop(first);

    // Two tabs share a job. Dropping one response must detach its poller
    // promptly, leaving the other tab able to stop the remaining work.
    let one = web.post(&start, identity("tab-one")).await;
    let two = web.post(&start, identity("tab-two")).await;
    drop(one);
    tokio::time::sleep(Duration::from_millis(230)).await;
    web.post_json(&stop, identity("tab-two")).await;
    tokio::time::timeout(Duration::from_secs(4), changes.recv())
        .await
        .unwrap()
        .unwrap();
    assert!(!hub.ai_plan(&id, false).unwrap().cached);
    drop(two);

    server
        .state
        .store
        .meta_set(&format!("{}.source", plan.key), "previous")
        .unwrap();
    let changed = web
        .post(&start, identity("changed"))
        .await
        .text()
        .await
        .unwrap();
    let frame: Value = serde_json::from_str(&changed).unwrap();
    assert_eq!(frame["type"], "error");
    assert_eq!(frame["provider_changed"], true);

    let mut force = identity("fresh");
    force["force"] = json!(true);
    let full = web.post(&start, force).await;
    web.post_json(&stop, identity("tab-two")).await;
    let text = full.text().await.unwrap();
    let mut seen = std::collections::HashSet::new();
    let mut batches = 0;
    let mut done = false;
    for line in text.lines() {
        let frame: Value = serde_json::from_str(line).unwrap();
        match frame["type"].as_str().unwrap() {
            "start" => {}
            "batch" => {
                batches += 1;
                let segments = frame["segments"].as_object().unwrap();
                assert!(!segments.is_empty());
                for id in segments.keys() {
                    assert!(
                        seen.insert(id.clone()),
                        "a delta repeated an earlier segment"
                    );
                }
            }
            "done" => {
                assert_eq!(frame["complete"], true);
                assert!(frame["segments"].as_object().unwrap().len() >= 64);
                done = true;
            }
            _ => panic!("unexpected translation frame"),
        }
    }
    assert!(batches >= 2 && done);
    server.stop().await;
}

/// A book with over 16 KiB of completion IDs. The second pause must not
/// lose the first device's translations or bill the same paragraphs twice.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn long_translation_survives_two_pauses_and_a_provider_switch() {
    use eddy_core::{AiRole, ProviderSettings, RunOptions, TextFormat};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let server_dir = tempfile::tempdir().unwrap();
    let local_dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(server_dir.path()).await;
    let hub = &server.state.engine;
    let local = client(local_dir.path());
    let body = (0..420)
        .map(|n| format!("A walk along the river at sunrise, paragraph number {n}."))
        .collect::<Vec<_>>()
        .join("\n\n");
    let id = hub
        .save_text(None, &body, TextFormat::Markdown, None)
        .await
        .unwrap()
        .item
        .id;
    local
        .connect_server(&server.url, &server.code(), "Reader")
        .await
        .unwrap();
    local.document(&id).await.unwrap().unwrap();
    let llm = MockServer::start().await;
    for (engine, name) in [(&local, "local"), (hub, "server")] {
        let mut a = engine.ai_settings().unwrap();
        a.local_translation_enabled = true;
        a.translation_provider = Some(ProviderSettings {
            base_url: format!("{}/v1", llm.uri()),
            model: name.to_owned(),
            max_concurrency: 1,
            ..Default::default()
        });
        engine.set_ai_settings(a).unwrap();
        engine
            .set_ai_role_key(AiRole::Translation, Some("test"))
            .unwrap();
    }
    let stop_local = local.clone();
    let stop_hub = hub.clone();
    let item = id.clone();
    let local_batches = Arc::new(AtomicUsize::new(0));
    let server_batches = Arc::new(AtomicUsize::new(0));
    let (a, b) = (local_batches.clone(), server_batches.clone());
    Mock::given(method("POST"))
        .respond_with(move |req: &wiremock::Request| {
            let payload: Value = serde_json::from_slice(&req.body).unwrap();
            let model = payload["model"].as_str().unwrap();
            if model == "local" {
                if a.fetch_add(1, Ordering::SeqCst) == 47 {
                    stop_local.cancel_translation(&item);
                }
            } else if b.fetch_add(1, Ordering::SeqCst) == 0 {
                stop_hub.cancel_translation(&item);
            }
            let content = payload["messages"][1]["content"]
                .as_str()
                .unwrap()
                .lines()
                .filter(|line| line.starts_with("<<<") && line.ends_with(">>>"))
                .map(|line| format!("{line}\n译文 {model}\n"))
                .collect::<String>();
            ResponseTemplate::new(200)
                .set_body_json(json!({"choices":[{"message":{"content":content}}]}))
        })
        .mount(&llm)
        .await;
    let first = local.translate(&id, false, None).await.unwrap();
    assert!(!first.complete && first.segments.len() == 384);
    let mut options = RunOptions {
        server: Some(true),
        ..Default::default()
    };
    let change = local
        .translate_routed(&id, options, None)
        .await
        .unwrap_err();
    assert!(change.to_string().contains("provider changed"));
    assert_eq!(server_batches.load(Ordering::SeqCst), 0);
    options.accept_change = true;
    let second = local.translate_routed(&id, options, None).await.unwrap();
    assert!(!second.complete && second.segments.len() > first.segments.len());
    let full = local.translate(&id, false, None).await.unwrap();
    assert!(full.complete);
    for (key, value) in &first.segments {
        assert_eq!(full.segments.get(key), Some(value));
    }
    assert_eq!(local_batches.load(Ordering::SeqCst), 48);
    assert_eq!(
        server_batches.load(Ordering::SeqCst),
        (full.segments.len() - 384).div_ceil(8)
    );
}
