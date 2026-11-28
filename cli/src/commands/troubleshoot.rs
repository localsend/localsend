//! `troubleshoot`: the checks to run when another device does not see this
//! one — can the port be bound, which addresses are there to dial, and does
//! multicast work at all.

use crate::commands::start_discovery;
use crate::storage::Repository;
use localsend::model::discovery::ProtocolType;
use localsend::multicast::{DEFAULT_MULTICAST_GROUP, DEFAULT_PORT};
use localsend::util::interface::{InterfaceFilter, local_interface_addresses};
use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr, TcpListener};

pub async fn run(storage: &Repository) -> anyhow::Result<()> {
    let identity = &storage.identity;
    println!("LocalSend CLI {}", env!("CARGO_PKG_VERSION"));
    println!("{:<14}{}", "Config:", storage.dir.display());
    println!("{:<14}{}", "Alias:", identity.alias);
    println!("{:<14}{}", "Port:", identity.port);

    check_port(identity.port);
    list_addresses(identity.port);
    check_multicast(storage).await;
    print_hints(identity.port);
    Ok(())
}

/// Whether the server could bind its port: an address in use usually means
/// another instance (or the Flutter app) is already running.
fn check_port(port: u16) {
    println!("\nPort {port}:");
    for (label, address) in [
        ("IPv4", SocketAddr::new(Ipv4Addr::UNSPECIFIED.into(), port)),
        ("IPv6", SocketAddr::new(Ipv6Addr::UNSPECIFIED.into(), port)),
    ] {
        match TcpListener::bind(address) {
            Ok(listener) => {
                drop(listener);
                println!("  {label}: can bind — nothing else is listening on it");
            }
            Err(err) => println!("  {label}: cannot bind: {err}"),
        }
    }
}

/// The addresses a peer on the same network can dial, with the scheme this
/// CLI serves.
fn list_addresses(port: u16) {
    println!("\nAddresses to dial:");
    match local_interface_addresses(&InterfaceFilter::default()) {
        Ok(addresses) if addresses.is_empty() => {
            println!("  - (no IPv4 interface found)")
        }
        Ok(addresses) => {
            for address in addresses {
                println!("  - https://{address}:{port}");
            }
        }
        Err(err) => println!("  - could not list the interfaces: {err}"),
    }
}

/// Starts the multicast side briefly: a bind failure is the common reason
/// announcements are neither heard nor sent.
async fn check_multicast(storage: &Repository) {
    println!("\nMulticast:");
    println!("  group {DEFAULT_MULTICAST_GROUP}, port {DEFAULT_PORT}");
    let discovery = start_discovery(&storage.identity, ProtocolType::Https).await;
    match discovery.handle.multicast_error() {
        Some(error) => println!("  cannot bind: {error:#}"),
        None => println!("  sockets bound"),
    }
    discovery.stop().await;
}

fn print_hints(port: u16) {
    println!("\nIf a device still does not appear:");
    println!(
        "  - both devices must be on the same network, without client isolation (AP isolation)"
    );
    println!("  - Windows: allow the port once, then retry");
    println!(
        "      netsh advfirewall firewall add rule name=\"LocalSend\" dir=in action=allow \
         protocol=TCP localport={port}"
    );
    println!(
        "      netsh advfirewall firewall add rule name=\"LocalSend UDP\" dir=in action=allow \
         protocol=UDP localport={DEFAULT_PORT}"
    );
    println!("  - Linux: ufw allow {port}/tcp && ufw allow {DEFAULT_PORT}/udp");
    println!("  - macOS: allow incoming connections for the terminal in the firewall settings");
    println!(
        "  - with multicast filtered, HTTP discovery still works: `localsend-cli scan` \
         falls back to scanning the local subnet"
    );
}
