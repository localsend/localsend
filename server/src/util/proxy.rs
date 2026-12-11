use axum::http::HeaderMap;
use std::net::{IpAddr, SocketAddr};
use std::str::FromStr;

const FORWARDED_FOR: &str = "x-forwarded-for";

/// Trusted when `TRUSTED_PROXIES` is not set: a reverse proxy on the same host.
/// A remote client never has a loopback peer address, so this does not let
/// anyone who connects directly forge the header.
const DEFAULT_TRUSTED_PROXIES: &str = "127.0.0.1,::1";

/// The reverse proxies whose `X-Forwarded-For` header is believed.
///
/// The header is client-controlled: anyone who reaches the server directly can
/// claim any address, and with it any signaling room. It is therefore only
/// read when the TCP peer is one of these proxies.
#[derive(Debug, Default)]
pub struct TrustedProxies(Vec<IpNet>);

#[derive(Debug)]
struct IpNet {
    addr: IpAddr,
    prefix_len: u8,
}

impl TrustedProxies {
    /// Reads the comma-separated `TRUSTED_PROXIES` environment variable.
    /// Unset means loopback only, empty means that no proxy is trusted.
    pub fn from_env() -> Result<Self, String> {
        match std::env::var("TRUSTED_PROXIES") {
            Ok(value) => Self::parse(&value),
            Err(_) => Ok(Self::loopback()),
        }
    }

    fn loopback() -> Self {
        Self::parse(DEFAULT_TRUSTED_PROXIES).expect("valid default")
    }

    /// Parses a comma-separated list of IP addresses and CIDR ranges.
    pub fn parse(value: &str) -> Result<Self, String> {
        value
            .split(',')
            .map(str::trim)
            .filter(|entry| !entry.is_empty())
            .map(IpNet::parse)
            .collect::<Result<Vec<_>, _>>()
            .map(Self)
    }

    pub fn len(&self) -> usize {
        self.0.len()
    }

    fn contains(&self, ip: IpAddr) -> bool {
        let ip = ip.to_canonical();
        self.0.iter().any(|net| net.contains(ip))
    }

    /// Returns the address of the client behind the trusted proxies.
    ///
    /// Every proxy appends the address it received the request from, so the
    /// chain is walked from the TCP peer backwards and ends at the first
    /// address that is not a trusted proxy. Everything left of that address
    /// was written by the client and is ignored.
    pub fn client_ip(&self, peer: IpAddr, headers: &HeaderMap) -> IpAddr {
        let mut client = peer.to_canonical();
        if !self.contains(client) {
            return client;
        }

        let forwarded = headers
            .get_all(FORWARDED_FOR)
            .iter()
            .filter_map(|value| value.to_str().ok())
            .flat_map(|value| value.split(','))
            .rev();

        for entry in forwarded {
            let Some(ip) = parse_forwarded_entry(entry) else {
                break;
            };

            client = ip;
            if !self.contains(client) {
                break;
            }
        }

        client
    }
}

impl IpNet {
    fn parse(value: &str) -> Result<Self, String> {
        let invalid = || format!("Invalid entry in TRUSTED_PROXIES: {value}");

        let (addr, prefix_len) = match value.split_once('/') {
            Some((addr, prefix_len)) => (addr, Some(prefix_len)),
            None => (value, None),
        };

        let addr = IpAddr::from_str(addr).map_err(|_| invalid())?;
        let max_prefix_len = match addr {
            IpAddr::V4(_) => 32,
            IpAddr::V6(_) => 128,
        };
        let prefix_len = match prefix_len {
            Some(prefix_len) => prefix_len.parse::<u8>().map_err(|_| invalid())?,
            None => max_prefix_len,
        };
        if prefix_len > max_prefix_len {
            return Err(invalid());
        }

        // Candidates are canonicalized, so an IPv4-mapped entry has to be
        // stored as IPv4 to match anything. A shorter prefix reaches beyond
        // the mapped block and stays an IPv6 range.
        if let (IpAddr::V6(v6), IpAddr::V4(v4)) = (addr, addr.to_canonical()) {
            if prefix_len >= 96 && v6.to_ipv4_mapped().is_some() {
                return Ok(Self {
                    addr: IpAddr::V4(v4),
                    prefix_len: prefix_len - 96,
                });
            }
        }

        Ok(Self { addr, prefix_len })
    }

    fn contains(&self, ip: IpAddr) -> bool {
        match (self.addr, ip) {
            (IpAddr::V4(net), IpAddr::V4(ip)) => {
                let mask = u32::MAX
                    .checked_shl(32 - u32::from(self.prefix_len))
                    .unwrap_or(0);
                u32::from(net) & mask == u32::from(ip) & mask
            }
            (IpAddr::V6(net), IpAddr::V6(ip)) => {
                let mask = u128::MAX
                    .checked_shl(128 - u32::from(self.prefix_len))
                    .unwrap_or(0);
                u128::from(net) & mask == u128::from(ip) & mask
            }
            _ => false,
        }
    }
}

/// Parses one `X-Forwarded-For` entry. Some proxies append the port.
fn parse_forwarded_entry(entry: &str) -> Option<IpAddr> {
    let entry = entry.trim();
    IpAddr::from_str(entry)
        .ok()
        .or_else(|| SocketAddr::from_str(entry).ok().map(|addr| addr.ip()))
        .map(|ip| ip.to_canonical())
}

#[cfg(test)]
mod tests {
    use super::*;
    use axum::http::HeaderValue;

    fn ip(value: &str) -> IpAddr {
        IpAddr::from_str(value).unwrap()
    }

    fn headers(values: &[&str]) -> HeaderMap {
        let mut headers = HeaderMap::new();
        for value in values {
            headers.append(FORWARDED_FOR, HeaderValue::from_str(value).unwrap());
        }
        headers
    }

    /// The reported attack: a client that connects directly claims the
    /// address of a victim to join its room.
    #[test]
    fn header_is_ignored_without_trusted_proxies() {
        let trusted = TrustedProxies::default();
        assert_eq!(
            trusted.client_ip(ip("203.0.113.7"), &headers(&["127.0.0.1"])),
            ip("203.0.113.7")
        );
    }

    #[test]
    fn header_is_ignored_from_an_untrusted_peer() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("203.0.113.7"), &headers(&["198.51.100.1"])),
            ip("203.0.113.7")
        );
    }

    #[test]
    fn header_is_used_from_a_trusted_peer() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["198.51.100.1"])),
            ip("198.51.100.1")
        );
    }

    /// The proxy appends the real address, so whatever the client sent in
    /// front of it must not win.
    #[test]
    fn entries_written_by_the_client_are_ignored() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["127.0.0.1, 198.51.100.1"])),
            ip("198.51.100.1")
        );
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["127.0.0.1", "198.51.100.1"])),
            ip("198.51.100.1")
        );
    }

    #[test]
    fn trusted_proxies_in_the_chain_are_skipped() {
        let trusted = TrustedProxies::parse("10.0.0.0/8, 2001:db8::/32").unwrap();
        assert_eq!(
            trusted.client_ip(
                ip("10.0.0.1"),
                &headers(&["127.0.0.1, 198.51.100.1, 2001:db8::5, 10.1.2.3"])
            ),
            ip("198.51.100.1")
        );
    }

    #[test]
    fn peer_is_used_without_a_header() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &HeaderMap::new()),
            ip("10.0.0.1")
        );
    }

    /// An entry that is not an address ends the walk: nothing left of it can
    /// be attributed to a trusted proxy.
    #[test]
    fn walk_stops_at_an_invalid_entry() {
        let trusted = TrustedProxies::parse("10.0.0.0/8").unwrap();
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["198.51.100.1, unknown"])),
            ip("10.0.0.1")
        );
        assert_eq!(
            trusted.client_ip(
                ip("10.0.0.1"),
                &headers(&["198.51.100.1, unknown, 10.0.0.2"])
            ),
            ip("10.0.0.2")
        );
    }

    #[test]
    fn entries_with_a_port_are_parsed() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["198.51.100.1:1234"])),
            ip("198.51.100.1")
        );
        assert_eq!(
            trusted.client_ip(ip("10.0.0.1"), &headers(&["[2001:db8::1]:1234"])),
            ip("2001:db8::1")
        );
    }

    /// A proxy that reaches a dual-stack listener over IPv4 is reported as an
    /// IPv4-mapped IPv6 address.
    #[test]
    fn mapped_ipv4_peer_matches_an_ipv4_entry() {
        let trusted = TrustedProxies::parse("10.0.0.1").unwrap();
        assert_eq!(
            trusted.client_ip(ip("::ffff:10.0.0.1"), &headers(&["198.51.100.1"])),
            ip("198.51.100.1")
        );
    }

    /// An IPv4-mapped entry is the same proxy as its IPv4 form.
    #[test]
    fn mapped_ipv4_entries_match_ipv4_peers() {
        let trusted = TrustedProxies::parse("::ffff:10.0.0.1").unwrap();
        for peer in ["10.0.0.1", "::ffff:10.0.0.1"] {
            assert_eq!(
                trusted.client_ip(ip(peer), &headers(&["198.51.100.1"])),
                ip("198.51.100.1")
            );
        }
        assert!(!trusted.contains(ip("10.0.0.2")));

        let trusted = TrustedProxies::parse("::ffff:10.0.0.0/104").unwrap();
        assert!(trusted.contains(ip("10.255.0.1")));
        assert!(trusted.contains(ip("::ffff:10.255.0.1")));
        assert!(!trusted.contains(ip("11.0.0.1")));

        let trusted = TrustedProxies::parse("::ffff:0.0.0.0/96").unwrap();
        assert!(trusted.contains(ip("203.0.113.7")));
        assert!(!trusted.contains(ip("2001:db8::1")));
    }

    #[test]
    fn cidr_ranges_are_matched() {
        let trusted = TrustedProxies::parse("10.0.0.0/8, 2001:db8::/32, 0.0.0.0/0").unwrap();
        assert_eq!(trusted.len(), 3);

        let trusted = TrustedProxies::parse("10.0.0.0/8, 2001:db8::/32").unwrap();
        assert!(trusted.contains(ip("10.255.0.1")));
        assert!(!trusted.contains(ip("11.0.0.1")));
        assert!(trusted.contains(ip("2001:db8:1::1")));
        assert!(!trusted.contains(ip("2001:db9::1")));

        assert!(TrustedProxies::parse("0.0.0.0/0")
            .unwrap()
            .contains(ip("203.0.113.7")));
        assert!(!TrustedProxies::parse("0.0.0.0/0")
            .unwrap()
            .contains(ip("2001:db8::1")));
        assert!(TrustedProxies::parse("::/0")
            .unwrap()
            .contains(ip("2001:db8::1")));
    }

    /// The default must cover a proxy on the same host and nothing else:
    /// a remote peer keeps its own address whatever it claims.
    #[test]
    fn default_trusts_loopback_only() {
        let trusted = TrustedProxies::loopback();
        for peer in ["127.0.0.1", "::1", "::ffff:127.0.0.1"] {
            assert_eq!(
                trusted.client_ip(ip(peer), &headers(&["198.51.100.1"])),
                ip("198.51.100.1")
            );
        }
        for peer in [
            "203.0.113.7",
            "10.0.0.1",
            "172.17.0.1",
            "192.168.1.1",
            "fe80::1",
        ] {
            assert_eq!(
                trusted.client_ip(ip(peer), &headers(&["127.0.0.1"])),
                ip(peer)
            );
        }
    }

    #[test]
    fn empty_list_trusts_nobody() {
        assert_eq!(TrustedProxies::parse("").unwrap().len(), 0);
        assert_eq!(TrustedProxies::parse(" , ").unwrap().len(), 0);
    }

    #[test]
    fn invalid_entries_are_rejected() {
        assert!(TrustedProxies::parse("proxy.example.com").is_err());
        assert!(TrustedProxies::parse("10.0.0.0/33").is_err());
        assert!(TrustedProxies::parse("2001:db8::/129").is_err());
        assert!(TrustedProxies::parse("10.0.0.0/x").is_err());
    }
}
