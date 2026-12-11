use super::{ClientBuildConfig, ClientError, ResponseExt, ResultWithPublicKey};
use crate::http::client::url::{ApiVersion, TargetUrl};
use crate::http::dto_v2::{
    InfoResponseDtoV2, PrepareDownloadResponseDtoV2, PrepareUploadRequestDtoV2,
    PrepareUploadResponseDtoV2, PrepareUploadResultV2, RegisterDtoV2, RegisterResponseDtoV2,
};
use crate::model::discovery::ProtocolType;
use crate::util::interface::select_local_address_for_host;
use futures_util::StreamExt;
use lru::LruCache;
use reqwest::{Response, StatusCode};
use std::collections::HashMap;
use std::net::IpAddr;
use std::num::NonZeroUsize;
use std::sync::{LazyLock, Mutex};
use tokio::io::AsyncWriteExt;
use tokio_util::sync::CancellationToken;

const SESSION_CLIENT_CACHE_CAP: usize = 256;

static SESSION_TRANSPORT_HINTS: LazyLock<Mutex<LruCache<String, Option<IpAddr>>>> =
    LazyLock::new(|| {
        Mutex::new(LruCache::new(
            NonZeroUsize::new(SESSION_CLIENT_CACHE_CAP).unwrap(),
        ))
    });

/// HTTP client for LocalSend Protocol v2.2.
pub struct LsHttpClientV2 {
    client: reqwest::Client,
    config: Option<ClientBuildConfig>,
    bound_clients: Mutex<HashMap<IpAddr, reqwest::Client>>,
    session_clients: Mutex<LruCache<String, reqwest::Client>>,
    local_address_selector: fn(&str) -> Option<IpAddr>,
}

impl LsHttpClientV2 {
    /// Creates a new HTTP client for v2.2 protocol.
    ///
    /// # Arguments
    /// * `private_key` - PEM-encoded private key for client certificate
    /// * `cert` - PEM-encoded certificate for client authentication
    /// * `expected_fingerprint` - SHA-256 fingerprint (uppercase hex) the peer
    ///   certificate must have. Enforced during the TLS handshake, so nothing
    ///   is sent to a mismatching peer. [`None`] accepts any valid certificate
    ///   and must only be used for discovery.
    /// * `timeout` - Optional total request timeout (e.g. for discovery scans)
    ///
    /// # Returns
    /// A new client instance or an error if TLS setup fails.
    pub fn try_new(
        private_key: &str,
        cert: &str,
        expected_fingerprint: Option<String>,
        timeout: Option<std::time::Duration>,
    ) -> Result<Self, ClientError> {
        let config =
            super::make_client_build_config(private_key, cert, expected_fingerprint, timeout);
        let client = config.build(None)?;
        Ok(Self {
            client,
            config: Some(config),
            bound_clients: Mutex::new(HashMap::new()),
            session_clients: Mutex::new(LruCache::new(
                NonZeroUsize::new(SESSION_CLIENT_CACHE_CAP).unwrap(),
            )),
            local_address_selector: select_local_address_for_host,
        })
    }

    /// Creates a new HTTP client without TLS client certificate.
    ///
    /// Use this for HTTP-only connections or when client authentication is not needed.
    pub fn try_new_without_cert() -> Result<Self, ClientError> {
        let _ = rustls::crypto::ring::default_provider().install_default();

        let client = reqwest::Client::builder()
            .use_rustls_tls()
            .danger_accept_invalid_certs(true)
            .tls_info(true)
            // Same as `create_reqwest_client`: peers are local, never proxy
            // and never redirect.
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .build()?;

        Ok(Self {
            client,
            config: None,
            bound_clients: Mutex::new(HashMap::new()),
            session_clients: Mutex::new(LruCache::new(
                NonZeroUsize::new(SESSION_CLIENT_CACHE_CAP).unwrap(),
            )),
            local_address_selector: select_local_address_for_host,
        })
    }

    fn client_for_local_address(&self, local_addr: IpAddr) -> (reqwest::Client, Option<IpAddr>) {
        let Some(config) = &self.config else {
            return (self.client.clone(), None);
        };
        if let Ok(guard) = self.bound_clients.lock() {
            if let Some(existing) = guard.get(&local_addr) {
                return (existing.clone(), Some(local_addr));
            }
        }
        match config.build(Some(local_addr)) {
            Ok(bound) => {
                if let Ok(mut guard) = self.bound_clients.lock() {
                    guard.insert(local_addr, bound.clone());
                }
                (bound, Some(local_addr))
            }
            Err(err) => {
                tracing::debug!("Could not bind local address {local_addr}: {err}");
                (self.client.clone(), None)
            }
        }
    }

    fn client_for_host(&self, host: &str) -> (reqwest::Client, Option<IpAddr>) {
        if self.config.is_none() {
            return (self.client.clone(), None);
        }
        let Some(local_addr) = (self.local_address_selector)(host) else {
            return (self.client.clone(), None);
        };
        self.client_for_local_address(local_addr)
    }

    fn record_session_client(
        &self,
        session_id: &str,
        client: reqwest::Client,
        bound_addr: Option<IpAddr>,
    ) {
        if let Ok(mut guard) = self.session_clients.lock() {
            guard.put(session_id.to_string(), client);
        }
        if let Ok(mut guard) = SESSION_TRANSPORT_HINTS.lock() {
            guard.put(session_id.to_string(), bound_addr);
        }
    }

    fn forget_session(&self, session_id: &str) {
        if let Ok(mut guard) = self.session_clients.lock() {
            guard.pop(session_id);
        }
        if let Ok(mut guard) = SESSION_TRANSPORT_HINTS.lock() {
            guard.pop(session_id);
        }
    }

    fn client_for_session(&self, session_id: &str, host: &str) -> reqwest::Client {
        if let Ok(mut guard) = self.session_clients.lock() {
            if let Some(client) = guard.get(session_id) {
                return client.clone();
            }
        }
        let shared_hint = SESSION_TRANSPORT_HINTS
            .lock()
            .ok()
            .and_then(|mut guard| guard.get(session_id).copied());
        if let Some(hint) = shared_hint {
            let client = match hint {
                Some(local_addr) => self.client_for_local_address(local_addr).0,
                None => self.client.clone(),
            };
            if let Ok(mut guard) = self.session_clients.lock() {
                guard.put(session_id.to_string(), client.clone());
            }
            return client;
        }
        self.client_for_host(host).0
    }

    async fn post_json_with_fallback(
        &self,
        ip: &str,
        url: &str,
        body_json: String,
    ) -> Result<(Response, reqwest::Client, Option<IpAddr>), ClientError> {
        let deadline = self
            .config
            .as_ref()
            .and_then(|c| c.timeout)
            .map(|t| tokio::time::Instant::now() + t);
        let (client, bound_addr) = self.client_for_host(ip);
        match client
            .post(url)
            .header("Content-Type", "application/json")
            .body(body_json.clone())
            .send()
            .await
        {
            Ok(res) => Ok((res, client, bound_addr)),
            Err(err) if bound_addr.is_some() => {
                let is_timeout = err.is_timeout();
                let is_connect = err.is_connect();
                let err = ClientError::from(err);
                if err.is_unreachable() && (!is_timeout || is_connect) {
                    let mut req = self
                        .client
                        .post(url)
                        .header("Content-Type", "application/json")
                        .body(body_json);
                    if let Some(deadline) = deadline {
                        let remaining =
                            deadline.saturating_duration_since(tokio::time::Instant::now());
                        if remaining.is_zero() {
                            return Err(err);
                        }
                        req = req.timeout(remaining);
                    }
                    let res = req.send().await?;
                    if let Some(addr) = bound_addr {
                        if !is_timeout {
                            if let Ok(mut guard) = self.bound_clients.lock() {
                                guard.remove(&addr);
                            }
                        }
                    }
                    Ok((res, self.client.clone(), None))
                } else {
                    Err(err)
                }
            }
            Err(err) => Err(err.into()),
        }
    }

    /// Registers with another device for discovery.
    ///
    /// POST /api/localsend/v2/register
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Target device IP address
    /// * `port` - Target device port
    /// * `payload` - Device information to register
    ///
    /// # Returns
    /// Registration result containing the remote device info and optional public key.
    pub async fn register(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        payload: RegisterDtoV2,
    ) -> Result<ResultWithPublicKey<RegisterResponseDtoV2>, ClientError> {
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/register",
            params: &[],
        }
        .to_string();

        let body_json = serde_json::to_string(&payload)?;
        let (res, _, _) = self.post_json_with_fallback(ip, &url, body_json).await?;

        if res.status() != StatusCode::OK {
            return res.into_error().await;
        }

        let (public_key, cert_fingerprint) = match protocol {
            ProtocolType::Https => (
                Some(super::verify_cert_from_res(&res, None)?),
                Some(super::cert_fingerprint_from_res(&res)?),
            ),
            _ => (None, None),
        };

        let body = res.json::<RegisterResponseDtoV2>().await?;

        Ok(ResultWithPublicKey {
            public_key,
            cert_fingerprint,
            body,
        })
    }

    /// Prepares a file upload session with the receiver.
    ///
    /// POST /api/localsend/v2/prepare-upload
    ///
    /// The receiver will decide if this request gets accepted, partially accepted, or rejected.
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Receiver's IP address
    /// * `port` - Receiver's port
    /// * `public_key` - Expected public key for verification (HTTPS only)
    /// * `payload` - Upload request with device info and file metadata
    /// * `pin` - Optional PIN if required by receiver
    /// * `cancel` - Cancellation token; cancelling it aborts the request with
    ///   [`ClientError::Cancelled`]. Aborting closes the connection, which
    ///   tells the receiver that the sender is no longer waiting for a
    ///   decision.
    ///
    /// # Returns
    /// Session ID and accepted file tokens, or an error.
    ///
    /// # Errors
    /// * 204 - No file transfer needed (e.g. text-only transfer)
    /// * 400 - Invalid body
    /// * 401 - PIN required or invalid
    /// * 403 - Rejected by user
    /// * 409 - Blocked by another session
    /// * 429 - Too many requests
    /// * 500 - Unknown error
    pub async fn prepare_upload(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        public_key: Option<String>,
        payload: PrepareUploadRequestDtoV2,
        pin: Option<&str>,
        cancel: CancellationToken,
    ) -> Result<PrepareUploadResultV2, ClientError> {
        let pin_params: &[(&'static str, &str)] = match &pin {
            Some(pin) => &[("pin", pin)],
            None => &[],
        };
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/prepare-upload",
            params: pin_params,
        }
        .to_string();

        // Cancellation must also cover reading the response body: a receiver
        // that stalls after sending the headers would otherwise keep the
        // cancelled request alive.
        let response = async {
            let body_json = serde_json::to_string(&payload)?;
            let (res, used_client, used_bound_addr) =
                self.post_json_with_fallback(ip, &url, body_json).await?;

            if protocol == ProtocolType::Https {
                super::verify_cert_from_res(&res, public_key)?;
            }

            let status = res.status();

            if status.as_u16() >= 400 {
                return res.into_error().await;
            }

            if status == StatusCode::NO_CONTENT {
                return Ok(PrepareUploadResultV2 {
                    status_code: status.as_u16(),
                    response: None,
                });
            }

            let body = res.json::<PrepareUploadResponseDtoV2>().await?;
            self.record_session_client(&body.session_id, used_client, used_bound_addr);

            Ok(PrepareUploadResultV2 {
                status_code: status.as_u16(),
                response: Some(body),
            })
        };

        tokio::select! {
            biased;
            _ = cancel.cancelled() => Err(ClientError::Cancelled),
            result = response => result,
        }
    }

    /// Uploads a file to the receiver.
    ///
    /// POST /api/localsend/v2/upload?sessionId=...&fileId=...&token=...
    ///
    /// Use the session_id, file_id, and token from prepare_upload response.
    /// This method can be called in parallel for multiple files.
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Receiver's IP address
    /// * `port` - Receiver's port
    /// * `session_id` - Session ID from prepare_upload
    /// * `file_id` - File ID to upload
    /// * `token` - File-specific token from prepare_upload
    /// * `body` - The streaming request body carrying the file content
    /// * `cancel` - Cancellation token; cancelling it aborts the upload with [`ClientError::Cancelled`]
    ///
    /// # Errors
    /// * 400 - Missing parameters
    /// * 403 - Invalid token or IP address
    /// * 409 - Blocked by another session
    /// * 422 - Checksum mismatch
    /// * 500 - Unknown error
    pub async fn upload(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        public_key: Option<String>,
        session_id: &str,
        file_id: &str,
        token: &str,
        body: reqwest::Body,
        cancel: CancellationToken,
    ) -> Result<(), ClientError> {
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/upload",
            params: &[
                ("sessionId", session_id),
                ("fileId", file_id),
                ("token", token),
            ],
        }
        .to_string();

        // Cancellation must also cover reading an error body.
        let response = async {
            let client = self.client_for_session(session_id, ip);
            let res = client.post(&url).body(body).send().await?;

            if protocol == ProtocolType::Https {
                super::verify_cert_from_res(&res, public_key)?;
            }

            if res.status() != StatusCode::OK {
                return res.into_error().await;
            }

            Ok(())
        };

        tokio::select! {
            biased;
            _ = cancel.cancelled() => Err(ClientError::Cancelled),
            result = response => result,
        }
    }

    /// Cancels an ongoing file transfer session.
    ///
    /// POST /api/localsend/v2/cancel?sessionId=...
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Receiver's IP address
    /// * `port` - Receiver's port
    /// * `session_id` - Session ID to cancel
    pub async fn cancel(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        session_id: &str,
    ) -> Result<(), ClientError> {
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/cancel",
            params: &[("sessionId", session_id)],
        }
        .to_string();

        let client = self.client_for_session(session_id, ip);
        let result = client.post(&url).send().await;
        self.forget_session(session_id);
        result?;

        Ok(())
    }

    /// Gets device info from a remote device.
    ///
    /// GET /api/localsend/v2/info
    ///
    /// This is primarily for debugging purposes.
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Target device IP address
    /// * `port` - Target device port
    ///
    /// # Returns
    /// Device information including alias, version, device type, fingerprint, etc.
    pub async fn info(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
    ) -> Result<InfoResponseDtoV2, ClientError> {
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/info",
            params: &[],
        }
        .to_string();

        let (client, _) = self.client_for_host(ip);
        let res = client.get(&url).send().await?;

        if res.status() != StatusCode::OK {
            return res.into_error().await;
        }

        let body = res.json::<InfoResponseDtoV2>().await?;

        Ok(body)
    }

    /// Prepares to download files from a sender (Download API).
    ///
    /// POST /api/localsend/v2/prepare-download
    ///
    /// This is used in reverse file transfer mode where the sender hosts the files
    /// and receivers download them.
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Sender's IP address
    /// * `port` - Sender's port
    /// * `session_id` - Optional existing session ID (for browser refresh scenarios)
    /// * `pin` - Optional PIN if required by sender
    ///
    /// # Returns
    /// Sender info, session ID, and available files.
    ///
    /// # Errors
    /// * 401 - PIN required or invalid
    /// * 403 - Rejected
    /// * 429 - Too many requests
    /// * 500 - Unknown error
    pub async fn prepare_download(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        session_id: Option<&str>,
        pin: Option<&str>,
    ) -> Result<PrepareDownloadResponseDtoV2, ClientError> {
        let mut params: Vec<(&'static str, &str)> = Vec::new();
        if let Some(session_id) = session_id {
            params.push(("sessionId", session_id));
        }
        if let Some(pin) = pin {
            params.push(("pin", pin));
        }
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/prepare-download",
            params: &params,
        }
        .to_string();

        let (client, _) = self.client_for_host(ip);
        let res = client.post(&url).send().await?;

        if res.status() != StatusCode::OK {
            return res.into_error().await;
        }

        let body = res.json::<PrepareDownloadResponseDtoV2>().await?;

        Ok(body)
    }

    /// Downloads a file from a sender (Download API).
    ///
    /// GET /api/localsend/v2/download?sessionId=...&fileId=...
    ///
    /// This method can be called in parallel for multiple files.
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Sender's IP address
    /// * `port` - Sender's port
    /// * `session_id` - Session ID from prepare_download
    /// * `file_id` - File ID to download
    ///
    /// # Returns
    /// Response containing the file data stream.
    pub async fn download(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        session_id: &str,
        file_id: &str,
    ) -> Result<Response, ClientError> {
        let url = TargetUrl {
            version: ApiVersion::V2,
            protocol: protocol.as_str(),
            host: ip.to_string(),
            port,
            path: "/download",
            params: &[("sessionId", session_id), ("fileId", file_id)],
        }
        .to_string();

        let (client, _) = self.client_for_host(ip);
        let res = client.get(&url).send().await?;

        if res.status() != StatusCode::OK {
            return res.into_error().await;
        }

        Ok(res)
    }

    /// Downloads a file to a writer (convenience method).
    ///
    /// # Arguments
    /// * `protocol` - HTTP or HTTPS
    /// * `ip` - Sender's IP address
    /// * `port` - Sender's port
    /// * `session_id` - Session ID from prepare_download
    /// * `file_id` - File ID to download
    /// * `writer` - AsyncWrite destination for file data
    ///
    /// # Returns
    /// Total bytes written.
    pub async fn download_to_writer<W: tokio::io::AsyncWrite + Unpin>(
        &self,
        protocol: ProtocolType,
        ip: &str,
        port: u16,
        session_id: &str,
        file_id: &str,
        writer: &mut W,
    ) -> Result<u64, ClientError> {
        let response = self
            .download(protocol, ip, port, session_id, file_id)
            .await?;

        let mut stream = response.bytes_stream();
        let mut total_bytes = 0u64;

        while let Some(chunk) = stream.next().await {
            let chunk = chunk?;
            writer.write_all(&chunk).await?;
            total_bytes += chunk.len() as u64;
        }

        writer.flush().await?;

        Ok(total_bytes)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::crypto;
    use crate::model::transfer::FileDto;
    use std::net::Ipv4Addr;
    use tokio::io::AsyncReadExt;

    fn unreachable_local_addr(_: &str) -> Option<IpAddr> {
        Some(IpAddr::V4(Ipv4Addr::new(198, 51, 100, 1)))
    }

    fn loopback_local_addr(_: &str) -> Option<IpAddr> {
        Some(IpAddr::V4(Ipv4Addr::LOCALHOST))
    }

    fn sample_prepare_payload() -> PrepareUploadRequestDtoV2 {
        let mut files = HashMap::new();
        files.insert(
            "f1".to_string(),
            FileDto {
                id: "f1".to_string(),
                file_name: "a.bin".to_string(),
                size: 4,
                file_type: "application/octet-stream".to_string(),
                sha256: None,
                preview: None,
                metadata: None,
            },
        );
        PrepareUploadRequestDtoV2 {
            info: RegisterDtoV2 {
                alias: "Sender".to_string(),
                version: "2.2".to_string(),
                device_model: None,
                device_type: None,
                fingerprint: "SENDER-FP".to_string(),
                port: 53317,
                protocol: ProtocolType::Http,
                download: false,
            },
            files,
        }
    }

    async fn spawn_mock_v2_server(session_id: String) -> (u16, tokio::task::JoinHandle<()>) {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let task = tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else {
                    break;
                };
                let session_id = session_id.clone();
                tokio::spawn(async move {
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    loop {
                        let Ok(n) = stream.read(&mut tmp).await else {
                            return;
                        };
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        let Some(header_end) = buf.windows(4).position(|w| w == b"\r\n\r\n") else {
                            continue;
                        };
                        let header = String::from_utf8_lossy(&buf[..header_end]);
                        let first_line = header.lines().next().unwrap_or("");
                        let content_len = header
                            .lines()
                            .find_map(|line| {
                                let (k, v) = line.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                        let is_chunked = header.lines().any(|line| {
                            line.to_ascii_lowercase().starts_with("transfer-encoding:")
                                && line.to_ascii_lowercase().contains("chunked")
                        });
                        let complete = if is_chunked {
                            buf[header_end + 4..].ends_with(b"0\r\n\r\n")
                        } else {
                            buf.len() >= header_end + 4 + content_len
                        };
                        if !complete {
                            continue;
                        }
                        let response = if first_line.contains("/prepare-upload") {
                            let body = format!(
                                "{{\"sessionId\":\"{session_id}\",\"files\":{{\"f1\":\"tok-1\"}}}}"
                            );
                            format!(
                                "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                                body.len(),
                                body
                            )
                        } else {
                            "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                                .to_string()
                        };
                        let _ = stream.write_all(response.as_bytes()).await;
                        return;
                    }
                });
            }
        });
        (port, task)
    }

    static TEST_HINT_LOCK: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

    #[tokio::test]
    async fn upload_reuses_fallback_client_after_bound_prepare_failure() {
        let _hint_guard = TEST_HINT_LOCK.lock().await;
        let session_id = format!("sess-fallback-{}", uuid::Uuid::new_v4());
        let (port, server_task) = spawn_mock_v2_server(session_id.clone()).await;
        let identity = crypto::cert::generate_self_signed().unwrap();

        let mut client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        client.local_address_selector = unreachable_local_addr;

        let prepared = client
            .prepare_upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                sample_prepare_payload(),
                None,
                CancellationToken::new(),
            )
            .await
            .unwrap()
            .response
            .unwrap();
        assert_eq!(prepared.session_id, session_id);

        client
            .upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                &prepared.session_id,
                "f1",
                "tok-1",
                reqwest::Body::from(b"data".to_vec()),
                CancellationToken::new(),
            )
            .await
            .unwrap();

        let mut second_client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        second_client.local_address_selector = unreachable_local_addr;

        second_client
            .upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                &prepared.session_id,
                "f1",
                "tok-1",
                reqwest::Body::from(b"data".to_vec()),
                CancellationToken::new(),
            )
            .await
            .unwrap();

        client
            .cancel(ProtocolType::Http, "127.0.0.1", port, &prepared.session_id)
            .await
            .unwrap();

        server_task.abort();
    }

    #[tokio::test]
    async fn upload_reuses_bound_client_when_bound_prepare_succeeded() {
        let _hint_guard = TEST_HINT_LOCK.lock().await;
        let session_id = format!("sess-bound-{}", uuid::Uuid::new_v4());
        let (port, server_task) = spawn_mock_v2_server(session_id.clone()).await;
        let identity = crypto::cert::generate_self_signed().unwrap();

        let mut client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        client.local_address_selector = loopback_local_addr;

        let prepared = client
            .prepare_upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                sample_prepare_payload(),
                None,
                CancellationToken::new(),
            )
            .await
            .unwrap()
            .response
            .unwrap();
        assert_eq!(prepared.session_id, session_id);
        assert_eq!(
            SESSION_TRANSPORT_HINTS
                .lock()
                .unwrap()
                .get(&prepared.session_id)
                .copied(),
            Some(Some(IpAddr::V4(Ipv4Addr::LOCALHOST)))
        );

        let mut second_client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        second_client.local_address_selector = unreachable_local_addr;

        second_client
            .upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                &prepared.session_id,
                "f1",
                "tok-1",
                reqwest::Body::from(b"data".to_vec()),
                CancellationToken::new(),
            )
            .await
            .unwrap();

        assert!(second_client
            .bound_clients
            .lock()
            .unwrap()
            .contains_key(&IpAddr::V4(Ipv4Addr::LOCALHOST)));

        server_task.abort();
    }

    #[tokio::test]
    async fn upload_client_retains_fallback_transport_after_shared_hint_eviction() {
        let _hint_guard = TEST_HINT_LOCK.lock().await;
        let session_id = format!("sess-evict-{}", uuid::Uuid::new_v4());
        let (port, server_task) = spawn_mock_v2_server(session_id.clone()).await;
        let identity = crypto::cert::generate_self_signed().unwrap();

        let mut prepare_client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        prepare_client.local_address_selector = unreachable_local_addr;

        let prepared = prepare_client
            .prepare_upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                sample_prepare_payload(),
                None,
                CancellationToken::new(),
            )
            .await
            .unwrap()
            .response
            .unwrap();

        let mut upload_client = LsHttpClientV2::try_new(
            &identity.private_key_pem,
            &identity.certificate_pem,
            None,
            None,
        )
        .unwrap();
        upload_client.local_address_selector = unreachable_local_addr;

        upload_client
            .upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                &prepared.session_id,
                "f1",
                "tok-1",
                reqwest::Body::from(b"file-1".to_vec()),
                CancellationToken::new(),
            )
            .await
            .unwrap();

        {
            let mut guard = SESSION_TRANSPORT_HINTS.lock().unwrap();
            for i in 0..(SESSION_CLIENT_CACHE_CAP + 16) {
                guard.put(format!("evict-other-{i}"), None);
            }
            assert!(guard.get(&prepared.session_id).is_none());
        }

        upload_client
            .upload(
                ProtocolType::Http,
                "127.0.0.1",
                port,
                None,
                &prepared.session_id,
                "f2",
                "tok-2",
                reqwest::Body::from(b"file-2".to_vec()),
                CancellationToken::new(),
            )
            .await
            .unwrap();

        upload_client
            .cancel(ProtocolType::Http, "127.0.0.1", port, &prepared.session_id)
            .await
            .unwrap();

        assert!(upload_client
            .session_clients
            .lock()
            .unwrap()
            .get(&prepared.session_id)
            .is_none());

        server_task.abort();
    }

    fn test_tls_acceptor(cert_pem: &str, key_pem: &str) -> tokio_rustls::TlsAcceptor {
        use rustls::pki_types::pem::PemObject;
        use rustls::pki_types::{CertificateDer, PrivateKeyDer};
        use std::sync::Arc;

        let _ = rustls::crypto::ring::default_provider().install_default();
        let certs = vec![CertificateDer::from_pem_slice(cert_pem.as_bytes()).unwrap()];
        let key = PrivateKeyDer::from_pem_slice(key_pem.as_bytes()).unwrap();
        let mut cfg = rustls::ServerConfig::builder()
            .with_no_client_auth()
            .with_single_cert(certs, key)
            .unwrap();
        cfg.alpn_protocols = vec![b"http/1.1".to_vec()];
        tokio_rustls::TlsAcceptor::from(Arc::new(cfg))
    }

    fn sample_register_payload() -> RegisterDtoV2 {
        RegisterDtoV2 {
            alias: "Sender".to_string(),
            version: "2.2".to_string(),
            device_model: None,
            device_type: None,
            fingerprint: "SENDER-FP".to_string(),
            port: 53317,
            protocol: ProtocolType::Https,
            download: false,
        }
    }

    #[tokio::test]
    async fn register_falls_back_to_unbound_after_bound_connect_timeout() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::sync::Arc;
        use std::time::Duration;

        let _hint_guard = TEST_HINT_LOCK.lock().await;
        let client_id = crypto::cert::generate_self_signed().unwrap();
        let server_id = crypto::cert::generate_self_signed().unwrap();
        let acceptor = test_tls_acceptor(&server_id.certificate_pem, &server_id.private_key_pem);
        let expected_fp = server_id.fingerprint.clone();

        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let attempts = Arc::new(AtomicUsize::new(0));
        let attempts_server = attempts.clone();

        let server_task = tokio::spawn(async move {
            loop {
                let Ok((stream, _)) = listener.accept().await else {
                    break;
                };
                let attempt = attempts_server.fetch_add(1, Ordering::SeqCst);
                let acceptor = acceptor.clone();
                let fp = expected_fp.clone();
                tokio::spawn(async move {
                    if attempt == 0 {
                        let _held = stream;
                        std::future::pending::<()>().await;
                        return;
                    }
                    let Ok(mut tls) = acceptor.accept(stream).await else {
                        return;
                    };
                    let mut buf = Vec::new();
                    let mut tmp = [0u8; 4096];
                    loop {
                        let Ok(n) = tls.read(&mut tmp).await else {
                            return;
                        };
                        if n == 0 {
                            return;
                        }
                        buf.extend_from_slice(&tmp[..n]);
                        let Some(header_end) = buf.windows(4).position(|w| w == b"\r\n\r\n") else {
                            continue;
                        };
                        let header = String::from_utf8_lossy(&buf[..header_end]);
                        let content_len = header
                            .lines()
                            .find_map(|line| {
                                let (k, v) = line.split_once(':')?;
                                k.eq_ignore_ascii_case("content-length")
                                    .then(|| v.trim().parse::<usize>().ok())
                                    .flatten()
                            })
                            .unwrap_or(0);
                        if buf.len() < header_end + 4 + content_len {
                            continue;
                        }
                        let body = format!(
                            "{{\"alias\":\"Peer\",\"version\":\"2.2\",\"fingerprint\":\"{fp}\",\"download\":false}}"
                        );
                        let resp = format!(
                            "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
                            body.len(),
                            body
                        );
                        let _ = tls.write_all(resp.as_bytes()).await;
                        let _ = tls.flush().await;
                        return;
                    }
                });
            }
        });

        let mut client = LsHttpClientV2::try_new(
            &client_id.private_key_pem,
            &client_id.certificate_pem,
            None,
            Some(Duration::from_millis(800)),
        )
        .unwrap();
        client.local_address_selector = loopback_local_addr;

        let res = client
            .register(
                ProtocolType::Https,
                "127.0.0.1",
                port,
                sample_register_payload(),
            )
            .await
            .unwrap();

        server_task.abort();
        assert_eq!(attempts.load(Ordering::SeqCst), 2);
        assert_eq!(res.body.alias, "Peer");
        assert_eq!(
            res.cert_fingerprint.as_deref(),
            Some(server_id.fingerprint.as_str())
        );
        assert!(client
            .bound_clients
            .lock()
            .unwrap()
            .contains_key(&IpAddr::V4(Ipv4Addr::LOCALHOST)));
    }

    #[tokio::test]
    async fn register_timeout_fallback_stays_within_total_timeout() {
        use std::sync::atomic::{AtomicUsize, Ordering};
        use std::sync::Arc;
        use std::time::{Duration, Instant};

        let _hint_guard = TEST_HINT_LOCK.lock().await;
        let client_id = crypto::cert::generate_self_signed().unwrap();
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        let attempts = Arc::new(AtomicUsize::new(0));
        let attempts_server = attempts.clone();

        let server_task = tokio::spawn(async move {
            let mut held = Vec::new();
            while let Ok((stream, _)) = listener.accept().await {
                attempts_server.fetch_add(1, Ordering::SeqCst);
                held.push(stream);
            }
        });

        let total_timeout = Duration::from_millis(600);
        let mut client = LsHttpClientV2::try_new(
            &client_id.private_key_pem,
            &client_id.certificate_pem,
            None,
            Some(total_timeout),
        )
        .unwrap();
        client.local_address_selector = loopback_local_addr;

        let started = Instant::now();
        let result = client
            .register(
                ProtocolType::Https,
                "127.0.0.1",
                port,
                sample_register_payload(),
            )
            .await;
        let elapsed = started.elapsed();

        server_task.abort();
        assert!(result.is_err());
        assert_eq!(attempts.load(Ordering::SeqCst), 2);
        assert!(
            elapsed < Duration::from_millis(1000),
            "fallback exceeded total timeout budget: {elapsed:?}"
        );
    }
}
