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
use localsend::http::server::common::save::FileUploadTarget;
use localsend::http::server::v2::{PrepareUploadDecisionV2, ServerEventV2, SessionEndReasonV2};
use localsend::http::server::web::{WebConfig, WebMode};
use localsend::http::server::{ServerConfigV2, ServerHandle, start_with_port};
use localsend::model::discovery::ProtocolType;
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
    /// One entry per requested file: its size, and whether it landed. A retry
    /// replaces the entry, so a file is never counted twice.
    outcomes: HashMap<String, (u64, bool)>,
    /// The attempt each file is on. A retried file can have two writes in
    /// flight at once, and the older result may reach the loop last: only the
    /// latest attempt is allowed to set the outcome.
    attempts: HashMap<String, u32>,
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
        file_id: String,
        attempt: u32,
        name: String,
        size: u64,
        result: Result<(), String>,
    },
}

/// An incoming request, as the server event carries it: what a decision needs.
struct Requested {
    session_id: String,
    files: HashMap<String, FileDto>,
    decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
    /// The verified channel the request arrived on. The discovery store is
    /// updated in a spawned task, so it may not know the device yet when the
    /// pairing is written: this is what the pairing falls back to.
    channel: Option<PairedChannel>,
}

/// A request waiting for the operator's answer on stdin. The event loop keeps
/// draining the server meanwhile, so Ctrl+C is still handled.
enum Pending {
    /// Files, plus possibly the preview text of a message.
    Files {
        request: Requested,
        alias: String,
        fingerprint: String,
        verified: bool,
    },

    /// A message alone: nothing is transferred, the answer decides whether its
    /// text is shown at all.
    Message {
        alias: String,
        text: String,
        decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
    },
}

pub async fn run(mut storage: Repository, options: Options) -> anyhow::Result<()> {
    std::fs::create_dir_all(&storage.destination).with_context(|| {
        format!(
            "Could not create the destination directory {}",
            storage.destination.display()
        )
    })?;
    let mut identity = storage.identity.as_ref().clone();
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
    // `--port 0` binds an ephemeral port: what is announced and printed has to
    // be the bound one, or peers dial a port nobody listens on.
    identity.port = server.port();

    let mut discovery = start_discovery(
        &identity,
        match options.web {
            true => ProtocolType::Http,
            false => ProtocolType::Https,
        },
    )
    .await;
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
    // The answers to the prompts: the read itself runs in its own task, so a
    // pending question does not stop the loop.
    let (choices_tx, mut choices_rx) = mpsc::channel::<(String, Choice)>(8);
    let mut sessions: HashMap<String, Incoming> = HashMap::new();
    let mut pending: HashMap<String, Pending> = HashMap::new();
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
                    let alias = sanitize::single_line(&info.alias);
                    // Only a fingerprint proven by a client certificate may be
                    // matched against the paired devices: over plain HTTP it
                    // is a self-reported value that anyone can claim.
                    let verified = !options.web && sender_fingerprint.is_some();
                    if verified {
                        device_confirmed(
                            &discovery.handle,
                            &identity.fingerprint,
                            ip.to_string(),
                            info.clone(),
                        );
                    }
                    let fingerprint = sender_fingerprint
                        .clone()
                        .unwrap_or_else(|| info.fingerprint.clone());
                    let paired = verified && storage.paired.contains(&fingerprint);

                    // A message carries its text in the request: accepting no
                    // file ends the session right away and nothing is
                    // transferred. It goes through the policy all the same: a
                    // receiver that declines everyone must not take text from
                    // a stranger either, and one that asks must ask.
                    if let Some(message) = message_of(&files) {
                        let text = sanitize::multi_line(message);
                        match (paired || policy == Policy::Accept, policy) {
                            (true, _) => {
                                let _ = decision_tx
                                    .send(PrepareUploadDecisionV2::Accept(HashSet::new()));
                                println!("\n{alias}: message\n{text}");
                            }
                            (false, Policy::Ask) => {
                                let choices = choices_tx.clone();
                                let prompt_alias = alias.clone();
                                pending.insert(
                                    session_id.clone(),
                                    Pending::Message {
                                        alias,
                                        text,
                                        decision_tx,
                                    },
                                );
                                tokio::spawn(async move {
                                    let choice = ask_message(&prompt_alias).await;
                                    let _ = choices.send((session_id, choice)).await;
                                });
                            }
                            (false, _) => {
                                let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
                                println!(
                                    "{alias}: message declined (no terminal to ask; use --auto-accept)"
                                );
                            }
                        }
                        continue;
                    }

                    let request = Requested {
                        session_id: session_id.clone(),
                        files,
                        decision_tx,
                        channel: match verified {
                            true => Some(PairedChannel {
                                host: ip.to_string(),
                                port: info.port,
                                protocol: info.protocol,
                            }),
                            false => None,
                        },
                    };
                    match (paired || policy == Policy::Accept, policy) {
                        (true, _) => {
                            if let Some((session_id, session)) = apply_choice(
                                &mut storage,
                                &discovery.handle,
                                &fingerprint,
                                request,
                                alias,
                                verified,
                                Choice::Accept,
                            ) {
                                sessions.insert(session_id, session);
                            }
                        }
                        (false, Policy::Ask) => {
                            // The blocking read is moved off this loop so the
                            // server keeps answering, and Ctrl+C still works,
                            // while the prompt waits.
                            let prompt_files = request.files.clone();
                            let choices = choices_tx.clone();
                            let prompt_alias = alias.clone();
                            pending.insert(
                                session_id.clone(),
                                Pending::Files {
                                    request,
                                    alias,
                                    fingerprint,
                                    verified,
                                },
                            );
                            tokio::spawn(async move {
                                let choice = ask(&prompt_alias, &prompt_files, verified).await;
                                let _ = choices.send((session_id, choice)).await;
                            });
                        }
                        (false, _) => {
                            if let Some((session_id, session)) = apply_choice(
                                &mut storage,
                                &discovery.handle,
                                &fingerprint,
                                request,
                                alias,
                                verified,
                                Choice::Decline,
                            ) {
                                sessions.insert(session_id, session);
                            }
                        }
                    }
                }
                ServerEventV2::FileUpload {
                    session_id,
                    file_id,
                    file,
                    target_tx,
                } => {
                    match sessions.get_mut(&session_id) {
                        // A upload offered after the session ended is not
                        // written: dropping the responder fails it in the core.
                        Some(session) if session.ended.is_none() => start_upload(
                            session,
                            &session_id,
                            &file_id,
                            &storage.destination,
                            file,
                            target_tx,
                            &results_tx,
                        ),
                        // An unknown session: dropping the responder fails the
                        // upload instead of writing an untracked file.
                        _ => drop((file_id, target_tx)),
                    }
                }
                ServerEventV2::SessionEnd { session_id, reason } => {
                    if let Some(session) = sessions.get_mut(&session_id) {
                        session.ended = Some(reason);
                    }
                    finish_if_done(&mut sessions, &session_id);
                }
                ServerEventV2::PrepareUploadAborted { session_id } => {
                    if pending.remove(&session_id).is_none() && !sessions.contains_key(&session_id) {
                        println!("A sender aborted its request");
                    }
                }
                ServerEventV2::CancelReceived { .. } => {}
                ServerEventV2::ListenerFailed { error } => {
                    break Err(anyhow::anyhow!("Server stopped: {error}"));
                }
            },
            Some((session_id, choice)) = choices_rx.recv() => {
                match pending.remove(&session_id) {
                    Some(Pending::Files {
                        request,
                        alias,
                        fingerprint,
                        verified,
                    }) => {
                        if let Some((session_id, session)) = apply_choice(
                            &mut storage,
                            &discovery.handle,
                            &fingerprint,
                            request,
                            alias,
                            verified,
                            choice,
                        ) {
                            sessions.insert(session_id, session);
                        }
                    }
                    Some(Pending::Message {
                        alias,
                        text,
                        decision_tx,
                    }) => apply_message_choice(&alias, &text, decision_tx, choice),
                    None => {}
                }
            }
            Some(event) = results_rx.recv() => {
                let ServeEvent::FileResult {
                    session_id,
                    file_id,
                    attempt,
                    name,
                    size,
                    result,
                } = event;
                apply_file_result(
                    &mut sessions,
                    &session_id,
                    &file_id,
                    attempt,
                    &name,
                    size,
                    result,
                );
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
    println!("{:<14}{}", "Port:", server.port());
    println!("{:<14}{}", "Destination:", storage.destination.display());
    println!("{:<14}{}", "Config:", storage.dir.display());
    println!("{:<14}{}", "Fingerprint:", storage.identity.fingerprint);
    // Whether a PIN is set, never which one: the banner is also what ends up
    // in a service's log.
    if options.pin.is_some() {
        println!("{:<14}enabled (the sender passes it as --pin)", "PIN:");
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

/// Answers an incoming request and returns the session to track when it was
/// accepted. The decision is taken here: telling the sender first, and
/// persisting the pairing only if that succeeded.
fn apply_choice(
    storage: &mut Repository,
    discovery: &Arc<DiscoveryHandle>,
    fingerprint: &str,
    request: Requested,
    alias: String,
    verified: bool,
    choice: Choice,
) -> Option<(String, Incoming)> {
    let Requested {
        session_id,
        files,
        decision_tx,
        channel,
    } = request;

    if choice == Choice::Decline {
        let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
        println!("{alias}: declined");
        return None;
    }

    // The sizes are added up before the sender is told: an overflowing total
    // is a request that cannot be accounted for, so it is declined instead.
    let Some(total_bytes) = files
        .values()
        .try_fold(0u64, |total, file| total.checked_add(file.size))
    else {
        let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
        println!("{alias}: declined (the declared sizes do not add up)");
        return None;
    };

    let ids: HashSet<String> = files.keys().cloned().collect();
    if decision_tx
        .send(PrepareUploadDecisionV2::Accept(ids))
        .is_err()
    {
        println!("{alias}: the request already ended");
        return None;
    }
    // The decision is delivered, so the pairing can be written: a request that
    // ended before its answer is not a device worth remembering.
    if choice == Choice::Pair && verified {
        pair(storage, discovery, fingerprint, &alias, channel.as_ref());
    }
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
            outcomes: HashMap::new(),
            attempts: HashMap::new(),
            in_flight: 0,
            started: Instant::now(),
            ended: None,
        },
    ))
}

/// Answers a message request: nothing is written, and the text is shown only
/// when the operator took it.
fn apply_message_choice(
    alias: &str,
    text: &str,
    decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
    choice: Choice,
) {
    if choice == Choice::Decline {
        let _ = decision_tx.send(PrepareUploadDecisionV2::Decline);
        println!("{alias}: message declined");
        return;
    }
    if decision_tx
        .send(PrepareUploadDecisionV2::Accept(HashSet::new()))
        .is_err()
    {
        println!("{alias}: the request already ended");
        return;
    }
    println!("\n{alias}: message\n{text}");
}

/// Asks about a message on stdin, off the runtime like [`ask`].
///
/// The text is not shown here: a stranger's message must not be displayed
/// before it is accepted, and the prompt is a decision aid, not a reader.
async fn ask_message(alias: &str) -> Choice {
    let alias = alias.to_string();
    tokio::task::spawn_blocking(move || prompt_message(&alias))
        .await
        .unwrap_or(Choice::Decline)
}

fn prompt_message(alias: &str) -> Choice {
    println!("\n{alias} wants to send a message (its text is shown only if accepted).");
    print!("Accept? y/N ");
    let _ = std::io::stdout().flush();

    let mut line = String::new();
    match std::io::stdin().lock().read_line(&mut line) {
        Ok(0) | Err(_) => Choice::Decline,
        Ok(_) => match line.trim().to_ascii_lowercase().as_str() {
            "y" | "yes" => Choice::Accept,
            _ => Choice::Decline,
        },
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
    let count = listed.len();
    // A short list is what a decision needs; a long one only drowns it.
    let mut omitted = 0;
    if count > 20 {
        listed.truncate(20);
        omitted = count - 20;
    }
    tokio::task::spawn_blocking(move || prompt(&alias, &listed, count, total, omitted, verified))
        .await
        .unwrap_or(Choice::Decline)
}

fn prompt(
    alias: &str,
    listed: &[(String, u64)],
    count: usize,
    total: u64,
    omitted: usize,
    verified: bool,
) -> Choice {
    // The count is the request's, not the shortened list's: the answer
    // applies to everything the sender asked to send.
    println!(
        "\n{alias} wants to send {count} file{} ({})",
        if count == 1 { "" } else { "s" },
        util::format_bytes(total),
    );
    for (name, size) in listed {
        println!("  {name} ({})", util::format_bytes(*size));
    }
    if omitted > 0 {
        println!("  ... and {omitted} more, not listed");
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
    current: Option<&PairedChannel>,
) {
    let mut channels = discovery
        .device_by_fingerprint(fingerprint)
        .map(|stored| PairedChannel::channels_of(&stored))
        .unwrap_or_default();
    // The channel of the request is proven by its client certificate, so it is
    // kept even when the discovery update for it has not run yet — otherwise
    // the pairing would be saved without any address to rediscover.
    match current {
        Some(channel) if !channels.contains(channel) => channels.insert(0, channel.clone()),
        _ => {}
    }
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
    file_id: &str,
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
            // nothing; the summary still counts the file as failed.
            println!("{}: cannot receive {name}: {err}", session.alias);
            session.outcomes.insert(file_id.to_string(), (size, false));
            return;
        }
    };
    let attempt = session.attempts.get(file_id).copied().unwrap_or(0) + 1;
    session.attempts.insert(file_id.to_string(), attempt);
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
    let file_id = file_id.to_string();
    tokio::spawn(async move {
        let result = match result_rx.await {
            Ok(result) => result,
            // The responder was dropped: the upload was aborted.
            Err(_) => Err("upload aborted".to_string()),
        };
        let _ = results_tx
            .send(ServeEvent::FileResult {
                session_id,
                file_id,
                attempt,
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
    file_id: &str,
    attempt: u32,
    name: &str,
    size: u64,
    result: Result<(), String>,
) {
    let Some(session) = sessions.get_mut(session_id) else {
        return;
    };
    session.in_flight = session.in_flight.saturating_sub(1);
    // A retried file can still have its older attempt reporting now. That
    // result is stale: applying it would overwrite the newer one, so a
    // successful retry could end up counted as a failure.
    if session.attempts.get(file_id).copied().unwrap_or(0) != attempt {
        return;
    }
    match result {
        Ok(()) => {
            println!(
                "{}: received {name} ({})",
                session.alias,
                util::format_bytes(size)
            );
            session.outcomes.insert(file_id.to_string(), (size, true));
        }
        Err(err) => {
            println!("{}: failed to receive {name}: {err}", session.alias);
            // A later retry of the same file replaces this outcome instead of
            // counting as a second file.
            session.outcomes.insert(file_id.to_string(), (size, false));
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
    // Counted from the per-file outcomes, so a file that was retried is one
    // file and its last attempt is what counts.
    let received = session.outcomes.values().filter(|(_, ok)| *ok).count();
    let failed = session.outcomes.len() - received;
    let received_bytes: u64 = session
        .outcomes
        .values()
        .filter(|(_, ok)| *ok)
        .map(|(size, _)| size)
        .sum();
    match reason {
        SessionEndReasonV2::Finished => {
            let mut text = format!(
                "{}: received {} of {} file{} ({} of {}, took {})",
                session.alias,
                received,
                session.files,
                if session.files == 1 { "" } else { "s" },
                util::format_bytes(received_bytes),
                util::format_bytes(session.total_bytes),
                util::format_duration(session.started.elapsed()),
            );
            if failed > 0 {
                text.push_str(&format!(", {failed} failed"));
            }
            println!("{text}");
        }
        SessionEndReasonV2::Cancelled => println!(
            "{}: cancelled by the sender ({} of {} files received)",
            session.alias, received, session.files,
        ),
    }
}
