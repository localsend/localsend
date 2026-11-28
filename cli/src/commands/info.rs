//! `info`: what another device sees of this one — alias, port, protocol,
//! fingerprint, save directory — plus the addresses to hand to someone on
//! another network, which is what the fingerprint and port are for.

use crate::storage::Repository;
use localsend::model::discovery::PROTOCOL_VERSION_V2;
use localsend::util::interface::{InterfaceFilter, local_interface_addresses};
use serde::Serialize;
use std::net::{Ipv4Addr, SocketAddr};

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct InfoJson {
    alias: String,
    version: &'static str,
    protocol: &'static str,
    port: u16,
    fingerprint: String,
    destination: String,
    config: String,
    addresses: Vec<String>,
}

pub fn run(storage: &Repository, json: bool) -> anyhow::Result<()> {
    let identity = &storage.identity;
    let addresses = listening_addresses(identity.port);
    // Plain URLs, not the log lines of the interactive mode: this output is
    // meant to be pasted or parsed.
    let urls: Vec<String> = addresses
        .iter()
        .map(|address| format!("https://{address}"))
        .collect();

    if json {
        let info = InfoJson {
            alias: identity.alias.clone(),
            version: env!("CARGO_PKG_VERSION"),
            protocol: PROTOCOL_VERSION_V2,
            port: identity.port,
            fingerprint: identity.fingerprint.clone(),
            destination: storage.destination.display().to_string(),
            config: storage.dir.display().to_string(),
            addresses: urls,
        };
        println!(
            "{}",
            serde_json::to_string_pretty(&info).expect("the fields serialize")
        );
        return Ok(());
    }

    println!("LocalSend CLI {}", env!("CARGO_PKG_VERSION"));
    println!("{:<14}{}", "Alias:", identity.alias);
    println!("{:<14}{}", "Protocol:", PROTOCOL_VERSION_V2);
    println!("{:<14}{}", "Port:", identity.port);
    println!("{:<14}{}", "Fingerprint:", identity.fingerprint);
    println!("{:<14}{}", "Destination:", storage.destination.display());
    println!("{:<14}{}", "Config:", storage.dir.display());
    println!("Listening on:");
    match urls.len() {
        0 => println!("  (no network interface found)"),
        _ => {
            for url in &urls {
                println!("  {url}");
            }
        }
    }
    Ok(())
}

/// The IPv4 addresses of this host with the server's port, sorted so the
/// output is stable. IPv6 is left out: a link-local address is not dialable
/// from another host without the scope id, and the global ones are not what
/// a peer on the same network needs.
fn listening_addresses(port: u16) -> Vec<SocketAddr> {
    let mut addresses: Vec<Ipv4Addr> =
        local_interface_addresses(&InterfaceFilter::default()).unwrap_or_default();
    addresses.sort();
    addresses
        .into_iter()
        .map(|address| SocketAddr::new(address.into(), port))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::listening_addresses;

    #[test]
    fn carries_the_port_on_every_address() {
        let addresses = listening_addresses(53317);

        assert!(
            addresses.iter().all(|address| address.port() == 53317),
            "every address must be dialable on the server port"
        );
    }
}
