//! Enumeration and filtering of the local network interfaces.

use std::net::{IpAddr, Ipv4Addr};
use std::sync::Mutex;
use std::time::{Duration, Instant};

const VIRTUAL_PATTERNS: &[&str] = &[
    "tun",
    "tap",
    "utun",
    "wintun",
    "wireguard",
    "tailscale",
    "vethernet",
    "docker",
    "veth",
    "vboxnet",
    "vmnet",
    "virbr",
    "hamachi",
    "zerotier",
    "nordlynx",
    "proton",
    "clash",
    "mihomo",
    "sing-box",
    "openvpn",
    "npcap",
    "loopback",
    "wsl",
    "ppp",
];

pub fn is_virtual_interface_name(name: &str) -> bool {
    let lower = name.to_ascii_lowercase();
    VIRTUAL_PATTERNS.iter().any(|p| lower.contains(p))
        || lower == "wg"
        || lower.starts_with("br-")
        || (lower.starts_with("wg")
            && lower
                .as_bytes()
                .get(2)
                .is_some_and(|b| b.is_ascii_digit() || *b == b'-' || *b == b'_'))
}

fn is_private_lan_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            !v4.is_loopback()
                && !v4.is_unspecified()
                && !v4.is_multicast()
                && (v4.is_private() || v4.is_link_local())
        }
        IpAddr::V6(v6) => {
            !v6.is_loopback()
                && !v6.is_unspecified()
                && !v6.is_multicast()
                && (v6.segments()[0] & 0xfe00) == 0xfc00
        }
    }
}

fn select_local_address_for_target(
    target: IpAddr,
    candidates: &[(IpAddr, u8, bool)],
) -> Option<IpAddr> {
    if !is_private_lan_ip(target) {
        return None;
    }
    candidates
        .iter()
        .filter(|&&(addr, prefix, _)| match (target, addr) {
            (IpAddr::V4(a), IpAddr::V4(b)) if prefix > 0 && prefix <= 32 => {
                let mask = u32::MAX.checked_shl(32 - u32::from(prefix)).unwrap_or(0);
                (u32::from(a) & mask) == (u32::from(b) & mask)
            }
            (IpAddr::V6(a), IpAddr::V6(b)) if prefix > 0 && prefix <= 128 => {
                let mask = u128::MAX.checked_shl(128 - u32::from(prefix)).unwrap_or(0);
                (u128::from(a) & mask) == (u128::from(b) & mask)
            }
            _ => false,
        })
        .max_by_key(|&&(_, prefix, is_virtual)| (!is_virtual, prefix))
        .map(|&(addr, _, _)| addr)
}

static LOCAL_ADDR_CACHE: Mutex<Option<(Instant, Vec<(IpAddr, u8, bool)>)>> = Mutex::new(None);

pub fn select_local_address_for_host(host: &str) -> Option<IpAddr> {
    let trimmed = host.trim().trim_start_matches('[').trim_end_matches(']');
    if trimmed.contains('%') {
        return None;
    }
    let target: IpAddr = trimmed.parse().ok()?;
    if !is_private_lan_ip(target) {
        return None;
    }
    let now = Instant::now();
    if let Ok(guard) = LOCAL_ADDR_CACHE.lock() {
        if let Some((at, cached)) = guard.as_ref() {
            if now.duration_since(*at) < Duration::from_secs(2) {
                return select_local_address_for_target(target, cached);
            }
        }
    }
    let candidates: Vec<(IpAddr, u8, bool)> = if_addrs::get_if_addrs()
        .ok()?
        .into_iter()
        .filter(|i| !i.is_loopback())
        .map(|i| {
            let (addr, prefix) = match i.addr {
                if_addrs::IfAddr::V4(v4) => (
                    IpAddr::V4(v4.ip),
                    u32::from(v4.netmask).leading_ones() as u8,
                ),
                if_addrs::IfAddr::V6(v6) => (
                    IpAddr::V6(v6.ip),
                    u128::from(v6.netmask).leading_ones() as u8,
                ),
            };
            (addr, prefix, is_virtual_interface_name(&i.name))
        })
        .collect();
    let selected = select_local_address_for_target(target, &candidates);
    if let Ok(mut guard) = LOCAL_ADDR_CACHE.lock() {
        *guard = Some((now, candidates));
    }
    selected
}

/// Restricts the network interfaces that are used.
///
/// Filters are matched against every address of an interface. A `*` matches one
/// or more characters that are not a `.`, so `192.168.1.*` matches
/// `192.168.1.42` but not `192.168.10.1`.
#[derive(Clone, Debug, Default)]
pub struct InterfaceFilter {
    /// When set, only interfaces with a matching address are used.
    pub whitelist: Option<Vec<String>>,

    /// When set, interfaces with a matching address are skipped.
    pub blacklist: Option<Vec<String>>,
}

impl InterfaceFilter {
    /// Returns `true` when an interface with the given addresses must not be used.
    pub fn is_ignored(&self, addresses: &[IpAddr]) -> bool {
        if let Some(whitelist) = &self.whitelist {
            if !any_address_matches(addresses, whitelist) {
                return true;
            }
        }

        if let Some(blacklist) = &self.blacklist {
            if any_address_matches(addresses, blacklist) {
                return true;
            }
        }

        false
    }
}

/// Returns `true` when at least one of `addresses` matches at least one of `patterns`.
fn any_address_matches(addresses: &[IpAddr], patterns: &[String]) -> bool {
    addresses.iter().any(|address| {
        let address = address.to_string();
        patterns
            .iter()
            .any(|pattern| matches_ip_filter(pattern, &address))
    })
}

/// Matches the whole address against a filter pattern.
fn matches_ip_filter(pattern: &str, address: &str) -> bool {
    match pattern.split_once('*') {
        None => pattern == address,
        Some((prefix, rest)) => {
            let Some(remainder) = address.strip_prefix(prefix) else {
                return false;
            };

            // `*` must consume at least one character and may not cross a `.`.
            let max_len = remainder
                .find('.')
                .unwrap_or(remainder.len())
                .min(remainder.len());

            (1..=max_len).any(|len| matches_ip_filter(rest, &remainder[len..]))
        }
    }
}

/// A local IPv4 address that a multicast socket can be bound to.
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct LocalInterfaceV4 {
    /// The name of the interface, only used for logging.
    pub(crate) name: String,

    /// The IPv4 address of the interface, used to join the multicast group.
    pub(crate) address: Ipv4Addr,
}

/// A local interface that an IPv6 multicast socket can be bound to.
///
/// IPv6 group membership is joined per interface rather than per address, so a
/// single socket per interface covers all of its IPv6 addresses.
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct LocalInterfaceV6 {
    /// The name of the interface, only used for logging.
    pub(crate) name: String,

    /// The index of the interface, used to join the multicast group.
    pub(crate) index: u32,
}

/// The local network interfaces that multicast sockets can be bound to.
pub(crate) struct LocalInterfaces {
    /// One entry per IPv4 address of an interface.
    pub(crate) v4: Vec<LocalInterfaceV4>,

    /// One entry per interface that has at least one IPv6 address.
    pub(crate) v6: Vec<LocalInterfaceV6>,
}

/// Returns the addresses of all non-loopback interfaces that pass `filter`.
pub(crate) fn local_interfaces(filter: &InterfaceFilter) -> std::io::Result<LocalInterfaces> {
    struct Entry {
        name: String,
        index: Option<u32>,
        addresses: Vec<IpAddr>,
    }

    // Filters apply to an interface as a whole, so all of its addresses have to
    // be known before any of them can be accepted.
    let mut by_name: Vec<Entry> = Vec::new();
    for interface in if_addrs::get_if_addrs()? {
        if interface.is_loopback() {
            continue;
        }

        match by_name
            .iter_mut()
            .find(|entry| entry.name == interface.name)
        {
            Some(entry) => {
                entry.index = entry.index.or(interface.index);
                entry.addresses.push(interface.ip());
            }
            None => by_name.push(Entry {
                name: interface.name.clone(),
                index: interface.index,
                addresses: vec![interface.ip()],
            }),
        }
    }

    let mut result = LocalInterfaces {
        v4: Vec::new(),
        v6: Vec::new(),
    };
    for entry in by_name {
        if filter.is_ignored(&entry.addresses) {
            tracing::debug!(
                "Ignoring network interface {} ({:?})",
                entry.name,
                entry.addresses
            );
            continue;
        }

        let mut has_v6 = false;
        for address in &entry.addresses {
            match address {
                // IPv4 group membership is joined per address.
                IpAddr::V4(address) => result.v4.push(LocalInterfaceV4 {
                    name: entry.name.clone(),
                    address: *address,
                }),
                IpAddr::V6(_) => has_v6 = true,
            }
        }

        if has_v6 {
            match entry.index {
                Some(index) => result.v6.push(LocalInterfaceV6 {
                    name: entry.name,
                    index,
                }),
                // Joining an IPv6 group requires the interface index.
                None => tracing::debug!(
                    "Interface {} has no index, not using it for IPv6 multicast",
                    entry.name
                ),
            }
        }
    }

    result
        .v4
        .sort_by_key(|entry| is_virtual_interface_name(&entry.name));
    result
        .v6
        .sort_by_key(|entry| is_virtual_interface_name(&entry.name));

    Ok(result)
}

/// The IPv4 addresses of all usable (non-loopback, unfiltered) local
/// interfaces, e.g. the subnets to fall back-scan when multicast is silent.
pub fn local_interface_addresses(filter: &InterfaceFilter) -> std::io::Result<Vec<Ipv4Addr>> {
    Ok(local_interfaces(filter)?
        .v4
        .into_iter()
        .map(|interface| interface.address)
        .collect())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(address: &str) -> IpAddr {
        address.parse().unwrap()
    }

    #[test]
    fn test_exact_pattern() {
        assert!(matches_ip_filter("192.168.1.42", "192.168.1.42"));
        assert!(!matches_ip_filter("192.168.1.42", "192.168.1.43"));
    }

    #[test]
    fn test_wildcard_does_not_cross_dots() {
        assert!(matches_ip_filter("192.168.1.*", "192.168.1.42"));
        assert!(!matches_ip_filter("192.168.1.*", "192.168.1.42.1"));
        assert!(!matches_ip_filter("192.168.*", "192.168.1.42"));
        assert!(matches_ip_filter("192.168.*.42", "192.168.1.42"));
    }

    #[test]
    fn test_wildcard_requires_at_least_one_character() {
        assert!(!matches_ip_filter("192.168.1.*", "192.168.1."));
    }

    #[test]
    fn test_multiple_wildcards() {
        assert!(matches_ip_filter("192.*.*.42", "192.168.1.42"));
        assert!(!matches_ip_filter("192.*.*.42", "192.168.1.43"));
    }

    #[test]
    fn test_ipv6_wildcard() {
        assert!(matches_ip_filter("1::1:*:3", "1::1:2:3"));
        assert!(!matches_ip_filter("1::1:*:3", "1::1:2:4"));
    }

    #[test]
    fn test_no_filter_accepts_everything() {
        let filter = InterfaceFilter::default();
        assert!(!filter.is_ignored(&[ip("192.168.1.42")]));
    }

    #[test]
    fn test_whitelist_skips_non_matching_interfaces() {
        let filter = InterfaceFilter {
            whitelist: Some(vec!["192.168.1.*".to_string()]),
            blacklist: None,
        };

        assert!(!filter.is_ignored(&[ip("192.168.1.42")]));
        assert!(filter.is_ignored(&[ip("10.0.0.1")]));
        // A single matching address is enough to keep the interface.
        assert!(!filter.is_ignored(&[ip("10.0.0.1"), ip("192.168.1.42")]));
    }

    #[test]
    fn test_blacklist_skips_matching_interfaces() {
        let filter = InterfaceFilter {
            whitelist: None,
            blacklist: Some(vec!["10.0.0.*".to_string()]),
        };

        assert!(!filter.is_ignored(&[ip("192.168.1.42")]));
        assert!(filter.is_ignored(&[ip("10.0.0.1")]));
        // A single matching address is enough to drop the interface.
        assert!(filter.is_ignored(&[ip("192.168.1.42"), ip("10.0.0.1")]));
    }

    #[test]
    fn test_blacklist_wins_over_whitelist() {
        let filter = InterfaceFilter {
            whitelist: Some(vec!["192.168.*.*".to_string()]),
            blacklist: Some(vec!["192.168.1.*".to_string()]),
        };

        assert!(!filter.is_ignored(&[ip("192.168.2.42")]));
        assert!(filter.is_ignored(&[ip("192.168.1.42")]));
    }

    #[test]
    fn test_virtual_and_local_address_selection() {
        assert!(is_virtual_interface_name("Tailscale"));
        assert!(is_virtual_interface_name("wg0"));
        assert!(is_virtual_interface_name("vEthernet (WSL)"));
        assert!(!is_virtual_interface_name("Wi-Fi"));
        assert!(!is_virtual_interface_name("eth0"));

        let candidates = [
            (ip("192.168.0.10"), 24, false),
            (ip("192.168.0.50"), 24, true),
            (ip("192.168.0.130"), 25, false),
        ];
        assert_eq!(
            select_local_address_for_target(ip("192.168.0.2"), &candidates),
            Some(ip("192.168.0.10"))
        );
        let reversed_candidates = [
            (ip("192.168.0.50"), 24, true),
            (ip("192.168.0.10"), 24, false),
            (ip("192.168.0.130"), 25, false),
        ];
        assert_eq!(
            select_local_address_for_target(ip("192.168.0.2"), &reversed_candidates),
            Some(ip("192.168.0.10"))
        );
        assert_eq!(
            select_local_address_for_target(ip("192.168.0.200"), &candidates),
            Some(ip("192.168.0.130"))
        );
        assert_eq!(
            select_local_address_for_target(ip("192.168.1.2"), &candidates),
            None
        );
        assert_eq!(
            select_local_address_for_target(ip("127.0.0.1"), &candidates),
            None
        );
        assert_eq!(
            select_local_address_for_target(ip("100.64.0.2"), &candidates),
            None
        );
    }
}
