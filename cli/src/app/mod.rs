mod devices;
pub(crate) mod discovery;
mod headless;
mod keys;
pub(crate) mod receive;
mod sending;
mod status;
mod target;
mod web_link;

use crate::commands;
use crate::device_list::DeviceList;
use crate::picker::Picker;
use crate::slots::Slots;
use crate::storage;
use crate::ui::{Category, Ui};
use crate::{Args, Command};
use crossterm::event::{Event, KeyEvent, KeyEventKind};
use keys::{Intent, KeyDecoder};
use localsend::discovery::{
    DEFAULT_DISCOVERY_TIMEOUT, DeviceChannel, DeviceIdentity, DiscoveryConfig, DiscoveryEvent,
    DiscoveryHandle, HttpChannel,
};
use localsend::http::server::v2::ServerEventV2;
use localsend::http::server::web::{WebConfig, WebDownloadEvent};
use localsend::http::server::{ServerConfigV2, ServerHandle, start_with_port};
use localsend::model::discovery::ProtocolType;
use localsend::multicast::{DEFAULT_MULTICAST_GROUP, DEFAULT_MULTICAST_GROUP_V6, DEFAULT_PORT};
use localsend::util::interface::{InterfaceFilter, local_interface_addresses};
use receive::{Answer, PendingReceive, ReceiveSession};
use sending::{Payload, SendState};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;
use target::TargetSelector;
use tokio::sync::{mpsc, oneshot};
use tokio_util::task::TaskTracker;

/// Everything that can happen to the application.
pub enum AppEvent {
    /// A key was pressed.
    Key(KeyEvent),

    /// An event of the HTTP server (protocol v2).
    Server(ServerEventV2),

    /// An event of the "share via link" download page.
    Web(WebDownloadEvent),

    /// A device entered or updated the discovery store.
    Discovery(DiscoveryEvent),

    /// The periodic redraw of the status line and the open overlay.
    Tick,

    /// A file of the active receive session finished (or failed).
    ReceiveFileResult {
        session_id: String,
        file_id: String,
        result: Result<(), String>,
    },

    /// The first request of the send task had an outcome: the device
    /// answered (`Ok`), or it could not be reached over `channel` (`Err`
    /// with the reason).
    SendDialed {
        fingerprint: String,
        channel: DeviceChannel,
        result: Result<(), String>,
    },

    /// The send task created its upload session.
    SendSessionStarted {
        session_id: String,
        accepted_bytes: u64,
    },

    /// The send task ended.
    SendEnded { success: bool },

    /// The staged startup discovery finished.
    DiscoveryFinished,

    /// A log line produced by a background task.
    Log { category: Category, text: String },
}

pub async fn run(args: Args) -> anyhow::Result<()> {
    // The non-interactive commands do not build the interactive app: they
    // load the storage, run their task and exit.
    match &args.command {
        Some(Command::Scan { timeout, json, ip }) => {
            let storage = storage::Repository::load(&args)?;
            return commands::scan::run(
                storage,
                commands::scan::Options {
                    timeout: *timeout,
                    json: *json,
                    address: ip.clone(),
                },
            )
            .await;
        }
        Some(Command::Serve {
            auto_accept,
            confirm,
            web,
        }) => {
            let storage = storage::Repository::load(&args)?;
            return commands::serve::run(
                storage,
                commands::serve::Options {
                    pin: args.pin.clone(),
                    auto_accept: *auto_accept,
                    confirm: *confirm,
                    web: *web,
                },
            )
            .await;
        }
        Some(Command::Info { json }) => {
            let storage = storage::Repository::load(&args)?;
            return commands::info::run(&storage, *json);
        }
        // `--show` is the default: without `--set`/`--reset` the command
        // prints the file and the settings in effect.
        Some(Command::Config { set, reset, .. }) => {
            return commands::config::run(
                &args,
                commands::config::Options {
                    set: set.clone(),
                    reset: *reset,
                },
            );
        }
        Some(Command::Troubleshoot) => {
            let storage = storage::Repository::load(&args)?;
            return commands::troubleshoot::run(&storage).await;
        }
        Some(Command::Send { .. }) | None => {}
    }

    let (payload, target) = match &args.command {
        Some(Command::Send { to, text, paths }) => {
            let payload = match text {
                Some(text) => Payload::Text(sending::read_text(text)?),
                None => Payload::Files(paths.clone()),
            };
            (
                payload,
                to.as_deref().map(TargetSelector::parse).transpose()?,
            )
        }
        None => (Payload::Files(Vec::new()), None),
        // Every other command returned above.
        Some(_) => unreachable!("the non-interactive commands return before this"),
    };
    if let Payload::Files(paths) = &payload {
        for path in paths {
            anyhow::ensure!(
                path.is_file() || path.is_dir(),
                "Not a file or directory: {}",
                path.display()
            );
        }
    }
    let storage = storage::Repository::load(&args)?;
    match (target, payload) {
        (Some(target), payload) => headless::run(storage, target, payload, args.pin.clone()).await,
        (None, Payload::Files(preselected)) => {
            run_interactive(storage, preselected, args.pin.clone()).await
        }
        // clap only accepts `--text` together with `--to`.
        (None, Payload::Text(_)) => unreachable!("--text requires --to"),
    }
}

/// The network tasks shared by the interactive and the headless mode: the
/// HTTP server (TLS, like the app) and the discovery.
struct Network {
    server: Arc<ServerHandle>,
    server_stop_tx: oneshot::Sender<()>,

    /// Event sender handed to every (re)started server, so the receiver
    /// survives server restarts.
    server_tx: mpsc::Sender<ServerEventV2>,
    server_rx: mpsc::Receiver<ServerEventV2>,

    /// The core discovery: the store of confirmed devices, and the multicast
    /// side when it could be started.
    discovery: Arc<DiscoveryHandle>,
    discovery_rx: mpsc::Receiver<DiscoveryEvent>,
    discovery_stop_tx: oneshot::Sender<()>,
}

async fn start_network(
    identity: &Arc<storage::Identity>,
    pin: Option<String>,
) -> anyhow::Result<Network> {
    let (server_tx, server_rx) = mpsc::channel::<ServerEventV2>(16);
    let (server_stop_tx, server_stop_rx) = oneshot::channel::<()>();
    let server = start_with_port(
        identity.port,
        Some(identity.tls_config()),
        identity.client_info(),
        None,
        Some(ServerConfigV2 {
            pin,
            verify_checksums: true,
            event_tx: server_tx.clone(),
        }),
        WebConfig::default(),
        server_stop_rx,
    )
    .await?;

    // Discovery: multicast, plus the register requests answering other
    // devices' announcements. Multicast failure is not fatal: the store keeps
    // collecting the devices that contact this device over HTTP.
    let (discovery_tx, discovery_rx) = mpsc::channel::<DiscoveryEvent>(16);
    let (discovery_stop_tx, discovery_stop_rx) = oneshot::channel::<()>();
    let discovery = Arc::new(
        localsend::discovery::start(
            DiscoveryConfig {
                group: DEFAULT_MULTICAST_GROUP,
                group_v6: Some(DEFAULT_MULTICAST_GROUP_V6),
                port: DEFAULT_PORT,
                interface_filter: InterfaceFilter::default(),
                // HTTPS: the interactive server is encrypted except while a
                // web link is active, and the announcement cannot follow that
                // switch (the device it carries is fixed at startup).
                device: identity.multicast_device(ProtocolType::Https),
                identity: DeviceIdentity {
                    cert_pem: identity.cert_pem.clone(),
                    private_key_pem: identity.key_pem.clone(),
                },
                timeout: DEFAULT_DISCOVERY_TIMEOUT,
                event_tx: Some(discovery_tx),
            },
            discovery_stop_rx,
        )
        .await,
    );
    if let Some(err) = discovery.multicast_error() {
        eprintln!("Multicast unavailable: {err:#}");
    }

    Ok(Network {
        server: Arc::new(server),
        server_stop_tx,
        server_tx,
        server_rx,
        discovery,
        discovery_rx,
        discovery_stop_tx,
    })
}

/// Discovers in stages: announce this device (peers answer with an HTTP
/// register request), probe the known addresses, and fall back to scanning
/// the local subnets when nothing was confirmed. Ends by emitting
/// [AppEvent::DiscoveryFinished].
fn spawn_staged_discovery(
    discovery: Arc<DiscoveryHandle>,
    events_tx: mpsc::Sender<AppEvent>,
    known_channels: Vec<HttpChannel>,
    port: u16,
) {
    let interface_ips = local_interface_addresses(&InterfaceFilter::default()).unwrap_or_default();
    tokio::spawn(async move {
        let result = discovery
            .discover_staged(
                known_channels,
                interface_ips,
                port,
                ProtocolType::Https,
                Duration::from_secs(1),
            )
            .await;
        if let Err(err) = result {
            let _ = events_tx
                .send(AppEvent::Log {
                    category: Category::Discovery,
                    text: format!("Discovery failed: {err}"),
                })
                .await;
        }
        let _ = events_tx.send(AppEvent::DiscoveryFinished).await;
    });
}

/// Stops the server and the discovery, waiting briefly so the ports are
/// released cleanly.
async fn stop_network(
    server: &ServerHandle,
    server_stop_tx: Option<oneshot::Sender<()>>,
    discovery: &DiscoveryHandle,
    discovery_stop_tx: oneshot::Sender<()>,
) {
    if let Some(stop_tx) = server_stop_tx {
        let _ = stop_tx.send(());
    }
    let _ = discovery_stop_tx.send(());
    let _ = tokio::time::timeout(Duration::from_secs(1), server.wait_stopped()).await;
    let _ = tokio::time::timeout(Duration::from_secs(1), discovery.wait_stopped()).await;
}

/// The modal overlay owning the alternate screen. At most one is open at a
/// time, and while it is, it consumes every key.
enum Overlay {
    None,
    Picker(Box<Picker>),
    DeviceList(DeviceList),
}

struct App {
    ui: Ui,
    server: Arc<ServerHandle>,

    /// Stops the running server. Consumed on shutdown and whenever the server
    /// is restarted for the web share toggle.
    server_stop_tx: Option<oneshot::Sender<()>>,

    /// Event senders handed to every (re)started server, so the receivers in
    /// [run_interactive]'s select loop survive server restarts.
    server_tx: mpsc::Sender<ServerEventV2>,
    web_tx: mpsc::Sender<WebDownloadEvent>,

    /// The active web link mode ("share via link" / "receive via link");
    /// `Some` while the server runs in plain-HTTP mode for browsers.
    web: Option<web_link::WebMode>,

    /// Decodes key presses into [Intent]s, tracking the W+S / W+R chords.
    keys: KeyDecoder,

    /// The core discovery: the store of confirmed devices, and the multicast
    /// side when it could be started.
    discovery: Arc<DiscoveryHandle>,

    /// The hotkeys (1-9) of the devices in the discovery store.
    slots: Slots,

    /// The devices that were logged as announcing themselves but out of
    /// reach.
    unreachable: discovery::UnreachableNotices,

    /// Config, identity and paired devices, see [`storage::Repository`].
    storage: storage::Repository,

    pending: Option<PendingReceive>,
    receive: Option<ReceiveSession>,

    /// The uploads being received, including those of a cancelled session that
    /// still have to remove their incomplete file.
    uploads: TaskTracker,

    send: Option<SendState>,
    overlay: Overlay,

    /// Paths given to the `send` command without `--to`: sending uses these
    /// instead of the picker, and the one transfer is the whole program.
    preselected: Vec<PathBuf>,

    /// Returned after network tasks have shut down when a `send` command
    /// could not complete.
    exit_error: Option<anyhow::Error>,

    /// PIN of the receiver a transfer is sent to (`--pin`).
    pin: Option<String>,

    events_tx: mpsc::Sender<AppEvent>,
}

/// The interactive mode: the append-only event log with hotkeys, and the
/// overlays opened from them.
async fn run_interactive(
    storage: storage::Repository,
    preselected: Vec<PathBuf>,
    pin: Option<String>,
) -> anyhow::Result<()> {
    let identity = storage.identity.clone();
    let (events_tx, mut events_rx) = mpsc::channel::<AppEvent>(64);
    let (web_tx, mut web_rx) = mpsc::channel::<WebDownloadEvent>(16);
    let Network {
        server,
        server_stop_tx,
        server_tx,
        mut server_rx,
        discovery,
        mut discovery_rx,
        discovery_stop_tx,
    } = start_network(&identity, pin.clone()).await?;
    spawn_staged_discovery(
        discovery.clone(),
        events_tx.clone(),
        storage.paired.known_http_channels(),
        identity.port,
    );

    crossterm::terminal::enable_raw_mode()?;

    // Keyboard reader. The blocking thread ends with the process.
    std::thread::spawn({
        let events_tx = events_tx.clone();
        move || {
            loop {
                match crossterm::event::read() {
                    Ok(Event::Key(key)) if key.kind == KeyEventKind::Press => {
                        if events_tx.blocking_send(AppEvent::Key(key)).is_err() {
                            return;
                        }
                    }
                    Ok(_) => {}
                    Err(_) => return,
                }
            }
        }
    });

    let mut app = App {
        ui: Ui::new(),
        server,
        server_stop_tx: Some(server_stop_tx),
        server_tx,
        web_tx,
        web: None,
        keys: KeyDecoder::new(),
        discovery: discovery.clone(),
        slots: Slots::new(),
        unreachable: discovery::UnreachableNotices::new(),
        storage,
        pending: None,
        receive: None,
        uploads: TaskTracker::new(),
        send: None,
        overlay: Overlay::None,
        preselected,
        exit_error: None,
        pin,
        events_tx: events_tx.clone(),
    };

    match app.preselected.is_empty() {
        true => app
            .ui
            .log_plain(&crate::banner::render(&app.storage, &app.server)),
        false => app.open_device_list(),
    }

    let mut tick = tokio::time::interval(Duration::from_millis(250));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

    let mut quit = false;
    while !quit {
        let event = tokio::select! {
            Some(event) = events_rx.recv() => event,
            Some(event) = server_rx.recv() => AppEvent::Server(event),
            Some(event) = web_rx.recv() => AppEvent::Web(event),
            Some(event) = discovery_rx.recv() => AppEvent::Discovery(event),
            _ = tick.tick() => AppEvent::Tick,
        };
        quit = app.dispatch(event).await;
    }

    // Shutdown: leave a possibly open overlay, restore the terminal, stop the
    // network tasks.
    app.close_overlay();
    app.ui.set_status(None);
    let _ = crossterm::terminal::disable_raw_mode();
    stop_network(
        &app.server,
        app.server_stop_tx.take(),
        &discovery,
        discovery_stop_tx,
    )
    .await;
    app.uploads.close();
    let _ = tokio::time::timeout(Duration::from_secs(1), app.uploads.wait()).await;
    match app.exit_error.take() {
        Some(error) => Err(error),
        None => Ok(()),
    }
}

impl App {
    /// Handles an event; returns `true` when the application should quit.
    async fn dispatch(&mut self, event: AppEvent) -> bool {
        match event {
            AppEvent::Key(key) => return self.handle_key(key).await,
            AppEvent::Server(event) => self.handle_server_event(event),
            AppEvent::Web(event) => self.handle_web_event(event),
            AppEvent::Discovery(event) => self.handle_discovery(event),
            AppEvent::Tick => self.tick(),
            AppEvent::ReceiveFileResult {
                session_id,
                file_id,
                result,
            } => self.receive_file_result(session_id, file_id, result),
            AppEvent::SendDialed {
                fingerprint,
                channel,
                result,
            } => {
                // Comes back as a discovery event, like every observation.
                self.discovery
                    .report_outbound(&fingerprint, channel, result);
                // Saved right away: in `send` mode, `SendEnded` may quit
                // before that discovery event is handled.
                discovery::refresh_paired_channels(
                    &mut self.ui,
                    &mut self.storage.paired,
                    &self.discovery,
                    &fingerprint,
                );
            }
            AppEvent::SendSessionStarted {
                session_id,
                accepted_bytes,
            } => {
                if let Some(send) = &mut self.send {
                    send.session_id = Some(session_id);
                    send.total_bytes = accepted_bytes;
                }
            }
            AppEvent::SendEnded { success } => {
                self.send = None;
                self.render_status();
                if !success && !self.preselected.is_empty() {
                    self.exit_error = Some(anyhow::anyhow!("Transfer failed"));
                }
                // In `send` mode the transfer is the whole program.
                return !self.preselected.is_empty();
            }
            // Only the headless mode acts on the end of the startup discovery.
            AppEvent::DiscoveryFinished => {}
            AppEvent::Log { category, text } => self.ui.log(category, &text),
        }
        false
    }

    async fn handle_key(&mut self, key: KeyEvent) -> bool {
        let overlay_open = !matches!(self.overlay, Overlay::None);
        match self.keys.decode(key, overlay_open) {
            Some(intent) => self.handle_intent(intent).await,
            None => false,
        }
    }

    /// Acts on a decoded intent; returns `true` when the application should
    /// quit.
    async fn handle_intent(&mut self, intent: Intent) -> bool {
        match intent {
            Intent::Cancel => return self.handle_ctrl_c(),
            Intent::Overlay(key) => {
                return match &self.overlay {
                    Overlay::Picker(_) => {
                        self.handle_picker_key(key).await;
                        false
                    }
                    Overlay::DeviceList(_) => self.handle_device_list_key(key),
                    Overlay::None => false,
                };
            }
            Intent::ToggleWebShare => self.toggle_web_share().await,
            Intent::ToggleWebReceive => self.toggle_web_receive().await,
            Intent::Answer(answer) => self.answer_pending(answer),
            Intent::OpenDeviceList => self.open_device_list(),
            Intent::PickDevice(slot) => self.start_picking(slot),
        }
        false
    }

    /// Cancels the current activity: the open overlay, the pending request and
    /// the active transfers. Returns `true` (quit) only when there was
    /// nothing to cancel.
    fn handle_ctrl_c(&mut self) -> bool {
        match &self.overlay {
            Overlay::Picker(_) => {
                self.close_overlay();
                return false;
            }
            Overlay::DeviceList(_) => {
                self.close_overlay();
                // In `send` mode the device list is the whole program.
                return !self.preselected.is_empty();
            }
            Overlay::None => {}
        }
        let mut cancelled = false;
        if self.pending.is_some() {
            self.answer_pending(Answer::Decline);
            cancelled = true;
        }
        if let Some(send) = &self.send {
            // The send task notices the token, notifies the receiver and
            // reports back via [AppEvent::SendEnded].
            send.cancel.token.cancel();
            cancelled = true;
        }
        if self.receive.is_some() {
            self.cancel_receive();
            cancelled = true;
        }
        !cancelled
    }

    /// Closes the open overlay (if any) and resumes the terminal output that
    /// was suspended while the overlay owned the alternate screen.
    fn close_overlay(&mut self) {
        match std::mem::replace(&mut self.overlay, Overlay::None) {
            Overlay::None => return,
            Overlay::Picker(picker) => picker.close(),
            Overlay::DeviceList(list) => list.close(),
        }
        self.ui.resume();
    }
}
