#![cfg(feature = "discovery")]

//! End-to-end discovery tests: real HTTP servers confirm the register
//! requests. Most tests use plain HTTP; the client side of TLS pinning is
//! covered by `v2_tls_pinning.rs`.
//!
//! Binding multicast sockets and delivering multicast traffic depends on the
//! machine, so these tests skip themselves instead of failing when the
//! environment does not cooperate.

use localsend::crypto::cert::generate_self_signed;
use localsend::discovery::{
    self, DeviceChannel, DeviceIdentity, DeviceLogEvent, DiscoveredDevice, DiscoveryConfig,
    DiscoveryEvent, DiscoveryHandle, HttpChannel, Outbound,
};
use localsend::http::server::web::WebConfig;
use localsend::http::server::{start_with_port, ServerConfigV2, TlsConfig};
use localsend::http::state::ClientInfo;
use localsend::model::discovery::{DeviceType, ProtocolType, PROTOCOL_VERSION_V2};
use localsend::multicast::MulticastDevice;
use localsend::util::interface::InterfaceFilter;
use std::net::{Ipv4Addr, Ipv6Addr};
use std::sync::atomic::{AtomicU16, Ordering};
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::{mpsc, oneshot};

/// Like the group the protocol uses, but distinct from it (and from the one in
/// `multicast.rs`) so that unrelated instances stay out.
const TEST_GROUP: Ipv4Addr = Ipv4Addr::new(224, 0, 0, 169);

/// See [TEST_GROUP].
const TEST_GROUP_V6: Ipv6Addr = Ipv6Addr::new(0xff12, 0, 0, 0, 0, 0, 0xfd3a, 0xe422);

const RECEIVE_TIMEOUT: Duration = Duration::from_secs(5);

/// Multicast ports are not reused between tests: a lingering membership of a
/// stopped instance would leak messages into the next test.
static NEXT_MULTICAST_PORT: AtomicU16 = AtomicU16::new(55317);

/// Returns a port to announce for instances that do not run a real server.
///
/// The port is never bound; it only needs to differ between instances.
fn announce_port() -> u16 {
    static PORT_COUNTER: AtomicU16 = AtomicU16::new(41551);
    PORT_COUNTER.fetch_add(1, Ordering::Relaxed)
}

/// Starts a v2 server that only exists to answer register requests with the
/// given identity, over TLS when `tls` is given. Returns the port the OS
/// picked.
async fn start_register_server(
    alias: &str,
    fingerprint: &str,
    tls: Option<TlsConfig>,
) -> (u16, oneshot::Sender<()>) {
    let _ = tracing_subscriber::fmt().with_test_writer().try_init();

    // The receiver is dropped: the register endpoint responds either way.
    let (event_tx, _) = mpsc::channel(16);
    let (stop_tx, stop_rx) = oneshot::channel();

    // Port 0 lets the OS pick a free port, avoiding collisions between tests.
    let handle = start_with_port(
        0,
        tls,
        ClientInfo {
            alias: alias.to_string(),
            version: PROTOCOL_VERSION_V2.to_string(),
            device_model: Some("Rust".to_string()),
            device_type: Some(DeviceType::Headless),
            token: fingerprint.to_string(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx,
        }),
        WebConfig::default(),
        stop_rx,
    )
    .await
    .expect("Failed to start server");

    (handle.port(), stop_tx)
}

struct TestInstance {
    fingerprint: String,
    handle: DiscoveryHandle,
    events: mpsc::Receiver<DiscoveryEvent>,
    _stop_tx: oneshot::Sender<()>,
}

impl TestInstance {
    /// Waits for the discovery of the device with the given fingerprint,
    /// ignoring unrelated devices that may be on the network.
    async fn next_discovery(&mut self, fingerprint: &str) -> Option<DiscoveredDevice> {
        self.next_device(fingerprint, |event| match event {
            DiscoveryEvent::Discovered { device } => Some(device),
            _ => None,
        })
        .await
    }

    /// Waits for a re-confirmation of the device with the given fingerprint,
    /// ignoring unrelated devices that may be on the network.
    async fn next_update(&mut self, fingerprint: &str) -> Option<DiscoveredDevice> {
        self.next_device(fingerprint, |event| match event {
            DiscoveryEvent::Updated { device } => Some(device),
            _ => None,
        })
        .await
    }

    /// Waits for a failed request to the unconfirmed device with the given
    /// fingerprint, ignoring unrelated devices that may be on the network.
    async fn next_unreachable(&mut self, fingerprint: &str) -> Option<DiscoveredDevice> {
        self.next_device(fingerprint, |event| match event {
            DiscoveryEvent::Unreachable { device, .. } => Some(device),
            _ => None,
        })
        .await
    }

    /// Waits for an event that `pick` accepts and that is about the device
    /// with the given fingerprint.
    async fn next_device(
        &mut self,
        fingerprint: &str,
        pick: impl Fn(DiscoveryEvent) -> Option<DiscoveredDevice>,
    ) -> Option<DiscoveredDevice> {
        let deadline = tokio::time::Instant::now() + RECEIVE_TIMEOUT;
        loop {
            let event = tokio::time::timeout_at(deadline, self.events.recv())
                .await
                .ok()??;
            if let Some(device) = pick(event) {
                if device.fingerprint == fingerprint {
                    return Some(device);
                }
            }
        }
    }
}

/// Starts a discovery instance announcing `server_port` as its HTTP port, or
/// returns `None` when this machine has no interface multicast can be bound to.
async fn start_instance(
    alias: &str,
    multicast_port: u16,
    server_port: u16,
) -> Option<TestInstance> {
    let cert = generate_self_signed().expect("Failed to generate an identity");
    start_instance_with_cert(alias, multicast_port, server_port, cert).await
}

/// Like [start_instance], but with a pre-generated identity, for tests that
/// need the fingerprint before the instance exists.
async fn start_instance_with_cert(
    alias: &str,
    multicast_port: u16,
    server_port: u16,
    cert: localsend::crypto::cert::SelfSignedCert,
) -> Option<TestInstance> {
    let (event_tx, events) = mpsc::channel(32);
    let (stop_tx, stop_rx) = oneshot::channel();

    let handle = discovery::start(
        DiscoveryConfig {
            group: TEST_GROUP,
            group_v6: Some(TEST_GROUP_V6),
            port: multicast_port,
            interface_filter: Default::default(),
            device: MulticastDevice {
                alias: alias.to_string(),
                version: PROTOCOL_VERSION_V2.to_string(),
                device_model: Some("Rust".to_string()),
                device_type: Some(DeviceType::Headless),
                fingerprint: cert.fingerprint.clone(),
                port: server_port,
                protocol: ProtocolType::Http,
                download: false,
            },
            identity: DeviceIdentity {
                cert_pem: cert.certificate_pem,
                private_key_pem: cert.private_key_pem,
            },
            timeout: discovery::DEFAULT_DISCOVERY_TIMEOUT,
            event_tx: Some(event_tx),
        },
        stop_rx,
    )
    .await;
    if handle.multicast_error().is_some() {
        return None;
    }

    Some(TestInstance {
        fingerprint: cert.fingerprint,
        handle,
        events,
        _stop_tx: stop_tx,
    })
}

fn skip(reason: &str) {
    eprintln!("skipping discovery test: {reason}");
}

#[tokio::test]
async fn test_targeted_discovery_stores_and_emits_device() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) =
        start_register_server("Target", "target-fingerprint", None).await;

    let Some(mut instance) = start_instance("Finder", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    let device = instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed")
        .expect("The target must not be mistaken for the device itself");

    assert_eq!(device.device.alias, "Target");
    assert_eq!(device.device.fingerprint, "target-fingerprint");
    let http = device
        .device
        .http()
        .expect("The device must have an HTTP channel");
    assert_eq!(http.host, "127.0.0.1");
    assert_eq!(http.port, server_port);

    let stored = instance
        .handle
        .device_by_fingerprint("target-fingerprint")
        .expect("The discovered device must be stored");
    assert_eq!(stored.device.alias, "Target");

    let emitted = instance
        .next_discovery("target-fingerprint")
        .await
        .expect("The discovered device must be emitted");
    assert_eq!(emitted.alias, "Target");

    // Discovering the same device again emits Updated instead of Discovered.
    let updated = instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed")
        .expect("The target must still be discoverable");
    assert_eq!(instance.handle.devices().len(), 1);
    assert_eq!(
        updated.logs.len(),
        2,
        "every confirmation must be logged on the stored device"
    );
    match instance.events.try_recv() {
        Ok(DiscoveryEvent::Updated { device }) => {
            assert_eq!(device.fingerprint, "target-fingerprint");
        }
        other => panic!("expected an Updated event for a known device, got {other:?}"),
    }
}

#[tokio::test]
async fn test_targeted_discovery_does_not_discover_itself() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    let Some(instance) = start_instance("Selfish", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // A server answering with this instance's own fingerprint, as the
    // instance's real server would.
    let (server_port, _server_stop) =
        start_register_server("Selfish", &instance.fingerprint, None).await;

    let device = instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed");

    assert!(device.is_none(), "a device must not discover itself");
    assert!(instance.handle.devices().is_empty());
}

#[tokio::test]
async fn test_subnet_scan_finds_device_on_loopback() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) =
        start_register_server("ScanTarget", "scan-fingerprint", None).await;

    let Some(mut instance) = start_instance("Scanner", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // The scan probes 127.0.0.0/24 except the interface address itself.
    // Loopback routes the whole subnet to this host, so depending on the OS
    // the server is found on one or many of the addresses.
    let found = instance
        .handle
        .scan_subnet(
            Ipv4Addr::new(127, 0, 0, 99),
            server_port,
            ProtocolType::Http,
        )
        .await
        .expect("Subnet scan failed");

    assert!(!found.is_empty(), "the scan must find the loopback server");
    assert!(found
        .iter()
        .all(|device| device.device.fingerprint == "scan-fingerprint"));

    let stored = instance
        .handle
        .device_by_fingerprint("scan-fingerprint")
        .expect("The scanned device must be stored");
    assert_eq!(stored.device.alias, "ScanTarget");
    assert!(
        stored
            .channels
            .keys()
            .filter_map(|channel| channel.http())
            .all(|http| http.host != "127.0.0.99"),
        "the interface address itself must not be probed"
    );

    let emitted = instance
        .next_discovery("scan-fingerprint")
        .await
        .expect("The scanned device must be emitted");
    assert_eq!(emitted.alias, "ScanTarget");
}

#[tokio::test]
async fn test_targeted_discovery_reads_fingerprint_from_certificate_on_https() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    let Some(instance) = start_instance("TlsFinder", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // A TLS server whose response body claims a fingerprint that does not
    // match its certificate.
    let server_cert = generate_self_signed().expect("Failed to generate an identity");
    let (server_port, _server_stop) = start_register_server(
        "TlsTarget",
        "claimed-fingerprint",
        Some(TlsConfig {
            cert: server_cert.certificate_pem.clone(),
            private_key: server_cert.private_key_pem.clone(),
        }),
    )
    .await;

    let device = instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Https)
        .await
        .expect("Targeted discovery failed")
        .expect("The target must not be mistaken for the device itself");

    assert_eq!(
        device.device.fingerprint, server_cert.fingerprint,
        "on HTTPS the identity must be the certificate fingerprint, not the claimed one"
    );
    assert!(instance
        .handle
        .device_by_fingerprint(&server_cert.fingerprint)
        .is_some());
    assert!(instance
        .handle
        .device_by_fingerprint("claimed-fingerprint")
        .is_none());
}

#[tokio::test]
async fn test_discovery_works_without_multicast() {
    let (server_port, _server_stop) =
        start_register_server("Target", "target-fingerprint", None).await;

    // An interface whitelist matching no interface makes the multicast side
    // fail deterministically.
    let cert = generate_self_signed().expect("Failed to generate an identity");
    let (stop_tx, stop_rx) = oneshot::channel();
    let handle = discovery::start(
        DiscoveryConfig {
            group: TEST_GROUP,
            group_v6: Some(TEST_GROUP_V6),
            port: NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed),
            interface_filter: InterfaceFilter {
                whitelist: Some(vec!["203.0.113.1".to_string()]),
                blacklist: None,
            },
            device: MulticastDevice {
                alias: "NoMulticast".to_string(),
                version: PROTOCOL_VERSION_V2.to_string(),
                device_model: Some("Rust".to_string()),
                device_type: Some(DeviceType::Headless),
                fingerprint: cert.fingerprint.clone(),
                port: announce_port(),
                protocol: ProtocolType::Http,
                download: false,
            },
            identity: DeviceIdentity {
                cert_pem: cert.certificate_pem,
                private_key_pem: cert.private_key_pem,
            },
            timeout: discovery::DEFAULT_DISCOVERY_TIMEOUT,
            event_tx: None,
        },
        stop_rx,
    )
    .await;

    assert!(
        handle.multicast_error().is_some(),
        "no interface matches the whitelist, so multicast must be unavailable"
    );

    // Announcing is a no-op, the active operations still work.
    handle.announce().await;
    let device = handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed")
        .expect("The target must not be mistaken for the device itself");
    assert_eq!(device.device.alias, "Target");
    assert!(handle.device_by_fingerprint("target-fingerprint").is_some());

    // Stopping must not hang without multicast sockets to close.
    drop(stop_tx);
    handle.wait_stopped().await;
}

#[tokio::test]
async fn test_announcement_is_answered_and_device_stored() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    // The receiver answers the announcement with a register request to the
    // announcer's HTTP server, so the announcer needs a real one.
    let Some(mut receiver) = start_instance("Receiver", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };
    let announcer_cert = generate_self_signed().expect("Failed to generate an identity");
    let (announcer_port, _server_stop) =
        start_register_server("Announcer", &announcer_cert.fingerprint, None).await;
    let Some(announcer) =
        start_instance_with_cert("Announcer", multicast_port, announcer_port, announcer_cert).await
    else {
        return skip("no network interface available for multicast");
    };

    announcer.handle.announce().await;

    let Some(device) = receiver.next_discovery(&announcer.fingerprint).await else {
        return skip("multicast traffic is not delivered on this machine");
    };

    assert_eq!(device.alias, "Announcer");
    let http = device.http().expect("The device must have an HTTP channel");
    assert_eq!(http.port, announcer_port);
    assert_eq!(http.protocol, ProtocolType::Http);

    assert!(
        receiver
            .handle
            .device_by_fingerprint(&announcer.fingerprint)
            .is_some(),
        "the announced device must be stored"
    );
    assert!(
        announcer
            .handle
            .device_by_fingerprint(&receiver.fingerprint)
            .is_none(),
        "answering over HTTP must not make the receiver appear on the announcer's side"
    );
}

/// A device as the application reports it after the device sent a request to
/// this device's server from 127.0.0.1, claiming to serve on `port`.
fn inbound_peer(port: u16) -> DiscoveredDevice {
    DiscoveredDevice {
        alias: "Peer".to_string(),
        version: PROTOCOL_VERSION_V2.to_string(),
        device_model: None,
        device_type: None,
        fingerprint: "peer-fingerprint".to_string(),
        channel: DeviceChannel::Http(HttpChannel {
            host: "127.0.0.1".to_string(),
            port,
            protocol: ProtocolType::Http,
        }),
        download: false,
    }
}

#[tokio::test]
async fn test_inbound_device_is_dialed_back() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) = start_register_server("Peer", "peer-fingerprint", None).await;

    let Some(mut instance) = start_instance("Host", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // The peer registered with this device's server.
    let peer = inbound_peer(server_port);
    let channel = peer.channel.clone();
    let is_new = instance.handle.observe_inbound(peer).await;
    assert!(is_new, "a device reaching us must be discovered");
    instance
        .next_discovery("peer-fingerprint")
        .await
        .expect("The inbound device must be emitted");

    // Its request says nothing about the way back, which is why the peer is
    // dialed back on its own.
    let dialed = instance
        .next_update("peer-fingerprint")
        .await
        .expect("The answer to the dial-back must be emitted");
    assert_eq!(dialed.channel, channel);

    let stored = instance
        .handle
        .device_by_fingerprint("peer-fingerprint")
        .expect("The inbound device must be stored");
    let state = stored.channels[&channel];
    assert!(matches!(state.outbound, Outbound::Reachable(_)));
    assert!(
        state.inbound.is_some(),
        "dialing back must keep the inbound direction"
    );
    assert_eq!(stored.channels.len(), 1);
    assert_eq!(
        stored
            .logs
            .iter()
            .map(|log| log.event.clone())
            .collect::<Vec<_>>(),
        vec![
            DeviceLogEvent::Inbound {
                channel: channel.clone()
            },
            DeviceLogEvent::Outbound { channel },
        ],
    );
}

#[tokio::test]
async fn test_inbound_device_that_cannot_be_dialed_back_is_marked_as_failed() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    let Some(mut instance) = start_instance("Host", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // The peer claims a port that nobody listens on, like a device whose
    // server is blocked by a firewall.
    let peer = inbound_peer(announce_port());
    let channel = peer.channel.clone();
    instance.handle.observe_inbound(peer).await;
    instance
        .next_discovery("peer-fingerprint")
        .await
        .expect("The inbound device must be emitted");

    let failed = instance
        .next_update("peer-fingerprint")
        .await
        .expect("The failed dial-back must be emitted");
    assert_eq!(failed.channel, channel);

    let stored = instance
        .handle
        .device_by_fingerprint("peer-fingerprint")
        .expect("A device that reached us must stay confirmed");
    let state = stored.channels[&channel];
    assert!(matches!(state.outbound, Outbound::Failed(_)));
    assert!(state.inbound.is_some());
    assert!(instance.handle.unconfirmed_devices().is_empty());
}

#[tokio::test]
async fn test_inbound_device_is_not_dialed_back_on_a_tested_channel() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) = start_register_server("Peer", "peer-fingerprint", None).await;

    let Some(instance) = start_instance("Host", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // The peer was dialed before it reached us, like a device answering a
    // register request with one of its own: answering that one again would
    // go back and forth forever.
    instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed")
        .expect("The peer must not be mistaken for the device itself");

    let peer = inbound_peer(server_port);
    let channel = peer.channel.clone();
    let is_new = instance.handle.observe_inbound(peer).await;
    assert!(!is_new);

    // A dial-back over loopback would be answered long before this.
    tokio::time::sleep(Duration::from_millis(200)).await;

    let stored = instance
        .handle
        .device_by_fingerprint("peer-fingerprint")
        .expect("The peer must be stored");
    assert_eq!(
        stored
            .logs
            .iter()
            .map(|log| log.event.clone())
            .collect::<Vec<_>>(),
        vec![
            DeviceLogEvent::Outbound {
                channel: channel.clone()
            },
            DeviceLogEvent::Inbound { channel },
        ],
        "a channel that was dialed before must not be dialed again"
    );
}

#[tokio::test]
async fn test_reported_failure_marks_the_channel_and_is_emitted() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) =
        start_register_server("Target", "target-fingerprint", None).await;

    let Some(mut instance) = start_instance("Finder", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    let device = instance
        .handle
        .discover("127.0.0.1", server_port, ProtocolType::Http)
        .await
        .expect("Targeted discovery failed")
        .expect("The target must not be mistaken for the device itself");
    let channel = device.device.channel.clone();

    assert!(instance.handle.report_outbound(
        "target-fingerprint",
        channel.clone(),
        Err("connection refused".to_string()),
    ));

    let failed = instance
        .next_update("target-fingerprint")
        .await
        .expect("The failure must be emitted");
    assert_eq!(failed.channel, channel);

    let stored = instance
        .handle
        .device_by_fingerprint("target-fingerprint")
        .expect("A failure must not remove a confirmed device");
    assert!(matches!(
        stored.channels[&channel].outbound,
        Outbound::Failed(_)
    ));
    assert!(instance.handle.unconfirmed_devices().is_empty());

    assert!(
        !instance
            .handle
            .report_outbound("unknown-fingerprint", channel, Ok(())),
        "an outcome for an unknown device must be rejected"
    );
}

#[tokio::test]
async fn test_unanswered_announcement_is_stored_unconfirmed() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    let Some(mut receiver) = start_instance("Receiver", multicast_port, announce_port()).await
    else {
        return skip("no network interface available for multicast");
    };
    // The announcer advertises a port that nobody listens on, like a device
    // whose server is blocked by a firewall.
    let Some(announcer) = start_instance("Announcer", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    announcer.handle.announce().await;

    let Some(device) = receiver.next_unreachable(&announcer.fingerprint).await else {
        return skip("multicast traffic is not delivered on this machine");
    };
    assert_eq!(device.alias, "Announcer");

    assert!(
        receiver
            .handle
            .device_by_fingerprint(&announcer.fingerprint)
            .is_none(),
        "a device that did not answer must not be discovered"
    );
    assert!(receiver
        .handle
        .devices()
        .iter()
        .all(|known| known.device.fingerprint != announcer.fingerprint));

    let unconfirmed = receiver
        .handle
        .unconfirmed_devices()
        .into_iter()
        .find(|known| known.device.fingerprint == announcer.fingerprint)
        .expect("The device that did not answer must be kept for diagnostics");
    assert!(!unconfirmed.confirmed);
    assert!(
        unconfirmed.channels.values().all(|state| {
            matches!(state.outbound, Outbound::Failed(_)) && state.inbound.is_none()
        }),
        "every address the device announced from must be marked as failed"
    );
    assert!(
        unconfirmed
            .logs
            .iter()
            .any(|log| matches!(log.event, DeviceLogEvent::MulticastInbound { .. })),
        "the heard announcement must be logged"
    );
    assert!(
        unconfirmed
            .logs
            .iter()
            .any(|log| matches!(log.event, DeviceLogEvent::OutboundFailed { .. })),
        "the failed register request must be logged"
    );
}

/// Starts a server that answers every request like a third party at that
/// address (a router, a captive portal, ...): a valid HTTP response that is
/// not a registration.
async fn start_non_localsend_server() -> (u16, oneshot::Sender<()>) {
    let listener = TcpListener::bind(("127.0.0.1", 0))
        .await
        .expect("Failed to bind the stub server");
    let port = listener
        .local_addr()
        .expect("Failed to read the stub server address")
        .port();
    let (stop_tx, mut stop_rx) = oneshot::channel();

    tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = &mut stop_rx => return,
                accepted = listener.accept() => {
                    let Ok((mut socket, _)) = accepted else { return };
                    read_request(&mut socket).await;
                    let body = "<html><body>Not LocalSend</body></html>";
                    let response = format!(
                        "HTTP/1.1 404 Not Found\r\nContent-Type: text/html\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = socket.write_all(response.as_bytes()).await;
                    let _ = socket.shutdown().await;
                }
            }
        }
    });

    (port, stop_tx)
}

/// Reads one HTTP request, headers and (when announced) body, so that the
/// client is not still writing when the response closes the connection.
async fn read_request(socket: &mut tokio::net::TcpStream) {
    let mut request = Vec::new();
    let mut buffer = [0u8; 1024];
    loop {
        if let Some(headers_end) = request.windows(4).position(|window| window == b"\r\n\r\n") {
            let body_len = content_length(&request[..headers_end]).unwrap_or(0);
            if request.len() >= headers_end + 4 + body_len {
                return;
            }
        }
        match socket.read(&mut buffer).await {
            Ok(0) | Err(_) => return,
            Ok(read) => request.extend_from_slice(&buffer[..read]),
        }
    }
}

fn content_length(headers: &[u8]) -> Option<usize> {
    String::from_utf8_lossy(headers).lines().find_map(|line| {
        let (name, value) = line.split_once(':')?;
        if name.trim().eq_ignore_ascii_case("content-length") {
            value.trim().parse().ok()
        } else {
            None
        }
    })
}

/// A request from a peer must not count as proof that this device can dial
/// anybody: behind a NAT, a VPN or a VPN exit node the source address of that
/// request can be another device (e.g. the router), so the subnet scan may be
/// the only way to find the address the peer is actually reachable at.
#[tokio::test]
async fn test_inbound_confirmation_does_not_suppress_the_subnet_scan() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);
    let (server_port, _server_stop) = start_register_server("Peer", "peer-fingerprint", None).await;

    let Some(instance) = start_instance("Host", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // The peer reached this device from an address that cannot be dialed back,
    // like the address of a NAT or of a VPN exit node.
    let inbound = inbound_peer(announce_port());

    let (scanned, _) = tokio::join!(
        instance.handle.discover_staged(
            Vec::new(),
            vec![Ipv4Addr::new(127, 0, 0, 99)],
            server_port,
            ProtocolType::Http,
            Duration::from_millis(300),
        ),
        async {
            // While the staged discovery waits for the cheap stages to answer.
            tokio::time::sleep(Duration::from_millis(50)).await;
            instance.handle.observe_inbound(inbound).await;
        }
    );
    scanned.expect("The staged discovery failed");

    let stored = instance
        .handle
        .device_by_fingerprint("peer-fingerprint")
        .expect("The inbound peer must be stored");
    assert!(
        stored.channels.iter().any(|(channel, state)| {
            channel.http().is_some_and(|http| http.port == server_port)
                && matches!(state.outbound, Outbound::Reachable(_))
        }),
        "the scan must still run and find the address that answers: {:?}",
        stored.channels
    );
}

/// An address that answers a register request with something that is not a
/// registration does not prove that the peer is there: a router or a captive
/// portal may have answered the dial-back. Such a channel must not be
/// promoted over the address the peer is actually reachable at.
#[tokio::test]
async fn test_non_registration_answer_does_not_mark_the_channel_reachable() {
    let multicast_port = NEXT_MULTICAST_PORT.fetch_add(1, Ordering::Relaxed);

    let Some(mut instance) = start_instance("Host", multicast_port, announce_port()).await else {
        return skip("no network interface available for multicast");
    };

    // Something that is not LocalSend listens where the peer claims to serve.
    let (port, _stub_stop) = start_non_localsend_server().await;

    let peer = inbound_peer(port);
    let channel = peer.channel.clone();
    instance.handle.observe_inbound(peer).await;
    instance
        .next_discovery("peer-fingerprint")
        .await
        .expect("The inbound device must be emitted");

    let dialed = instance
        .next_update("peer-fingerprint")
        .await
        .expect("The answer to the dial-back must be emitted");
    assert_eq!(dialed.channel, channel);

    let stored = instance
        .handle
        .device_by_fingerprint("peer-fingerprint")
        .expect("The inbound device must be stored");
    let state = stored.channels[&channel];
    assert!(
        matches!(state.outbound, Outbound::Failed(_)),
        "an answer that is not a registration must not be taken as a confirmation: {:?}",
        state.outbound
    );
    assert!(state.inbound.is_some());
    assert!(
        stored
            .logs
            .iter()
            .any(|log| matches!(log.event, DeviceLogEvent::OutboundFailed { .. })),
        "the non-registration answer must be logged as a failure"
    );
}
