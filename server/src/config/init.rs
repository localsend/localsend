use crate::config::scheduler;
use crate::config::state::AppState;
use crate::util::proxy::TrustedProxies;
use tracing::Level;

pub async fn init() -> AppState {
    // Set up tracing / logging
    tracing_subscriber::fmt().with_max_level(Level::INFO).init();

    tracing::info!("Starting LocalSend WebRTC signaling server...");

    // Initialize the AppState
    let trusted_proxies = TrustedProxies::from_env().unwrap_or_else(|e| panic!("{e}"));
    if trusted_proxies.len() == 0 {
        tracing::info!("TRUSTED_PROXIES is empty: X-Forwarded-For is ignored");
    } else {
        tracing::info!(
            "Trusting X-Forwarded-For from {} proxy address(es) / range(s)",
            trusted_proxies.len()
        );
    }

    let app_state = AppState::new(trusted_proxies);

    // Setup scheduler
    scheduler::configure_scheduling(app_state.request_count_map.clone())
        .await
        .expect("Error configuring scheduler");

    app_state
}
