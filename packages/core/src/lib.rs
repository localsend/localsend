#[cfg(feature = "crypto")]
pub mod crypto;
#[cfg(feature = "discovery")]
pub mod discovery;
#[cfg(feature = "http")]
pub mod http;
pub mod model;
#[cfg(feature = "multicast")]
pub mod multicast;
pub mod util;
pub mod webrtc;

#[cfg(feature = "http")]
pub use reqwest;
pub use serde_json;

/// The rustls crypto provider for the TLS connections LocalSend makes and accepts.
///
/// It is aws-lc-rs with rustls' `prefer-post-quantum` ordering: the hybrid
/// post-quantum key exchange `X25519MLKEM768` is offered first, and classical
/// `X25519` (then P-256 and P-384) remains available for peers that do not
/// support it, so older LocalSend versions keep connecting.
///
/// Configs are built with this provider explicitly instead of relying on the
/// process-wide default, which another dependency may have installed with a
/// different provider (e.g. `ring`, which is also compiled in through WebRTC).
#[cfg(any(feature = "http", feature = "webrtc-signaling"))]
pub fn tls_crypto_provider() -> std::sync::Arc<rustls::crypto::CryptoProvider> {
    static PROVIDER: std::sync::OnceLock<std::sync::Arc<rustls::crypto::CryptoProvider>> =
        std::sync::OnceLock::new();
    PROVIDER
        .get_or_init(|| std::sync::Arc::new(rustls::crypto::aws_lc_rs::default_provider()))
        .clone()
}

/// Installs [`tls_crypto_provider`] as the process-wide default, unless one is
/// already installed.
///
/// Needed where a library builds the rustls config itself and picks up the
/// default: reqwest's `use_rustls_tls()` and tokio-tungstenite's
/// `connect_async`. With both `ring` and `aws-lc-rs` compiled in, rustls cannot
/// choose a default on its own. Selects the same provider whether HTTPS or
/// secure WebSocket signaling starts first.
#[cfg(any(feature = "http", feature = "webrtc-signaling"))]
fn install_tls_provider() {
    if rustls::crypto::CryptoProvider::get_default().is_none() {
        let _ =
            rustls::crypto::CryptoProvider::install_default(tls_crypto_provider().as_ref().clone());
    }
}
