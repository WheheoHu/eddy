//! eddy-server [serve]            run the sync hub
//! eddy-server pairing-code [MIN] print a one-time pairing code (default 15 minutes)
//! eddy-server devices            list paired devices
//! eddy-server remove-device ID   revoke a device
//! eddy-server --version          print the core version and commit
//!
//! Environment: EDDY_DATA_DIR (default /data), EDDY_BIND (default
//! 0.0.0.0:8080), EDDY_MASTER_KEY (base64, 32 bytes), EDDY_REFRESH_MINUTES
//! (default 15), EDDY_ADMIN_PASSWORD (turns on the admin page at /admin),
//! EDDY_SERVER_URL (external URL for pairing, alias SERVER_URL).

use std::io::IsTerminal;
use std::path::PathBuf;
use std::time::Duration;

use eddy_server::{
    AppState, ServerConfig, create_pairing_code, pairing, router, secrets::parse_master_key,
    spawn_poller,
};
use eddy_store::Store;

fn env(name: &str, default: &str) -> String {
    std::env::var(name).unwrap_or_else(|_| default.to_string())
}

fn fail(message: &str) -> ! {
    eprintln!("eddy-server: {message}");
    std::process::exit(1)
}

#[tokio::main]
async fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let command = args.first().map(String::as_str).unwrap_or("serve");
    let tracing = tracing_subscriber::fmt().with_env_filter(
        tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| "info".into()),
    );
    if command == "pairing-code" {
        // Scripts capture the bare code on stdout, even with RUST_LOG set.
        tracing.with_writer(std::io::stderr).init();
    } else {
        tracing.init();
    }
    if matches!(command, "--version" | "-V") {
        println!("eddy-server {}", eddy_core::core_version());
        return;
    }
    let data_dir = PathBuf::from(env("EDDY_DATA_DIR", "/data"));
    match command {
        "serve" => serve(data_dir).await,
        "pairing-code" => {
            let minutes: u64 = args.get(1).and_then(|m| m.parse().ok()).unwrap_or(15);
            let configured = pairing::server_url_from_env().unwrap_or_else(|e| fail(&e));
            let server = pairing::resolve_for_cli(
                configured.as_deref(),
                &env("EDDY_BIND", "0.0.0.0:8080"),
                std::env::var("EDDY_PUBLISH_ADDRESS").ok().as_deref(),
            );
            let store = Store::open(&data_dir).unwrap_or_else(|e| fail(&e.to_string()));
            let code = create_pairing_code(&store, Duration::from_secs(minutes * 60))
                .unwrap_or_else(|e| fail(&e));
            println!("{code}");
            let uri = pairing::pairing_uri(&server.url, &code);
            let qr = pairing::qr_terminal(&uri).unwrap_or_else(|e| fail(&e));
            // Keep the quiet zone white in a dark terminal, and leave
            // redirected output free of escape sequences.
            if std::io::stderr().is_terminal() && std::env::var_os("NO_COLOR").is_none() {
                for line in qr.lines() {
                    eprintln!("\x1b[30;107m{line}\x1b[0m");
                }
            } else {
                eprintln!("{qr}");
            }
            let note = match server.source {
                "configured" => "",
                "loopback" => " (local only, set EDDY_SERVER_URL for another device)",
                _ => " (auto-detected, set EDDY_SERVER_URL for a reverse proxy or custom address)",
            };
            eprintln!("server: {}{note}", server.url);
            eprintln!("link: {uri}");
            eprintln!("valid for {minutes} minutes, single use");
        }
        "devices" => {
            let store = Store::open(&data_dir).unwrap_or_else(|e| fail(&e.to_string()));
            for d in store.devices().unwrap_or_else(|e| fail(&e.to_string())) {
                println!("{}  {}  last seen {:?}", d.id, d.name, d.last_seen);
            }
        }
        "remove-device" => {
            let id = args
                .get(1)
                .unwrap_or_else(|| fail("usage: eddy-server remove-device ID"));
            let store = Store::open(&data_dir).unwrap_or_else(|e| fail(&e.to_string()));
            store
                .remove_device(id)
                .unwrap_or_else(|e| fail(&e.to_string()));
            // The serving process has its own in-memory broadcast channel.
            store
                .meta_set(
                    eddy_server::REVOCATION_EPOCH,
                    &eddy_model::ids::new_local_id(),
                )
                .unwrap_or_else(|e| fail(&e.to_string()));
        }
        other => fail(&format!("unknown command {other}")),
    }
}

async fn serve(data_dir: PathBuf) {
    let server_url = pairing::server_url_from_env().unwrap_or_else(|e| fail(&e));
    let key = std::env::var("EDDY_MASTER_KEY")
        .unwrap_or_else(|_| fail("EDDY_MASTER_KEY is not set (openssl rand -base64 32)"));
    let master_key = parse_master_key(&key).unwrap_or_else(|e| fail(&e));
    let state = AppState::open(&ServerConfig {
        data_dir,
        master_key,
        server_url,
        admin_password: std::env::var("EDDY_ADMIN_PASSWORD")
            .ok()
            .filter(|p| !p.trim().is_empty()),
    })
    .unwrap_or_else(|e| fail(&e));
    let minutes: u64 = env("EDDY_REFRESH_MINUTES", "15")
        .parse()
        .unwrap_or(15)
        .max(1);
    spawn_poller(state.clone(), Duration::from_secs(minutes * 60));
    let bind = env("EDDY_BIND", "0.0.0.0:8080");
    let listener = tokio::net::TcpListener::bind(&bind)
        .await
        .unwrap_or_else(|e| fail(&format!("bind {bind}: {e}")));
    tracing::info!(
        "eddy-server {} listening on {bind}",
        eddy_core::core_version()
    );
    let closing = state.clone();
    axum::serve(listener, router(state))
        .with_graceful_shutdown(async move {
            shutdown().await;
            tracing::info!("shutting down");
            closing.closing.notify_waiters();
        })
        .await
        .unwrap_or_else(|e| fail(&e.to_string()));
}

/// Ctrl-C, or SIGTERM from `docker stop`: open requests finish first.
async fn shutdown() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{SignalKind, signal};
        match signal(SignalKind::terminate()) {
            Ok(mut term) => tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = term.recv() => {}
            },
            Err(_) => {
                let _ = tokio::signal::ctrl_c().await;
            }
        }
    }
    #[cfg(not(unix))]
    {
        let _ = tokio::signal::ctrl_c().await;
    }
}
