use std::net::IpAddr;

pub(crate) fn get_ip_group(ip: IpAddr) -> String {
    // An IPv4 peer that reaches a dual-stack listener is reported as an
    // IPv4-mapped IPv6 address (`::ffff:a.b.c.d`). It is an IPv4 peer: the
    // first four segments of the mapped form are zero for every such address,
    // so grouping it as IPv6 would put unrelated peers, loopback included,
    // into one room. The core crate canonicalizes for the same reason, see
    // `ConnectionLimiter::try_acquire`.
    match ip.to_canonical() {
        IpAddr::V4(ip) => {
            // IPv4: Each IP address is already a group.
            ip.to_string()
        }
        IpAddr::V6(ip) => {
            // IPv6: We treat /64 as a group.
            let segments = ip.segments();
            format!(
                "{:x}:{:x}:{:x}:{:x}",
                segments[0], segments[1], segments[2], segments[3]
            )
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::str::FromStr;

    #[test]
    fn test_get_ip_group() {
        assert_eq!(
            get_ip_group(IpAddr::from_str("1.2.3.4").unwrap()),
            "1.2.3.4"
        );
        assert_eq!(
            get_ip_group(IpAddr::from_str("1:2:3:4:5:6:7:8").unwrap()),
            "1:2:3:4"
        );
        assert_eq!(
            get_ip_group(IpAddr::from_str("a:b:c:d:e:f:0:1").unwrap()),
            "a:b:c:d"
        );
    }

    /// An IPv4 client that reaches a dual-stack listener is reported as an
    /// IPv4-mapped IPv6 address. It is an IPv4 peer, so it must be grouped by
    /// that address — not by the first four segments of the mapped form, which
    /// are zero for every mapped address.
    #[test]
    fn test_ipv4_mapped_ipv6_is_grouped_by_its_ipv4_address() {
        assert_eq!(
            get_ip_group(IpAddr::from_str("::ffff:1.2.3.4").unwrap()),
            "1.2.3.4"
        );
        assert_ne!(
            get_ip_group(IpAddr::from_str("::ffff:1.2.3.4").unwrap()),
            get_ip_group(IpAddr::from_str("::ffff:5.6.7.8").unwrap())
        );
    }

    /// Loopback shares the zero prefix with every IPv4-mapped address, so a
    /// mapped peer must not end up in the same room as `::1`.
    #[test]
    fn test_loopback_does_not_share_a_group_with_a_mapped_peer() {
        assert_ne!(
            get_ip_group(IpAddr::from_str("::1").unwrap()),
            get_ip_group(IpAddr::from_str("::ffff:1.2.3.4").unwrap())
        );
    }
}
