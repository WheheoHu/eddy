//! Exercise the real process so environment precedence and stdout/stderr
//! are tested without changing the environment of concurrent tests.

use std::process::Command;

fn server(dir: &tempfile::TempDir) -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_eddy-server"));
    command
        .env("EDDY_DATA_DIR", dir.path())
        .env("EDDY_BIND", "0.0.0.0:8788")
        .env("EDDY_PUBLISH_ADDRESS", "192.168.1.20")
        .env_remove("EDDY_SERVER_URL")
        .env_remove("SERVER_URL");
    command
}

#[test]
fn only_the_code_goes_to_stdout_and_stderr_contains_the_matching_qr() {
    let dir = tempfile::tempdir().unwrap();
    for (primary, alias, expected) in [
        (
            Some("https://custom.example.com/"),
            Some("invalid"),
            "https://custom.example.com",
        ),
        (
            Some(" \t"),
            Some("https://alias.example.com"),
            "https://alias.example.com",
        ),
        (
            None,
            Some("https://alias.example.com/"),
            "https://alias.example.com",
        ),
        (None, None, "http://192.168.1.20:8788"),
    ] {
        let mut cmd = server(&dir);
        if let Some(url) = primary {
            cmd.env("EDDY_SERVER_URL", url);
        }
        if let Some(url) = alias {
            cmd.env("SERVER_URL", url);
        }

        let output = cmd.args(["pairing-code", "5"]).output().unwrap();
        assert!(output.status.success());
        let stdout = String::from_utf8(output.stdout).unwrap();
        let code = stdout.strip_suffix('\n').unwrap();
        assert_eq!(code.len(), 9);
        assert_eq!(code.as_bytes()[4], b'-');
        assert!(code.split('-').all(|part| {
            part.len() == 4
                && part
                    .bytes()
                    .all(|c| c.is_ascii_uppercase() || c.is_ascii_digit())
        }));

        let stderr = String::from_utf8(output.stderr).unwrap();
        let uri = eddy_server::pairing::pairing_uri(expected, code);
        let qr = eddy_server::pairing::qr_terminal(&uri).unwrap();
        assert!(stderr.contains(&format!("{qr}\nserver: {expected}")));
        assert!(stderr.ends_with(&format!("link: {uri}\nvalid for 5 minutes, single use\n")));
        assert_eq!(stderr.contains("auto-detected"), alias.is_none());
    }
}

#[test]
fn invalid_primary_or_alias_fails_before_creating_a_code_or_serving() {
    let dir = tempfile::tempdir().unwrap();
    for command in ["serve", "pairing-code"] {
        for name in ["EDDY_SERVER_URL", "SERVER_URL"] {
            let output = server(&dir)
                .arg(command)
                .env("SERVER_URL", "https://alias.example.com")
                .env(name, "http://user:secret@host")
                .output()
                .unwrap();
            assert!(!output.status.success());
            assert!(output.stdout.is_empty());
            let error = String::from_utf8(output.stderr).unwrap();
            assert!(error.contains(name) && !error.contains("secret"));
            assert!(!dir.path().join("eddy.sqlite3").exists());
        }
    }
}
