use crate::http::dto_v2::{
    InfoResponseDtoV2, PrepareUploadRequestDtoV2, PrepareUploadResponseDtoV2, RegisterDtoV2,
    RegisterResponseDtoV2,
};
use crate::http::server::common::collect_to_json::CollectToJson;
use crate::http::server::common::error::AppError;
use crate::http::server::common::pin::check_pin;
use crate::http::server::common::query::parse_query;
use crate::http::server::common::response::{empty_body, BoxedBody, JsonResponse};
use crate::http::server::common::save::{FileTimestamps, FileUploadTarget, SaveResult};
use crate::http::server::common::session::{
    FileStatusV2, PendingSessionV2, SessionFileV2, SessionStateV2, UploadSessionV2,
};
use crate::http::server::PeerIp;
use crate::http::server::{common, AppState, RequestClientInfo, V2State};
use crate::model::discovery::PROTOCOL_VERSION_V2;
use crate::model::transfer::FileDto;
use crate::util::filename;
use hyper::body::Incoming;
use hyper::{Request, Response, StatusCode};
use std::collections::{HashMap, HashSet};
use std::sync::Arc;
use tokio::sync::{oneshot, Notify};
use tokio_util::sync::CancellationToken;
use uuid::Uuid;

/// Events emitted by the v2 HTTP server that must be handled by the application.
#[derive(Debug)]
pub enum ServerEventV2 {
    /// A device registered itself via `POST /api/localsend/v2/register`.
    ///
    /// On TLS, this event is only emitted when `info.fingerprint` matches the
    /// SHA-256 fingerprint of the client certificate verified during the mTLS
    /// handshake, so the fingerprint cannot be spoofed. Clients without a
    /// certificate are ignored.
    Register {
        /// The IP address of the remote device.
        ip: PeerIp,

        /// The device information sent by the remote device.
        info: RegisterDtoV2,
    },

    /// A sender requests to upload files via `POST /api/localsend/v2/prepare-upload`.
    ///
    /// The application must answer on `decision_tx`.
    /// Dropping `decision_tx` results in a 500 response.
    PrepareUpload {
        /// The session ID the upload session will have when the request is
        /// accepted. Pre-generated so the application can track the session
        /// consistently from the start.
        session_id: String,

        /// The IP address of the sender.
        ip: PeerIp,

        /// The device information of the sender.
        ///
        /// On TLS with a client certificate, `info.fingerprint` matches
        /// `sender_fingerprint` (up to case): the request is rejected
        /// otherwise. Without one, `info` is self-reported.
        info: RegisterDtoV2,

        /// The fingerprint identifying the sender. Use this instead of
        /// `info.fingerprint`, which is self-reported.
        ///
        /// On TLS, the SHA-256 fingerprint (uppercase hex) of the sender's
        /// client certificate verified during the mTLS handshake, so it cannot
        /// be spoofed. Without TLS, the self-reported `info.fingerprint`.
        ///
        /// `None` when the sender presented no client certificate on TLS (e.g. a
        /// browser while the web pages are served): the sender is anonymous and
        /// must not be treated as a known device.
        sender_fingerprint: Option<String>,

        /// The offered files, mapped by file ID.
        files: HashMap<String, FileDto>,

        /// Channel to send the decision (accept all, a subset, or decline).
        decision_tx: oneshot::Sender<PrepareUploadDecisionV2>,
    },

    /// An accepted file is being uploaded via `POST /api/localsend/v2/upload`.
    ///
    /// The application must answer on `target_tx` with where the file content
    /// should go (a stream to consume itself, a path, or a file descriptor).
    /// Dropping `target_tx` results in a 500 response.
    FileUpload {
        /// The session ID of the upload session.
        session_id: String,

        /// The ID of the file being uploaded.
        file_id: String,

        /// The metadata of the file being uploaded.
        file: FileDto,

        /// Channel to send the target the file content should be written to.
        target_tx: oneshot::Sender<FileUploadTarget>,
    },

    /// An upload session ended.
    SessionEnd {
        /// The session ID of the ended session.
        session_id: String,

        /// Why the session ended.
        reason: SessionEndReasonV2,
    },

    /// A prepare-upload request was aborted before a session was created,
    /// e.g. the sender disconnected while the application was still deciding.
    /// The `decision_tx` of the [ServerEventV2::PrepareUpload] with the same
    /// session ID is dead; answering it has no effect.
    PrepareUploadAborted {
        /// The session ID of the aborted prepare-upload request.
        session_id: String,
    },

    /// `POST /api/localsend/v2/cancel` was received for a session this server
    /// does not manage. This happens when the remote device cancels a transfer
    /// that this application is currently *sending* to it: the session ID is
    /// the one issued by the remote device during prepare-upload.
    ///
    /// The application must verify that `ip` matches the target of the
    /// send session before cancelling it.
    CancelReceived {
        /// The IP address of the remote device requesting the cancellation.
        ip: PeerIp,

        /// The session ID as known by the remote device.
        session_id: String,
    },

    /// The listening socket failed permanently, e.g. because the OS
    /// invalidated it while the application was suspended (iOS reclaims the
    /// sockets of suspended apps). The server has stopped itself; the
    /// application must restart it to become reachable again.
    ListenerFailed {
        /// Description of the failure.
        error: String,
    },
}

/// The application's decision for a prepare-upload request.
#[derive(Debug)]
pub enum PrepareUploadDecisionV2 {
    /// Accept the given file IDs (a subset of the offered files).
    /// An empty set responds with 204 (no file transfer needed).
    Accept(HashSet<String>),

    /// Decline the request (403).
    Decline,
}

/// Why an upload session ended.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SessionEndReasonV2 {
    /// All accepted files reached a final state (finished or failed).
    Finished,

    /// The sender cancelled the session via `POST /api/localsend/v2/cancel`.
    Cancelled,
}

pub(crate) async fn register(
    body: Incoming,
    state: AppState,
    client_info: RequestClientInfo,
) -> Result<JsonResponse<RegisterResponseDtoV2>, AppError> {
    let payload = body.collect_to_json::<RegisterDtoV2>().await?;

    // On TLS, only trust registrations whose claimed fingerprint is proven
    // by the client certificate of the mTLS handshake.
    let fingerprint_valid = match client_info.sender_fingerprint(&payload.fingerprint) {
        Some(fingerprint) => payload.fingerprint.eq_ignore_ascii_case(&fingerprint),
        None => false,
    };

    if let Some(v2) = &state.v2 {
        if fingerprint_valid {
            // Not awaited: registrations arrive in bursts (every device on the
            // network answers an announcement, and a peer scanning its subnet
            // registers with everyone), so the channel fills up easily. Waiting
            // would block this request handler — and every later one — until
            // the application catches up, which is what makes the device stop
            // answering `register` altogether.
            //
            // The event carries no responder, and peers repeat their
            // announcement, so a dropped registration is recoverable.
            if let Err(err) = v2.event_tx.try_send(ServerEventV2::Register {
                ip: client_info.ip,
                info: payload,
            }) {
                tracing::debug!("Dropped a register event: {err}");
            }
        } else {
            tracing::warn!(
                "Ignoring register from {}: claimed fingerprint is not proven by a client certificate",
                client_info.ip
            );
        }
    }

    let info = state.info.lock().await.clone();
    let download = state.web.share.download().is_some();

    Ok(JsonResponse {
        status: StatusCode::OK,
        body: RegisterResponseDtoV2 {
            alias: info.alias,
            version: PROTOCOL_VERSION_V2.to_string(),
            device_model: info.device_model,
            device_type: info.device_type,
            fingerprint: info.token,
            download,
        },
    })
}

pub(crate) async fn info(state: AppState) -> Result<JsonResponse<InfoResponseDtoV2>, AppError> {
    let info = state.info.lock().await.clone();
    let download = state.web.share.download().is_some();

    Ok(JsonResponse {
        status: StatusCode::OK,
        body: InfoResponseDtoV2 {
            alias: info.alias,
            version: PROTOCOL_VERSION_V2.to_string(),
            device_model: info.device_model,
            device_type: info.device_type,
            fingerprint: info.token,
            download,
        },
    })
}

pub(crate) async fn prepare_upload(
    req: Request<Incoming>,
    state: AppState,
    client_info: RequestClientInfo,
) -> Result<Response<BoxedBody>, AppError> {
    let v2 = require_v2(&state)?;
    let query = parse_query(req.uri().query());

    check_pin(
        v2.pin.as_deref(),
        &v2.pin_attempts,
        &query,
        client_info.ip.ip,
    )
    .await?;

    let mut payload = req
        .into_body()
        .collect_to_json::<PrepareUploadRequestDtoV2>()
        .await?;

    if payload.files.is_empty() {
        return Err(AppError::BadRequest("No files provided".to_string()));
    }

    // Senders on macOS send NFD names (e.g. Korean as separate jamo). Normalize
    // once here so every consumer (UI, history, save path) sees NFC.
    for file in payload.files.values_mut() {
        file.file_name = filename::normalize(&file.file_name);
    }

    // Like `register`: a sender with a client certificate must claim the
    // fingerprint of that certificate, so that `info` cannot pass itself off
    // as another device. Plain HTTP and anonymous senders have nothing to
    // check the claim against.
    let sender_fingerprint = client_info.sender_fingerprint(&payload.info.fingerprint);
    if sender_fingerprint
        .as_deref()
        .is_some_and(|fingerprint| !payload.info.fingerprint.eq_ignore_ascii_case(fingerprint))
    {
        return Err(AppError::Message(
            StatusCode::FORBIDDEN,
            "Fingerprint does not match the client certificate".to_string(),
        ));
    }

    let session_id = Uuid::new_v4().to_string();
    let cancelled = CancellationToken::new();

    // Claim the single session slot.
    {
        let mut slot = v2.session.lock().await;
        if slot.is_some() {
            return Err(AppError::Message(
                StatusCode::CONFLICT,
                "Blocked by another session".to_string(),
            ));
        }
        *slot = Some(SessionStateV2::Pending(PendingSessionV2 {
            session_id: session_id.clone(),
            sender_ip: client_info.ip,
            cancel: cancelled.clone(),
        }));
    }

    // Frees the slot again if this request is aborted before a session is created.
    let mut pending_guard = PendingSessionGuard::new(v2.clone(), session_id.clone());

    let (decision_tx, decision_rx) = oneshot::channel();
    let event = ServerEventV2::PrepareUpload {
        session_id: session_id.clone(),
        ip: client_info.ip,
        info: payload.info,
        sender_fingerprint,
        files: payload.files.clone(),
        decision_tx,
    };
    if v2.event_tx.send(event).await.is_err() {
        return Err(AppError::Status(StatusCode::INTERNAL_SERVER_ERROR));
    }

    // The sender may cancel the request while the application is deciding.
    // Returning with the guard still armed frees the slot and emits
    // [ServerEventV2::PrepareUploadAborted], like a dropped connection.
    let decision = tokio::select! {
        decision = decision_rx => {
            decision.map_err(|_| AppError::Status(StatusCode::INTERNAL_SERVER_ERROR))?
        }
        _ = cancelled.cancelled() => {
            return Err(AppError::Message(
                StatusCode::FORBIDDEN,
                "Cancelled by sender".to_string(),
            ));
        }
    };

    let accepted_ids = match decision {
        PrepareUploadDecisionV2::Decline => {
            pending_guard.clear().await;
            return Err(AppError::Message(
                StatusCode::FORBIDDEN,
                "Rejected".to_string(),
            ));
        }
        PrepareUploadDecisionV2::Accept(ids) => ids,
    };

    let files: HashMap<String, SessionFileV2> = payload
        .files
        .into_iter()
        .filter(|(id, _)| accepted_ids.contains(id))
        .map(|(id, dto)| {
            let file = SessionFileV2 {
                dto,
                token: Uuid::new_v4().to_string(),
                status: FileStatusV2::Pending,
                attempts: 0,
            };
            (id, file)
        })
        .collect();

    if files.is_empty() {
        // Nothing to transfer.
        pending_guard.clear().await;
        let mut res = Response::new(empty_body());
        *res.status_mut() = StatusCode::NO_CONTENT;
        return Ok(res);
    }

    let tokens: HashMap<String, String> = files
        .iter()
        .map(|(id, file)| (id.clone(), file.token.clone()))
        .collect();

    {
        let mut slot = v2.session.lock().await;
        *slot = Some(SessionStateV2::Active(UploadSessionV2 {
            session_id: session_id.clone(),
            sender_ip: client_info.ip,
            files,
            state_changed: Arc::new(Notify::new()),
        }));
    }
    pending_guard.disarm();

    tracing::info!("Upload session created: {session_id}");

    Ok(JsonResponse {
        status: StatusCode::OK,
        body: PrepareUploadResponseDtoV2 {
            session_id,
            files: tokens,
        },
    }
    .into_response())
}

pub(crate) async fn upload(
    req: Request<Incoming>,
    state: AppState,
    client_info: RequestClientInfo,
) -> Result<Response<BoxedBody>, AppError> {
    let v2 = require_v2(&state)?;
    let query = parse_query(req.uri().query());

    let (Some(session_id), Some(file_id), Some(token)) = (
        query.get("sessionId"),
        query.get("fileId"),
        query.get("token"),
    ) else {
        return Err(AppError::Message(
            StatusCode::BAD_REQUEST,
            "Missing parameters".to_string(),
        ));
    };

    // Validate the request and mark the file as in progress.
    let file_dto = acquire_upload_slot(&v2, session_id, file_id, token, client_info.ip).await?;

    // Marks the file as failed if this request is aborted mid-transfer.
    let mut upload_guard = UploadGuard::new(v2.clone(), session_id.clone(), file_id.clone());

    let file_size = file_dto.size;
    let expected_sha256 = match v2.verify_checksums {
        true => file_dto.sha256.clone(),
        false => None,
    };
    let timestamps = match &file_dto.metadata {
        Some(metadata) => FileTimestamps {
            modified: metadata.modified_time(),
            accessed: metadata.accessed_time(),
        },
        None => FileTimestamps::default(),
    };
    let (target_tx, target_rx) = oneshot::channel::<FileUploadTarget>();

    let event = ServerEventV2::FileUpload {
        session_id: session_id.clone(),
        file_id: file_id.clone(),
        file: file_dto,
        target_tx,
    };
    if v2.event_tx.send(event).await.is_err() {
        upload_guard.finish(SaveResult::Failed).await;
        return Err(AppError::Status(StatusCode::INTERNAL_SERVER_ERROR));
    }

    let Ok(target) = target_rx.await else {
        upload_guard.finish(SaveResult::Failed).await;
        return Err(AppError::Status(StatusCode::INTERNAL_SERVER_ERROR));
    };

    let shutdown = v2.shutdown.clone();
    let save_task = v2.upload_tasks.spawn(async move {
        let save_and_finish = async move {
            let result = common::save::save_req_to_target(
                req,
                target,
                file_size,
                expected_sha256.as_deref(),
                timestamps,
            )
            .await;
            let retryable = upload_guard.finish(result).await;
            (result, retryable)
        };
        tokio::select! {
            biased;
            _ = shutdown.cancelled() => (SaveResult::Failed, false),
            outcome = save_and_finish => outcome,
        }
    });

    let (result, retryable) = save_task.await.unwrap_or((SaveResult::Failed, false));

    match result {
        SaveResult::Success => Ok(Response::new(empty_body())),
        SaveResult::StreamInterrupted if retryable => Err(AppError::Message(
            StatusCode::SERVICE_UNAVAILABLE,
            "Upload stream interrupted".to_string(),
        )),
        SaveResult::Failed | SaveResult::StreamInterrupted => {
            Err(AppError::Status(StatusCode::INTERNAL_SERVER_ERROR))
        }
        SaveResult::HashMismatch => Err(AppError::Message(
            StatusCode::UNPROCESSABLE_ENTITY,
            "Checksum mismatch".to_string(),
        )),
    }
}

pub(crate) async fn cancel(
    req: Request<Incoming>,
    state: AppState,
    client_info: RequestClientInfo,
) -> Result<Response<BoxedBody>, AppError> {
    let v2 = require_v2(&state)?;
    let query = parse_query(req.uri().query());
    let session_id = query.get("sessionId");

    // A pending prepare-upload request: the sender does not know the session
    // ID yet (it is part of the response), so a cancel from the pending
    // sender's address is accepted without one.
    let pending_cancelled = {
        let slot = v2.session.lock().await;
        match slot.as_ref() {
            Some(SessionStateV2::Pending(pending))
                if pending.sender_ip == client_info.ip
                    && session_id.is_none_or(|id| *id == pending.session_id) =>
            {
                tracing::info!(
                    "Pending upload session cancelled by sender: {}",
                    pending.session_id
                );
                // The waiting prepare-upload handler frees the slot and
                // notifies the application.
                pending.cancel.cancel();
                true
            }
            _ => false,
        }
    };

    if pending_cancelled {
        return Ok(Response::new(empty_body()));
    }

    if let Some(session_id) = session_id {
        let cancelled = {
            let mut slot = v2.session.lock().await;
            match slot.as_ref() {
                Some(SessionStateV2::Active(session))
                    if session.session_id == *session_id && session.sender_ip == client_info.ip =>
                {
                    if let Some(SessionStateV2::Active(removed)) = slot.take() {
                        removed.state_changed.notify_waiters();
                    }
                    true
                }
                _ => false,
            }
        };

        if cancelled {
            tracing::info!("Upload session cancelled by sender: {session_id}");
            let _ = v2
                .event_tx
                .send(ServerEventV2::SessionEnd {
                    session_id: session_id.clone(),
                    reason: SessionEndReasonV2::Cancelled,
                })
                .await;
        } else {
            // Not one of our upload sessions: the remote device may be
            // cancelling a transfer this application is sending to it.
            let _ = v2
                .event_tx
                .send(ServerEventV2::CancelReceived {
                    ip: client_info.ip,
                    session_id: session_id.clone(),
                })
                .await;
        }
    }

    Ok(Response::new(empty_body()))
}

fn require_v2(state: &AppState) -> Result<Arc<V2State>, AppError> {
    state
        .v2
        .clone()
        .ok_or(AppError::Status(StatusCode::NOT_FOUND))
}

fn invalid_token_error() -> AppError {
    AppError::Message(
        StatusCode::FORBIDDEN,
        "Invalid token or IP address".to_string(),
    )
}

/// Frees a claimed `Pending` session slot unless a session was created.
///
/// The cleanup also runs on drop so the slot is not leaked
/// when the request future is cancelled (e.g. the sender disconnected
/// while the application was still deciding).
struct PendingSessionGuard {
    v2: Arc<V2State>,
    session_id: String,
    armed: bool,
}

impl PendingSessionGuard {
    fn new(v2: Arc<V2State>, session_id: String) -> Self {
        Self {
            v2,
            session_id,
            armed: true,
        }
    }

    /// Disarms the guard after the pending slot was replaced by an active session.
    fn disarm(&mut self) {
        self.armed = false;
    }

    /// Frees the pending slot immediately.
    async fn clear(&mut self) {
        self.armed = false;
        clear_pending_session(&self.v2).await;
    }
}

impl Drop for PendingSessionGuard {
    fn drop(&mut self) {
        if !self.armed {
            return;
        }
        let v2 = self.v2.clone();
        let session_id = std::mem::take(&mut self.session_id);
        tokio::spawn(async move {
            clear_pending_session(&v2).await;
            // The application may still be waiting for a decision; tell it
            // that answering is pointless now.
            let _ = v2
                .event_tx
                .send(ServerEventV2::PrepareUploadAborted { session_id })
                .await;
        });
    }
}

async fn clear_pending_session(v2: &V2State) {
    let mut slot = v2.session.lock().await;
    if matches!(*slot, Some(SessionStateV2::Pending(_))) {
        *slot = None;
    }
}

/// Sets the final status of a file after an upload attempt.
///
/// The cleanup also runs on drop (as a failure) so the file is not stuck
/// in progress when the request future is cancelled mid-transfer.
struct UploadGuard {
    v2: Arc<V2State>,
    session_id: String,
    file_id: String,
    armed: bool,
}

impl UploadGuard {
    fn new(v2: Arc<V2State>, session_id: String, file_id: String) -> Self {
        Self {
            v2,
            session_id,
            file_id,
            armed: true,
        }
    }

    async fn finish(&mut self, result: SaveResult) -> bool {
        let retryable = finalize_file(&self.v2, &self.session_id, &self.file_id, result).await;
        self.armed = false;
        retryable
    }
}

impl Drop for UploadGuard {
    fn drop(&mut self) {
        if !self.armed || self.v2.shutdown.is_cancelled() {
            return;
        }
        let v2 = self.v2.clone();
        let session_id = std::mem::take(&mut self.session_id);
        let file_id = std::mem::take(&mut self.file_id);
        self.v2.upload_tasks.spawn(async move {
            tokio::select! {
                biased;
                _ = v2.shutdown.cancelled() => {}
                _ = finalize_file(&v2, &session_id, &file_id, SaveResult::Failed) => {}
            }
        });
    }
}

/// How often an upload of the same file may be started, i.e. how often a
/// sender may retry a file after a checksum mismatch.
/// Senders must not retry more often than this (see the upload isolate).
const MAX_UPLOAD_ATTEMPTS: u8 = 3;

/// Sets the final status of a file and ends the session once all files are done.
///
/// A checksum mismatch resets the file to [FileStatusV2::Pending] (as long as
/// [MAX_UPLOAD_ATTEMPTS] is not exhausted) so the sender can retry the upload
/// with the same token; the session stays active in that case.
const STREAM_RETRY_GRACE: std::time::Duration = std::time::Duration::from_secs(15);

async fn acquire_upload_slot(
    v2: &V2State,
    session_id: &str,
    file_id: &str,
    token: &str,
    sender_ip: PeerIp,
) -> Result<FileDto, AppError> {
    let deadline = tokio::time::Instant::now() + STREAM_RETRY_GRACE;
    loop {
        let notified = {
            let mut slot = v2.session.lock().await;
            let Some(SessionStateV2::Active(session)) = slot.as_mut() else {
                return Err(invalid_token_error());
            };
            if session.session_id != session_id || session.sender_ip != sender_ip {
                return Err(invalid_token_error());
            }
            let Some(file) = session.files.get_mut(file_id) else {
                return Err(invalid_token_error());
            };
            if file.token != token {
                return Err(invalid_token_error());
            }
            match file.status {
                FileStatusV2::Pending => {
                    file.status = FileStatusV2::InProgress;
                    file.attempts = file.attempts.saturating_add(1);
                    return Ok(file.dto.clone());
                }
                FileStatusV2::InProgress => {
                    if file.attempts >= MAX_UPLOAD_ATTEMPTS {
                        return Err(invalid_token_error());
                    }
                    let mut notified = Box::pin(session.state_changed.clone().notified_owned());
                    notified.as_mut().enable();
                    notified
                }
                FileStatusV2::Finished | FileStatusV2::Failed => {
                    return Err(invalid_token_error());
                }
            }
        };

        if tokio::time::timeout_at(deadline, notified).await.is_err() {
            return Err(AppError::Message(
                StatusCode::SERVICE_UNAVAILABLE,
                "Upload still in progress".to_string(),
            ));
        }
    }
}

async fn finalize_file(
    v2: &Arc<V2State>,
    session_id: &str,
    file_id: &str,
    result: SaveResult,
) -> bool {
    let mut retry_expiry_attempt: Option<u8> = None;
    let mut retryable = false;
    let (session_ended, notify) = {
        let mut slot = v2.session.lock().await;
        let Some(SessionStateV2::Active(session)) = slot.as_mut() else {
            return false;
        };
        if session.session_id != session_id {
            return false;
        }
        let notify = session.state_changed.clone();
        if let Some(file) = session.files.get_mut(file_id) {
            if file.status == FileStatusV2::InProgress {
                file.status = match result {
                    SaveResult::Success => FileStatusV2::Finished,
                    SaveResult::HashMismatch if file.attempts < MAX_UPLOAD_ATTEMPTS => {
                        retryable = true;
                        FileStatusV2::Pending
                    }
                    SaveResult::StreamInterrupted if file.attempts < MAX_UPLOAD_ATTEMPTS => {
                        retryable = true;
                        retry_expiry_attempt = Some(file.attempts);
                        FileStatusV2::Pending
                    }
                    SaveResult::Failed
                    | SaveResult::HashMismatch
                    | SaveResult::StreamInterrupted => FileStatusV2::Failed,
                };
            }
        }
        let ended = match session.is_complete() {
            true => {
                *slot = None;
                true
            }
            false => false,
        };
        (ended, notify)
    };
    notify.notify_waiters();

    if let Some(expected_attempts) = retry_expiry_attempt {
        let v2_clone = v2.clone();
        let session_id = session_id.to_string();
        let file_id = file_id.to_string();
        v2.upload_tasks.spawn(async move {
            tokio::select! {
                biased;
                _ = v2_clone.shutdown.cancelled() => return,
                _ = tokio::time::sleep(STREAM_RETRY_GRACE) => {}
            }
            if v2_clone.shutdown.is_cancelled() {
                return;
            }
            let (expired_session, expired_notify) = {
                let mut slot = v2_clone.session.lock().await;
                let Some(SessionStateV2::Active(session)) = slot.as_mut() else {
                    return;
                };
                if session.session_id != session_id {
                    return;
                }
                let notify = session.state_changed.clone();
                if let Some(file) = session.files.get_mut(&file_id) {
                    if file.status == FileStatusV2::Pending && file.attempts == expected_attempts {
                        file.status = FileStatusV2::Failed;
                    }
                }
                let ended = match session.is_complete() {
                    true => {
                        *slot = None;
                        true
                    }
                    false => false,
                };
                (ended, notify)
            };
            expired_notify.notify_waiters();
            if expired_session {
                tracing::info!("Upload session finished after retry timeout: {session_id}");
                tokio::select! {
                    biased;
                    _ = v2_clone.shutdown.cancelled() => {}
                    _ = v2_clone.event_tx.send(ServerEventV2::SessionEnd {
                        session_id,
                        reason: SessionEndReasonV2::Finished,
                    }) => {}
                }
            }
        });
    }

    if session_ended {
        tracing::info!("Upload session finished: {session_id}");
        let _ = v2
            .event_tx
            .send(ServerEventV2::SessionEnd {
                session_id: session_id.to_string(),
                reason: SessionEndReasonV2::Finished,
            })
            .await;
    }

    retryable
}
