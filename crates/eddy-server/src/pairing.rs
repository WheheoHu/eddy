//! Resolve the server origin a new device should contact and encode the
//! same single-use link for the admin page and the terminal.

use std::fmt::Write;
use std::net::{IpAddr, Ipv4Addr, SocketAddr, UdpSocket};

use axum::http::{HeaderMap, uri::Authority};
use qrcode::{Color, EcLevel, QrCode, render::unicode::Dense1x2};
use url::{Host, Url};

/// Eddy's API paths are rooted at the origin. Never echo the input in an
/// error since a misconfigured URL could contain credentials.
pub fn parse_server_url(raw: &str) -> Result<String, String> {
    let raw = raw.trim();
    let url = Url::parse(raw).map_err(|_| "expected an HTTP or HTTPS server URL")?;
    if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
        return Err("expected an HTTP or HTTPS server URL with a host".into());
    }
    if !url.username().is_empty() || url.password().is_some() || raw.contains('@') {
        return Err("server URL must not include credentials".into());
    }
    if url.query().is_some() || url.fragment().is_some() {
        return Err("server URL must not include a query or fragment".into());
    }
    // Url normalizes dot segments, backslashes and some control characters.
    // Reject these before accepting what might now look like a bare origin.
    let (_, rest) = raw
        .split_once("://")
        .ok_or("expected scheme://host[:port]")?;
    if !matches!(url.path(), "" | "/")
        || rest.strip_suffix('/').unwrap_or(rest).contains(['/', '\\'])
        || raw.contains(char::is_control)
    {
        return Err("server URL must point to the root, without a subpath".into());
    }
    Ok(url.origin().ascii_serialization())
}

pub fn server_url_from_env() -> Result<Option<String>, String> {
    for name in ["EDDY_SERVER_URL", "SERVER_URL"] {
        match std::env::var(name) {
            Ok(raw) if !raw.trim().is_empty() => {
                return parse_server_url(&raw)
                    .map(Some)
                    .map_err(|e| format!("{name}: {e}"));
            }
            Err(std::env::VarError::NotUnicode(_)) => return Err(format!("{name} must be UTF-8")),
            _ => {}
        }
    }
    Ok(None)
}

#[derive(Debug, PartialEq, Eq)]
pub struct ResolvedServerUrl {
    pub url: String,
    pub source: &'static str,
}

impl ResolvedServerUrl {
    fn configured(url: &str) -> Self {
        Self {
            url: url.into(),
            source: "configured",
        }
    }

    fn ip(scheme: &str, ip: IpAddr, port: u16) -> Self {
        let addr = SocketAddr::new(ip, port);
        let url = Url::parse(&format!("{scheme}://{addr}")).expect("valid socket address");
        Self {
            url: url.origin().ascii_serialization(),
            source: if ip.is_loopback() {
                "loopback"
            } else {
                "lan_ip"
            },
        }
    }
}

/// Ask the OS which interface it would route through. UDP connect selects
/// a local address without transmitting a datagram.
pub fn detect_lan_ipv4() -> Option<Ipv4Addr> {
    let socket = UdpSocket::bind("0.0.0.0:0").ok()?;
    for dest in ["192.0.2.1:80", "10.255.255.255:80"] {
        if socket.connect(dest).is_ok()
            && let Ok(SocketAddr::V4(addr)) = socket.local_addr()
        {
            let ip = *addr.ip();
            if !ip.is_loopback() && !ip.is_unspecified() && !ip.is_link_local() {
                return Some(ip);
            }
        }
    }
    None
}

fn lan_ip(publish_address: Option<&str>, detect: fn() -> Option<Ipv4Addr>) -> Option<IpAddr> {
    publish_address
        .and_then(|s| s.trim().parse::<IpAddr>().ok())
        .filter(|ip| !ip.is_loopback() && !ip.is_unspecified())
        .or_else(|| detect().map(IpAddr::V4))
}

fn first_header<'a>(headers: &'a HeaderMap, name: &str) -> Option<&'a str> {
    let item = headers.get(name)?.to_str().ok()?.split(',').next()?.trim();
    (!item.is_empty()).then_some(item)
}

// Parse as an HTTP authority first so a path, userinfo or a second origin
// cannot be normalized away. Keep explicit ports, even for :80 and :443.
fn host_url(scheme: &str, host: &str) -> Option<(Url, Option<u16>)> {
    let authority = host.parse::<Authority>().ok()?;
    if host.contains(['@', '*', ',']) || host.ends_with(':') {
        return None;
    }
    let url = Url::parse(&format!("{scheme}://{authority}")).ok()?;
    Some((url, authority.port_u16()))
}

fn is_local(url: &Url) -> bool {
    match url.host() {
        Some(Host::Domain(name)) => name.trim_end_matches('.') == "localhost",
        Some(Host::Ipv4(ip)) => ip.is_loopback() || ip.is_unspecified(),
        Some(Host::Ipv6(ip)) => ip.is_loopback() || ip.is_unspecified(),
        None => true,
    }
}

pub fn resolve_for_request(
    configured: Option<&str>,
    headers: &HeaderMap,
    fallback_port: u16,
) -> ResolvedServerUrl {
    if let Some(url) = configured {
        return ResolvedServerUrl::configured(url);
    }
    request_origin(headers, fallback_port, || {
        lan_ip(
            std::env::var("EDDY_PUBLISH_ADDRESS").ok().as_deref(),
            detect_lan_ipv4,
        )
    })
}

fn request_origin(
    headers: &HeaderMap,
    fallback_port: u16,
    local_ip: impl FnOnce() -> Option<IpAddr>,
) -> ResolvedServerUrl {
    let scheme = if first_header(headers, "x-forwarded-proto")
        .is_some_and(|v| v.eq_ignore_ascii_case("https"))
    {
        "https"
    } else {
        "http"
    };
    let host =
        first_header(headers, "x-forwarded-host").or_else(|| headers.get("host")?.to_str().ok());
    if let Some((url, port)) = host.and_then(|v| host_url(scheme, v)) {
        let local = is_local(&url);
        if local && let Some(ip) = local_ip() {
            return ResolvedServerUrl::ip(scheme, ip, port.unwrap_or(fallback_port));
        }
        return ResolvedServerUrl {
            url: url.origin().ascii_serialization(),
            source: if local { "loopback" } else { "request" },
        };
    }
    ResolvedServerUrl::ip(
        "http",
        local_ip().unwrap_or(Ipv4Addr::LOCALHOST.into()),
        fallback_port,
    )
}

pub(crate) fn bind_port(bind: &str) -> u16 {
    bind.rsplit_once(':')
        .and_then(|(_, port)| port.parse().ok())
        .unwrap_or(8080)
}

pub fn resolve_for_cli(
    configured: Option<&str>,
    bind: &str,
    publish_address: Option<&str>,
) -> ResolvedServerUrl {
    if let Some(url) = configured {
        return ResolvedServerUrl::configured(url);
    }
    cli_origin(bind, publish_address, detect_lan_ipv4)
}

fn cli_origin(
    bind: &str,
    publish_address: Option<&str>,
    detect: fn() -> Option<Ipv4Addr>,
) -> ResolvedServerUrl {
    let port = bind_port(bind);
    if let Some((mut url, _)) = host_url("http", bind)
        && !is_local(&url)
    {
        url.set_port(Some(port))
            .expect("HTTP origin supports ports");
        return ResolvedServerUrl {
            url: url.origin().ascii_serialization(),
            source: "lan_ip",
        };
    }
    let ip = lan_ip(publish_address, detect).unwrap_or(Ipv4Addr::LOCALHOST.into());
    ResolvedServerUrl::ip("http", ip, port)
}

pub fn pairing_uri(server_url: &str, code: &str) -> String {
    let mut uri = Url::parse("eddy://pair").expect("valid pairing URI");
    uri.query_pairs_mut()
        .append_pair("url", server_url)
        .append_pair("code", code.trim());
    uri.into()
}

fn qr(payload: &str) -> Result<QrCode, String> {
    QrCode::with_error_correction_level(payload.as_bytes(), EcLevel::M)
        .map_err(|e| format!("Could not encode pairing QR code: {e}"))
}

/// ViewBox side length and one SVG path, one rectangle per dark run.
pub fn qr_svg_path(payload: &str) -> Result<(u32, String), String> {
    const QUIET: usize = 4;
    let code = qr(payload)?;
    let width = code.width();
    let mut path = String::new();
    for y in 0..width {
        let mut x = 0;
        while x < width {
            if code[(x, y)] == Color::Light {
                x += 1;
                continue;
            }
            let start = x;
            while x < width && code[(x, y)] == Color::Dark {
                x += 1;
            }
            let run = x - start;
            write!(path, "M{} {}h{run}v1h-{run}z", start + QUIET, y + QUIET).unwrap();
        }
    }
    Ok(((width + 2 * QUIET) as u32, path))
}

pub fn qr_terminal(payload: &str) -> Result<String, String> {
    Ok(qr(payload)?
        .render::<Dense1x2>()
        .quiet_zone(true)
        .light_color(Dense1x2::Light)
        .dark_color(Dense1x2::Dark)
        .build())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn check(actual: ResolvedServerUrl, url: &str, source: &str) {
        assert_eq!(actual.url, url);
        assert_eq!(actual.source, source);
    }

    #[test]
    fn server_url_is_a_normalized_http_origin() {
        for (raw, expected) in [
            ("https://eddy.example.com", "https://eddy.example.com"),
            (
                " HTTPS://Eddy.Example.com:443/ ",
                "https://eddy.example.com",
            ),
            ("http://192.168.1.20:8787/", "http://192.168.1.20:8787"),
            ("http://[fd00::1]:80/", "http://[fd00::1]"),
        ] {
            assert_eq!(parse_server_url(raw).unwrap(), expected);
        }
    }

    #[test]
    fn invalid_server_urls_fail_without_leaking_credentials() {
        for raw in [
            "",
            "eddy.example.com",
            "https://",
            "https:host",
            "ftp://host",
            "http://alice@host",
            "http://alice:secret@host",
            "http://:secret@host",
            "https://host?",
            "https://host?q=secret",
            "https://host#secret",
            "http://host/path",
            "http://host/path/..",
            "http://host//",
            "http://ho\nst",
            "http://host:65536",
        ] {
            assert!(!parse_server_url(raw).unwrap_err().contains("secret"));
        }
    }

    #[test]
    fn admin_prefers_configured_then_first_proxy_host_then_host() {
        let mut headers = HeaderMap::new();
        headers.insert("host", "192.168.1.20:8787".parse().unwrap());
        check(
            resolve_for_request(None, &headers, 8080),
            "http://192.168.1.20:8787",
            "request",
        );
        headers.insert("x-forwarded-proto", "HTTPS, http".parse().unwrap());
        headers.insert("x-forwarded-host", ", proxy".parse().unwrap());
        check(
            resolve_for_request(None, &headers, 8080),
            "https://192.168.1.20:8787",
            "request",
        );
        headers.insert(
            "x-forwarded-host",
            "Eddy.Example.com:443, proxy".parse().unwrap(),
        );
        check(
            resolve_for_request(None, &headers, 8080),
            "https://eddy.example.com",
            "request",
        );
        let configured = "https://custom.example.com:8443";
        check(
            resolve_for_request(Some(configured), &headers, 8080),
            configured,
            "configured",
        );
    }

    #[test]
    fn loopback_substitution_keeps_explicit_ports_and_scheme() {
        let mut headers = HeaderMap::new();
        let published = || lan_ip(Some("192.168.1.20"), || panic!("unexpected detection"));
        headers.insert("host", "127.0.0.1:8787".parse().unwrap());
        check(
            request_origin(&headers, 8080, published),
            "http://192.168.1.20:8787",
            "lan_ip",
        );
        check(
            request_origin(&headers, 8080, || None),
            "http://127.0.0.1:8787",
            "loopback",
        );
        headers.insert("host", "localhost".parse().unwrap());
        headers.insert("x-forwarded-proto", "https".parse().unwrap());
        check(
            request_origin(&headers, 8443, published),
            "https://192.168.1.20:8443",
            "lan_ip",
        );
        headers.insert("host", "[::1]:443".parse().unwrap());
        check(
            request_origin(&headers, 8443, published),
            "https://192.168.1.20",
            "lan_ip",
        );
    }

    #[test]
    fn missing_or_malformed_hosts_cannot_supply_a_pairing_origin() {
        let mut headers = HeaderMap::new();
        check(
            request_origin(&headers, 8788, || None),
            "http://127.0.0.1:8788",
            "loopback",
        );
        for raw in [
            "user@host",
            "foo/path",
            "foo/",
            "foo/..",
            "foo?query",
            "foo#fragment",
            r"foo\bar",
            "bad host",
            "foo:123456",
            "foo,bar",
            "foo:",
        ] {
            headers.insert("host", raw.parse().unwrap());
            check(
                request_origin(&headers, 8788, || Some([10, 0, 0, 1].into())),
                "http://10.0.0.1:8788",
                "lan_ip",
            );
        }
        assert!(host_url("http", "foo\r\nhost: bar").is_none());
    }

    #[test]
    fn cli_prefers_configured_then_bind_then_published_address() {
        let bind = "192.168.1.20:8788";
        let published = Some("10.0.0.1");
        let configured = "https://eddy.example.com";
        check(
            resolve_for_cli(Some(configured), bind, published),
            configured,
            "configured",
        );
        check(
            resolve_for_cli(None, bind, published),
            "http://192.168.1.20:8788",
            "lan_ip",
        );
        check(
            resolve_for_cli(None, "0.0.0.0:8080", published),
            "http://10.0.0.1:8080",
            "lan_ip",
        );
        check(
            resolve_for_cli(None, "[::]:80", Some("fd00::a")),
            "http://[fd00::a]",
            "lan_ip",
        );
        check(
            resolve_for_cli(None, "[fd00::b]:8081", None),
            "http://[fd00::b]:8081",
            "lan_ip",
        );
    }

    #[test]
    fn cli_can_detect_lan_or_fall_back_to_loopback_offline() {
        for publish in [None, Some("127.0.0.1"), Some("::"), Some("not an IP")] {
            check(
                cli_origin("localhost:8788", publish, || Some([10, 0, 0, 2].into())),
                "http://10.0.0.2:8788",
                "lan_ip",
            );
            check(
                cli_origin("0.0.0.0:8788", publish, || None),
                "http://127.0.0.1:8788",
                "loopback",
            );
        }
        check(
            cli_origin("", None, || None),
            "http://127.0.0.1:8080",
            "loopback",
        );
    }

    #[test]
    fn link_encodes_origin_then_trimmed_code() {
        assert_eq!(
            pairing_uri("https://eddy.example.com", " ABCD-EFGH\n"),
            "eddy://pair?url=https%3A%2F%2Feddy.example.com&code=ABCD-EFGH"
        );
        assert_eq!(
            pairing_uri("http://[fd00::1]:8788", "AB&CD"),
            "eddy://pair?url=http%3A%2F%2F%5Bfd00%3A%3A1%5D%3A8788&code=AB%26CD"
        );
    }

    #[test]
    fn svg_and_half_blocks_draw_the_same_modules_with_a_quiet_zone() {
        let uri = pairing_uri("https://eddy.example.com", "ABCD-EFGH");
        let (size, path) = qr_svg_path(&uri).unwrap();
        assert!(size >= 29 && path.starts_with("M4 4h7v1h-7z"));
        let size = size as usize;
        let mut pixels = vec![vec![false; size]; size];
        for rect in path.split_terminator('z') {
            let (xy, run) = rect.strip_prefix('M').unwrap().split_once('h').unwrap();
            let (x, y) = xy.split_once(' ').unwrap();
            let (x, y) = (x.parse::<usize>().unwrap(), y.parse::<usize>().unwrap());
            let (width, back) = run.split_once("v1h-").unwrap();
            assert_eq!(width, back);
            let end = x + width.parse::<usize>().unwrap();
            assert!(x >= 4 && end <= size - 4 && (4..size - 4).contains(&y));
            pixels[y][x..end].fill(true);
        }

        let terminal = qr_terminal(&uri).unwrap();
        assert!(terminal.contains('▀') && terminal.contains('▄'));
        assert_eq!(terminal.lines().count(), size.div_ceil(2));
        for (row, line) in terminal.lines().enumerate() {
            assert_eq!(line.chars().count(), size);
            for (x, c) in line.chars().enumerate() {
                assert_eq!(pixels[row * 2][x], matches!(c, '▀' | '█'));
                if row * 2 + 1 < size {
                    assert_eq!(pixels[row * 2 + 1][x], matches!(c, '▄' | '█'));
                }
            }
        }
        assert!(qr_svg_path(&"a".repeat(5000)).is_err());
        assert!(qr_terminal(&"a".repeat(5000)).is_err());
    }
}
