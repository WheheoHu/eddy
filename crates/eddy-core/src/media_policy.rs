//! Egress for article images, favicon discovery pages and icons only.
//! In particular, a configured FreshRSS or AI endpoint grants no media access.

use std::collections::HashSet;
use std::net::{IpAddr, Ipv6Addr, SocketAddr};
use std::time::Duration;

use reqwest::{Client, ClientBuilder, Response, header};
use tokio::time::{Instant, timeout_at};
use url::{Host, Origin, Url};

use crate::engine::Inner;
use crate::{EngineError, Result};

const MAX_REDIRECTS: usize = 5;
const CONNECT_TIMEOUT: Duration = Duration::from_secs(15);

#[derive(Clone, Debug, Default)]
pub enum MediaEgressPolicy {
    /// Native engines retain local network access and system proxy settings.
    #[default]
    Unrestricted,
    ServerSafe {
        allowed_private_origins: HashSet<Origin>,
    },
}

impl MediaEgressPolicy {
    /// Parse the server's comma-separated list before opening the data store.
    /// Report the position only: a malformed entry could contain credentials.
    pub fn server_safe(origins: &str) -> std::result::Result<Self, String> {
        let mut allowed_private_origins = HashSet::new();
        if !origins.trim().is_empty() {
            for (index, value) in origins.split(',').enumerate() {
                let origin = parse_origin(value.trim()).ok_or_else(|| {
                    format!(
                        "entry {} must be an exact http(s) origin (scheme, host and optional port)",
                        index + 1
                    )
                })?;
                allowed_private_origins.insert(origin);
            }
        }
        Ok(Self::ServerSafe {
            allowed_private_origins,
        })
    }
}

fn parse_origin(value: &str) -> Option<Origin> {
    // URL parsing alone silently normalizes credentials, empty ports,
    // backslashes and paths like /a/.. that have no place in this setting.
    let (scheme, authority) = value.split_once("://")?;
    if !scheme.eq_ignore_ascii_case("http") && !scheme.eq_ignore_ascii_case("https") {
        return None;
    }
    let authority = authority.strip_suffix('/').unwrap_or(authority);
    if authority.is_empty()
        || authority.ends_with(':')
        || authority.contains(['/', '\\', '@', '?', '#', '*', '%'])
        || value.chars().any(|c| c.is_whitespace() || c.is_control())
    {
        return None;
    }
    let url = Url::parse(value).ok()?;
    validate_url(&url).ok()?;
    if let Some(Host::Domain(host)) = url.host()
        && (host.len() > 254
            || host
                .strip_suffix('.')
                .unwrap_or(host)
                .split('.')
                .any(|label| {
                    label.is_empty()
                        || label.len() > 63
                        || label.starts_with('-')
                        || label.ends_with('-')
                        || !label
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'-')
                }))
    {
        return None;
    }
    Some(url.origin())
}

fn validate_url(url: &Url) -> Result<u16> {
    if matches!(url.scheme(), "http" | "https")
        && url.has_host()
        && url.username().is_empty()
        && url.password().is_none()
        && let Some(port @ 1..) = url.port_or_known_default()
    {
        return Ok(port);
    }
    Err(EngineError::Invalid("媒体地址无效。".into()))
}

fn permitted(ip: IpAddr, allow_private: bool) -> bool {
    // Canonicalize mapped IPv6 before making *any* exceptions. In particular,
    // a private origin may never point at a link-local or metadata address.
    match ip.to_canonical() {
        IpAddr::V4(v4) => {
            let [a, b, ..] = v4.octets();
            if a == 0 || a >= 224 || v4.is_link_local() {
                return false;
            }
            // 198.18.0.0/15 is deliberately accessible for Fake-IP proxies.
            allow_private
                || !(v4.is_loopback() || v4.is_private() || (a == 100 && (64..128).contains(&b)))
        }
        IpAddr::V6(v6) => {
            const METADATA: Ipv6Addr = Ipv6Addr::new(0xfd00, 0xec2, 0, 0, 0, 0, 0, 0x254);
            if v6.is_unspecified()
                || v6.is_multicast()
                || v6.is_unicast_link_local()
                || v6 == METADATA
            {
                return false;
            }
            allow_private || !(v6.is_loopback() || v6.is_unique_local())
        }
    }
}

fn check_addresses(addrs: &[SocketAddr], allow_private: bool) -> Result<()> {
    if addrs.is_empty() {
        return Err(EngineError::Network("无法解析媒体地址。".into()));
    }
    if addrs.iter().any(|a| !permitted(a.ip(), allow_private)) {
        return Err(EngineError::Invalid("不允许访问此媒体地址。".into()));
    }
    Ok(())
}

pub(crate) fn client_builder() -> ClientBuilder {
    Client::builder()
        .redirect(reqwest::redirect::Policy::none())
        .connect_timeout(CONNECT_TIMEOUT)
        .http2_max_header_list_size(eddy_fetch::MAX_HEADER_LIST_BYTES)
        .user_agent(concat!(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) Eddy/",
            env!("CARGO_PKG_VERSION")
        ))
}

fn network_error(e: reqwest::Error) -> EngineError {
    EngineError::Network(e.without_url().to_string())
}

async fn pinned_client(url: &Url, port: u16, allow_private: bool) -> Result<Client> {
    let addrs = match url
        .host()
        .ok_or_else(|| EngineError::Invalid("媒体地址无效。".into()))?
    {
        Host::Ipv4(ip) => vec![SocketAddr::new(ip.into(), port)],
        Host::Ipv6(ip) => vec![SocketAddr::new(ip.into(), port)],
        Host::Domain(name) => tokio::net::lookup_host((name, port))
            .await
            .map_err(|_| EngineError::Network("无法解析媒体地址。".into()))?
            .collect(),
    };
    client_for_addresses(url, &addrs, allow_private)
}

fn client_for_addresses(url: &Url, addrs: &[SocketAddr], allow_private: bool) -> Result<Client> {
    check_addresses(addrs, allow_private)?;
    // One client per hop: no connection pool from an earlier resolution, and
    // no forward proxy performing a second lookup. Keep Host and TLS SNI.
    let mut builder = client_builder().no_proxy();
    if let Some(Host::Domain(name)) = url.host() {
        builder = builder.resolve_to_addrs(name, addrs);
    }
    builder.build().map_err(network_error)
}

impl Inner {
    pub(crate) async fn get_media(
        &self,
        mut url: Url,
        referer: Option<&str>,
        timeout: Duration,
    ) -> Result<Response> {
        let deadline = Instant::now() + timeout;
        let timed_out = || EngineError::Network("媒体请求超时。".into());
        for _ in 0..=MAX_REDIRECTS {
            let port = validate_url(&url)?;
            let client = match &self.options.media_egress_policy {
                MediaEgressPolicy::Unrestricted => self.media_http.clone(),
                MediaEgressPolicy::ServerSafe {
                    allowed_private_origins,
                } => {
                    let allowed = allowed_private_origins.contains(&url.origin());
                    timeout_at(
                        deadline.min(Instant::now() + CONNECT_TIMEOUT),
                        pinned_client(&url, port, allowed),
                    )
                    .await
                    .map_err(|_| timed_out())??
                }
            };
            let remaining = deadline
                .checked_duration_since(Instant::now())
                .ok_or_else(timed_out)?;
            let mut request = client.get(url.clone()).timeout(remaining);
            if let Some(referer) = referer {
                request = request.header(header::REFERER, referer);
            }
            let response = request.send().await.map_err(network_error)?;
            if !matches!(response.status().as_u16(), 301 | 302 | 303 | 307 | 308) {
                return Ok(response);
            }
            url = response
                .headers()
                .get(header::LOCATION)
                .and_then(|location| location.to_str().ok())
                .and_then(|location| url.join(location).ok())
                .ok_or_else(|| EngineError::Invalid("媒体重定向地址无效。".into()))?;
        }
        Err(EngineError::Invalid("媒体重定向次数过多。".into()))
    }
}

/// Count the decoded body, including responses without a Content-Length.
/// Only an actual GIF signature can select the larger article image limit.
pub(crate) async fn read_limited(
    mut response: Response,
    limit: usize,
    gif_limit: usize,
) -> Result<Vec<u8>> {
    let too_large = || EngineError::Invalid("媒体文件太大。".into());
    let length = response.content_length();
    if length.is_some_and(|n| n > limit.max(gif_limit) as u64) {
        return Err(too_large());
    }
    let mut bytes = Vec::new();
    while let Some(chunk) = response.chunk().await.map_err(network_error)? {
        // The six-byte signature can itself span multiple chunks.
        let prefix = chunk.len().min(6usize.saturating_sub(bytes.len()));
        bytes.extend_from_slice(&chunk[..prefix]);
        let cap = if is_gif(&bytes) { gif_limit } else { limit };
        if bytes.len() + (chunk.len() - prefix) > cap
            || (bytes.len() >= 6 && length.is_some_and(|n| n > cap as u64))
        {
            return Err(too_large());
        }
        // Avoid doubling the allocation past the ceiling for large GIFs.
        if bytes.capacity() > cap / 2 && chunk.len() - prefix > bytes.capacity() - bytes.len() {
            bytes.reserve_exact(cap - bytes.len());
        }
        bytes.extend_from_slice(&chunk[prefix..]);
    }
    Ok(bytes)
}

pub(crate) fn is_gif(bytes: &[u8]) -> bool {
    bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a")
}

#[cfg(test)]
mod tests {
    use super::*;
    use wiremock::{Mock, MockServer, ResponseTemplate, matchers::method};

    #[test]
    fn network_boundaries_and_mapped_addresses() {
        for addr in [
            "0.12.3.4",
            "169.254.0.1",
            "169.254.169.254",
            "::ffff:169.254.169.254",
            "224.0.0.1",
            "239.255.255.255",
            "240.0.0.0",
            "255.255.255.255",
            "::",
            "fe80::1",
            "febf::1",
            "fd00:ec2::254",
            "ff02::1",
        ] {
            let ip = addr.parse().unwrap();
            assert!(!permitted(ip, false) && !permitted(ip, true), "{addr}");
        }
        for addr in [
            "127.255.255.255",
            "192.168.1.1",
            "10.0.0.1",
            "172.16.0.1",
            "172.31.255.255",
            "100.64.0.0",
            "100.127.255.255",
            "::ffff:10.0.0.1",
            "::ffff:127.0.0.1",
            "::1",
            "fc00::1",
            "fdff::1",
        ] {
            let ip = addr.parse().unwrap();
            assert!(!permitted(ip, false) && permitted(ip, true), "{addr}");
        }
        for addr in [
            "198.18.0.1",
            "198.19.255.255",
            "::ffff:198.18.0.1",
            "100.63.255.255",
            "100.128.0.1",
            "172.15.255.255",
            "172.32.0.1",
            "2001:db8::1",
        ] {
            assert!(permitted(addr.parse().unwrap(), false), "{addr}");
        }
    }

    #[test]
    fn all_dns_answers_must_be_eligible() {
        let public = "198.18.0.1:80".parse().unwrap();
        let private = "[::1]:80".parse().unwrap();
        let metadata = "169.254.169.254:80".parse().unwrap();
        assert!(check_addresses(&[], false).is_err());
        assert!(check_addresses(&[public, private], false).is_err());
        assert!(check_addresses(&[public, private], true).is_ok());
        assert!(check_addresses(&[public, metadata], true).is_err());
    }

    #[test]
    fn exact_origins_and_strict_startup_errors() {
        let MediaEgressPolicy::ServerSafe {
            allowed_private_origins,
        } = MediaEgressPolicy::server_safe("HTTPS://Blog.LAN:443/, http://[::1]:8080").unwrap()
        else {
            panic!("missing server policy")
        };
        for url in ["https://blog.lan/pic", "http://[::1]:8080/site"] {
            assert!(allowed_private_origins.contains(&Url::parse(url).unwrap().origin()));
        }
        for url in [
            "http://blog.lan:443/",
            "https://blog.lan:444/",
            "https://cdn.blog.lan/",
        ] {
            assert!(!allowed_private_origins.contains(&Url::parse(url).unwrap().origin()));
        }
        for bad in [
            ",",
            "https://a,",
            "https://a,,https://b",
            "a",
            "ftp://host",
            "http:///host",
            "http:example.com/https://host",
            "http://a:",
            "http://a:0",
            "http://a:65536",
            "http://a/path",
            "http://a/path/..",
            "http://a?x",
            "http://a#",
            "http://@a",
            "http://*.lan",
            "http://a\\b",
            "http://b\nlog",
            "http://a..b",
        ] {
            assert!(MediaEgressPolicy::server_safe(bad).is_err(), "{bad:?}");
        }
        let error =
            MediaEgressPolicy::server_safe("http://host,http://user:private@host").unwrap_err();
        assert!(error.contains("entry 2") && !error.contains("user:private"));
    }

    #[tokio::test]
    async fn pinned_host_needs_no_second_lookup_and_gif_bytes_select_the_cap() {
        let site = MockServer::start().await;
        let addr = *site.address();
        let url = Url::parse(&format!("http://media.invalid:{}/", addr.port())).unwrap();
        assert!(client_for_addresses(&url, &[addr], false).is_err());
        let client = client_for_addresses(&url, &[addr], true).unwrap();
        let body = b"GIF89a123456";
        Mock::given(method("GET"))
            .and(wiremock::matchers::header(
                "host",
                format!("media.invalid:{}", addr.port()),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_bytes(body.as_slice()))
            .mount(&site)
            .await;
        let get = || client.get(url.clone()).send();
        assert_eq!(
            read_limited(get().await.unwrap(), 8, 12).await.unwrap(),
            body
        );
        assert!(read_limited(get().await.unwrap(), 8, 11).await.is_err());
    }

    #[tokio::test]
    async fn decoded_size_controls_the_limit() {
        let site = MockServer::start().await;
        // A 24-byte gzip stream expanding to 65 bytes.
        let gzip = [
            31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 115, 116, 164, 16, 0, 0, 110, 174, 247, 252, 65, 0,
            0, 0,
        ];
        Mock::given(method("GET"))
            .respond_with(
                ResponseTemplate::new(200)
                    .insert_header("Content-Encoding", "gzip")
                    .set_body_bytes(gzip),
            )
            .mount(&site)
            .await;
        let client = client_builder().no_proxy().build().unwrap();
        let get = || client.get(site.uri()).send();
        assert!(matches!(
            read_limited(get().await.unwrap(), 64, 120).await,
            Err(EngineError::Invalid(_))
        ));
        assert_eq!(
            read_limited(get().await.unwrap(), 65, 120).await.unwrap(),
            vec![b'A'; 65]
        );
    }
}
