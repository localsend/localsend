#![cfg(feature = "http")]

use bytes::Bytes;
use localsend::http::client::{ClientError, LsHttpClientV2};
use localsend::http::server::v2::ServerEventV2;
use localsend::http::server::web::WebDownloadConfig;
use localsend::http::server::web::{WebConfig, WebDownloadEvent, WebMode, WebPages};
use localsend::http::server::{start_with_port, ServerConfigV2};
use localsend::http::state::ClientInfo;
use localsend::model::discovery::ProtocolType;
use localsend::model::transfer::{FileContent, FileDto};
use std::collections::HashMap;
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;
use tokio::io::AsyncReadExt;
use tokio::sync::{mpsc, oneshot};

struct TestServer {
    port: u16,
    /// Number of `PrepareDownload` events received.
    prepare_download_events: Arc<AtomicU32>,
    _stop_tx: oneshot::Sender<()>,
}

/// The content sources backing the offered files, used by the test event
/// handler to answer `FileDownload` events.
#[derive(Clone)]
enum TestFileContent {
    Bytes(Bytes),
    Path(PathBuf),
}

impl TestFileContent {
    /// Streams the content into `tx`, mimicking how an application would
    /// serve in-memory content or a file from disk.
    async fn stream(self, tx: mpsc::Sender<Bytes>) {
        match self {
            TestFileContent::Bytes(bytes) => {
                let _ = tx.send(bytes).await;
            }
            TestFileContent::Path(path) => {
                let mut file = tokio::fs::File::open(&path)
                    .await
                    .expect("Failed to open test file");
                let mut buffer = vec![0u8; 4096];
                loop {
                    let bytes_read = file.read(&mut buffer).await.expect("Failed to read");
                    if bytes_read == 0 {
                        break; // EOF
                    }
                    if tx
                        .send(Bytes::copy_from_slice(&buffer[..bytes_read]))
                        .await
                        .is_err()
                    {
                        break; // client disconnected
                    }
                }
            }
        }
    }
}

async fn start_test_server(
    web_download: Option<(WebDownloadConfig, HashMap<String, TestFileContent>)>,
    accept: bool,
) -> TestServer {
    let _ = tracing_subscriber::fmt().with_test_writer().try_init();
    let prepare_download_events = Arc::new(AtomicU32::new(0));

    let (web_download, contents) = match web_download {
        Some((config, contents)) => (Some(config), contents),
        None => (None, HashMap::new()),
    };

    // Web download emits its own event type, independent of the v2 protocol events.
    let (web_event_tx, mut web_event_rx) = mpsc::channel::<WebDownloadEvent>(16);

    tokio::spawn({
        let prepare_download_events = prepare_download_events.clone();
        async move {
            while let Some(event) = web_event_rx.recv().await {
                match event {
                    WebDownloadEvent::PrepareDownload { decision_tx, .. } => {
                        prepare_download_events.fetch_add(1, Ordering::SeqCst);
                        let _ = decision_tx.send(accept);
                    }
                    WebDownloadEvent::FileDownload {
                        file_id,
                        content_tx,
                        ..
                    } => {
                        let content = contents
                            .get(&file_id)
                            .expect("FileDownload for unknown file")
                            .clone();
                        tokio::spawn(async move {
                            let (tx, rx) = mpsc::channel::<Bytes>(16);
                            if content_tx.send(FileContent::Stream(rx)).is_err() {
                                return;
                            }
                            content.stream(tx).await;
                        });
                    }
                }
            }
        }
    });

    // v2 stays enabled so the `/info` endpoint (which advertises `download`) can be
    // exercised. Its event channel is unused by these tests.
    let (v2_event_tx, _v2_event_rx) = tokio::sync::mpsc::channel::<ServerEventV2>(16);

    let (stop_tx, stop_rx) = oneshot::channel::<()>();

    // Web download is configured independently of the v2 endpoints.
    let web_config = match web_download {
        Some(mut config) => {
            config.event_tx = web_event_tx;
            WebConfig {
                mode: WebMode::Download(config),
                ..WebConfig::default()
            }
        }
        None => WebConfig::default(),
    };

    // Port 0 lets the OS pick a free port, avoiding collisions between tests.
    let handle = start_with_port(
        0,
        None, // plain HTTP
        ClientInfo {
            alias: "Test Server".to_string(),
            version: "2.2".to_string(),
            device_model: Some("Rust".to_string()),
            device_type: None,
            token: "server-fingerprint".to_string(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx: v2_event_tx,
        }),
        web_config,
        stop_rx,
    )
    .await
    .expect("Failed to start server");

    TestServer {
        port: handle.port(),
        prepare_download_events,
        _stop_tx: stop_tx,
    }
}

fn file_dto(id: &str, name: &str, size: u64) -> FileDto {
    FileDto {
        id: id.to_string(),
        file_name: name.to_string(),
        size,
        file_type: "application/octet-stream".to_string(),
        sha256: None,
        preview: None,
        metadata: None,
    }
}

/// Creates a web download config with an in-memory text file and a file on disk.
///
/// Returns the config, the content sources for the test event handler and
/// the path of the file on disk (the caller should delete it).
fn web_download_config(
    pin: Option<String>,
) -> (
    WebDownloadConfig,
    HashMap<String, TestFileContent>,
    PathBuf,
    Vec<u8>,
) {
    let disk_content: Vec<u8> = (0..100_000u32).map(|i| i as u8).collect();
    let disk_path =
        std::env::temp_dir().join(format!("localsend-web-download-{}", uuid::Uuid::new_v4()));
    std::fs::write(&disk_path, &disk_content).expect("Failed to write test file");

    // The config only carries the metadata; the content is streamed by the
    // test event handler when the server emits `FileDownload`.
    let files = HashMap::from([
        (
            "file-text".to_string(),
            file_dto("file-text", "message.txt", 5),
        ),
        (
            "file-disk".to_string(),
            file_dto("file-disk", "dir/data.bin", disk_content.len() as u64),
        ),
    ]);

    let contents = HashMap::from([
        (
            "file-text".to_string(),
            TestFileContent::Bytes(Bytes::from_static(b"hello")),
        ),
        (
            "file-disk".to_string(),
            TestFileContent::Path(disk_path.clone()),
        ),
    ]);

    // The event channel is a placeholder; `start_test_server` replaces it with
    // the one whose receiver handles the web download events.
    let (event_tx, _event_rx) = tokio::sync::mpsc::channel::<WebDownloadEvent>(16);

    (
        WebDownloadConfig {
            files,
            pin,
            event_tx,
        },
        contents,
        disk_path,
        disk_content,
    )
}

fn assert_status(result: Result<impl Sized, ClientError>, expected_status: u16) {
    match result {
        Err(ClientError::StatusCode(err)) => assert_eq!(err.status, expected_status),
        Err(err) => panic!("Expected status code {expected_status}, got error: {err:?}"),
        Ok(_) => panic!("Expected status code {expected_status}, got success"),
    }
}

#[tokio::test]
async fn test_web_page() {
    let (config, contents, disk_path, _) = web_download_config(None);
    let server = start_test_server(Some((config, contents)), true).await;
    let client = localsend::reqwest::Client::new();
    let base_url = format!("http://127.0.0.1:{}", server.port);

    let response = client.get(&base_url).send().await.unwrap();
    assert_eq!(response.status().as_u16(), 200);
    let body = response.text().await.unwrap();
    assert!(body.contains("LocalSend"));
    assert!(body.contains("prepare-download"));

    let response = client
        .get(format!("{base_url}/i18n.json"))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 200);
    let i18n = response.json::<HashMap<String, String>>().await.unwrap();
    assert_eq!(i18n["enterPin"], "Enter PIN");
    assert!(i18n.contains_key("waiting"));

    // The register/info endpoints advertise the download API.
    let info = LsHttpClientV2::try_new_without_cert()
        .unwrap()
        .info(ProtocolType::Http, "127.0.0.1", server.port)
        .await
        .unwrap();
    assert!(info.download);

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_web_page_disabled() {
    let server = start_test_server(None, true).await;
    let client = localsend::reqwest::Client::new();
    let base_url = format!("http://127.0.0.1:{}", server.port);

    let response = client.get(&base_url).send().await.unwrap();
    assert_eq!(response.status().as_u16(), 403);

    let response = client
        .post(format!("{base_url}/api/localsend/v2/prepare-download"))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 403);

    let info = LsHttpClientV2::try_new_without_cert()
        .unwrap()
        .info(ProtocolType::Http, "127.0.0.1", server.port)
        .await
        .unwrap();
    assert!(!info.download);
}

#[tokio::test]
async fn test_upload_page() {
    let _ = tracing_subscriber::fmt().with_test_writer().try_init();
    let (v2_event_tx, _v2_event_rx) = mpsc::channel::<ServerEventV2>(16);
    let (_stop_tx, stop_rx) = oneshot::channel::<()>();

    let handle = start_with_port(
        0,
        None, // plain HTTP
        ClientInfo {
            alias: "Test Server".to_string(),
            version: "2.2".to_string(),
            device_model: Some("Rust".to_string()),
            device_type: None,
            token: "server-fingerprint".to_string(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx: v2_event_tx,
        }),
        WebConfig {
            mode: WebMode::Upload,
            ..WebConfig::default()
        },
        stop_rx,
    )
    .await
    .expect("Failed to start server");
    let port = handle.port();

    let client = localsend::reqwest::Client::new();
    let base_url = format!("http://127.0.0.1:{port}");

    // The upload page is served at `/` because web download is not active.
    let response = client.get(&base_url).send().await.unwrap();
    assert_eq!(response.status().as_u16(), 200);
    let body = response.text().await.unwrap();
    assert!(body.contains("LocalSend"));
    assert!(body.contains("prepare-upload"));
    // The download page is not served without web download.
    assert!(!body.contains("prepare-download"));

    let response = client
        .get(format!("{base_url}/i18n.json"))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 200);
    let i18n = response.json::<HashMap<String, String>>().await.unwrap();
    assert!(i18n.contains_key("busy"));
    assert!(i18n.contains_key("uploadRejected"));
    assert!(i18n.contains_key("dropHint"));
}

#[tokio::test]
async fn test_custom_web_pages() {
    let (v2_event_tx, _v2_event_rx) = mpsc::channel::<ServerEventV2>(16);
    let (_stop_tx, stop_rx) = oneshot::channel::<()>();

    let handle = start_with_port(
        0,
        None, // plain HTTP
        ClientInfo {
            alias: "Test Server".to_string(),
            version: "2.2".to_string(),
            device_model: Some("Rust".to_string()),
            device_type: None,
            token: "server-fingerprint".to_string(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx: v2_event_tx,
        }),
        WebConfig {
            mode: WebMode::Upload,
            pages: WebPages {
                download_html: None,
                upload_html: Some("<html>custom upload page</html>".to_string()),
                error_403_html: None,
            },
            ..WebConfig::default()
        },
        stop_rx,
    )
    .await
    .expect("Failed to start server");

    let client = localsend::reqwest::Client::new();
    let response = client
        .get(format!("http://127.0.0.1:{}", handle.port()))
        .send()
        .await
        .unwrap();
    assert_eq!(response.status().as_u16(), 200);
    assert_eq!(
        response.text().await.unwrap(),
        "<html>custom upload page</html>"
    );
}

#[tokio::test]
async fn test_full_download_flow() {
    let (config, contents, disk_path, disk_content) = web_download_config(None);
    let server = start_test_server(Some((config, contents)), true).await;
    let client = LsHttpClientV2::try_new_without_cert().unwrap();

    let response = client
        .prepare_download(ProtocolType::Http, "127.0.0.1", server.port, None, None)
        .await
        .unwrap();

    assert_eq!(response.info.alias, "Test Server");
    assert_eq!(response.files.len(), 2);
    assert_eq!(response.files["file-text"].file_name, "message.txt");
    assert_eq!(server.prepare_download_events.load(Ordering::SeqCst), 1);

    // Download the in-memory file.
    let mut bytes = Vec::new();
    client
        .download_to_writer(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &response.session_id,
            "file-text",
            &mut bytes,
        )
        .await
        .unwrap();
    assert_eq!(bytes, b"hello");

    // Download the file from disk (streamed).
    let download_response = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &response.session_id,
            "file-disk",
        )
        .await
        .unwrap();
    assert_eq!(
        download_response.headers()["content-length"],
        disk_content.len().to_string().as_str()
    );
    assert_eq!(
        download_response.headers()["content-disposition"],
        "attachment; filename=\"dir-data.bin\""
    );
    assert_eq!(
        download_response.bytes().await.unwrap().as_ref(),
        disk_content.as_slice()
    );

    // The session can be reused without a new permission request (e.g. page reload).
    let reused = client
        .prepare_download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            Some(&response.session_id),
            None,
        )
        .await
        .unwrap();
    assert_eq!(reused.session_id, response.session_id);
    assert_eq!(server.prepare_download_events.load(Ordering::SeqCst), 1);

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_prepare_download_rejected() {
    let (config, contents, disk_path, _) = web_download_config(None);
    let server = start_test_server(Some((config, contents)), false).await;
    let client = LsHttpClientV2::try_new_without_cert().unwrap();

    let result = client
        .prepare_download(ProtocolType::Http, "127.0.0.1", server.port, None, None)
        .await;
    assert_status(result, 403);

    // The rejected session must not allow downloads.
    let local_ip: IpAddr = "127.0.0.1".parse().unwrap();
    let result = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &local_ip.to_string(),
            "file-text",
        )
        .await;
    assert_status(result, 403);

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_download_invalid_session() {
    let (config, contents, disk_path, _) = web_download_config(None);
    let server = start_test_server(Some((config, contents)), true).await;
    let client = LsHttpClientV2::try_new_without_cert().unwrap();

    let result = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            "unknown-session",
            "file-text",
        )
        .await;
    assert_status(result, 403);

    // Valid session but unknown file.
    let response = client
        .prepare_download(ProtocolType::Http, "127.0.0.1", server.port, None, None)
        .await
        .unwrap();
    let result = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &response.session_id,
            "unknown-file",
        )
        .await;
    assert_status(result, 403);

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_pin() {
    let (config, contents, disk_path, _) = web_download_config(Some("123456".to_string()));
    let server = start_test_server(Some((config, contents)), true).await;
    let client = LsHttpClientV2::try_new_without_cert().unwrap();

    // Missing PIN.
    let result = client
        .prepare_download(ProtocolType::Http, "127.0.0.1", server.port, None, None)
        .await;
    assert_status(result, 401);

    // Wrong PIN.
    let result = client
        .prepare_download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            None,
            Some("000000"),
        )
        .await;
    assert_status(result, 401);

    // Correct PIN.
    client
        .prepare_download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            None,
            Some("123456"),
        )
        .await
        .unwrap();

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_pin_too_many_attempts() {
    let (config, contents, disk_path, _) = web_download_config(Some("123456".to_string()));
    let server = start_test_server(Some((config, contents)), true).await;
    let client = LsHttpClientV2::try_new_without_cert().unwrap();

    for _ in 0..3 {
        let result = client
            .prepare_download(
                ProtocolType::Http,
                "127.0.0.1",
                server.port,
                None,
                Some("000000"),
            )
            .await;
        assert_status(result, 401);
    }

    // Blocked even with the correct PIN.
    let result = client
        .prepare_download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            None,
            Some("123456"),
        )
        .await;
    assert_status(result, 429);

    let _ = std::fs::remove_file(disk_path);
}

struct ManualTestServer {
    port: u16,
    prepare_rx: mpsc::Receiver<oneshot::Sender<bool>>,
    _stop_tx: oneshot::Sender<()>,
}

async fn start_manual_test_server(
    mut config: WebDownloadConfig,
    contents: HashMap<String, TestFileContent>,
) -> ManualTestServer {
    let _ = tracing_subscriber::fmt().with_test_writer().try_init();
    let (web_event_tx, mut web_event_rx) = mpsc::channel::<WebDownloadEvent>(16);
    let (prepare_tx, prepare_rx) = mpsc::channel::<oneshot::Sender<bool>>(16);

    tokio::spawn(async move {
        while let Some(event) = web_event_rx.recv().await {
            match event {
                WebDownloadEvent::PrepareDownload { decision_tx, .. } => {
                    if prepare_tx.send(decision_tx).await.is_err() {
                        break;
                    }
                }
                WebDownloadEvent::FileDownload {
                    file_id,
                    content_tx,
                    ..
                } => {
                    let content = contents
                        .get(&file_id)
                        .expect("FileDownload for unknown file")
                        .clone();
                    tokio::spawn(async move {
                        let (tx, rx) = mpsc::channel::<Bytes>(16);
                        if content_tx.send(FileContent::Stream(rx)).is_err() {
                            return;
                        }
                        content.stream(tx).await;
                    });
                }
            }
        }
    });

    let (v2_event_tx, _v2_event_rx) = mpsc::channel::<ServerEventV2>(16);
    let (stop_tx, stop_rx) = oneshot::channel::<()>();

    config.event_tx = web_event_tx;
    let handle = start_with_port(
        0,
        None,
        ClientInfo {
            alias: "Test Server".to_string(),
            version: "2.2".to_string(),
            device_model: Some("Rust".to_string()),
            device_type: None,
            token: "server-fingerprint".to_string(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx: v2_event_tx,
        }),
        WebConfig {
            mode: WebMode::Download(config),
            ..WebConfig::default()
        },
        stop_rx,
    )
    .await
    .expect("Failed to start server");

    ManualTestServer {
        port: handle.port(),
        prepare_rx,
        _stop_tx: stop_tx,
    }
}

#[tokio::test]
async fn test_overlapping_prepare_download_dropped_first_keeps_second_session() {
    let (config, contents, disk_path, _) = web_download_config(None);
    let mut server = start_manual_test_server(config, contents).await;

    let client1 = LsHttpClientV2::try_new_without_cert().unwrap();
    let port = server.port;
    let req1 = tokio::spawn(async move {
        client1
            .prepare_download(ProtocolType::Http, "127.0.0.1", port, None, None)
            .await
    });
    let decision1 = server.prepare_rx.recv().await.unwrap();

    // A second prepare-download from the same IP arrives while the first is still pending
    // (e.g. the user reloads the browser page before the host accepts).
    let client2 = LsHttpClientV2::try_new_without_cert().unwrap();
    let req2 = tokio::spawn(async move {
        client2
            .prepare_download(ProtocolType::Http, "127.0.0.1", port, None, None)
            .await
    });
    let decision2 = server.prepare_rx.recv().await.unwrap();

    // Dropping the first decision_tx causes the first request to return 500 and
    // drop its PendingWebSessionGuard.
    drop(decision1);
    assert_status(req1.await.unwrap(), 500);
    tokio::task::yield_now().await;

    // Accepting the second request must leave an accepted session that can download files.
    decision2.send(true).unwrap();
    let response = req2.await.unwrap().unwrap();

    let client = LsHttpClientV2::try_new_without_cert().unwrap();
    let download = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &response.session_id,
            "file-text",
        )
        .await
        .unwrap();
    assert_eq!(download.bytes().await.unwrap().as_ref(), b"hello");

    let _ = std::fs::remove_file(disk_path);
}

#[tokio::test]
async fn test_overlapping_prepare_download_rejected_first_keeps_second_session() {
    let (config, contents, disk_path, _) = web_download_config(None);
    let mut server = start_manual_test_server(config, contents).await;

    let client1 = LsHttpClientV2::try_new_without_cert().unwrap();
    let port = server.port;
    let req1 = tokio::spawn(async move {
        client1
            .prepare_download(ProtocolType::Http, "127.0.0.1", port, None, None)
            .await
    });
    let decision1 = server.prepare_rx.recv().await.unwrap();

    let client2 = LsHttpClientV2::try_new_without_cert().unwrap();
    let req2 = tokio::spawn(async move {
        client2
            .prepare_download(ProtocolType::Http, "127.0.0.1", port, None, None)
            .await
    });
    let decision2 = server.prepare_rx.recv().await.unwrap();

    // Declining the superseded first request must not clear the second request's pending session.
    decision1.send(false).unwrap();
    assert_status(req1.await.unwrap(), 403);

    decision2.send(true).unwrap();
    let response = req2.await.unwrap().unwrap();

    let client = LsHttpClientV2::try_new_without_cert().unwrap();
    let download = client
        .download(
            ProtocolType::Http,
            "127.0.0.1",
            server.port,
            &response.session_id,
            "file-text",
        )
        .await
        .unwrap();
    assert_eq!(download.bytes().await.unwrap().as_ref(), b"hello");

    let _ = std::fs::remove_file(disk_path);
}
