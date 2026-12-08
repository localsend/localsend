use crate::crypto;
use bytes::Bytes;
use http_body_util::BodyExt;
use hyper::body::Incoming;
use hyper::Request;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::time::Duration;
use tokio::sync::{mpsc, oneshot};

const MAX_STAGING_ATTEMPTS: usize = 16;

/// Channel capacity for file upload chunks (provides backpressure).
const UPLOAD_CHANNEL_CAPACITY: usize = 16;

/// Size of the write buffer that coalesces incoming body chunks (typically one
/// TLS record, ~16 KiB) into larger file writes.
const WRITE_BUFFER_SIZE: usize = 512 * 1024;

/// Where the content of an uploaded file should go, decided by the application.
#[derive(Debug)]
pub enum FileUploadTarget {
    /// The application consumes the binary chunks itself.
    ///
    /// The server forwards chunks into `binary_tx` and closes it at end of file.
    /// The application should compare the number of received bytes with `file.size`
    /// and report the result on the sender side of `result_rx` which determines
    /// the HTTP response (200 on `Ok`, 500 on `Err` or when the sender is dropped).
    ///
    /// Note: the checksum is only verified after the application reported its
    /// result, so a checksum mismatch is not observable by the application here
    /// (unlike [FileUploadTarget::Path] and [FileUploadTarget::Fd]).
    Stream {
        /// Channel the server sends the binary chunks of the file into.
        binary_tx: mpsc::Sender<Bytes>,

        /// Channel on which the application reports whether the file was
        /// processed successfully.
        result_rx: oneshot::Receiver<Result<(), String>>,
    },

    /// The server writes the file to this path (created or truncated)
    /// and reports the result on `result_tx`.
    ///
    /// Timestamps provided in the sender's file metadata are applied to the
    /// written file, so the application does not need to set them itself.
    Path {
        /// The path to write the file to.
        path: PathBuf,

        replace_existing: bool,

        /// Channel on which the server reports whether the file was saved
        /// successfully, including the checksum verification if one was given.
        result_tx: oneshot::Sender<Result<(), String>>,

        /// Optional channel on which the server reports the number of bytes
        /// written so far. Events are dropped when the channel is full.
        progress_tx: Option<mpsc::Sender<u64>>,
    },

    /// The server writes the file to this raw file descriptor (Android only)
    /// and reports the result on `result_tx`.
    ///
    /// Timestamps provided in the sender's file metadata are applied through
    /// the descriptor, which also covers SAF documents that have no path.
    #[cfg(target_os = "android")]
    Fd {
        /// The raw file descriptor to write the file to.
        /// Ownership is transferred; the descriptor is closed after writing.
        fd: std::os::fd::RawFd,

        /// Channel on which the server reports whether the file was saved
        /// successfully, including the checksum verification if one was given.
        result_tx: oneshot::Sender<Result<(), String>>,

        /// Optional channel on which the server reports the number of bytes
        /// written so far. Events are dropped when the channel is full.
        progress_tx: Option<mpsc::Sender<u64>>,
    },
}

/// The sender-provided timestamps of an uploaded file, applied to the written
/// file for [FileUploadTarget::Path] and [FileUploadTarget::Fd].
#[derive(Debug, Clone, Copy, Default)]
pub(crate) struct FileTimestamps {
    pub modified: Option<std::time::SystemTime>,
    pub accessed: Option<std::time::SystemTime>,
}

impl FileTimestamps {
    fn is_empty(&self) -> bool {
        self.modified.is_none() && self.accessed.is_none()
    }
}

/// Outcome of receiving an uploaded file.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SaveResult {
    /// The file has been received and, if a checksum was given, it matched.
    Success,

    /// The body could not be read or the target failed to process it.
    Failed,

    /// The received bytes do not match the expected SHA-256 checksum.
    HashMismatch,
}

#[derive(Debug)]
struct StagedFileGuard {
    part_path: Option<PathBuf>,
}

impl StagedFileGuard {
    fn new(part_path: PathBuf) -> Self {
        Self {
            part_path: Some(part_path),
        }
    }

    fn path(&self) -> &Path {
        self.part_path
            .as_deref()
            .expect("staged file path unavailable after disarm")
    }

    fn disarm(&mut self) {
        self.part_path = None;
    }

    async fn cleanup(mut self) {
        let Some(path) = self.part_path.clone() else {
            return;
        };
        if let Err(e) = remove_staged_file_async(&path).await {
            tracing::warn!("Failed to remove staging file {}: {e}", path.display());
        }
        self.part_path = None;
    }
}

impl Drop for StagedFileGuard {
    fn drop(&mut self) {
        if let Some(path) = self.part_path.take() {
            if let Err(e) = std::fs::remove_file(&path) {
                if e.kind() != std::io::ErrorKind::NotFound {
                    tracing::warn!("Failed to remove staging file {}: {e}", path.display());
                }
            }
        }
    }
}

fn is_transient_fs_error(err: &std::io::Error) -> bool {
    if matches!(
        err.kind(),
        std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::WouldBlock
    ) {
        return true;
    }
    #[cfg(windows)]
    {
        if matches!(err.raw_os_error(), Some(32 | 33)) {
            return true;
        }
    }
    false
}

async fn remove_staged_file_async(path: &Path) -> std::io::Result<()> {
    let mut last_err = None;
    for delay in [0u64, 50, 150, 300] {
        if delay > 0 {
            tokio::time::sleep(Duration::from_millis(delay)).await;
        }
        match tokio::fs::remove_file(path).await {
            Ok(()) => return Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(()),
            Err(e) => {
                let retryable = is_transient_fs_error(&e);
                last_err = Some(e);
                if !retryable {
                    break;
                }
            }
        }
    }
    Err(last_err.unwrap_or_else(|| std::io::Error::other("failed to remove staging file")))
}

#[cfg(windows)]
fn rename_no_replace_sync(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::ffi::OsStr;
    use std::os::windows::ffi::OsStrExt;

    #[link(name = "kernel32")]
    extern "system" {
        fn MoveFileExW(
            lp_existing_file_name: *const u16,
            lp_new_file_name: *const u16,
            dw_flags: u32,
        ) -> i32;
    }

    fn to_wide(s: &OsStr) -> std::io::Result<Vec<u16>> {
        let mut wide: Vec<u16> = s.encode_wide().collect();
        if wide.contains(&0) {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "path contains interior NUL byte",
            ));
        }
        wide.push(0);
        Ok(wide)
    }

    let canonical_from = std::fs::canonicalize(from)?;
    let dst_path = match (from.parent(), to.parent(), to.file_name()) {
        (Some(fp), Some(tp), Some(name)) if fp == tp => canonical_from.with_file_name(name),
        (_, Some(tp), Some(name)) => std::fs::canonicalize(tp)?.join(name),
        _ => to.to_path_buf(),
    };

    let src = to_wide(canonical_from.as_os_str())?;
    let dst = to_wide(dst_path.as_os_str())?;
    let ok = unsafe { MoveFileExW(src.as_ptr(), dst.as_ptr(), 0) };
    if ok != 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

#[cfg(unix)]
fn is_hard_link_unsupported(err: &std::io::Error) -> bool {
    let Some(code) = err.raw_os_error() else {
        return false;
    };
    code == libc::EPERM
        || code == libc::EACCES
        || code == libc::EOPNOTSUPP
        || code == libc::ENOTSUP
        || code == libc::ENOSYS
        || code == libc::EINVAL
        || code == libc::EMLINK
}

#[cfg(unix)]
fn hard_link_or_checked_rename(from: &Path, to: &Path) -> std::io::Result<()> {
    match std::fs::hard_link(from, to) {
        Ok(()) => {
            if let Err(remove_err) = std::fs::remove_file(from) {
                if remove_err.kind() != std::io::ErrorKind::NotFound {
                    tracing::warn!(
                        "Failed to remove staging link {}: {remove_err}",
                        from.display()
                    );
                }
            }
            Ok(())
        }
        Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => Err(err),
        Err(err) if is_hard_link_unsupported(&err) => match std::fs::symlink_metadata(to) {
            Ok(_) => Err(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                format!("destination already exists: {}", to.display()),
            )),
            Err(meta_err) if meta_err.kind() == std::io::ErrorKind::NotFound => {
                std::fs::rename(from, to)
            }
            Err(meta_err) => Err(meta_err),
        },
        Err(err) => Err(err),
    }
}

#[cfg(any(target_os = "linux", target_os = "android"))]
fn rename_no_replace_sync(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let src = CString::new(from.as_os_str().as_bytes())
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidInput, e))?;
    let dst = CString::new(to.as_os_str().as_bytes())
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidInput, e))?;

    const RENAME_NOREPLACE: libc::c_uint = 1;
    let rc = unsafe {
        libc::syscall(
            libc::SYS_renameat2,
            libc::AT_FDCWD,
            src.as_ptr(),
            libc::AT_FDCWD,
            dst.as_ptr(),
            RENAME_NOREPLACE,
        )
    };
    if rc == 0 {
        return Ok(());
    }
    let err = std::io::Error::last_os_error();
    if matches!(
        err.raw_os_error(),
        Some(libc::ENOSYS | libc::EINVAL | libc::EOPNOTSUPP)
    ) {
        return hard_link_or_checked_rename(from, to);
    }
    Err(err)
}

#[cfg(any(target_os = "macos", target_os = "ios"))]
fn rename_no_replace_sync(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt;

    let src = CString::new(from.as_os_str().as_bytes())
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidInput, e))?;
    let dst = CString::new(to.as_os_str().as_bytes())
        .map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidInput, e))?;

    let rc = unsafe { libc::renamex_np(src.as_ptr(), dst.as_ptr(), libc::RENAME_EXCL) };
    if rc == 0 {
        return Ok(());
    }
    let err = std::io::Error::last_os_error();
    if matches!(err.raw_os_error(), Some(libc::ENOTSUP | libc::EINVAL)) {
        return hard_link_or_checked_rename(from, to);
    }
    Err(err)
}

#[cfg(all(
    unix,
    not(any(
        target_os = "linux",
        target_os = "android",
        target_os = "macos",
        target_os = "ios"
    ))
))]
fn rename_no_replace_sync(from: &Path, to: &Path) -> std::io::Result<()> {
    hard_link_or_checked_rename(from, to)
}

async fn commit_staged_file(from: &Path, to: &Path, replace_existing: bool) -> std::io::Result<()> {
    if replace_existing {
        return tokio::fs::rename(from, to).await;
    }
    let from = from.to_path_buf();
    let to = to.to_path_buf();
    tokio::task::spawn_blocking(move || rename_no_replace_sync(&from, &to))
        .await
        .map_err(std::io::Error::other)?
}

enum WriterResultRx {
    Stream(oneshot::Receiver<Result<(), String>>),
    Managed(oneshot::Receiver<Result<Option<StagedFileGuard>, String>>),
}

impl WriterResultRx {
    async fn wait(
        self,
    ) -> Result<Result<Option<StagedFileGuard>, String>, oneshot::error::RecvError> {
        match self {
            WriterResultRx::Stream(rx) => rx.await.map(|res| res.map(|()| None)),
            WriterResultRx::Managed(rx) => rx.await,
        }
    }
}

fn next_staging_file_name() -> String {
    format!(".localsend-{}.part", uuid::Uuid::new_v4().simple())
}

async fn create_staging_file(
    final_path: &Path,
) -> Result<(tokio::fs::File, StagedFileGuard), String> {
    create_staging_file_with_namer(final_path, next_staging_file_name).await
}

async fn create_staging_file_with_namer(
    final_path: &Path,
    mut next_name: impl FnMut() -> String,
) -> Result<(tokio::fs::File, StagedFileGuard), String> {
    let mut last_err = None;
    for _ in 0..MAX_STAGING_ATTEMPTS {
        let part_path = final_path.with_file_name(next_name());
        match tokio::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&part_path)
            .await
        {
            Ok(file) => return Ok((file, StagedFileGuard::new(part_path))),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {
                last_err = Some(e);
            }
            Err(e) => {
                return Err(format!("Failed to create {}: {e}", part_path.display()));
            }
        }
    }
    Err(format!(
        "Failed to create staging file for {}: {}",
        final_path.display(),
        last_err
            .map(|e| e.to_string())
            .unwrap_or_else(|| "file already exists".to_string())
    ))
}

/// Forwards the body of `req` to `target`.
pub(crate) async fn save_req_to_target(
    req: Request<Incoming>,
    target: FileUploadTarget,
    file_size: u64,
    expected_sha256: Option<&str>,
    timestamps: FileTimestamps,
) -> SaveResult {
    use sha2::{Digest, Sha256};

    // Resolve the target into a chunk sender and a result receiver.
    // For [FileUploadTarget::Path] and [FileUploadTarget::Fd], the application's
    // result channel is answered by this function once the complete outcome
    // (including the checksum verification) is known.
    let mut final_path: Option<(PathBuf, bool)> = None;
    let (binary_tx, result_rx, app_result_tx) = match target {
        FileUploadTarget::Stream {
            binary_tx,
            result_rx,
        } => (binary_tx, WriterResultRx::Stream(result_rx), None),
        FileUploadTarget::Path {
            path,
            replace_existing,
            result_tx,
            progress_tx,
        } => {
            final_path = Some((path.clone(), replace_existing));
            let (binary_tx, result_rx) = spawn_file_writer(
                async move {
                    let (file, guard) = create_staging_file(&path).await?;
                    Ok((file, Some(guard)))
                },
                file_size,
                progress_tx,
                timestamps,
                true,
            );
            (
                binary_tx,
                WriterResultRx::Managed(result_rx),
                Some(result_tx),
            )
        }
        #[cfg(target_os = "android")]
        FileUploadTarget::Fd {
            fd,
            result_tx,
            progress_tx,
        } => {
            let (binary_tx, result_rx) = spawn_file_writer(
                async move {
                    use std::os::fd::FromRawFd;

                    // SAFETY: the descriptor is owned by this transfer; wrapping it in
                    // a File transfers that ownership so it is closed once writing finishes.
                    let std_file = unsafe { std::fs::File::from_raw_fd(fd) };
                    Ok((tokio::fs::File::from_std(std_file), None))
                },
                file_size,
                progress_tx,
                timestamps,
                false,
            );
            (
                binary_tx,
                WriterResultRx::Managed(result_rx),
                Some(result_tx),
            )
        }
    };

    // Forward the request body to the target, hashing it on the way if requested.
    let mut hasher = expected_sha256.map(|_| Sha256::new());
    let mut body = req.into_body();
    let mut stream_error = false;
    while let Some(frame) = body.frame().await {
        match frame {
            Ok(frame) => {
                let Ok(data) = frame.into_data() else {
                    continue; // ignore non-data frames (e.g. trailers)
                };
                if data.is_empty() {
                    continue;
                }
                if let Some(hasher) = &mut hasher {
                    hasher.update(&data);
                }
                if binary_tx.send(data).await.is_err() {
                    // The receiver is gone (dropped by the application or
                    // closed by the file writer after an error).
                    stream_error = true;
                    break;
                }
            }
            Err(err) => {
                tracing::warn!("Error reading upload body of file: {err:#}");
                stream_error = true;
                break;
            }
        }
    }

    // Signal end of file to the receiving side.
    drop(binary_tx);

    // Determine the outcome; `error` carries the reason for the application.
    let mut staged_guard: Option<StagedFileGuard> = None;
    let (result, error): (SaveResult, Option<String>) = 'outcome: {
        if stream_error {
            // The file writer (if any) fails with a size mismatch or its own
            // write error once the channel is closed; collect that reason.
            let error = match app_result_tx.is_some() {
                true => match result_rx.wait().await {
                    Ok(Ok(guard)) => {
                        staged_guard = guard;
                        None
                    }
                    Ok(Err(err)) => Some(err),
                    Err(_) => None,
                },
                false => None,
            };
            break 'outcome (
                SaveResult::Failed,
                error.or(Some("Upload aborted".to_string())),
            );
        }

        match result_rx.wait().await {
            Ok(Ok(guard)) => {
                staged_guard = guard;
            }
            Ok(Err(err)) => {
                tracing::warn!("Failed to process file: {err}");
                break 'outcome (SaveResult::Failed, Some(err));
            }
            Err(_) => break 'outcome (SaveResult::Failed, Some("Upload aborted".to_string())),
        }

        if let (Some(hasher), Some(expected)) = (hasher, expected_sha256) {
            let actual = crypto::hash::to_hex(&hasher.finalize());
            if !actual.eq_ignore_ascii_case(expected) {
                tracing::warn!("Checksum mismatch: expected {expected}, got {actual}");
                break 'outcome (
                    SaveResult::HashMismatch,
                    Some("Checksum mismatch".to_string()),
                );
            }
        }

        if let (Some(guard), Some((final_path, replace_existing))) =
            (staged_guard.as_mut(), final_path.as_ref())
        {
            let mut rename_err = None;
            for delay in [0u64, 50, 150, 300] {
                if delay > 0 {
                    tokio::time::sleep(Duration::from_millis(delay)).await;
                }
                match commit_staged_file(guard.path(), final_path, *replace_existing).await {
                    Ok(()) => {
                        guard.disarm();
                        rename_err = None;
                        break;
                    }
                    Err(e) => {
                        let retryable = is_transient_fs_error(&e);
                        rename_err =
                            Some(format!("Failed to finalize {}: {e}", final_path.display()));
                        if !retryable {
                            break;
                        }
                    }
                }
            }
            if let Some(err) = rename_err {
                tracing::warn!("{err}");
                break 'outcome (SaveResult::Failed, Some(err));
            }
        }

        (SaveResult::Success, None)
    };

    if let Some(guard) = staged_guard {
        guard.cleanup().await;
    }

    if let Some(app_result_tx) = app_result_tx {
        let _ = app_result_tx.send(match error {
            None => Ok(()),
            Some(err) => Err(err),
        });
    }

    result
}

/// Spawns a task that writes incoming chunks to a file provided by `open`.
///
/// Returns the sender for the binary chunks and a receiver for the final result.
fn spawn_file_writer(
    open: impl Future<Output = Result<(tokio::fs::File, Option<StagedFileGuard>), String>>
        + Send
        + 'static,
    expected_size: u64,
    progress_tx: Option<mpsc::Sender<u64>>,
    timestamps: FileTimestamps,
    strict_sync: bool,
) -> (
    mpsc::Sender<Bytes>,
    oneshot::Receiver<Result<Option<StagedFileGuard>, String>>,
) {
    let (binary_tx, mut binary_rx) = mpsc::channel::<Bytes>(UPLOAD_CHANNEL_CAPACITY);
    let (internal_tx, internal_rx) = oneshot::channel::<Result<Option<StagedFileGuard>, String>>();

    tokio::spawn(async move {
        let result = write_file_from_receiver(
            open,
            expected_size,
            &mut binary_rx,
            progress_tx,
            timestamps,
            strict_sync,
        )
        .await;
        // Unblock the request handler if it is still sending chunks.
        binary_rx.close();
        if let Err(Ok(Some(guard))) = internal_tx.send(result) {
            guard.cleanup().await;
        }
    });

    (binary_tx, internal_rx)
}

/// Writes all chunks received on `rx` to the file provided by `open`.
///
/// Fails if the total number of written bytes does not match `expected_size`
/// (e.g. the sender disconnected mid-transfer).
///
/// The file is truncated to the written size, so that a target that pointed at
/// a longer, pre-existing file cannot keep a tail of the old content.
///
/// The sender-provided `timestamps` are applied to the completely written
/// file. This happens on the still-open handle: an Android file descriptor has
/// no path to address the file by afterwards.
async fn write_file_from_receiver(
    open: impl Future<Output = Result<(tokio::fs::File, Option<StagedFileGuard>), String>>,
    expected_size: u64,
    rx: &mut mpsc::Receiver<Bytes>,
    progress_tx: Option<mpsc::Sender<u64>>,
    timestamps: FileTimestamps,
    strict_sync: bool,
) -> Result<Option<StagedFileGuard>, String> {
    let (file, guard) = open.await?;
    let write_result = write_and_close_file(
        file,
        expected_size,
        rx,
        progress_tx,
        timestamps,
        strict_sync,
    )
    .await;
    match write_result {
        Ok(()) => Ok(guard),
        Err(err) => {
            if let Some(guard) = guard {
                guard.cleanup().await;
            }
            Err(err)
        }
    }
}

async fn write_and_close_file(
    file: tokio::fs::File,
    expected_size: u64,
    rx: &mut mpsc::Receiver<Bytes>,
    progress_tx: Option<mpsc::Sender<u64>>,
    timestamps: FileTimestamps,
    strict_sync: bool,
) -> Result<(), String> {
    use tokio::io::AsyncWriteExt;

    let mut writer = tokio::io::BufWriter::with_capacity(WRITE_BUFFER_SIZE, file);
    let mut written: u64 = 0;
    let mut write_err: Option<String> = None;

    while let Some(chunk) = rx.recv().await {
        written += chunk.len() as u64;
        if written > expected_size {
            write_err = Some(format!(
                "Expected {expected_size} bytes, received at least {written}"
            ));
            break;
        }
        if let Err(e) = writer.write_all(&chunk).await {
            write_err = Some(format!("Failed to write file: {e}"));
            break;
        }
        if let Some(progress_tx) = &progress_tx {
            // Progress is best-effort: drop the event when the consumer lags.
            let _ = progress_tx.try_send(written);
        }
    }

    if write_err.is_none() {
        if let Err(e) = writer.flush().await {
            write_err = Some(format!("Failed to flush file: {e}"));
        }
    }

    let file = writer.into_inner();

    if write_err.is_none() && written != expected_size {
        write_err = Some(format!(
            "Expected {expected_size} bytes, received {written}"
        ));
    }

    // Drops content beyond the file that was just written, in case the target
    // pointed at a longer, pre-existing file: opening truncates for paths and
    // for descriptors opened with the SAF "wt" mode, but a document provider is
    // free to ignore that mode. Retries of the same upload are covered by the
    // exact size check above either way.
    //
    // Best-effort: a provider may back the descriptor by something that cannot
    // be truncated (e.g. a pipe), which must not fail the completed transfer.
    if write_err.is_none() {
        if let Err(e) = file.set_len(written).await {
            if let Ok(meta) = file.metadata().await {
                if meta.len() > written {
                    write_err = Some(format!(
                        "Failed to truncate file to {written} bytes (actual {}): {e}",
                        meta.len()
                    ));
                }
            }
            if write_err.is_none() {
                tracing::warn!("Could not truncate file to {written} bytes: {e}");
            }
        }
    }

    if write_err.is_none() {
        if let Err(e) = file.sync_data().await {
            let ignorable = !strict_sync
                && matches!(
                    e.kind(),
                    std::io::ErrorKind::InvalidInput
                        | std::io::ErrorKind::Unsupported
                        | std::io::ErrorKind::PermissionDenied
                );
            if ignorable {
                tracing::warn!("Could not sync file data: {e}");
            } else {
                write_err = Some(format!("Failed to sync file: {e}"));
            }
        }
    }

    // The timestamps are applied last because the writes and the truncation
    // above update the modification time themselves.
    //
    // Best-effort: the provider backing an Android file descriptor may not
    // support changing timestamps, which must not fail the completed transfer.
    let std_file = file.into_std().await;
    if write_err.is_none() && !timestamps.is_empty() {
        let mut times = std::fs::FileTimes::new();
        if let Some(modified) = timestamps.modified {
            times = times.set_modified(modified);
        }
        if let Some(accessed) = timestamps.accessed {
            times = times.set_accessed(accessed);
        }
        // Also closes the file, off the async runtime like tokio::fs does.
        let result = tokio::task::spawn_blocking(move || {
            let res = std_file.set_times(times);
            drop(std_file);
            res
        })
        .await;
        if let Ok(Err(e)) = result {
            tracing::warn!("Could not set file timestamps: {e}");
        }
    } else {
        let _ = tokio::task::spawn_blocking(move || {
            drop(std_file);
        })
        .await;
    }

    match write_err {
        None => Ok(()),
        Some(err) => Err(err),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    async fn read_dir_names(dir: &Path) -> Vec<String> {
        let mut entries = tokio::fs::read_dir(dir).await.unwrap();
        let mut names = Vec::new();
        while let Some(entry) = entries.next_entry().await.unwrap() {
            names.push(entry.file_name().to_string_lossy().to_string());
        }
        names
    }

    #[tokio::test]
    async fn staging_file_basename_is_short_and_independent_of_destination() {
        let temp_dir = std::env::temp_dir().join(format!("ls-save-short-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let long_name = format!("{}.bin", "a".repeat(180));
        let dest = temp_dir.join(&long_name);
        let (file, guard) = create_staging_file(&dest).await.unwrap();
        let staged_name = guard
            .path()
            .file_name()
            .unwrap()
            .to_str()
            .unwrap()
            .to_string();
        assert_eq!(guard.path().parent(), dest.parent());
        assert!(
            staged_name.len() < 64,
            "staged name too long: {staged_name}"
        );
        assert!(!staged_name.contains(&"a".repeat(20)));

        let std_file = file.into_std().await;
        drop(std_file);
        guard.cleanup().await;

        let names = read_dir_names(&temp_dir).await;
        assert!(names.is_empty(), "expected empty dir, found {names:?}");
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn staging_file_creation_retries_on_already_exists_without_deleting_existing() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-collide-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let existing_path = temp_dir.join(".localsend-existing.part");
        tokio::fs::write(&existing_path, b"keep-me").await.unwrap();

        let attempt = Arc::new(AtomicUsize::new(0));
        let attempt_clone = attempt.clone();
        let dest = temp_dir.join("target.bin");
        let (file, guard) = create_staging_file_with_namer(&dest, move || {
            let idx = attempt_clone.fetch_add(1, Ordering::Relaxed);
            if idx == 0 {
                ".localsend-existing.part".to_string()
            } else {
                ".localsend-retry.part".to_string()
            }
        })
        .await
        .unwrap();

        assert_eq!(guard.path(), temp_dir.join(".localsend-retry.part"));
        let std_file = file.into_std().await;
        drop(std_file);
        guard.cleanup().await;

        assert_eq!(tokio::fs::read(&existing_path).await.unwrap(), b"keep-me");
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn staging_file_creation_failure_preserves_existing_file() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-exhaust-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let existing_path = temp_dir.join(".localsend-existing.part");
        tokio::fs::write(&existing_path, b"do-not-delete")
            .await
            .unwrap();

        let dest = temp_dir.join("target.bin");
        let err = create_staging_file_with_namer(&dest, || ".localsend-existing.part".to_string())
            .await
            .unwrap_err();
        assert!(err.contains("Failed to create staging file"));
        assert_eq!(
            tokio::fs::read(&existing_path).await.unwrap(),
            b"do-not-delete"
        );
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn writer_cleans_up_staged_file_when_handler_drops_mid_upload() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-drop-mid-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let dest = temp_dir.join("video.mp4");
        let (opened_tx, opened_rx) = oneshot::channel();
        let (binary_tx, result_rx) = spawn_file_writer(
            async move {
                let (file, guard) = create_staging_file(&dest).await?;
                let _ = opened_tx.send(guard.path().to_path_buf());
                Ok((file, Some(guard)))
            },
            100,
            None,
            FileTimestamps::default(),
            true,
        );

        binary_tx
            .send(Bytes::from_static(b"partial"))
            .await
            .unwrap();
        let staged_path = opened_rx.await.unwrap();
        assert!(tokio::fs::try_exists(&staged_path).await.unwrap());

        drop(result_rx);
        drop(binary_tx);

        for _ in 0..100 {
            if !tokio::fs::try_exists(&staged_path).await.unwrap() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let names = read_dir_names(&temp_dir).await;
        assert!(
            names.is_empty(),
            "expected no leftover files, found {names:?}"
        );
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn writer_cleans_up_staged_file_when_handler_drops_after_full_write() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-drop-done-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let dest = temp_dir.join("complete.bin");
        let (opened_tx, opened_rx) = oneshot::channel();
        let (binary_tx, result_rx) = spawn_file_writer(
            async move {
                let (file, guard) = create_staging_file(&dest).await?;
                let _ = opened_tx.send(guard.path().to_path_buf());
                Ok((file, Some(guard)))
            },
            5,
            None,
            FileTimestamps::default(),
            true,
        );

        binary_tx.send(Bytes::from_static(b"12345")).await.unwrap();
        let staged_path = opened_rx.await.unwrap();
        drop(result_rx);
        drop(binary_tx);

        for _ in 0..100 {
            if !tokio::fs::try_exists(&staged_path).await.unwrap() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
        let names = read_dir_names(&temp_dir).await;
        assert!(
            names.is_empty(),
            "expected no leftover files, found {names:?}"
        );
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn commit_no_replace_refuses_to_overwrite_existing_file() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-noreplace-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let final_path = temp_dir.join("report.pdf");
        tokio::fs::write(&final_path, b"session-b-content")
            .await
            .unwrap();

        let (mut file, guard) = create_staging_file(&final_path).await.unwrap();
        use tokio::io::AsyncWriteExt;
        file.write_all(b"session-a-stale").await.unwrap();
        drop(file);

        let err = commit_staged_file(guard.path(), &final_path, false)
            .await
            .unwrap_err();
        assert_eq!(err.kind(), std::io::ErrorKind::AlreadyExists);
        guard.cleanup().await;

        assert_eq!(
            tokio::fs::read(&final_path).await.unwrap(),
            b"session-b-content"
        );
        assert_eq!(read_dir_names(&temp_dir).await, vec!["report.pdf"]);
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[tokio::test]
    async fn commit_replace_existing_overwrites_placeholder_file() {
        let temp_dir =
            std::env::temp_dir().join(format!("ls-save-replace-{}", uuid::Uuid::new_v4()));
        tokio::fs::create_dir_all(&temp_dir).await.unwrap();

        let final_path = temp_dir.join("placeholder.bin");
        tokio::fs::write(&final_path, b"").await.unwrap();

        let (mut file, mut guard) = create_staging_file(&final_path).await.unwrap();
        use tokio::io::AsyncWriteExt;
        file.write_all(b"uploaded-data").await.unwrap();
        drop(file);

        commit_staged_file(guard.path(), &final_path, true)
            .await
            .unwrap();
        guard.disarm();

        assert_eq!(
            tokio::fs::read(&final_path).await.unwrap(),
            b"uploaded-data"
        );
        assert_eq!(read_dir_names(&temp_dir).await, vec!["placeholder.bin"]);
        tokio::fs::remove_dir_all(&temp_dir).await.unwrap();
    }

    #[cfg(windows)]
    #[test]
    fn windows_sharing_and_lock_violations_are_transient() {
        assert!(is_transient_fs_error(&std::io::Error::from_raw_os_error(
            32
        )));
        assert!(is_transient_fs_error(&std::io::Error::from_raw_os_error(
            33
        )));
    }
}
