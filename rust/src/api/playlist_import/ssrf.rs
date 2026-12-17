use reqwest::blocking::Client;
use reqwest::redirect;
use std::io::Read;
use std::net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr, ToSocketAddrs};
use std::time::Duration;

pub(crate) const MAX_ONLINE_RESPONSE_BYTES: usize = 5 * 1024 * 1024;
pub(crate) const ALLOWED_HOSTS: &[&str] = &[
    "open.spotify.com",
    "music.youtube.com",
    "www.youtube.com",
    "youtube.com",
    "youtu.be",
];

pub(crate) fn validate_target_url(raw_url: &str) -> Result<reqwest::Url, String> {
    let url = reqwest::Url::parse(raw_url).map_err(|e| format!("Invalid URL: {e}"))?;
    validate_parsed_url(&url)?;
    Ok(url)
}

pub(crate) fn validate_parsed_url(url: &reqwest::Url) -> Result<(), String> {
    if url.scheme() != "https" {
        return Err("Only HTTPS URLs are allowed".to_string());
    }
    let port = url.port_or_known_default();
    if port != Some(443) {
        return Err("Only port 443 is allowed".to_string());
    }
    let host = url
        .host_str()
        .map(|h| h.to_ascii_lowercase())
        .ok_or_else(|| "URL missing host".to_string())?;
    if !ALLOWED_HOSTS.contains(&host.as_str()) {
        return Err(format!("Host '{host}' is not in the allowlist"));
    }
    Ok(())
}

pub(crate) fn is_global_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_global_ipv4(v4),
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return is_global_ipv4(mapped);
            }
            is_global_ipv6(v6)
        }
    }
}

fn is_global_ipv4(v4: Ipv4Addr) -> bool {
    let octets = v4.octets();
    let is_cgnat = octets[0] == 100 && (octets[1] & 0b1100_0000) == 64; // 100.64.0.0/10
    let is_benchmark = octets[0] == 198 && (octets[1] == 18 || octets[1] == 19); // 198.18.0.0/15
    let is_this_net = octets[0] == 0; // 0.0.0.0/8

    !v4.is_loopback()
        && !v4.is_private()
        && !v4.is_link_local()
        && !v4.is_unspecified()
        && !v4.is_broadcast()
        && !v4.is_multicast()
        && !v4.is_documentation()
        && !is_cgnat
        && !is_benchmark
        && !is_this_net
}

fn is_global_ipv6(v6: Ipv6Addr) -> bool {
    let segs = v6.segments();
    let is_ula = (segs[0] & 0xfe00) == 0xfc00; // fc00::/7
    let is_link_local = (segs[0] & 0xffc0) == 0xfe80; // fe80::/10
    let is_doc = segs[0] == 0x2001 && segs[1] == 0x0db8; // 2001:db8::/32

    !v6.is_loopback()
        && !v6.is_unspecified()
        && !v6.is_multicast()
        && !is_ula
        && !is_link_local
        && !is_doc
}

pub(crate) fn validate_resolved_addrs(addrs: Vec<SocketAddr>) -> Result<Vec<SocketAddr>, String> {
    if addrs.is_empty() {
        return Err("DNS resolution returned no addresses".to_string());
    }
    for addr in &addrs {
        if !is_global_ip(addr.ip()) {
            return Err(format!("SSRF blocked: non-global IP address {}", addr.ip()));
        }
    }
    Ok(addrs)
}

pub(crate) fn build_ssrf_guarded_client(host: &str) -> Result<Client, String> {
    crate::api::simple::require_online_consent()?;
    let addrs: Vec<SocketAddr> = (host, 443)
        .to_socket_addrs()
        .map_err(|e| format!("DNS resolution failed for {host}: {e}"))?
        .collect();
    let validated = validate_resolved_addrs(addrs)?;

    let policy = redirect::Policy::custom(|attempt| {
        if let Err(error) = crate::api::simple::require_online_consent() {
            return attempt.error(error);
        }
        if attempt.previous().len() >= 5 {
            return attempt.error("Too many redirects (max 5)");
        }
        if let Err(err) = validate_parsed_url(attempt.url()) {
            return attempt.error(err);
        }
        attempt.follow()
    });

    Client::builder()
        .https_only(true)
        .no_proxy()
        .redirect(policy)
        .resolve(host, validated[0])
        .user_agent(concat!("Lirvelo/", env!("CARGO_PKG_VERSION")))
        .connect_timeout(Duration::from_secs(10))
        .timeout(Duration::from_secs(10))
        .build()
        .map_err(|e| format!("Failed to build HTTP client: {e}"))
}

pub(crate) fn read_capped_body(mut resp: reqwest::blocking::Response) -> Result<String, String> {
    if let Some(len) = resp.content_length() {
        if len > MAX_ONLINE_RESPONSE_BYTES as u64 {
            return Err(format!("Response exceeds 5 MiB cap ({len} bytes)"));
        }
    }
    let mut buf = Vec::new();
    let mut limited = (&mut resp).take((MAX_ONLINE_RESPONSE_BYTES + 1) as u64);
    limited
        .read_to_end(&mut buf)
        .map_err(|e| format!("Failed to read HTTP response: {e}"))?;
    if buf.len() > MAX_ONLINE_RESPONSE_BYTES {
        return Err("Response body exceeds 5 MiB cap".to_string());
    }
    String::from_utf8(buf).map_err(|e| format!("Invalid UTF-8 in response: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_non_global_ips_and_ipv4_mapped_ipv6() {
        let blocked = [
            "127.0.0.1",
            "10.0.0.1",
            "192.168.1.1",
            "169.254.169.254",
            "::1",
            "::ffff:127.0.0.1",
            "fc00::1",
        ];
        for raw in blocked {
            let ip: IpAddr = raw.parse().unwrap();
            assert!(!is_global_ip(ip), "Expected {raw} to be rejected");
        }
        assert!(is_global_ip("1.1.1.1".parse().unwrap()));
    }

    #[test]
    fn rejects_non_allowlisted_host_and_non_443_port() {
        assert!(validate_target_url("https://evil.com/playlist/123").is_err());
        assert!(validate_target_url("https://open.spotify.com:8443/playlist/123").is_err());
        assert!(validate_target_url("http://open.spotify.com/playlist/123").is_err());
        assert!(
            validate_target_url("https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M").is_ok()
        );
    }

    #[test]
    fn rejects_mixed_dns_if_any_ip_is_non_global() {
        let addrs = vec![
            SocketAddr::new("1.1.1.1".parse().unwrap(), 443),
            SocketAddr::new("127.0.0.1".parse().unwrap(), 443),
        ];
        assert!(validate_resolved_addrs(addrs).is_err());
    }
}
