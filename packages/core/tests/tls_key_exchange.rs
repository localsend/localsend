#![cfg(feature = "http")]

//! The TLS key exchange between LocalSend peers (#3826).
//!
//! Current peers agree on the hybrid post-quantum group `X25519MLKEM768`, so a
//! recorded session cannot be decrypted later with a quantum computer. A peer
//! that only offers classical groups (e.g. an older LocalSend version) must
//! still connect, using `X25519`.

use localsend::crypto::cert::fingerprint_from_cert_der;
use localsend::http::server::v2::ServerEventV2;
use localsend::http::server::web::WebConfig;
use localsend::http::server::{start_with_port, ServerConfigV2, TlsConfig};
use localsend::http::state::ClientInfo;
use rustls::client::danger::{HandshakeSignatureValid, ServerCertVerified, ServerCertVerifier};
use rustls::crypto::CryptoProvider;
use rustls::pki_types::pem::PemObject;
use rustls::pki_types::{CertificateDer, PrivateKeyDer, ServerName, UnixTime};
use rustls::{DigitallySignedStruct, NamedGroup, ProtocolVersion, SignatureScheme};
use std::sync::Arc;
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpStream;
use tokio::sync::{mpsc, oneshot};

/// A generated self-signed certificate, as LocalSend peers use them.
struct Identity {
    cert: String,
    private_key: String,
    /// Uppercase-hex SHA-256 of the certificate in DER format.
    fingerprint: String,
}

fn generate_identity() -> Identity {
    let cert = localsend::crypto::cert::generate_self_signed().unwrap();

    Identity {
        cert: cert.certificate_pem,
        private_key: cert.private_key_pem,
        fingerprint: cert.fingerprint,
    }
}

struct TestServer {
    port: u16,
    _event_rx: mpsc::Receiver<ServerEventV2>,
    _stop_tx: oneshot::Sender<()>,
}

/// Starts a LocalSend server over TLS (client certificate mandatory).
async fn start_tls_server(identity: &Identity) -> TestServer {
    let _ = tracing_subscriber::fmt().with_test_writer().try_init();
    let (event_tx, event_rx) = mpsc::channel::<ServerEventV2>(16);
    let (stop_tx, stop_rx) = oneshot::channel::<()>();

    // Port 0 lets the OS pick a free port, avoiding collisions between tests.
    let handle = start_with_port(
        0,
        Some(TlsConfig {
            cert: identity.cert.clone(),
            private_key: identity.private_key.clone(),
        }),
        ClientInfo {
            alias: "Test Server".to_string(),
            version: "2.2".to_string(),
            device_model: Some("Rust".to_string()),
            device_type: None,
            token: identity.fingerprint.clone(),
        },
        None,
        Some(ServerConfigV2 {
            pin: None,
            verify_checksums: true,
            event_tx,
        }),
        WebConfig::default(),
        stop_rx,
    )
    .await
    .expect("Failed to start server");

    TestServer {
        port: handle.port(),
        _event_rx: event_rx,
        _stop_tx: stop_tx,
    }
}

/// Accepts exactly the server certificate with the given fingerprint, like
/// the pinning of the LocalSend client.
#[derive(Debug)]
struct PinnedFingerprint {
    fingerprint: String,
    provider: Arc<CryptoProvider>,
}

impl ServerCertVerifier for PinnedFingerprint {
    fn verify_server_cert(
        &self,
        end_entity: &CertificateDer<'_>,
        _: &[CertificateDer<'_>],
        _: &ServerName<'_>,
        _: &[u8],
        _: UnixTime,
    ) -> Result<ServerCertVerified, rustls::Error> {
        if fingerprint_from_cert_der(end_entity.as_ref()) == self.fingerprint {
            Ok(ServerCertVerified::assertion())
        } else {
            Err(rustls::Error::InvalidCertificate(
                rustls::CertificateError::ApplicationVerificationFailure,
            ))
        }
    }

    fn verify_tls12_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls12_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn verify_tls13_signature(
        &self,
        message: &[u8],
        cert: &CertificateDer<'_>,
        dss: &DigitallySignedStruct,
    ) -> Result<HandshakeSignatureValid, rustls::Error> {
        rustls::crypto::verify_tls13_signature(
            message,
            cert,
            dss,
            &self.provider.signature_verification_algorithms,
        )
    }

    fn supported_verify_schemes(&self) -> Vec<SignatureScheme> {
        self.provider
            .signature_verification_algorithms
            .supported_schemes()
    }
}

/// What a client observed after connecting to the server.
struct Connection {
    key_exchange_group: Option<NamedGroup>,
    protocol_version: Option<ProtocolVersion>,
    /// First line of the HTTP response to `GET /api/localsend/v2/info`.
    status_line: String,
}

/// Connects with mTLS using `provider`, then sends one request to prove the
/// connection carries application data.
async fn connect(
    port: u16,
    server: &Identity,
    client: &Identity,
    provider: Arc<CryptoProvider>,
) -> Connection {
    let certs = vec![CertificateDer::from_pem_slice(client.cert.as_bytes()).unwrap()];
    let key = PrivateKeyDer::from_pem_slice(client.private_key.as_bytes()).unwrap();

    let config = rustls::ClientConfig::builder_with_provider(provider.clone())
        .with_safe_default_protocol_versions()
        .unwrap()
        .dangerous()
        .with_custom_certificate_verifier(Arc::new(PinnedFingerprint {
            fingerprint: server.fingerprint.clone(),
            provider,
        }))
        .with_client_auth_cert(certs, key)
        .unwrap();

    let connector = tokio_rustls::TlsConnector::from(Arc::new(config));
    let tcp = TcpStream::connect(("127.0.0.1", port)).await.unwrap();
    let server_name = ServerName::try_from("127.0.0.1".to_string()).unwrap();
    let mut tls =
        tokio::time::timeout(Duration::from_secs(10), connector.connect(server_name, tcp))
            .await
            .expect("TLS handshake timed out")
            .expect("TLS handshake should succeed");

    let (_, session) = tls.get_ref();
    let key_exchange_group = session.negotiated_key_exchange_group().map(|g| g.name());
    let protocol_version = session.protocol_version();

    tls.write_all(
        b"GET /api/localsend/v2/info HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n",
    )
    .await
    .unwrap();

    let mut response = Vec::new();
    tokio::time::timeout(Duration::from_secs(10), async {
        let mut buf = [0u8; 1024];
        while !response.windows(2).any(|w| w == b"\r\n") {
            let n = tls.read(&mut buf).await.expect("reading the response");
            if n == 0 {
                break;
            }
            response.extend_from_slice(&buf[..n]);
        }
    })
    .await
    .expect("no HTTP response in time");

    let status_line = String::from_utf8_lossy(&response)
        .lines()
        .next()
        .unwrap_or_default()
        .to_string();

    Connection {
        key_exchange_group,
        protocol_version,
        status_line,
    }
}

/// Two current LocalSend peers negotiate the hybrid post-quantum group.
#[tokio::test]
async fn test_current_peers_negotiate_hybrid_post_quantum_key_exchange() {
    let provider = localsend::tls_crypto_provider();
    let offered: Vec<NamedGroup> = provider.kx_groups.iter().map(|g| g.name()).collect();
    assert_eq!(
        offered.first(),
        Some(&NamedGroup::X25519MLKEM768),
        "the hybrid group must be offered first, offered: {offered:?}"
    );
    assert!(
        offered.contains(&NamedGroup::X25519),
        "classical X25519 must stay available as a fallback, offered: {offered:?}"
    );

    let server_identity = generate_identity();
    let client_identity = generate_identity();
    let server = start_tls_server(&server_identity).await;

    let connection = connect(server.port, &server_identity, &client_identity, provider).await;

    assert_eq!(
        connection.key_exchange_group,
        Some(NamedGroup::X25519MLKEM768)
    );
    assert_eq!(connection.protocol_version, Some(ProtocolVersion::TLSv1_3));
    assert!(
        connection.status_line.starts_with("HTTP/1.1 200"),
        "unexpected response: {:?}",
        connection.status_line
    );
}

/// A peer that only offers classical X25519 (like LocalSend versions before
/// #3826) still connects to a current peer and falls back to X25519.
#[tokio::test]
async fn test_classical_only_client_falls_back_to_x25519() {
    let mut classical = rustls::crypto::aws_lc_rs::default_provider();
    classical.kx_groups = vec![rustls::crypto::aws_lc_rs::kx_group::X25519];

    let server_identity = generate_identity();
    let client_identity = generate_identity();
    let server = start_tls_server(&server_identity).await;

    let connection = connect(
        server.port,
        &server_identity,
        &client_identity,
        Arc::new(classical),
    )
    .await;

    assert_eq!(connection.key_exchange_group, Some(NamedGroup::X25519));
    assert_eq!(connection.protocol_version, Some(ProtocolVersion::TLSv1_3));
    assert!(
        connection.status_line.starts_with("HTTP/1.1 200"),
        "unexpected response: {:?}",
        connection.status_line
    );
}
