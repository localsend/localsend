//! Limits on the connections being served, in total and per peer.

use std::collections::HashMap;
use std::net::IpAddr;
use std::sync::{Arc, Mutex};
use std::time::Instant;
use tokio_util::sync::CancellationToken;

/// How many connections are served at once. Protects the descriptors of the
/// process (which the application shares) against many peers together.
pub(crate) const MAX_CONNECTIONS: usize = 64;

/// How many connections a single peer may hold, so that one peer cannot take
/// every slot. Real peers use a few: a sender uploads up to
/// [PARALLEL_UPLOADS] files in parallel and browsers open up to six
/// connections per host.
pub(crate) const MAX_CONNECTIONS_PER_IP: usize = 16;

/// How many files a sender is told it may upload in parallel. Fewer than
/// [MAX_CONNECTIONS_PER_IP], because the sender holds other connections
/// beside its uploads, and a connection above the limit is closed without an
/// answer.
pub(crate) const PARALLEL_UPLOADS: u32 = 12;

const _: () = assert!((PARALLEL_UPLOADS as usize) < MAX_CONNECTIONS_PER_IP);

#[derive(Debug, PartialEq, Eq)]
pub(crate) enum LimitReached {
    Total,
    PerIp,
}

pub(crate) struct ConnectionLimiter {
    max_total: usize,
    max_per_ip: usize,
    counts: Mutex<Counts>,
}

#[derive(Default)]
struct Counts {
    per_ip: HashMap<IpAddr, usize>,
    connections: HashMap<u64, Connection>,
    next_id: u64,
    /// Replaced connections that still send the rest of their last response.
    /// They no longer hold a slot, so their number is limited separately.
    finishing: usize,
}

struct Connection {
    /// `None` when the connection is not limited per peer.
    ip: Option<IpAddr>,
    requests: usize,
    /// Since when the connection waits for its next request. `None` while a
    /// request is being served and before the first one.
    idle_since: Option<Instant>,
    closed: CancellationToken,
}

impl ConnectionLimiter {
    pub(crate) fn new(max_total: usize, max_per_ip: usize) -> Arc<Self> {
        Arc::new(Self {
            max_total,
            max_per_ip,
            counts: Mutex::new(Counts::default()),
        })
    }

    /// Reserves a slot for a connection from `ip`, released when the permit is dropped.
    ///
    /// At a limit, the new connection replaces the one that has waited longest
    /// for its next request, if there is one: a sender keeps the connections
    /// of a finished transfer open for a while, and these must not make the
    /// receiver refuse the next transfer. Connections that serve a request, or
    /// have not sent their first one yet, are never replaced.
    ///
    /// Loopback peers only count towards the total: they are on this device
    /// anyway, and tests and tools connect from there many times at once.
    pub(crate) fn try_acquire(
        self: &Arc<Self>,
        ip: IpAddr,
    ) -> Result<ConnectionPermit, LimitReached> {
        let ip = ip.to_canonical();
        let ip = (!ip.is_loopback()).then_some(ip);

        let mut counts = self.counts.lock().unwrap();
        if let Some(ip) = ip {
            if counts.per_ip.get(&ip).copied().unwrap_or(0) >= self.max_per_ip
                && !counts.close_longest_idle(Some(ip))
            {
                return Err(LimitReached::PerIp);
            }
        }
        if counts.connections.len() >= self.max_total && !counts.close_longest_idle(None) {
            return Err(LimitReached::Total);
        }

        if let Some(ip) = ip {
            *counts.per_ip.entry(ip).or_default() += 1;
        }
        let id = counts.next_id;
        counts.next_id += 1;
        let closed = CancellationToken::new();
        counts.connections.insert(
            id,
            Connection {
                ip,
                requests: 0,
                idle_since: None,
                closed: closed.clone(),
            },
        );

        Ok(ConnectionPermit {
            limiter: self.clone(),
            id,
            closed,
        })
    }

    #[cfg(test)]
    pub(crate) fn total(&self) -> usize {
        self.counts.lock().unwrap().connections.len()
    }
}

impl Counts {
    /// Closes the connection that has waited longest for its next request,
    /// among those of `ip` or among all. Returns whether there was one.
    fn close_longest_idle(&mut self, ip: Option<IpAddr>) -> bool {
        let longest_idle = self
            .connections
            .iter()
            .filter(|(_, connection)| ip.is_none() || connection.ip == ip)
            .filter_map(|(id, connection)| Some((connection.idle_since?, *id)))
            .min();
        let Some((_, id)) = longest_idle else {
            return false;
        };
        self.remove(id);
        true
    }

    /// Frees the slot of a connection and tells its task to close it.
    fn remove(&mut self, id: u64) {
        let Some(connection) = self.connections.remove(&id) else {
            return;
        };
        connection.closed.cancel();
        if let Some(ip) = connection.ip {
            if let Some(count) = self.per_ip.get_mut(&ip) {
                *count -= 1;
                if *count == 0 {
                    self.per_ip.remove(&ip);
                }
            }
        }
    }
}

pub(crate) struct ConnectionPermit {
    limiter: Arc<ConnectionLimiter>,
    id: u64,
    closed: CancellationToken,
}

impl ConnectionPermit {
    /// Completes once a newer connection has taken this one's slot; the
    /// connection must be closed then.
    pub(crate) async fn replaced(&self) {
        self.closed.cancelled().await
    }

    /// Marks a request as being served until the returned guard is dropped.
    ///
    /// `None` when a newer connection has taken this one's slot. The
    /// connection is about to be closed then and must not start the request:
    /// the sender sends a request again whose connection broke, and a file
    /// whose upload has started is not accepted a second time.
    pub(crate) fn begin_request(&self) -> Option<RequestGuard> {
        let mut counts = self.limiter.counts.lock().unwrap();
        let connection = counts.connections.get_mut(&self.id)?;
        connection.requests += 1;
        connection.idle_since = None;
        Some(RequestGuard {
            limiter: self.limiter.clone(),
            id: self.id,
        })
    }

    /// Lets this connection, after a newer one has taken its slot, finish
    /// sending its last response until the returned guard is dropped.
    ///
    /// `None` when as many replaced connections as the total limit allows are
    /// finishing already: this one must then be closed at once, so that the
    /// connections a peer can make the receiver hold stay bounded.
    pub(crate) fn begin_finishing(&self) -> Option<FinishingGuard> {
        let mut counts = self.limiter.counts.lock().unwrap();
        if counts.finishing >= self.limiter.max_total {
            return None;
        }
        counts.finishing += 1;
        Some(FinishingGuard {
            limiter: self.limiter.clone(),
        })
    }
}

/// A replaced connection finishing its last response, see [ConnectionPermit::begin_finishing].
pub(crate) struct FinishingGuard {
    limiter: Arc<ConnectionLimiter>,
}

impl Drop for FinishingGuard {
    fn drop(&mut self) {
        self.limiter.counts.lock().unwrap().finishing -= 1;
    }
}

impl Drop for ConnectionPermit {
    fn drop(&mut self) {
        self.limiter.counts.lock().unwrap().remove(self.id);
    }
}

/// A request being served on a connection, see [ConnectionPermit::begin_request].
pub(crate) struct RequestGuard {
    limiter: Arc<ConnectionLimiter>,
    id: u64,
}

impl Drop for RequestGuard {
    fn drop(&mut self) {
        let mut counts = self.limiter.counts.lock().unwrap();
        if let Some(connection) = counts.connections.get_mut(&self.id) {
            connection.requests -= 1;
            if connection.requests == 0 {
                connection.idle_since = Some(Instant::now());
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ip(s: &str) -> IpAddr {
        s.parse().unwrap()
    }

    #[test]
    fn limits_connections_per_ip() {
        let limiter = ConnectionLimiter::new(10, 2);
        let _a1 = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        let a2 = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        assert_eq!(
            limiter.try_acquire(ip("192.168.1.2")).err(),
            Some(LimitReached::PerIp)
        );

        // Other peers are not affected.
        let _b = limiter.try_acquire(ip("192.168.1.3")).unwrap();

        // A closed connection frees its slot.
        drop(a2);
        let _a3 = limiter.try_acquire(ip("192.168.1.2")).unwrap();
    }

    #[test]
    fn ipv4_mapped_addresses_count_as_the_ipv4_peer() {
        let limiter = ConnectionLimiter::new(10, 1);
        let _a = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        assert_eq!(
            limiter.try_acquire(ip("::ffff:192.168.1.2")).err(),
            Some(LimitReached::PerIp)
        );
    }

    #[test]
    fn limits_connections_in_total() {
        let limiter = ConnectionLimiter::new(2, 2);
        let a = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        let _b = limiter.try_acquire(ip("fe80::1")).unwrap();
        assert_eq!(
            limiter.try_acquire(ip("192.168.1.4")).err(),
            Some(LimitReached::Total)
        );

        drop(a);
        let _c = limiter.try_acquire(ip("192.168.1.4")).unwrap();
        assert_eq!(limiter.total(), 2);
    }

    #[test]
    fn loopback_peers_only_count_towards_the_total() {
        let limiter = ConnectionLimiter::new(3, 1);
        let permits: Vec<_> = ["127.0.0.1", "127.0.0.1", "::1"]
            .into_iter()
            .map(|peer| limiter.try_acquire(ip(peer)).unwrap())
            .collect();
        assert_eq!(
            limiter.try_acquire(ip("127.0.0.1")).err(),
            Some(LimitReached::Total)
        );

        drop(permits);
        assert_eq!(limiter.total(), 0);
        assert!(limiter.counts.lock().unwrap().per_ip.is_empty());
    }

    #[test]
    fn a_connection_waiting_for_its_next_request_is_replaced() {
        let limiter = ConnectionLimiter::new(10, 2);
        let first = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        let second = limiter.try_acquire(ip("192.168.1.2")).unwrap();

        // Neither has served a request yet.
        assert_eq!(
            limiter.try_acquire(ip("192.168.1.2")).err(),
            Some(LimitReached::PerIp)
        );

        // Both have served one; `first` has waited longer since.
        drop(first.begin_request());
        std::thread::sleep(std::time::Duration::from_millis(2));
        drop(second.begin_request());
        let _third = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        assert!(first.closed.is_cancelled());
        assert!(!second.closed.is_cancelled());

        // A request that reaches `first` after that is not started.
        assert!(first.begin_request().is_none());

        // `second` serves a request again, so nothing can be replaced.
        let request = second.begin_request();
        assert_eq!(
            limiter.try_acquire(ip("192.168.1.2")).err(),
            Some(LimitReached::PerIp)
        );
        drop(request);

        // Dropping the permit of a replaced connection frees nothing twice.
        drop(first);
        assert_eq!(limiter.total(), 2);
    }

    #[test]
    fn the_total_limit_replaces_a_waiting_connection_of_any_peer() {
        let limiter = ConnectionLimiter::new(2, 2);
        let a = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        let _b = limiter.try_acquire(ip("192.168.1.3")).unwrap();
        drop(a.begin_request());

        let _c = limiter.try_acquire(ip("192.168.1.4")).unwrap();
        assert!(a.closed.is_cancelled());
        assert_eq!(limiter.total(), 2);
    }

    #[test]
    fn replaced_connections_finish_only_up_to_the_total_limit() {
        let limiter = ConnectionLimiter::new(2, 2);
        let a = limiter.try_acquire(ip("192.168.1.2")).unwrap();
        let b = limiter.try_acquire(ip("192.168.1.3")).unwrap();
        let a_finishing = a.begin_finishing();
        let b_finishing = b.begin_finishing();
        assert!(a_finishing.is_some() && b_finishing.is_some());

        // Finishing connections hold no slot ...
        drop((a, b));
        let c = limiter.try_acquire(ip("192.168.1.4")).unwrap();
        // ... but a third one cannot finish and is closed at once.
        assert!(c.begin_finishing().is_none());

        // A connection that has finished frees its place.
        drop(a_finishing);
        assert!(c.begin_finishing().is_some());
    }
}
