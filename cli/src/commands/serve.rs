//! `serve`: receive files until Ctrl+C, without the full-screen UI.
//!
//! The same server as the interactive mode (`packages/core`, protocol v2),
//! with the same save rules (collision-free names, checksum verification, TLS
//! with a mandatory client certificate) — only the decision and the progress
//! reporting are textual.
//!
//! Acceptance policy:
//! - a paired device, proven by its client certificate, is accepted silently;
//! - `--auto-accept` accepts everyone;
//! - otherwise a terminal is asked `y/n/p` (`p` accepts and pairs);
//! - without a terminal (a service, a pipe) requests are declined: silently
//!   accepting whatever the network sends is not a sane default.

use crate::app::discovery::device_confirmed;
use crate::app::receive::message_of;
use crate::banner;
use crate::commands::start_discovery;
use crate::sanitize;
use crate::storage::{PairedChannel, Repository};
use crate::util;
use anyhow::Context;
use localsend::discovery::DiscoveryHandle;
use localsend::http::dto_v2::RegisterDtoV2;
use localsend::http::server::common::save::FileUploadTarget;
use localsend::http::server::v2::{PrepareUploadDecisionV2, ServerEventV2, SessionEndReasonV2};
use localsend::http::server::web::{WebConfig, WebMode};
use localsend::http::server::{ServerConfigV2, ServerHandle, start_with_port};
use localsend::model::transfer::FileDto;
use std::collections::{HashMap, HashSet};
use std::io::{BufRead, IsTerminal, Write};
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, oneshot};

pub struct Options {
    /// PIN senders must provide.
    pub pin: Option<String>,

    /// Accept every request without asking.
    pub auto_accept: bool,

    /// Ask even when stdin is not a terminal.
    pub confirm: bool,

    /// Serve the browser upload page at `/`, over plain HTTP.
    pub web: bool,
}

/// How an unpaired request is answered.
#[derive(Clone, Copy, PartialEq)]
enum Policy {
    Accept,
    Ask,
    Decline,
}

/// The user's decision on a request.
#[derive(Clone, Copy, PartialEq)]
enum Choice {
    Accept,
    Decline,
    Pair,
}

/// An accepted upload session.
struct Incoming {
    alias: String,
    files: usize,
    total_bytes: u64,
    received: usize,
    failed: usize,
    received_bytes: u64,
    /// Files of this session being written right now: the summary waits for
    /// their per-file outcome.
    in_flight: usize,
    started: Instant,
    ended: Option<SessionEndReasonV2>,
}

/// What the per-file tasks report back to the event loop.
enum ServeEvent {
    FileResult {
        session_id: String,
        name: String,
        size: u64,
        result: Result<(), String>,
    },
}

/// An incoming request, as the server event carries it.
struct Requested {
    session_id: String,
    ip: String,
    info: RegisterDtoV2,
    sender_fingerprint: Option<String>,
    files: HashMap<String, FileDto>,
    decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
}

pub async fn run(mut storage: Repository, options: Options) -> anyhow::Result<()> {
    std::fs::create_dir_all(&storage.destination).with_context(|| {
        format!(
            "Could not create the destination directory {}",
            storage.destination.display()
        )
    })?;
    let identity = storage.identity.clone();
    let policy = acceptance_policy(&options);

    let (server_tx, mut server_rx) = mpsc::channel::<ServerEventV2>(16);
    let (server_stop_tx, server_stop_rx) = oneshot::channel::<()>();
    // The web pages are opened in a browser, which cannot present a client
    // certificate: serving them means running without TLS, like the app does
    // while a link is active.
    let web_config = match options.web {
        true => WebConfig {
            mode: WebMode::Upload,
            ..WebConfig::default()
        },
        false => WebConfig::default(),
    };
    let server = Arc::new(
        start_with_port(
            identity.port,
            match options.web {
                true => None,
                false => Some(identity.tls_config()),
            },
            identity.client_info(),
            None,
            Some(ServerConfigV2 {
                pin: options.pin.clone(),
                verify_checksums: true,
                event_tx: server_tx,
            }),
            web_config,
            server_stop_rx,
        )
        .await?,
    );

    let mut discovery = start_discovery(&identity).await;
    if let Some(error) = discovery.handle.multicast_error() {
        eprintln!("Multicast unavailable: {error:#}");
    }
    print_banner(&storage, &server, &options, policy);

    // The announcement burst takes a few seconds; the device is reachable
    // while it runs, so it does not delay the first request.
    {
        let handle = discovery.handle.clone();
        tokio::spawn(async move { handle.announce().await });
    }

    let (results_tx, mut results_rx) = mpsc::channel::<ServeEvent>(16);
    let mut sessions: HashMap<String, Incoming> = HashMap::new();
    let mut announce_tick = tokio::time::interval(Duration::from_secs(30));
    announce_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    let result = loop {
        tokio::select! {
            Some(event) = server_rx.recv() => match event {
                ServerEventV2::Register { ip, info } => {
                    device_confirmed(&discovery.handle, &identity.fingerprint, ip.to_string(), info);
                }
                ServerEventV2::PrepareUpload {
                    session_id,
                    ip,
                    info,
                    sender_fingerprint,
                    files,
                    decision_tx,
                } => {
                    // A request queued by a server that has since been
                    // replaced: the sender is gone.
                    if decision_tx.is_closed() {
                        continue;
                    }
                    let requested = Requested {
                        session_id,
                        ip: ip.to_string(),
                        info,
                        sender_fingerprint,
                        files,
                        decision_tx,
                    };
                    if let Some((session_id, session)) = answer_request(
                        &mut storage,
                        &discovery.handle,
                        &options,
                        policy,
                        &identity.fingerprint,
                        requested,
                    )
                    .await
                    {
                        sessions.insert(session_id, session);
                    }
                }
                ServerEventV2::FileUpload {
                    session_id,
                    file_id,
                    file,
                    target_tx,
                } => {
                    match sessions.get_mut(&session_id) {
                        Some(session) => start_upload(
                            session,
                            &session_id,
                            &storage.destination,
                            file,
                            target_tx,
                            &results_tx,
                        ),
                        // An unknown session: dropping the responder fails the
                        // upload instead of writing an untracked file.
                        None => drop((file_id, target_tx)),
                    }
                }
                ServerEventV2::SessionEnd { session_id, reason } => {
                    if let Some(session) = sessions.get_mut(&session_id) {
                        session.ended = Some(reason);
                    }
                    finish_if_done(&mut sessions, &session_id);
                }
                ServerEventV2::PrepareUploadAborted { session_id } => {
                    if !sessions.contains_key(&session_id) {
                        println!("A sender aborted its request");
                    }
                }
                ServerEventV2::CancelReceived { .. } => {}
                ServerEventV2::ListenerFailed { error } => {
                    break Err(anyhow::anyhow!("Server stopped: {error}"));
                }
            },
            Some(event) = results_rx.recv() => {
                let ServeEvent::FileResult {
                    session_id,
                    name,
                    size,
                    result,
                } = event;
                apply_file_result(&mut sessions, &session_id, &name, size, result);
                finish_if_done(&mut sessions, &session_id);
            }
            Some(event) = discovery.events.recv() => {
                use localsend::discovery::DiscoveryEvent;
                match event {
                    DiscoveryEvent::Discovered { device } => println!(
                        "{} ({}) appeared",
                        sanitize::single_line(&device.alias),
                        device
                            .http()
                            .map(|http| http.host.as_str())
                            .unwrap_or("unknown address"),
                    ),
                    DiscoveryEvent::Unreachable { device, error } => println!(
                        "{} announced itself, but could not be reached: {}",
                        sanitize::single_line(&device.alias),
                        sanitize::single_line(&error),
                    ),
                    DiscoveryEvent::Updated { .. } | DiscoveryEvent::MulticastFailed => {}
                }
            }
            _ = announce_tick.tick() => {
                let handle = discovery.handle.clone();
                tokio::spawn(async move { handle.announce().await });
            }
            _ = tokio::signal::ctrl_c() => {
                println!("Stopping...");
                break Ok(());
            }
        }
    };

    let _ = server_stop_tx.send(());
    let _ = tokio::time::timeout(Duration::from_secs(2), server.wait_stopped()).await;
    discovery.stop().await;
    result
}

fn acceptance_policy(options: &Options) -> Policy {
    match options.auto_accept {
        true => Policy::Accept,
        false => match options.confirm || std::io::stdin().is_terminal() {
            true => Policy::Ask,
            false => Policy::Decline,
        },
    }
}

fn print_banner(storage: &Repository, server: &ServerHandle, options: &Options, policy: Policy) {
    let scheme = match options.web {
        true => "http",
        false => "https",
    };
    println!("LocalSend CLI {} — receiving", env!("CARGO_PKG_VERSION"));
    println!("{:<14}{}", "Alias:", storage.identity.alias);
    println!("{:<14}{}", "Port:", storage.identity.port);
    println!("{:<14}{}", "Destination:", storage.destination.display());
    println!("{:<14}{}", "Config:", storage.dir.display());
    println!("{:<14}{}", "Fingerprint:", storage.identity.fingerprint);
    if let Some(pin) = &options.pin {
        println!("{:<14}{pin}", "PIN:");
    }
    println!("Listening on:");
    match banner::listening_lines(&server.local_addresses(), scheme) {
        lines if lines.is_empty() => println!(" - (no network interface found)"),
        lines => {
            for line in lines {
                println!(" {line}");
            }
        }
    }
    if options.web {
        println!("Web upload page: open {} in a browser", "the address above");
    }
    println!(
        "\n{}",
        match policy {
            Policy::Accept => "Accepting every request without asking.",
            Policy::Ask =>
                "Asking before accepting a request (y = accept, n = decline, p = accept and pair).",
            Policy::Decline => {
                "Declining requests: stdin is not a terminal, use --auto-accept or run it in a terminal."
            }
        }
    );
    println!("Press Ctrl+C to stop.\n");
}

/// Decides an incoming request, answers the sender and returns the session
/// to track when it was accepted.
///
/// Only a fingerprint proven by a client certificate may be paired or matched
/// against the paired devices: over plain HTTP it is a self-reported value
/// that anyone can claim.
async fn answer_request(
    storage: &mut Repository,
    discovery: &Arc<DiscoveryHandle>,
    options: &Options,
    policy: Policy,
    own_fingerprint: &str,
    request: Requested,
) -> Option<(String, Incoming)> {
    let Requested {
        session_id,
        ip,
        info,
        sender_fingerprint,
        files,
        decision_tx,
    } = request;
    let verified = !options.web && sender_fingerprint.is_some();
    if verified {
        device_confirmed(discovery, own_fingerprint, ip, info.clone());
    }

    let alias = sanitize::single_line(&info.alias);

    // A message carries its text in the request: accepting no file ends the
    // session right away and nothing is transferred.
    if let Some(message) = message_of(&files) {
        let _ = decision_tx.send(PrepareUploadDecisionV2::Accept(HashSet::new()));
        println!("\n{alias}: message\n{}", sanitize::multi_line(message));
        return None;
    }

    let fingerprint = sender_fingerprint.unwrap_or_else(|| info.fingerprint.clone());
    let paired = verified && storage.paired.contains(&fingerprint);
    let choice = match (paired || policy == Policy::Accept, policy) {
        (true, _) => Choice::Accept,
        (false, Policy::Ask) => ask(&alias, &files, verified).await,
        (false, _) => {
            println!("{alias}: declined (no terminal to ask; use --auto-accept)");
            Choice::Decline
        }
    };

    match choice {
        Choice::Decline => {
            let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
            println!("{alias}: declined");
            None
        }
        Choice::Accept | Choice::Pair => {
            if choice == Choice::Pair && verified {
                pair(storage, discovery, &fingerprint, &alias);
            }
            let ids: HashSet<String> = files.keys().cloned().collect();
            if decision_tx
                .send(PrepareUploadDecisionV2::Accept(ids))
                .is_err()
            {
                println!("{alias}: the request already ended");
                return None;
            }
            let total_bytes = files.values().map(|file| file.size).sum();
            println!(
                "{alias}: accepting {} file{} ({})",
                files.len(),
                if files.len() == 1 { "" } else { "s" },
                util::format_bytes(total_bytes),
            );
            Some((
                session_id,
                Incoming {
                    alias,
                    files: files.len(),
                    total_bytes,
                    received: 0,
                    failed: 0,
                    received_bytes: 0,
                    in_flight: 0,
                    started: Instant::now(),
                    ended: None,
                },
            ))
        }
    }
}

/// Asks on stdin. The blocking read runs off the runtime: while it waits, the
/// event loop must keep draining the server, so the request it belongs to
/// does not stall the whole server.
async fn ask(alias: &str, files: &HashMap<String, FileDto>, verified: bool) -> Choice {
    let alias = alias.to_string();
    let mut listed: Vec<(String, u64)> = files
        .values()
        .map(|file| (sanitize::single_line(&file.file_name), file.size))
        .collect();
    listed.sort_by(|left, right| right.1.cmp(&left.1));
    let total: u64 = listed.iter().map(|(_, size)| size).sum();
    // A short list is what a decision needs; a long one only drowns it.
    if listed.len() > 20 {
        listed.truncate(20);
    }
    tokio::task::spawn_blocking(move || prompt(&alias, &listed, total, verified))
        .await
        .unwrap_or(Choice::Decline)
}

fn prompt(alias: &str, listed: &[(String, u64)], total: u64, verified: bool) -> Choice {
    println!(
        "\n{alias} wants to send {} file{} ({})",
        listed.len(),
        if listed.len() == 1 { "" } else { "s" },
        util::format_bytes(total),
    );
    for (name, size) in listed {
        println!("  {name} ({})", util::format_bytes(*size));
    }
    print!(
        "{}",
        match verified {
            true => "Accept? y/N/p (p = accept and pair) ",
            false => "Accept? y/N ",
        }
    );
    let _ = std::io::stdout().flush();

    let mut line = String::new();
    match std::io::stdin().lock().read_line(&mut line) {
        Ok(0) | Err(_) => Choice::Decline,
        Ok(_) => match line.trim().to_ascii_lowercase().as_str() {
            "y" | "yes" => Choice::Accept,
            "p" | "pair" if verified => Choice::Pair,
            _ => Choice::Decline,
        },
    }
}

/// Remembers the sender, so its later requests are accepted silently.
fn pair(
    storage: &mut Repository,
    discovery: &Arc<DiscoveryHandle>,
    fingerprint: &str,
    alias: &str,
) {
    let channels = discovery
        .device_by_fingerprint(fingerprint)
        .map(|stored| PairedChannel::channels_of(&stored))
        .unwrap_or_default();
    match storage
        .paired
        .insert(fingerprint.to_string(), alias.to_string(), channels)
    {
        Ok(()) => println!("{alias}: paired, future requests are accepted without asking"),
        Err(err) => println!("{alias}: paired for this run, but saving failed: {err:#}"),
    }
}

/// Writes one file of an accepted session to a collision-free path, and
/// reports the outcome back to the event loop when the core server is done.
fn start_upload(
    session: &mut Incoming,
    session_id: &str,
    destination: &Path,
    file: FileDto,
    target_tx: oneshot::Sender<FileUploadTarget>,
    results_tx: &mpsc::Sender<ServeEvent>,
) {
    let name = sanitize::single_line(&file.file_name);
    let size = file.size;
    // `create_unique` sanitizes the sender-provided name for this filesystem
    // and reserves it by creating the file, so it can neither escape the
    // destination directory nor collide with an upload running at the same
    // time.
    let path = match util::create_unique(destination, &file.file_name) {
        Ok(path) => path,
        Err(err) => {
            // Dropping the responder declines the upload, so the core writes
            // nothing; the session summary counts the file as failed.
            println!("{}: cannot receive {name}: {err}", session.alias);
            session.failed += 1;
            return;
        }
    };
    session.in_flight += 1;
    println!(
        "{}: receiving {name} ({})",
        session.alias,
        util::format_bytes(size)
    );

    let (result_tx, result_rx) = oneshot::channel::<Result<(), String>>();
    let _ = target_tx.send(FileUploadTarget::Path {
        path,
        result_tx,
        progress_tx: None,
    });

    let results_tx = results_tx.clone();
    let session_id = session_id.to_string();
    tokio::spawn(async move {
        let result = match result_rx.await {
            Ok(result) => result,
            // The responder was dropped: the upload was aborted.
            Err(_) => Err("upload aborted".to_string()),
        };
        let _ = results_tx
            .send(ServeEvent::FileResult {
                session_id,
                name,
                size,
                result,
            })
            .await;
    });
}

fn apply_file_result(
    sessions: &mut HashMap<String, Incoming>,
    session_id: &str,
    name: &str,
    size: u64,
    result: Result<(), String>,
) {
    let Some(session) = sessions.get_mut(session_id) else {
        return;
    };
    session.in_flight = session.in_flight.saturating_sub(1);
    match result {
        Ok(()) => {
            session.received += 1;
            session.received_bytes += size;
            println!(
                "{}: received {name} ({})",
                session.alias,
                util::format_bytes(size)
            );
        }
        Err(err) => {
            session.failed += 1;
            println!("{}: failed to receive {name}: {err}", session.alias);
        }
    }
}

/// Prints the session summary once the server reported its end and no file
/// is still being written.
fn finish_if_done(sessions: &mut HashMap<String, Incoming>, session_id: &str) {
    let done = sessions
        .get(session_id)
        .is_some_and(|session| session.ended.is_some() && session.in_flight == 0);
    if !done {
        return;
    }
    let Some(session) = sessions.remove(session_id) else {
        return;
    };
    let Some(reason) = session.ended else {
        return;
    };
    match reason {
        SessionEndReasonV2::Finished => {
            let mut text = format!(
                "{}: received {} of {} file{} ({} of {}, took {})",
                session.alias,
                session.received,
                session.files,
                if session.files == 1 { "" } else { "s" },
                util::format_bytes(session.received_bytes),
                util::format_bytes(session.total_bytes),
                util::format_duration(session.started.elapsed()),
            );
            if session.failed > 0 {
                text.push_str(&format!(", {} failed", session.failed));
            }
            println!("{text}");
        }
        SessionEndReasonV2::Cancelled => println!(
            "{}: cancelled by the sender ({} of {} files received)",
            session.alias, session.received, session.files,
        ),
    }
}
