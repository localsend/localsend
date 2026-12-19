import 'dart:async';
import 'dart:io';

import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/state/server/server_state.dart';
import 'package:localsend_app/model/state/server/web_share_state.dart';
import 'package:localsend_app/provider/network/server/controller/receive_controller.dart';
import 'package:localsend_app/provider/network/server/controller/send_controller.dart';
import 'package:localsend_app/provider/network/server/server_utils.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/alias_generator.dart';
import 'package:localsend_app/util/native/web_pages_loader.dart';
import 'package:localsend_isolates/constants.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/rust/api/server.dart' show WebI18n, WebMode, WebParams;
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('Server');

/// This provider runs the server and provides the current server state.
/// It is a singleton provider, so only one server can be running at a time.
/// The server state is null if the server is not running.
/// The server can receive files (since v1) and send files (since v2).
///
/// The HTTP server itself runs in Rust (inside the server isolate); this
/// provider starts it, listens to its events and holds the resulting state.
final serverProvider = NotifierProvider<ServerService, ServerState?>(
  (ref) {
    return ServerService();
  },
  onChanged: (_, next, ref) {
    final settings = ref.read(settingsProvider);
    final syncState = ref.read(parentIsolateProvider).syncState;
    final syncStatePrev = (syncState.alias, syncState.port, syncState.protocol, syncState.serverRunning, syncState.download);
    final syncStateNext = (
      next?.alias ?? settings.alias,
      next?.port ?? settings.port,
      (next?.https ?? settings.https) ? ProtocolType.https : ProtocolType.http,
      next != null,
      next?.webDownloadState != null,
    );

    if (syncStatePrev == syncStateNext) {
      return;
    }

    ref
        .redux(parentIsolateProvider)
        .dispatch(
          IsolateSyncServerStateAction(
            alias: syncStateNext.$1,
            port: syncStateNext.$2,
            protocol: syncStateNext.$3,
            serverRunning: syncStateNext.$4,
            download: syncStateNext.$5,
          ),
        );
  },
);

/// Holds the last error when starting the HTTP server failed, or null when running or stopped intentionally.
final serverStartErrorProvider = StateProvider<String?>((ref) => null, debugLabel: 'serverStartErrorProvider');

class ServerService extends Notifier<ServerState?> {
  late final _serverUtils = ServerUtils(
    refFunc: () => ref,
    getState: () => state!,
    getStateOrNull: () => state,
    setState: (builder) => state = builder(state),
  );

  late final _receiveController = ReceiveController(_serverUtils);
  late final _sendController = SendController(_serverUtils);

  StreamSubscription<HttpServerEvent>? _subscription;
  Future<void> _lifecycleQueue = Future<void>.value();
  int _serverGeneration = 0;
  (String, int, ProtocolType)? _announcedEndpoint;
  bool _hadWebShare = false;
  final Duration _startTimeout;

  ServerService({Duration startTimeout = const Duration(seconds: 10)}) : _startTimeout = startTimeout;

  /// Serializes server lifecycle operations so concurrent starts, stops, and restarts cannot interleave.
  Future<T> _runExclusive<T>(Future<T> Function() action) async {
    final previous = _lifecycleQueue;
    final completer = Completer<void>();
    _lifecycleQueue = completer.future;

    await previous;
    try {
      return await action();
    } finally {
      completer.complete();
    }
  }

  @override
  ServerState? init() {
    return null;
  }

  /// The default (equality) strategy runs the dart_mappable deep equality which
  /// walks the whole files map on every change, making state updates O(n) per received file.
  @override
  bool updateShouldNotify(ServerState? prev, ServerState? next) => !identical(prev, next);

  /// The debug observer stringifies the state on every change,
  /// so large file maps must be summarized to keep transfers responsive in debug mode.
  @override
  String describeState(ServerState? state) {
    final session = state?.session;
    if (session == null || session.files.length <= 10) {
      return state.toString();
    }
    return state!.copyWith(session: session.copyWith(files: {})).toString().replaceFirst('files: {}', 'files: <${session.files.length} files>');
  }

  /// Starts the server from user settings.
  Future<ServerState?> startServerFromSettings() {
    final settings = ref.read(settingsProvider);
    return startServer(
      alias: settings.alias,
      port: settings.port,
      https: settings.https,
    );
  }

  /// Starts the server.
  /// Passing a [web] share additionally serves the download page
  /// ([WebShareDownload], so web browsers can download the offered files)
  /// or the upload page ([WebShareUpload], so web browsers can upload files).
  Future<ServerState?> startServer({
    required String alias,
    required int port,
    required bool https,
    WebShareState? web,
  }) {
    return _runExclusive(
      () => _startServerInternal(
        alias: alias,
        port: port,
        https: https,
        web: web,
      ),
    );
  }

  Future<ServerState?> _startServerInternal({
    required String alias,
    required int port,
    required bool https,
    WebShareState? web,
  }) async {
    if (state != null) {
      _logger.info('Server already running.');
      return null;
    }

    alias = alias.trim();
    if (alias.isEmpty) {
      alias = generateRandomAlias();
    }

    if (port < 0 || port > 65535) {
      port = defaultPort;
    }

    _logger.info('Starting server...');

    final prevSyncState = ref.read(parentIsolateProvider).syncState;
    _announcedEndpoint ??= (prevSyncState.alias, prevSyncState.port, prevSyncState.protocol);
    final nextEndpoint = (alias, port, https ? ProtocolType.https : ProtocolType.http);

    // The server isolate derives its configuration from the sync state,
    // so it must be published before the start task.
    _syncServerState(alias: alias, port: port, https: https, serverRunning: true, download: web is WebShareDownload);

    final generation = ++_serverGeneration;
    StreamSubscription<HttpServerEvent>? subscription;
    try {
      final settings = ref.read(settingsProvider);
      // Custom pages provided by the user next to the executable, if any.
      // A custom error-403.html replaces the built-in 403 page even while no web
      // share is active; client certificates stay mandatory in that mode.
      final customWebPages = await loadCustomWebPages();
      final events = ref
          .redux(parentIsolateProvider)
          .dispatchTakeResult(
            IsolateHttpServerStartAction(
              pin: switch (web) {
                WebShareUpload(:final pin) => pin,
                _ => settings.receivePin,
              },
              verifyChecksums: settings.verifyChecksums,
              web: WebParams(
                mode: switch (web) {
                  WebShareDownload(:final state, :final pin) => WebMode.download(
                    files: {
                      for (final entry in state.files.entries) entry.key: entry.value.file.toRust(),
                    },
                    pin: pin,
                  ),
                  WebShareUpload() => const WebMode.upload(),
                  null => const WebMode.disabled(),
                },
                i18N: WebI18n(
                  waiting: t.web.waiting,
                  enterPin: t.web.enterPin,
                  invalidPin: t.web.invalidPin,
                  tooManyAttempts: t.web.tooManyAttempts,
                  rejected: t.web.rejected,
                  uploadRejected: t.sendPage.rejected,
                  busy: t.sendPage.busy,
                  files: t.web.files,
                  fileName: t.web.fileName,
                  size: t.web.size,
                  dropHint: t.sendTab.placeItems,
                ),
                pages: customWebPages,
              ),
              showToken: settings.showToken,
            ),
          );

      final started = Completer<void>();
      subscription = events.listen(
        (event) {
          if (event is HttpServerStartedEvent) {
            if (!started.isCompleted) {
              started.complete();
            }
            return;
          }
          _handleEvent(event, generation);
        },
        onError: (Object error) {
          if (!started.isCompleted) {
            started.completeError(error);
          } else {
            _logger.severe('HTTP server error: $error');
          }
        },
        onDone: () {
          if (!started.isCompleted) {
            started.completeError(StateError('Server isolate closed before starting'));
          }
        },
      );

      await started.future.timeout(_startTimeout);
    } catch (e) {
      await subscription?.cancel();
      if (e is TimeoutException) {
        try {
          await ref.redux(parentIsolateProvider).dispatchAsync(IsolateHttpServerStopAction()).timeout(const Duration(seconds: 2));
        } catch (stopError) {
          _logger.warning('Failed to stop server after start timeout', stopError);
        }
      }
      _syncServerState(alias: alias, port: port, https: https, serverRunning: false, download: false);
      ref.notifier(serverStartErrorProvider).setState((_) => e.toString());
      _logger.warning('Failed to start server', e);
      rethrow;
    }

    _subscription = subscription;

    final newServerState = ServerState(
      alias: alias,
      port: port,
      https: https,
      session: null,
      web: web,
    );

    ref.notifier(serverStartErrorProvider).setState((_) => null);
    state = newServerState;
    if (web != null) {
      // Web Share can temporarily run over HTTP for browser links and must not
      // re-advertise an unencrypted endpoint via LAN discovery.
      _hadWebShare = true;
    } else {
      final returningFromWebShare = _hadWebShare;
      _hadWebShare = false;
      if (returningFromWebShare || _announcedEndpoint != nextEndpoint) {
        _announcedEndpoint = nextEndpoint;
        ref.redux(parentIsolateProvider).dispatch(IsolateDiscoveryRestartAction());
      }
    }
    _logger.info('Server started. (Port: $port, ${https ? 'HTTPS' : 'HTTP'} only)');
    return newServerState;
  }

  Future<void> stopServer() {
    return _runExclusive(_stopServerInternal);
  }

  Future<void> _stopServerInternal() async {
    _logger.info('Stopping server...');
    await _subscription?.cancel();
    _subscription = null;
    await ref.redux(parentIsolateProvider).dispatchAsync(IsolateHttpServerStopAction());
    ref.notifier(serverStartErrorProvider).setState((_) => null);
    state = null;
    _logger.info('Server stopped.');
  }

  Future<ServerState?> restartServerFromSettings() {
    return _runExclusive(() async {
      await _stopServerInternal();
      final settings = ref.read(settingsProvider);
      return _startServerInternal(
        alias: settings.alias,
        port: settings.port,
        https: settings.https,
      );
    });
  }

  Future<ServerState?> restartServer({
    required String alias,
    required int port,
    required bool https,
    WebShareState? web,
  }) {
    return _runExclusive(() async {
      await _stopServerInternal();
      return _startServerInternal(alias: alias, port: port, https: https, web: web);
    });
  }

  Future<void> acceptFileRequest(Map<String, String> fileNameMap) async {
    await _receiveController.acceptFileRequest(fileNameMap);
  }

  void declineFileRequest() {
    _receiveController.declineFileRequest();
  }

  /// Updates the destination directory for the current session.
  void setSessionDestinationDir(String destinationDirectory) {
    _receiveController.setSessionDestinationDir(destinationDirectory);
  }

  /// Updates the save to gallery setting for the current session.
  void setSessionSaveToGallery(bool saveToGallery) {
    _receiveController.setSessionSaveToGallery(saveToGallery);
  }

  /// In addition to [closeSession], this method also cancels incoming requests.
  void cancelSession() {
    _receiveController.cancelSession();
  }

  /// Clears the session.
  void closeSession() {
    _receiveController.closeSession();
  }

  /// Restarts the server with web download (the download API) enabled for [files].
  /// The auto accept setting of a previous web download state is kept.
  Future<void> restartServerWithWebDownload({
    required String alias,
    required int port,
    required bool https,
    required List<CrossFile> files,
    String? pin,
  }) async {
    final webDownloadState = await _sendController.buildWebDownloadState(files: files);
    await restartServer(
      alias: alias,
      port: port,
      https: https,
      web: WebShareDownload(state: webDownloadState, pin: pin),
    );
  }

  /// Updates the pin of the active web share mode (download or upload page).
  /// The pin is enforced by the Rust server, so the server is restarted.
  Future<void> setWebPin(String? pin) async {
    final current = state;
    final web = current?.web;
    if (current == null || web == null || web.pin == pin) {
      return;
    }

    await restartServer(
      alias: current.alias,
      port: current.port,
      https: current.https,
      web: switch (web) {
        // Sessions do not survive a server restart.
        WebShareDownload(:final state) => WebShareDownload(
          state: state.copyWith(sessions: {}),
          pin: pin,
        ),
        WebShareUpload() => WebShareUpload(pin: pin),
      },
    );
  }

  /// Updates the auto accept setting for web download.
  void setWebDownloadAutoAccept(bool autoAccept) {
    state = state?.updateWebDownloadState((webDownload) => webDownload.copyWith(autoAccept: autoAccept));
  }

  /// Accepts the web download request.
  void acceptWebDownloadRequest(String sessionId) {
    _sendController.acceptRequest(sessionId);
  }

  /// Declines the web download request.
  void declineWebDownloadRequest(String sessionId) {
    _sendController.declineRequest(sessionId);
  }

  void _handleEvent(HttpServerEvent event, int serverGeneration) {
    switch (event) {
      case HttpServerStartedEvent():
        break;
      case HttpServerRegisterEvent():
        // ignore: discarded_futures
        _receiveController.onRegister(event);
      case HttpServerPrepareUploadEvent():
        // ignore: discarded_futures
        _receiveController.onPrepareUpload(event);
      case HttpServerFileUploadEvent():
        _receiveController.onFileUpload(event);
      case HttpServerFileUploadProgressEvent():
        _receiveController.onFileUploadProgress(event);
      case HttpServerFileUploadResultEvent():
        // ignore: discarded_futures
        _receiveController.onFileUploadResult(event);
      case HttpServerSessionEndEvent():
        _receiveController.onSessionEnd(event);
      case HttpServerPrepareUploadAbortedEvent():
        _receiveController.onPrepareUploadAborted(event);
      case HttpServerCancelReceivedEvent():
        _receiveController.onCancelReceived(event);
      case HttpServerShowEvent():
        _receiveController.onShow(event);
      case HttpServerWebPrepareDownloadEvent():
        _sendController.onPrepareDownload(event);
      case HttpServerWebFileDownloadEvent():
        // ignore: discarded_futures
        _sendController.onFileDownload(event);
      case HttpServerListenerFailedEvent():
        // ignore: discarded_futures
        _restartAfterListenerFailure(event.error, serverGeneration);
    }
  }

  /// Restarts the server after its listening socket failed permanently,
  /// e.g. because iOS reclaimed it while the app was suspended.
  /// The Rust server has already stopped itself at this point.
  Future<void> _restartAfterListenerFailure(String error, int failedGeneration) async {
    _logger.warning('The server listener failed: $error. Restarting server.');
    await _restartDeadServer(failedGeneration);
  }

  bool _probeInFlight = false;

  /// Restarts the server when it no longer accepts a loopback probe connection, e.g. because iOS invalidated the socket while the app was suspended.
  Future<void> ensureRunning() async {
    final current = state;
    if (current == null || _probeInFlight) {
      return;
    }

    final probedGeneration = _serverGeneration;
    _probeInFlight = true;
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        current.port,
        timeout: const Duration(seconds: 1),
      );
      socket.destroy();
    } catch (e) {
      _logger.warning('The server did not accept a probe connection: $e. Restarting server.');
      await _restartDeadServer(probedGeneration);
    } finally {
      _probeInFlight = false;
    }
  }

  /// Restarts the server with its current configuration after its listening socket died.
  /// Skips recovery if the failed server instance has already been stopped or replaced.
  Future<void> _restartDeadServer(int failedGeneration) async {
    try {
      await _runExclusive(() async {
        final current = state;
        if (current == null || _serverGeneration != failedGeneration) {
          return;
        }
        await _stopServerInternal();
        await _startServerInternal(
          alias: current.alias,
          port: current.port,
          https: current.https,
          web: switch (current.web) {
            // Sessions do not survive a server restart.
            WebShareDownload(:final state, :final pin) => WebShareDownload(
              state: state.copyWith(sessions: {}),
              pin: pin,
            ),
            final other => other,
          },
        );
      });
    } catch (e) {
      _logger.severe('Failed to restart the server after its listener failed', e);
    }
  }

  void _syncServerState({
    required String alias,
    required int port,
    required bool https,
    required bool serverRunning,
    required bool download,
  }) {
    ref
        .redux(parentIsolateProvider)
        .dispatch(
          IsolateSyncServerStateAction(
            alias: alias,
            port: port,
            protocol: https ? ProtocolType.https : ProtocolType.http,
            serverRunning: serverRunning,
            download: download,
          ),
        );
  }
}
