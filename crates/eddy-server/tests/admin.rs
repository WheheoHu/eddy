//! The admin page: off unless a password is set, closed to everything but a
//! signed-in browser session, and able to do what the command line does.

mod common;

use common::*;
use eddy_core::EngineError;
use eddy_server::admin::ADMIN_HEADER;
use eddy_sync::PROTOCOL_HEADER;
use reqwest::StatusCode;
use serde_json::{Value, json};

const PASSWORD: &str = "open sesame";

/// A browser: keeps the session cookie and sends the admin header.
struct Browser {
    http: reqwest::Client,
    base: String,
}

impl Browser {
    fn new(server: &TestServer) -> Browser {
        Browser {
            http: reqwest::Client::builder()
                .cookie_store(true)
                .build()
                .unwrap(),
            base: server.url.clone(),
        }
    }

    async fn send(
        &self,
        method: reqwest::Method,
        path: &str,
        body: Option<Value>,
    ) -> reqwest::Response {
        let mut req = self
            .http
            .request(method, format!("{}/admin/api/{path}", self.base))
            .header(ADMIN_HEADER, "1");
        if let Some(body) = body {
            req = req.json(&body);
        }
        req.send().await.unwrap()
    }

    async fn post(&self, path: &str, body: Value) -> reqwest::Response {
        self.send(reqwest::Method::POST, path, Some(body)).await
    }

    async fn sign_in(&self) {
        let res = self.post("login", json!({ "password": PASSWORD })).await;
        assert_eq!(res.status(), StatusCode::NO_CONTENT);
    }

    async fn state(&self) -> Value {
        let res = self.send(reqwest::Method::GET, "state", None).await;
        assert_eq!(res.status(), StatusCode::OK);
        res.json().await.unwrap()
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn without_a_password_the_admin_page_does_not_exist() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start(dir.path()).await;
    let browser = Browser::new(&server);
    let page = browser
        .http
        .get(format!("{}/admin", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(page.status(), StatusCode::NOT_FOUND);
    let asset = browser
        .http
        .get(format!("{}/admin/assets/app.mjs", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(asset.status(), StatusCode::NOT_FOUND);
    for (method, path) in [
        (reqwest::Method::GET, "state"),
        (reqwest::Method::POST, "login"),
        (reqwest::Method::POST, "pairing-codes"),
    ] {
        let res = browser
            .send(method, path, Some(json!({ "password": "" })))
            .await;
        assert_eq!(res.status(), StatusCode::NOT_FOUND, "{path}");
    }
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn only_a_signed_in_session_gets_in() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_admin(dir.path(), PASSWORD).await;
    let browser = Browser::new(&server);

    // The page itself is public (it is only the sign-in form) and locked down.
    let page = browser
        .http
        .get(format!("{}/admin", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(page.status(), StatusCode::OK);
    assert_eq!(page.headers()["x-frame-options"], "DENY");
    assert_eq!(page.headers()["x-content-type-options"], "nosniff");
    let csp = page.headers()["content-security-policy"].to_str().unwrap();
    assert!(csp.contains("frame-ancestors 'none'"));
    assert!(csp.contains("script-src 'self'"));
    assert!(csp.contains("style-src 'self'"));
    assert!(csp.contains("img-src 'self'"));
    assert!(!csp.contains("unsafe-inline"));
    assert!(!csp.contains("data:"));
    let html = page.text().await.unwrap();
    assert!(html.contains("Eddy Server"));
    assert!(html.contains(r#"<svg id="code-qr""#));
    assert!(html.contains("Copy Pairing Link"));
    assert!(!html.contains(PASSWORD));

    // Embedded static assets load with strict types; unknown files 404.
    for (file, expected_ct) in [
        ("admin.css", "text/css"),
        ("api.mjs", "text/javascript"),
        ("format.mjs", "text/javascript"),
        ("video-config.mjs", "text/javascript"),
        ("app.mjs", "text/javascript"),
        ("icon-32.png", "image/png"),
        ("icon-128.png", "image/png"),
    ] {
        let res = browser
            .http
            .get(format!("{}/admin/assets/{file}", server.url))
            .send()
            .await
            .unwrap();
        assert_eq!(res.status(), StatusCode::OK, "{file}");
        assert_eq!(res.headers()["x-content-type-options"], "nosniff");
        assert!(
            res.headers()["content-type"]
                .to_str()
                .unwrap()
                .starts_with(expected_ct),
            "{file}"
        );
    }
    let missing = browser
        .http
        .get(format!("{}/admin/assets/missing.js", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(missing.status(), StatusCode::NOT_FOUND);

    // Nothing works before signing in.
    let res = browser.send(reqwest::Method::GET, "state", None).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    let res = browser.post("pairing-codes", json!({})).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

    // A wrong password does not sign in.
    let res = browser.post("login", json!({ "password": "guess" })).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);
    assert!(res.headers().get("set-cookie").is_none());

    // A paired device's token is not an admin session, and the other way
    // round.
    let paired = eddy_sync::SyncClient::new(&server.url, None)
        .unwrap()
        .pair(&eddy_sync::PairRequest {
            code: server.code(),
            device_id: "dev".into(),
            device_name: "Device".into(),
        })
        .await
        .unwrap();
    let res = browser
        .http
        .get(format!("{}/admin/api/state", server.url))
        .bearer_auth(&paired.token)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

    browser.sign_in().await;
    let cookie_only = browser
        .http
        .get(format!("{}/v1/info", server.url))
        .header(PROTOCOL_HEADER, eddy_sync::PROTOCOL_VERSION)
        .send()
        .await
        .unwrap();
    assert_eq!(cookie_only.status(), StatusCode::UNAUTHORIZED);

    // Signed in, but a request another site could forge (no admin header)
    // changes nothing.
    let forged = browser
        .http
        .post(format!("{}/admin/api/pairing-codes", server.url))
        .json(&json!({}))
        .send()
        .await
        .unwrap();
    assert_eq!(forged.status(), StatusCode::FORBIDDEN);
    let forged = browser
        .http
        .delete(format!("{}/admin/api/devices/dev", server.url))
        .send()
        .await
        .unwrap();
    assert_eq!(forged.status(), StatusCode::FORBIDDEN);
    assert_eq!(server.state.store.devices().unwrap().len(), 1);

    // Signing out ends the session.
    let state = browser.state().await;
    assert_eq!(state["devices"][0]["name"], "Device");
    let res = browser.send(reqwest::Method::POST, "logout", None).await;
    assert_eq!(res.status(), StatusCode::NO_CONTENT);
    let res = browser.send(reqwest::Method::GET, "state", None).await;
    assert_eq!(res.status(), StatusCode::UNAUTHORIZED);

    // Guessing gets slower: after enough wrong passwords even the right
    // one has to wait.
    for _ in 0..5 {
        browser.post("login", json!({ "password": "guess" })).await;
    }
    let res = browser.post("login", json!({ "password": PASSWORD })).await;
    assert_eq!(res.status(), StatusCode::TOO_MANY_REQUESTS);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn only_the_incompatible_device_is_blocked_and_admin_shows_each_protocol() {
    use eddy_server::web::WEB_HEADER;
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_admin(dir.path(), PASSWORD).await;
    let admin = Browser::new(&server);
    admin.sign_in().await;
    let paired = eddy_sync::SyncClient::new(&server.url, None)
        .unwrap()
        .pair(&eddy_sync::PairRequest {
            code: server.code(),
            device_id: "old".into(),
            device_name: "Old".into(),
        })
        .await
        .unwrap();
    assert_eq!(
        server.state.store.devices().unwrap()[0].last_protocol,
        Some(5)
    );

    // An unclassified pre-migration device may never reconnect.
    server
        .state
        .store
        .add_device("retired", "Retired", "unused")
        .unwrap();
    rusqlite::Connection::open(dir.path().join("eddy.sqlite3"))
        .unwrap()
        .execute(
            "UPDATE devices SET client_kind='pending' WHERE id IN ('retired', 'old')",
            [],
        )
        .unwrap();
    for version in [None, Some(4)] {
        let mut req = admin
            .http
            .get(format!("{}/v1/info", server.url))
            .bearer_auth(&paired.token);
        if let Some(v) = version {
            req = req.header(PROTOCOL_HEADER, v);
        }
        assert_eq!(
            req.send().await.unwrap().status(),
            StatusCode::UPGRADE_REQUIRED
        );
        let devices = server.state.store.devices().unwrap();
        let old = devices.iter().find(|d| d.id == "old").unwrap();
        assert_eq!(old.last_protocol, Some(version.unwrap_or(1)));
        assert_eq!(old.client_kind, "native");
    }

    let native_dir = tempfile::tempdir().unwrap();
    let native = client(native_dir.path());
    native
        .connect_server(&server.url, &server.code(), "Current")
        .await
        .unwrap();
    let web = reqwest::Client::builder()
        .cookie_store(true)
        .build()
        .unwrap();
    let session: Value = web
        .post(format!("{}/api/pair", server.url))
        .header(WEB_HEADER, "5")
        .json(&json!({"code":server.code(), "device_name":"Browser"}))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    assert!(session.get("upgrade_pending").is_none());
    let web_id = session["device_id"].as_str().unwrap();
    let devices = server.state.store.devices().unwrap();
    assert_eq!(
        devices
            .iter()
            .find(|d| d.id == web_id)
            .unwrap()
            .last_protocol,
        Some(5)
    );
    // Simulate an existing browser reconnecting with a new server.
    server.state.store.set_device_protocol(web_id, 4).unwrap();
    let note: Value = web
        .post(format!("{}/api/rpc", server.url))
        .header(WEB_HEADER, "5")
        .json(
            &json!({"cmd":"add.text","args":{"title":"Shared","body":"A new note.","html":false}}),
        )
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    native.refresh().await.unwrap();
    let id = note["id"].as_str().unwrap();
    assert_eq!(native.item(id).unwrap().unwrap().item.title, "Shared");
    native.create_tag("Native edit").unwrap();
    native.refresh().await.unwrap();
    assert!(
        server
            .state
            .engine
            .tags()
            .unwrap()
            .iter()
            .any(|t| t.name == "Native edit")
    );

    let state = admin.state().await;
    let devices = state["devices"].as_array().unwrap();
    for (name, protocol, status) in [
        ("Old", json!(4), "upgrade_required"),
        ("Current", json!(5), "compatible"),
        ("Browser", json!(5), "compatible"),
        ("Retired", Value::Null, "unknown"),
    ] {
        let device = devices.iter().find(|d| d["name"] == name).unwrap();
        assert_eq!(device.get("last_protocol"), Some(&protocol));
        assert_eq!(device["protocol_status"], status);
        if name != "Retired" {
            assert_eq!(
                device["client_kind"],
                if name == "Browser" { "web" } else { "native" }
            );
        }
    }
    assert_eq!(
        admin.post("devices/retired/web", json!({})).await.status(),
        StatusCode::NOT_FOUND
    );
    let res = admin
        .http
        .get(format!("{}/v1/info", server.url))
        .bearer_auth(&paired.token)
        .header(PROTOCOL_HEADER, 6)
        .send()
        .await
        .unwrap();
    assert_eq!(res.status(), StatusCode::OK);
    let state = admin.state().await;
    let old = state["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["id"] == "old")
        .unwrap();
    assert_eq!(old["last_protocol"], 6);
    assert_eq!(old["protocol_status"], "compatible");
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn pairing_links_use_the_external_url_or_the_request_origin() {
    for (configured, forwarded, expected, source) in [
        (
            Some("https://CUSTOM.example.com:443/"),
            Some("proxy.example.com"),
            "https://custom.example.com",
            "configured",
        ),
        (
            None,
            Some("proxy.example.com:8443, internal"),
            "https://proxy.example.com:8443",
            "request",
        ),
        (None, None, "https://reader.example.com:8787", "request"),
    ] {
        let dir = tempfile::tempdir().unwrap();
        let server = TestServer::start_with_admin_url(dir.path(), PASSWORD, configured).await;
        let browser = Browser::new(&server);
        browser.sign_in().await;
        let state = browser.state().await;
        assert_eq!(
            state["service"].get("server_url"),
            Some(&json!(configured.map(|_| expected)))
        );

        let mut request = browser
            .http
            .post(format!("{}/admin/api/pairing-codes", server.url))
            .header(ADMIN_HEADER, "1")
            .header("host", "reader.example.com:8787")
            .header("x-forwarded-proto", "https, http")
            .json(&json!({ "minutes": 5 }));
        if let Some(host) = forwarded {
            request = request.header("x-forwarded-host", host);
        }
        let made: Value = request
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap()
            .json()
            .await
            .unwrap();
        let code = made["code"].as_str().unwrap();
        assert_eq!(code.len(), 9);
        assert_eq!(code.as_bytes()[4], b'-');
        let left = made["expires_at"].as_i64().unwrap() - eddy_model::now_ms();
        assert!((4 * 60_000..=5 * 60_000).contains(&left));
        assert_eq!(made["server_url"], expected);
        assert_eq!(made["server_url_source"], source);
        let uri = eddy_server::pairing::pairing_uri(expected, code);
        assert_eq!(made["pairing_uri"], uri);
        let (size, path) = eddy_server::pairing::qr_svg_path(&uri).unwrap();
        assert_eq!(made["qr_size"], size);
        assert_eq!(made["qr_path"], path);
        server.stop().await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn devices_are_paired_and_revoked_from_the_page() {
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_admin(dir.path(), PASSWORD).await;
    let browser = Browser::new(&server);
    browser.sign_in().await;

    let state = browser.state().await;
    assert_eq!(state["service"]["healthy"], true);
    assert!(
        state["service"]["version"]
            .as_str()
            .unwrap()
            .starts_with(eddy_core::CORE_VERSION)
    );
    assert_eq!(state["devices"].as_array().unwrap().len(), 0);
    assert_eq!(state["freshrss"]["account"], Value::Null);

    // A code made on the page pairs a real device, once.
    let made: Value = browser
        .post("pairing-codes", json!({ "minutes": 5 }))
        .await
        .json()
        .await
        .unwrap();
    let code = made["code"].as_str().unwrap().to_string();
    let left = made["expires_at"].as_i64().unwrap() - eddy_model::now_ms();
    assert!((4 * 60_000..=5 * 60_000).contains(&left));
    let dir_a = tempfile::tempdir().unwrap();
    let a = client(dir_a.path());
    a.connect_server(&server.url, &code, "Mac A").await.unwrap();
    let dir_b = tempfile::tempdir().unwrap();
    let b = client(dir_b.path());
    assert!(b.connect_server(&server.url, &code, "Mac B").await.is_err());

    a.start_live_sync();
    let hub = server.state.clone();
    assert!(eventually_for(10, move || hub.changes.receiver_count() == 1).await);
    let state = browser.state().await;
    assert_eq!(state["devices"][0]["name"], "Mac A");
    assert!(state["devices"][0]["last_seen"].is_i64());
    // It synced when it paired, so the page knows it has everything.
    assert_eq!(state["devices"][0]["behind"], 0);
    assert!(state["devices"][0]["synced_at"].is_i64());
    assert_eq!(state["service"]["live_connections"], 1);

    // Repeated updates to the same field compact in place, so another device
    // sees behind == 1 (live ops) rather than the raw cursor jump.
    let tag_id = a.create_tag("v0").unwrap();
    a.refresh().await.unwrap();
    let state_after_create = browser.state().await;
    let ops_after_create = state_after_create["service"]["ops_count"].as_i64().unwrap();
    let dir_c = tempfile::tempdir().unwrap();
    let c = client(dir_c.path());
    let made_c: Value = browser
        .post("pairing-codes", json!({ "minutes": 5 }))
        .await
        .json()
        .await
        .unwrap();
    c.connect_server(&server.url, made_c["code"].as_str().unwrap(), "Mac C")
        .await
        .unwrap();
    for i in 1..=10 {
        a.rename_tag(&tag_id, &format!("v{i}")).unwrap();
    }
    a.refresh().await.unwrap();
    let state_after_renames = browser.state().await;
    assert_eq!(
        state_after_renames["service"]["ops_count"]
            .as_i64()
            .unwrap(),
        ops_after_create + 1,
        "10 renames of the same tag leave 1 live title op"
    );
    let dev_c = state_after_renames["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["name"] == "Mac C")
        .unwrap();
    assert_eq!(
        dev_c["behind"], 1,
        "behind counts compacted live ops, not cursor gaps"
    );
    let res = browser
        .send(
            reqwest::Method::DELETE,
            &format!("devices/{}", c.device_id()),
            None,
        )
        .await;
    assert_eq!(res.status(), StatusCode::NO_CONTENT);

    // Revoking stops the device and drops its open connection.
    let id = a.device_id();
    let res = browser
        .send(reqwest::Method::DELETE, &format!("devices/{id}"), None)
        .await;
    assert_eq!(res.status(), StatusCode::NO_CONTENT);
    assert!(matches!(a.refresh().await, Err(EngineError::Unauthorized)));
    let hub = server.state.clone();
    assert!(
        eventually_for(10, move || hub.changes.receiver_count() == 0).await,
        "the revoked device's live connection was closed"
    );
    assert_eq!(
        browser.state().await["devices"].as_array().unwrap().len(),
        0
    );
    a.stop_live_sync();
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn freshrss_is_set_up_refreshed_and_watched_from_the_page() {
    let (fresh, fresh_state) = stateful_freshrss().await;
    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_admin(dir.path(), PASSWORD).await;
    let browser = Browser::new(&server);
    browser.sign_in().await;

    // No account: nothing to refresh, and a wrong account is refused.
    let res = browser.send(reqwest::Method::POST, "refresh", None).await;
    assert_eq!(res.status(), StatusCode::BAD_REQUEST);
    let res = browser
        .post(
            "account",
            json!({ "base_url": "http://127.0.0.1:1", "username": "me", "password": "secret-pw" }),
        )
        .await;
    assert_eq!(res.status(), StatusCode::BAD_REQUEST);
    assert!(!res.text().await.unwrap().contains("secret-pw"));

    let res = browser
        .post(
            "account",
            json!({ "base_url": fresh.uri(), "username": "me", "password": "secret-pw" }),
        )
        .await;
    assert_eq!(res.status(), StatusCode::NO_CONTENT);
    let mut state = Value::Null;
    for _ in 0..100 {
        state = browser.state().await;
        if state["freshrss"]["articles"] == 3 && state["freshrss"]["refreshing"] == false {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(state["freshrss"]["account"]["username"], "me");
    assert_eq!(state["freshrss"]["feeds"], 1);
    assert_eq!(state["freshrss"]["articles"], 3);
    assert!(state["freshrss"]["last_refresh"].is_i64());
    assert_eq!(state["freshrss"]["last_error"], Value::Null);
    assert!(
        !state.to_string().contains("secret-pw"),
        "the password never comes back"
    );

    // Refresh Now picks up a new article.
    fresh_state.lock().unwrap().listed.push(4);
    let res = browser.send(reqwest::Method::POST, "refresh", None).await;
    assert_eq!(res.status(), StatusCode::ACCEPTED);
    for _ in 0..100 {
        state = browser.state().await;
        if state["freshrss"]["articles"] == 4 && state["freshrss"]["refreshing"] == false {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert_eq!(state["freshrss"]["articles"], 4);
    assert_eq!(state["freshrss"]["refreshing"], false);

    // A failing FreshRSS (it now answers 404 to everything) shows up as
    // the last error.
    fresh.reset().await;
    let res = browser.send(reqwest::Method::POST, "refresh", None).await;
    assert_eq!(res.status(), StatusCode::ACCEPTED);
    for _ in 0..100 {
        state = browser.state().await;
        if state["freshrss"]["last_error"].is_string() && state["freshrss"]["refreshing"] == false {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    assert!(state["freshrss"]["last_error"].is_string());

    // Video jobs: listed, and refused when the server is not set up for them.
    assert_eq!(state["video"]["capable"], false);
    assert_eq!(state["video"]["jobs"].as_array().unwrap().len(), 0);
    let res = browser
        .post(
            "video-jobs",
            json!({ "source": "https://example.com/talk" }),
        )
        .await;
    assert_eq!(res.status(), StatusCode::BAD_REQUEST);
    server.stop().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn video_config_overrides_encrypt_keys_test_drafts_and_serve_device_status() {
    use wiremock::matchers::{header, method, path};
    use wiremock::{Mock, MockServer, ResponseTemplate};

    let llm = MockServer::start().await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(header("authorization", "Bearer sk-draft-secret-9999"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "choices": [{ "message": { "content": "OK" } }]
        })))
        .mount(&llm)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(header("authorization", "Bearer sk-saved-secret-1234"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({
            "choices": [{ "message": { "content": "OK" } }]
        })))
        .mount(&llm)
        .await;
    Mock::given(method("POST"))
        .and(path("/v1/chat/completions"))
        .and(header("authorization", "Bearer sk-bad-secret-7777"))
        .respond_with(
            ResponseTemplate::new(401).set_body_string("invalid api key sk-bad-secret-7777"),
        )
        .mount(&llm)
        .await;

    let dir = tempfile::tempdir().unwrap();
    let server = TestServer::start_with_admin(dir.path(), PASSWORD).await;
    let browser = Browser::new(&server);
    browser.sign_in().await;

    // 1. Draft test works BEFORE saving, and does not persist the draft.
    let draft_res = browser
        .post(
            "video-config/test",
            json!({
                "role": "stage2",
                "draft": {
                    "overrides": {
                        "stage2": {
                            "protocol": "openai",
                            "url": format!("{}/v1", llm.uri()),
                            "model": "draft-model"
                        }
                    },
                    "stage2_key": { "action": "set", "value": "sk-draft-secret-9999" }
                }
            }),
        )
        .await;
    assert_eq!(draft_res.status(), StatusCode::OK);
    let draft_body: Value = draft_res.json().await.unwrap();
    assert!(draft_body["latency_ms"].is_u64());
    let state_before = browser.state().await;
    assert_eq!(
        state_before["video"]["config"]["stage2"]["configured"],
        false
    );

    // Error responses redact secrets.
    let fail_res = browser
        .post(
            "video-config/test",
            json!({
                "role": "stage2",
                "draft": {
                    "overrides": {
                        "stage2": {
                            "protocol": "openai",
                            "url": format!("{}/v1", llm.uri()),
                            "model": "bad-model"
                        }
                    },
                    "stage2_key": { "action": "set", "value": "sk-bad-secret-7777" }
                }
            }),
        )
        .await;
    assert_eq!(fail_res.status(), StatusCode::BAD_REQUEST);
    let fail_text = fail_res.text().await.unwrap();
    assert!(!fail_text.contains("sk-bad-secret-7777"));

    // 2. Save overrides: encrypted at rest, masked in admin state.
    let save_res = browser
        .post(
            "video-config",
            json!({
                "overrides": {
                    "target_language": "English",
                    "pipeline": "local_frames_two_stage",
                    "transcript_policy": "always_asr",
                    "chapter_concurrency": 4,
                    "stage2": {
                        "protocol": "openai",
                        "url": format!("{}/v1", llm.uri()),
                        "model": "saved-writer"
                    }
                },
                "stage2_key": { "action": "set", "value": "sk-saved-secret-1234" }
            }),
        )
        .await;
    assert_eq!(save_res.status(), StatusCode::OK);
    let saved_view: Value = save_res.json().await.unwrap();
    assert_eq!(saved_view["target_language"]["effective"], "English");
    assert_eq!(saved_view["stage2"]["model"]["effective"], "saved-writer");
    assert_eq!(saved_view["stage2"]["key"]["override_mask"], "sk-s…1234");
    assert_eq!(saved_view["stage2"]["key"]["source"], "override");
    assert!(!saved_view.to_string().contains("sk-saved-secret-1234"));

    let secrets_file = std::fs::read_to_string(dir.path().join("secrets.json")).unwrap();
    assert!(
        !secrets_file.contains("sk-saved-secret-1234"),
        "override keys are encrypted in secrets.json"
    );

    // 3. Paired device inspects server status and runs stage test through the server.
    let dir_a = tempfile::tempdir().unwrap();
    let a = client(dir_a.path());
    a.connect_server(&server.url, &server.code(), "Mac A")
        .await
        .unwrap();
    let remote = a.server_video_status().await.unwrap().unwrap();
    assert_eq!(remote.target_language, "English");
    assert_eq!(remote.chapter_concurrency, 4);
    assert_eq!(remote.stage2.model, "saved-writer");
    assert_eq!(remote.stage2.key_mask.as_deref(), Some("sk-s…1234"));
    assert_eq!(remote.stage2.key_source, "override");
    assert!(remote.stage2.configured);
    assert!(remote.vlm.inherited_from_stage2);
    let latency = a
        .test_server_video_stage(eddy_core::VideoStageRole::Stage2)
        .await
        .unwrap();
    assert!(latency < 30_000);
    // Server probe rejects local filesystem paths.
    assert!(a.probe_server_video("/etc/passwd").await.is_err());

    // 4. Reset all overrides falls back cleanly to ENV (unconfigured in this test).
    let reset_res = browser
        .send(reqwest::Method::POST, "video-config/reset", None)
        .await;
    assert_eq!(reset_res.status(), StatusCode::OK);
    let reset_view: Value = reset_res.json().await.unwrap();
    assert_eq!(reset_view["stage2"]["key"]["has_override"], false);
    assert_eq!(reset_view["target_language"]["override_value"], Value::Null);
    assert_eq!(reset_view["stage2"]["configured"], false);
    assert!(
        a.test_server_video_stage(eddy_core::VideoStageRole::Stage2)
            .await
            .is_err()
    );
    server.stop().await;
}
