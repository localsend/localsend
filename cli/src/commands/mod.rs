//! The non-interactive subcommands added on top of the interactive client:
//! device discovery, headless receiving, configuration and diagnostics
//! (`scan`, `serve`, `info`, `config`, `troubleshoot`).
//!
//! They all share one discovery setup, so that a peer's view of this device
//! (port, protocol, alias, fingerprint) is identical whichever command runs.

pub mod config;
pub mod info;
pub mod scan;
pub mod serve;
pub mod troubleshoot;

use crate::storage::Identity;
use localsend::discovery::{
    DEFAULT_DISCOVERY_TIMEOUT, DeviceIdentity, DiscoveryConfig, DiscoveryEvent, DiscoveryHandle,
};
use localsend::model::discovery::ProtocolType;
use localsend::multicast::{DEFAULT_MULTICAST_GROUP, DEFAULT_MULTICAST_GROUP_V6, DEFAULT_PORT};
use localsend::util::interface::InterfaceFilter;
use std::sync::Arc;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

/// A running discovery. The multicast sockets stay bound until [`stop`]
/// is awaited, so short-lived commands must call it before exiting to leave
/// the port free for the next run.
///
/// [`stop`]: Discovery::stop
pub struct Discovery {
    pub handle: Arc<DiscoveryHandle>,

    /// The events of the store: a device confirmed over any channel, a
    /// re-observation, an unreachable announcer.
    pub events: mpsc::Receiver<DiscoveryEvent>,

    stop_tx: Option<oneshot::Sender<()>>,
}

impl Discovery {
    /// Signals the stop and waits briefly for the sockets to be released.
    pub async fn stop(mut self) {
        if let Some(stop_tx) = self.stop_tx.take() {
            let _ = stop_tx.send(());
        }
        let _ = tokio::time::timeout(Duration::from_secs(1), self.handle.wait_stopped()).await;
    }
}

/// Starts the multicast discovery, plus the HTTP register requests that
/// answer the announcements of other devices. `protocol` is what peers are
/// told to dial this device with.
pub async fn start_discovery(identity: &Identity, protocol: ProtocolType) -> Discovery {
    let (event_tx, events) = mpsc::channel::<DiscoveryEvent>(64);
    let (stop_tx, stop_rx) = oneshot::channel::<()>();
    let handle = Arc::new(
        localsend::discovery::start(
            DiscoveryConfig {
                group: DEFAULT_MULTICAST_GROUP,
                group_v6: Some(DEFAULT_MULTICAST_GROUP_V6),
                port: DEFAULT_PORT,
                interface_filter: InterfaceFilter::default(),
                device: identity.multicast_device(protocol),
                identity: DeviceIdentity {
                    cert_pem: identity.cert_pem.clone(),
                    private_key_pem: identity.key_pem.clone(),
                },
                timeout: DEFAULT_DISCOVERY_TIMEOUT,
                event_tx: Some(event_tx),
            },
            stop_rx,
        )
        .await,
    );
    Discovery {
        handle,
        events,
        stop_tx: Some(stop_tx),
    }
}

/// Parses `HOST`, `HOST:PORT` or `[IPv6]:PORT`, defaulting to `default_port`.
/// A bare IPv6 literal is taken as a host, since a colon there is no port.
pub fn parse_address(address: &str, default_port: u16) -> anyhow::Result<(String, u16)> {
    let address = address.trim();
    anyhow::ensure!(!address.is_empty(), "Empty address");

    if let Some(rest) = address.strip_prefix('[') {
        let Some((host, tail)) = rest.split_once(']') else {
            anyhow::bail!("Unterminated IPv6 address: {address}");
        };
        let port = match tail.strip_prefix(':') {
            Some(port) => port
                .parse()
                .map_err(|_| anyhow::anyhow!("Invalid port in {address}"))?,
            None => default_port,
        };
        return Ok((host.to_string(), port));
    }

    match address.split_once(':') {
        // Two or more colons: a bare IPv6 literal, not a host and a port.
        Some(_) if address.matches(':').count() > 1 => Ok((address.to_string(), default_port)),
        Some((host, port)) => Ok((
            host.to_string(),
            port.parse()
                .map_err(|_| anyhow::anyhow!("Invalid port in {address}"))?,
        )),
        None => Ok((address.to_string(), default_port)),
    }
}

#[cfg(test)]
mod tests {
    use super::parse_address;

    #[test]
    fn takes_a_bare_host() {
        assert_eq!(
            parse_address("192.168.1.20", 53317).unwrap(),
            ("192.168.1.20".to_string(), 53317)
        );
        assert_eq!(
            parse_address("phone.local", 53317).unwrap(),
            ("phone.local".to_string(), 53317)
        );
    }

    #[test]
    fn takes_a_host_and_a_port() {
        assert_eq!(
            parse_address("10.0.0.9:8443", 53317).unwrap(),
            ("10.0.0.9".to_string(), 8443)
        );
    }

    #[test]
    fn takes_a_bracketed_ipv6_host_and_port() {
        assert_eq!(
            parse_address("[fe80::1%3]:53317", 53317).unwrap(),
            ("fe80::1%3".to_string(), 53317)
        );
        assert_eq!(
            parse_address("[2a02::1]", 53317).unwrap(),
            ("2a02::1".to_string(), 53317)
        );
    }

    #[test]
    fn takes_a_bare_ipv6_literal() {
        assert_eq!(
            parse_address("fe80::1%3", 53317).unwrap(),
            ("fe80::1%3".to_string(), 53317)
        );
    }

    #[test]
    fn rejects_an_unusable_address() {
        assert!(parse_address("", 53317).is_err());
        assert!(parse_address("10.0.0.9:not-a-port", 53317).is_err());
        assert!(parse_address("[fe80::1", 53317).is_err());
    }
}
