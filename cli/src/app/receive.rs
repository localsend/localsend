//! The receiving side: incoming transfer requests, the Y/N/P decision and the
//! active receive session.

use super::App;
use super::sending::MAX_MESSAGE_BYTES;
use crate::sanitize;
use crate::ui::Category;
use crate::util::{self, SpeedMeter};
use localsend::http::client::v2::LsHttpClientV2;
use localsend::http::server::common::save::FileUploadTarget;
use localsend::http::server::v2::{PrepareUploadDecisionV2, ServerEventV2, SessionEndReasonV2};
use localsend::model::discovery::ProtocolType;
use localsend::model::transfer::FileDto;
use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, oneshot};

/// Where to reach the device a receive session originates from, so a
/// receiver-side cancel can be delivered back to it over HTTP.
#[derive(Clone)]
pub(super) struct SenderTarget {
    pub(super) host: String,
    pub(super) port: u16,
    pub(super) protocol: ProtocolType,
    pub(super) fingerprint: String,
}

/// An incoming transfer request waiting for the user's Y/N/P decision.
pub(super) struct PendingReceive {
    pub(super) session_id: String,
    pub(super) alias: String,
    pub(super) sender: SenderTarget,
    /// Whether `sender.fingerprint` is proven by a client certificate.
    /// Only verified senders can be paired.
    pub(super) verified: bool,
    pub(super) files: HashMap<String, FileDto>,
    pub(super) decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
}

/// An accepted upload session that is being received.
pub(super) struct ReceiveSession {
    pub(super) session_id: String,
    pub(super) alias: String,
    pub(super) sender: SenderTarget,
    pub(super) files: HashMap<String, FileDto>,
    pub(super) total_bytes: u64,
    pub(super) finished_files: usize,
    pub(super) failed_files: usize,
    pub(super) finalized_bytes: u64,
    pub(super) in_progress: HashMap<String, Arc<AtomicU64>>,
    attempts: HashMap<String, u64>,
    file_outcomes: HashMap<String, bool>,
    pub(super) started: Instant,
    pub(super) speed: SpeedMeter,

    /// Set when the server reported the end of the session. The summary is
    /// deferred until the in-flight per-file results have all arrived.
    pub(super) ended: Option<SessionEndReasonV2>,
}

impl ReceiveSession {
    fn new(
        session_id: String,
        alias: String,
        sender: SenderTarget,
        files: HashMap<String, FileDto>,
    ) -> Self {
        let total_bytes = files.values().map(|file| file.size).sum();
        Self {
            session_id,
            alias,
            sender,
            files,
            total_bytes,
            finished_files: 0,
            failed_files: 0,
            finalized_bytes: 0,
            in_progress: HashMap::new(),
            attempts: HashMap::new(),
            file_outcomes: HashMap::new(),
            started: Instant::now(),
            speed: SpeedMeter::new(),
            ended: None,
        }
    }

    pub(super) fn done_bytes(&self) -> u64 {
        self.finalized_bytes
            + self
                .in_progress
                .values()
                .map(|progress| progress.load(Ordering::Relaxed))
                .sum::<u64>()
    }

    fn begin_attempt(&mut self, file_id: &str) -> u64 {
        let entry = self.attempts.entry(file_id.to_string()).or_insert(0);
        *entry += 1;
        *entry
    }

    fn record_attempt_outcome(&mut self, file_id: &str, attempt: u64, ok: bool) -> bool {
        if self.attempts.get(file_id).copied() != Some(attempt) {
            return false;
        }
        self.in_progress.remove(file_id);
        let file_size = self.files.get(file_id).map(|file| file.size).unwrap_or(0);
        match self.file_outcomes.insert(file_id.to_string(), ok) {
            Some(true) => {
                self.finished_files = self.finished_files.saturating_sub(1);
                self.finalized_bytes = self.finalized_bytes.saturating_sub(file_size);
            }
            Some(false) => {
                self.failed_files = self.failed_files.saturating_sub(1);
            }
            None => {}
        }
        if ok {
            self.finished_files += 1;
            self.finalized_bytes += file_size;
        } else {
            self.failed_files += 1;
        }
        true
    }
}

/// Returns the text of a "message request": a single text file whose content
/// is already included as a preview, so there is nothing left to transfer.
/// Text larger than [`MAX_MESSAGE_BYTES`] is received as a file instead.
fn message_of(files: &HashMap<String, FileDto>) -> Option<&str> {
    if files.len() != 1 {
        return None;
    }
    let file = files.values().next()?;
    if file.file_type != "text" && !file.file_type.starts_with("text/") {
        return None;
    }
    if file.size > MAX_MESSAGE_BYTES as u64 {
        return None;
    }
    file.preview
        .as_deref()
        .filter(|preview| preview.len() <= MAX_MESSAGE_BYTES)
}

/// Maximum number of files listed in an incoming request prompt.
const MAX_LISTED_FILES: usize = 20;

/// The user's decision on a [`PendingReceive`].
#[derive(Debug, PartialEq)]
pub(super) enum Answer {
    Accept,
    Decline,
    AcceptAndPair,
}

/// Lets the server write an upload into the file created for it at `path`, and
/// returns the outcome. The file is removed again unless it arrived in full.
async fn receive_into(
    path: PathBuf,
    progress: Arc<AtomicU64>,
    target_tx: oneshot::Sender<FileUploadTarget>,
) -> Result<(), String> {
    let (progress_tx, mut progress_rx) = mpsc::channel::<u64>(16);
    let (result_tx, result_rx) = oneshot::channel::<Result<(), String>>();
    let _ = target_tx.send(FileUploadTarget::Path {
        path: path.clone(),
        result_tx,
        progress_tx: Some(progress_tx),
    });

    // A request that was dropped halfway leaves its writer running for a
    // moment, and that could create the file again after it was removed. The
    // writer keeps the progress channel open until it is done.
    let (result, ()) = tokio::join!(result_rx, async {
        while let Some(written) = progress_rx.recv().await {
            progress.store(written, Ordering::Relaxed);
        }
    });

    let result = result.unwrap_or_else(|_| Err("Upload aborted".to_string()));
    if result.is_err() {
        let _ = tokio::fs::remove_file(&path).await;
    }
    result
}

impl App {
    pub(super) fn handle_server_event(&mut self, event: ServerEventV2) {
        match event {
            ServerEventV2::Register { ip, info } => {
                self.device_confirmed(ip.to_string(), info);
            }
            ServerEventV2::PrepareUpload {
                session_id,
                ip,
                info,
                sender_fingerprint,
                files,
                decision_tx,
            } => {
                // Queued by a server that has since been stopped (e.g. a web
                // mode toggle): the sender is gone, and `verified` below would
                // be judged against the new mode.
                if decision_tx.is_closed() {
                    return;
                }

                // While a web page is served, the server runs without TLS (see
                // `restart_server`), so the fingerprint is only self-reported
                // and any sender could claim to be a paired device. Otherwise
                // it is proven by the client certificate, and core rejects a
                // request whose `info` claims another one.
                let verified = self.web.is_none() && sender_fingerprint.is_some();

                // The sender is clearly reachable; make sure it has a slot.
                // Only a proven `info` may enter the store: a claim could
                // rename a known device or attach a channel to it.
                if verified {
                    self.device_confirmed(ip.to_string(), info.clone());
                }

                let alias = sanitize::single_line(&info.alias);
                if let Some(message) = message_of(&files) {
                    // Nothing to transfer: the text is the request. Accepting
                    // no file ends the session right away.
                    let _ = decision_tx.send(PrepareUploadDecisionV2::Accept(HashSet::new()));
                    self.ui.log(
                        Category::Receive,
                        &format!(
                            "{alias}: Message received\n{}",
                            sanitize::multi_line(message)
                        ),
                    );
                    return;
                }

                let sender = SenderTarget {
                    host: ip.to_string(),
                    port: info.port,
                    protocol: info.protocol,
                    fingerprint: sender_fingerprint.unwrap_or_else(|| info.fingerprint.clone()),
                };

                if verified && self.storage.paired.contains(&sender.fingerprint) {
                    let ids: HashSet<String> = files.keys().cloned().collect();
                    if decision_tx
                        .send(PrepareUploadDecisionV2::Accept(ids))
                        .is_ok()
                    {
                        // Nothing to confirm: the progress bar and the summary
                        // are the whole story for an auto-accepted request.
                        self.receive = Some(ReceiveSession::new(session_id, alias, sender, files));
                    }
                } else {
                    let total: u64 = files.values().map(|file| file.size).sum();
                    let mut lines = vec![
                        alias.clone(),
                        format!("\nFiles ({}, {}):", files.len(), util::format_bytes(total)),
                    ];
                    let mut sorted: Vec<&FileDto> = files.values().collect();
                    sorted.sort_by_key(|file| std::cmp::Reverse(file.size));
                    for file in sorted.iter().take(MAX_LISTED_FILES) {
                        lines.push(format!(
                            "  {} ({})",
                            sanitize::single_line(&file.file_name),
                            util::format_bytes(file.size)
                        ));
                    }
                    if sorted.len() > MAX_LISTED_FILES {
                        lines.push(format!(
                            "  ... and {} more",
                            sorted.len() - MAX_LISTED_FILES
                        ));
                    }
                    // Unverified senders have no stable identity worth pairing:
                    // the fingerprint is a self-reported payload value.
                    let prompt = match verified {
                        false => "\nAccept? Y/N",
                        true => "\nAccept? Y/N/P (P = accept and pair)",
                    };
                    lines.push(prompt.to_string());
                    self.ui.log(Category::Receive, &lines.join("\n"));
                    self.pending = Some(PendingReceive {
                        session_id,
                        alias,
                        sender,
                        verified,
                        files,
                        decision_tx,
                    });
                }
            }
            ServerEventV2::FileUpload {
                session_id,
                file_id,
                file,
                target_tx,
            } => self.handle_file_upload(session_id, file_id, file, target_tx),
            ServerEventV2::SessionEnd { session_id, reason } => {
                let Some(session) = self
                    .receive
                    .as_mut()
                    .filter(|session| session.session_id == session_id)
                else {
                    return;
                };
                // The per-file results race with this event (they arrive on
                // the app's own channel); print the summary only once the
                // last in-flight file has reported its outcome.
                session.ended = Some(reason);
                self.finish_receive_if_done();
            }
            ServerEventV2::PrepareUploadAborted { session_id } => {
                if let Some(pending) = &self.pending
                    && pending.session_id == session_id
                {
                    let pending = self.pending.take().unwrap();
                    self.ui.log(
                        Category::Receive,
                        &format!("{}: Aborted by sender", pending.alias),
                    );
                }
            }
            ServerEventV2::CancelReceived { ip, session_id } => {
                if let Some(send) = &self.send
                    && send.session_id.as_deref() == Some(session_id.as_str())
                    && send.host == ip.to_string()
                {
                    send.cancel.by_peer.store(true, Ordering::Relaxed);
                    send.cancel.token.cancel();
                }
            }
            ServerEventV2::ListenerFailed { error } => {
                self.ui.log(
                    Category::Receive,
                    &format!("Server stopped, no longer receiving: {error}"),
                );
            }
        }
    }

    fn handle_file_upload(
        &mut self,
        session_id: String,
        file_id: String,
        file: FileDto,
        target_tx: oneshot::Sender<FileUploadTarget>,
    ) {
        let Some(session) = self
            .receive
            .as_mut()
            .filter(|session| session.session_id == session_id)
        else {
            // Unknown session: dropping the responder fails the request.
            return;
        };

        let attempt = session.begin_attempt(&file_id);
        let destination = &self.storage.destination;
        let path = match util::create_unique(destination, &file.file_name) {
            Ok(path) => path,
            Err(err) => {
                // Dropping the responder fails the request.
                let destination = destination.display();
                let result = Err(format!("Failed to create a file in {destination}: {err}"));
                self.receive_file_result(session_id, file_id, attempt, result);
                return;
            }
        };

        let progress = Arc::new(AtomicU64::new(0));
        session
            .in_progress
            .insert(file_id.clone(), progress.clone());

        let events_tx = self.events_tx.clone();
        self.uploads.spawn(async move {
            let result = receive_into(path, progress, target_tx).await;
            let _ = events_tx
                .send(super::AppEvent::ReceiveFileResult {
                    session_id,
                    file_id,
                    attempt,
                    result,
                })
                .await;
        });
    }

    pub(super) fn receive_file_result(
        &mut self,
        session_id: String,
        file_id: String,
        attempt: u64,
        result: Result<(), String>,
    ) {
        let Some(session) = self
            .receive
            .as_mut()
            .filter(|session| session.session_id == session_id)
        else {
            return;
        };
        if !session.record_attempt_outcome(&file_id, attempt, result.is_ok()) {
            return;
        }
        if let Err(err) = result {
            let name = session
                .files
                .get(&file_id)
                .map(|file| sanitize::single_line(&file.file_name))
                .unwrap_or_else(|| sanitize::single_line(&file_id));
            let alias = session.alias.clone();
            self.ui.log(
                Category::Receive,
                &format!("{alias}: Failed to receive {name}: {err}"),
            );
        }
        self.finish_receive_if_done();
    }

    /// Prints the session summary and clears the session once the server
    /// reported its end and no per-file result is outstanding.
    fn finish_receive_if_done(&mut self) {
        let done = self
            .receive
            .as_ref()
            .is_some_and(|session| session.ended.is_some() && session.in_progress.is_empty());
        if !done {
            return;
        }
        let session = self.receive.take().unwrap();
        match session.ended.unwrap() {
            SessionEndReasonV2::Finished => {
                let mut text = format!(
                    "{}: Received {} file{} ({}, took {})",
                    session.alias,
                    session.finished_files,
                    if session.finished_files == 1 { "" } else { "s" },
                    util::format_bytes(session.finalized_bytes),
                    util::format_duration(session.started.elapsed()),
                );
                if session.failed_files > 0 {
                    text.push_str(&format!(", {} failed", session.failed_files));
                }
                self.ui.log(Category::Receive, &text);
            }
            SessionEndReasonV2::Cancelled => {
                self.ui.log(
                    Category::Receive,
                    &format!(
                        "{}: Cancelled by sender ({} of {} files received)",
                        session.alias,
                        session.finished_files,
                        session.files.len(),
                    ),
                );
            }
        }
        self.render_status();
    }

    /// Cancels the active receive session: rejects further uploads on the
    /// server, notifies the sender and prints the summary. Late per-file
    /// results are dropped by the session-id filters.
    pub(super) fn cancel_receive(&mut self) {
        let Some(session) = self.receive.take() else {
            return;
        };
        let server = self.server.clone();
        let identity = self.storage.identity.clone();
        let sender = session.sender.clone();
        let session_id = session.session_id.clone();
        tokio::spawn(async move {
            server.cancel_v2_session(&session_id).await;

            // Best effort: without it the sender only notices through its
            // failing upload requests.
            let expected_fingerprint = match sender.protocol {
                ProtocolType::Https => Some(sender.fingerprint.clone()),
                ProtocolType::Http => None,
            };
            let Ok(client) = LsHttpClientV2::try_new(
                &identity.key_pem,
                &identity.cert_pem,
                expected_fingerprint,
                Some(Duration::from_secs(5)),
            ) else {
                return;
            };
            let protocol = match sender.protocol {
                ProtocolType::Http => ProtocolType::Http,
                ProtocolType::Https => ProtocolType::Https,
            };
            let _ = client
                .cancel(protocol, &sender.host, sender.port, &session_id)
                .await;
        });
        self.ui.log(
            Category::Receive,
            &format!(
                "{}: cancelled ({} of {} files received)",
                session.alias,
                session.finished_files,
                session.files.len(),
            ),
        );
        self.render_status();
    }

    pub(super) fn answer_pending(&mut self, answer: Answer) {
        let Some(pending) = self.pending.take() else {
            return;
        };
        match answer {
            Answer::Decline => {
                let _ = pending.decision_tx.send(PrepareUploadDecisionV2::Decline);
                self.ui.log(
                    Category::Receive,
                    &format!("{}: You declined", pending.alias),
                );
            }
            Answer::Accept | Answer::AcceptAndPair => {
                self.ui.log(
                    Category::Receive,
                    &format!("{}: You accepted", pending.alias),
                );
                // P was not offered for an unverified sender; a stray press
                // still accepts, but never pairs.
                if matches!(answer, Answer::AcceptAndPair) && pending.verified {
                    let channels = self
                        .discovery
                        .device_by_fingerprint(&pending.sender.fingerprint)
                        .map(|stored| crate::storage::PairedChannel::channels_of(&stored))
                        .unwrap_or_default();
                    match self.storage.paired.insert(
                        pending.sender.fingerprint.clone(),
                        pending.alias.clone(),
                        channels,
                    ) {
                        Ok(()) => self.ui.log(
                            Category::Receive,
                            &format!(
                                "{}: Paired. Future requests are auto-accepted.",
                                pending.alias
                            ),
                        ),
                        Err(err) => self.ui.log(
                            Category::Receive,
                            &format!(
                                "{}: Paired for this run, but saving failed: {err:#}",
                                pending.alias
                            ),
                        ),
                    }
                }
                let ids: HashSet<String> = pending.files.keys().cloned().collect();
                if pending
                    .decision_tx
                    .send(PrepareUploadDecisionV2::Accept(ids))
                    .is_err()
                {
                    self.ui.log(
                        Category::Receive,
                        &format!("{}: request already ended", pending.alias),
                    );
                    return;
                }
                self.receive = Some(ReceiveSession::new(
                    pending.session_id,
                    pending.alias,
                    pending.sender,
                    pending.files,
                ));
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::{MAX_MESSAGE_BYTES, ReceiveSession, SenderTarget, message_of, receive_into};
    use localsend::http::server::common::save::FileUploadTarget;
    use localsend::model::transfer::FileDto;
    use std::collections::HashMap;
    use std::path::PathBuf;
    use std::sync::Arc;
    use std::sync::atomic::AtomicU64;
    use std::time::Duration;
    use tokio::sync::{mpsc, oneshot};
    use tokio::task::JoinHandle;

    fn text_request(preview: &str, size: u64) -> HashMap<String, FileDto> {
        let file = FileDto {
            id: "id".to_string(),
            file_name: "id.txt".to_string(),
            size,
            file_type: "text/plain".to_string(),
            sha256: None,
            preview: Some(preview.to_string()),
            metadata: None,
        };
        HashMap::from([(file.id.clone(), file)])
    }

    #[test]
    fn short_text_is_a_message() {
        assert_eq!(message_of(&text_request("hello", 5)), Some("hello"));
        let limit = "a".repeat(MAX_MESSAGE_BYTES);
        assert_eq!(
            message_of(&text_request(&limit, MAX_MESSAGE_BYTES as u64)),
            Some(limit.as_str())
        );
    }

    #[test]
    fn oversized_text_is_received_as_a_file() {
        let text = "a".repeat(MAX_MESSAGE_BYTES + 1);
        assert_eq!(message_of(&text_request(&text, text.len() as u64)), None);
        // A peer cannot bypass the limit by claiming a small size.
        assert_eq!(message_of(&text_request(&text, 1)), None);
        // Nor send a short preview of a large file.
        assert_eq!(message_of(&text_request("preview", 42_000_000)), None);
    }

    /// An upload that is being received, with the ends of it the server has.
    struct Upload {
        path: PathBuf,
        outcome: JoinHandle<Result<(), String>>,
        result_tx: oneshot::Sender<Result<(), String>>,
        progress_tx: mpsc::Sender<u64>,
    }

    fn temp_file() -> PathBuf {
        let path = std::env::temp_dir().join(format!("localsend-{}", uuid::Uuid::new_v4()));
        std::fs::write(&path, "first bytes").unwrap();
        path
    }

    async fn start_upload() -> Upload {
        let path = temp_file();
        let (target_tx, target_rx) = oneshot::channel();
        let progress = Arc::new(AtomicU64::new(0));
        let outcome = tokio::spawn(receive_into(path.clone(), progress, target_tx));
        match target_rx.await.unwrap() {
            FileUploadTarget::Path {
                result_tx,
                progress_tx,
                ..
            } => Upload {
                path,
                outcome,
                result_tx,
                progress_tx: progress_tx.unwrap(),
            },
            _ => panic!("expected a path"),
        }
    }

    #[tokio::test]
    async fn a_complete_file_is_kept() {
        let upload = start_upload().await;

        drop(upload.progress_tx);
        upload.result_tx.send(Ok(())).unwrap();

        assert_eq!(upload.outcome.await.unwrap(), Ok(()));
        assert_eq!(std::fs::read(&upload.path).unwrap(), b"first bytes");
        std::fs::remove_file(upload.path).unwrap();
    }

    #[tokio::test]
    async fn a_failed_file_is_removed() {
        let upload = start_upload().await;

        drop(upload.progress_tx);
        let error = Err("Checksum mismatch".to_string());
        upload.result_tx.send(error.clone()).unwrap();

        assert_eq!(upload.outcome.await.unwrap(), error);
        assert!(!upload.path.exists());
    }

    #[tokio::test]
    async fn an_aborted_file_is_removed_once_its_writer_is_done() {
        let upload = start_upload().await;

        // The request is gone, but its writer has yet to open the file.
        drop(upload.result_tx);
        tokio::time::sleep(Duration::from_millis(50)).await;
        std::fs::write(&upload.path, "more bytes").unwrap();
        drop(upload.progress_tx);

        let error = Err("Upload aborted".to_string());
        assert_eq!(upload.outcome.await.unwrap(), error);
        assert!(!upload.path.exists());
    }

    #[tokio::test]
    async fn the_file_of_a_request_that_is_already_gone_is_removed() {
        let path = temp_file();
        let (target_tx, target_rx) = oneshot::channel();
        drop(target_rx);

        let result = receive_into(path.clone(), Arc::new(AtomicU64::new(0)), target_tx).await;

        assert_eq!(result, Err("Upload aborted".to_string()));
        assert!(!path.exists());
    }

    #[test]
    fn retry_replaces_prior_failed_outcome_and_ignores_stale_attempt() {
        let mut files = HashMap::new();
        files.insert(
            "f1".to_string(),
            FileDto {
                id: "f1".to_string(),
                file_name: "a.bin".to_string(),
                size: 1024,
                file_type: "application/octet-stream".to_string(),
                sha256: None,
                preview: None,
                metadata: None,
            },
        );
        let mut session = ReceiveSession::new(
            "s1".to_string(),
            "Peer".to_string(),
            SenderTarget {
                protocol: localsend::model::discovery::ProtocolType::Http,
                host: "127.0.0.1".to_string(),
                port: 53317,
                fingerprint: "peer-fp".to_string(),
            },
            files,
        );

        let a1 = session.begin_attempt("f1");
        session
            .in_progress
            .insert("f1".to_string(), Arc::new(AtomicU64::new(100)));
        assert!(session.record_attempt_outcome("f1", a1, false));
        assert_eq!(session.failed_files, 1);
        assert_eq!(session.finished_files, 0);

        let a2 = session.begin_attempt("f1");
        session
            .in_progress
            .insert("f1".to_string(), Arc::new(AtomicU64::new(512)));
        assert!(!session.record_attempt_outcome("f1", a1, false));
        assert!(session.in_progress.contains_key("f1"));

        assert!(session.record_attempt_outcome("f1", a2, true));
        assert_eq!(session.finished_files, 1);
        assert_eq!(session.failed_files, 0);
        assert_eq!(session.finalized_bytes, 1024);
        assert!(session.in_progress.is_empty());
    }

    #[test]
    fn failed_file_without_retry_stays_failed() {
        let mut files = HashMap::new();
        files.insert(
            "f1".to_string(),
            FileDto {
                id: "f1".to_string(),
                file_name: "a.bin".to_string(),
                size: 256,
                file_type: "application/octet-stream".to_string(),
                sha256: None,
                preview: None,
                metadata: None,
            },
        );
        let mut session = ReceiveSession::new(
            "s2".to_string(),
            "Peer".to_string(),
            SenderTarget {
                protocol: localsend::model::discovery::ProtocolType::Http,
                host: "127.0.0.1".to_string(),
                port: 53317,
                fingerprint: "peer-fp".to_string(),
            },
            files,
        );

        let a1 = session.begin_attempt("f1");
        session
            .in_progress
            .insert("f1".to_string(), Arc::new(AtomicU64::new(64)));
        assert!(session.record_attempt_outcome("f1", a1, false));
        assert_eq!(session.finished_files, 0);
        assert_eq!(session.failed_files, 1);
        assert_eq!(session.finalized_bytes, 0);
    }
}
