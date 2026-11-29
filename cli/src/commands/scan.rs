//! `scan`: discover the devices around this host, as a table or as JSON.
//!
//! The store of `packages/core` is filled by the multicast announcement
//! handshake (this device announces, peers answer with an HTTP register
//! request) and by the HTTP fallback: probing known paired addresses and
//! scanning the local `/24` subnets, for networks where multicast is
//! filtered — the same staging the interactive mode uses.

use crate::app::discovery::device_confirmed;
use crate::commands::{Discovery, parse_address, start_discovery};
use crate::sanitize;
use crate::storage::Repository;
use localsend::discovery::{DiscoveryEvent, StatefulDevice};
use localsend::http::server::v2::{PrepareUploadDecisionV2, ServerEventV2};
use localsend::http::server::web::WebConfig;
use localsend::http::server::{ServerConfigV2, start_with_port};
use localsend::model::discovery::{DeviceType, ProtocolType};
use localsend::util::interface::{InterfaceFilter, local_interface_addresses};
use serde::Serialize;
use std::collections::HashSet;
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

pub struct Options {
    /// Seconds to listen before printing the result.
    pub timeout: u64,

    /// Print the devices as JSON instead of a table.
    pub json: bool,

    /// A single address to probe instead of announcing (`HOST[:PORT]`).
    pub address: Option<String>,
}

pub async fn run(storage: Repository, options: Options) -> anyhow::Result<()> {
    let identity = storage.identity.clone();
    let mut discovery = start_discovery(&identity, ProtocolType::Https).await;
    // Answering stays on: the answer to a peer's announcement is a register
    // request of our own, and its reply is what tells the store who the peer
    // is. Turning this off makes the device deaf to announcements instead of
    // merely silent.
    if let Some(error) = discovery.handle.multicast_error() {
        eprintln!("Multicast unavailable: {error:#}");
    }

    match options.address {
        Some(address) => {
            let found = probe(&discovery, &address, identity.port).await?;
            print_devices(found.as_slice(), options.json);
        }
        None => {
            let discovered =
                probe_and_listen(&mut discovery, &storage, options.timeout, options.json).await;
            print_devices(discovered.as_slice(), options.json);
        }
    }

    discovery.stop().await;
    Ok(())
}

/// Probes one address: HTTPS first, then plain HTTP, since a peer that speaks
/// both answers the pinned request and only an unencrypted peer answers the
/// second. Returns the device when it answered.
async fn probe(
    discovery: &Discovery,
    address: &str,
    default_port: u16,
) -> anyhow::Result<Vec<StatefulDevice>> {
    let (host, port) = parse_address(address, default_port)?;
    let device = match discovery
        .handle
        .discover(&host, port, ProtocolType::Https)
        .await
    {
        Ok(Some(device)) => Some(device),
        Ok(None) => None,
        Err(_) => discovery
            .handle
            .discover(&host, port, ProtocolType::Http)
            .await
            .ok()
            .flatten(),
    };
    anyhow::ensure!(
        device.is_some(),
        "{host}:{port} did not answer (wrong port, or a firewall blocking it)"
    );
    Ok(device.into_iter().collect())
}

/// Probes the known addresses and the local subnets for `timeout` seconds
/// while listening for announcements and answering them. Returns the devices
/// the store holds at the end.
///
/// An answer to a peer's announcement is a register request the peer sends
/// back to this device's port, so the command runs a server for the duration
/// of the scan: without one, peers can announce but never register, and a
/// `scan` between two instances would find nothing. Any upload offered in
/// the meantime is declined — this command only decides a listing.
async fn probe_and_listen(
    discovery: &mut Discovery,
    storage: &Repository,
    timeout: u64,
    json: bool,
) -> Vec<StatefulDevice> {
    let identity = &storage.identity;
    let (server_tx, mut server_rx) = mpsc::channel::<ServerEventV2>(16);
    let (server_stop_tx, server_stop_rx) = oneshot::channel::<()>();
    let server = start_with_port(
        identity.port,
        Some(identity.tls_config()),
        identity.client_info(),
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx: server_tx,
        }),
        WebConfig::default(),
        server_stop_rx,
    )
    .await;

    match &server {
        Ok(_) => {
            // The announcement makes peers register with us, which puts them
            // in the store within a second, with no subnet scan involved.
            let handle = discovery.handle.clone();
            tokio::spawn(async move { handle.announce().await });
        }
        Err(err) => {
            // An announcement would point peers at a port nobody listens on.
            if !json {
                eprintln!(
                    "Could not listen on port {} ({err:#}); listening only, without announcing",
                    identity.port
                );
            }
        }
    }

    let handle = discovery.handle.clone();
    let known_channels = storage.paired.known_http_channels();
    let interface_ips = local_interface_addresses(&InterfaceFilter::default()).unwrap_or_default();
    let port = identity.port;
    let probing = tokio::spawn(async move {
        // The addresses that worked last run answer first; the subnet scan
        // then covers the devices that do not announce at all.
        let _ = handle.discover_known_http_channels(known_channels).await;
        tokio::time::sleep(Duration::from_secs(1)).await;
        // One scan per interface at a time, but the interfaces scan in
        // parallel: a silent subnet must not eat the window before the next
        // interface is even probed. Inside a worker the two protocols take
        // turns, so an HTTP-only peer answers the second pass.
        for ip in interface_ips {
            let handle = handle.clone();
            tokio::spawn(async move {
                let _ = handle.scan_subnet(ip, port, ProtocolType::Https).await;
                let _ = handle.scan_subnet(ip, port, ProtocolType::Http).await;
            });
        }
    });

    let deadline = tokio::time::sleep(Duration::from_secs(timeout.max(1)));
    tokio::pin!(deadline);

    let mut announced: HashSet<String> = HashSet::new();
    loop {
        tokio::select! {
            _ = &mut deadline => break,
            Some(event) = server_rx.recv() => match event {
                ServerEventV2::Register { ip, info } => {
                    device_confirmed(
                        &discovery.handle,
                        &identity.fingerprint,
                        ip.to_string(),
                        info,
                    );
                }
                ServerEventV2::PrepareUpload {
                    info,
                    decision_tx,
                    ..
                } => {
                    let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
                    if !json {
                        eprintln!(
                            "{} offered files; declined (scan only)",
                            sanitize::single_line(&info.alias)
                        );
                    }
                }
                ServerEventV2::ListenerFailed { error } => {
                    if !json {
                        eprintln!("Server stopped: {error}");
                    }
                }
                _ => {}
            },
            event = discovery.events.recv() => match event {
                Some(DiscoveryEvent::Discovered { device }) => {
                    if !json {
                        // Progress lines go to stderr: stdout stays the
                        // machine-readable result.
                        eprintln!(
                            "  {} ({})",
                            sanitize::single_line(&device.alias),
                            address_of(&device),
                        );
                    }
                    announced.insert(device.fingerprint);
                }
                Some(DiscoveryEvent::Updated { .. }) => {}
                Some(DiscoveryEvent::Unreachable { device, error }) => {
                    if !json {
                        eprintln!(
                            "  {} ({}): announced, but could not be reached: {}",
                            sanitize::single_line(&device.alias),
                            address_of(&device),
                            sanitize::single_line(&error),
                        );
                    }
                }
                Some(DiscoveryEvent::MulticastFailed) => {
                    eprintln!("Multicast stopped; HTTP discovery keeps running")
                }
                None => break,
            },
        }
    }
    // The probes run for longer than the window worth waiting for; the result
    // is printed from the store, so they do not need to finish.
    probing.abort();

    let devices = discovery.handle.devices();
    if !json && devices.is_empty() && announced.is_empty() {
        eprintln!(
            "No device answered. Check the firewall (TCP/UDP 53317) and whether the \
             access point blocks multicast."
        );
    }

    if let Ok(server) = server {
        let _ = server_stop_tx.send(());
        let _ = tokio::time::timeout(Duration::from_secs(2), server.wait_stopped()).await;
    } else {
        let _ = server_stop_tx.send(());
    }
    devices
}

/// `HOST:PORT`, with an IPv6 host bracketed: `fe80::1%3:53317` would read as
/// one IPv6 literal instead of an address and a port.
fn endpoint(host: &str, port: u16) -> String {
    match host.contains(':') {
        true => format!("[{host}]:{port}"),
        false => format!("{host}:{port}"),
    }
}

fn address_of(device: &localsend::discovery::DiscoveredDevice) -> String {
    match device.http() {
        Some(http) => format!(
            "{} ({})",
            endpoint(&http.host, http.port),
            http.protocol.as_str()
        ),
        None => "unknown address".to_string(),
    }
}

/// A device as the JSON output carries it: flat, camelCase, no nested channel.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DeviceJson {
    alias: String,
    version: String,
    device_model: Option<String>,
    device_type: &'static str,
    fingerprint: String,
    host: Option<String>,
    port: Option<u16>,
    protocol: Option<&'static str>,
    confirmed: bool,
}

impl DeviceJson {
    fn of(device: &StatefulDevice) -> Self {
        let http = device.device.http();
        Self {
            alias: device.device.alias.clone(),
            version: device.device.version.clone(),
            device_model: device.device.device_model.clone(),
            device_type: device_type_name(device.device.device_type.as_ref()),
            fingerprint: device.device.fingerprint.clone(),
            host: http.map(|http| http.host.clone()),
            port: http.map(|http| http.port),
            protocol: http.map(|http| http.protocol.as_str()),
            confirmed: device.confirmed,
        }
    }
}

fn device_type_name(device_type: Option<&DeviceType>) -> &'static str {
    match device_type {
        Some(DeviceType::Mobile) => "mobile",
        Some(DeviceType::Desktop) => "desktop",
        Some(DeviceType::Web) => "web",
        Some(DeviceType::Headless) => "headless",
        Some(DeviceType::Server) => "server",
        None => "unknown",
    }
}

fn print_devices(devices: &[StatefulDevice], json: bool) {
    let mut sorted: Vec<&StatefulDevice> = devices.iter().collect();
    sorted.sort_by(|left, right| left.device.alias.cmp(&right.device.alias));

    if json {
        let devices: Vec<DeviceJson> = sorted.iter().map(|device| DeviceJson::of(device)).collect();
        // The JSON is the command's output: it must not be interleaved with
        // anything else on stdout.
        println!(
            "{}",
            serde_json::to_string_pretty(&devices).expect("the fields serialize")
        );
        return;
    }

    if sorted.is_empty() {
        println!("No devices found.");
        return;
    }
    println!(
        "{} device{} found:",
        sorted.len(),
        if sorted.len() == 1 { "" } else { "s" }
    );
    for device in sorted {
        println!(
            "  {:<24} {:<28} {:<6} {}",
            sanitize::single_line(&device.device.alias),
            device
                .device
                .http()
                .map(|http| endpoint(&http.host, http.port))
                .unwrap_or_else(|| "unknown address".to_string()),
            device
                .device
                .http()
                .map(|http| http.protocol.as_str())
                .unwrap_or("?"),
            device_type_name(device.device.device_type.as_ref()),
        );
    }
}
