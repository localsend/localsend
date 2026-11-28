import 'dart:async';
import 'dart:convert';

import 'package:localsend_app/model/state/server/receive_session_state.dart';
import 'package:localsend_app/model/state/server/receiving_file.dart';
import 'package:localsend_app/pages/progress_page.dart';
import 'package:localsend_app/pages/receive_page.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/server/external_receive_session.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/receive_history_provider.dart';
import 'package:localsend_app/provider/selection/selected_receiving_files_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/file_saver.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart' as rust_http;
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';
import 'package:uuid/uuid.dart';

final _logger = Logger('AppClipReceive');

/// Owns one "Receive from iPhone" attempt: the native hotspot/NFC host, the
/// authenticated reverse-download offer, and the downloads.
///
/// Once the iPhone's offer arrives, the session is handed to [ServerService] as an
/// [ExternalReceiveSession], so LocalSend's regular [ReceivePage] (accept/decline,
/// receive options) and [ProgressPage] (progress, cancel, done) display it exactly
/// like a LAN transfer. This controller then only reacts to those pages' decisions.
final appClipReceiveProvider = ChangeNotifierProvider((ref) => AppClipReceiveController(ref));

enum AppClipReceivePhase { idle, starting, readyForTap, loadingOffer, handedOff, failed }

class _DirectFile {
  final rust_model.FileDto source;
  final FileDto display;
  FileSaveTarget? target;
  RsCancellationToken? cancelToken;

  _DirectFile(this.source) : display = source.toDart();
}

class AppClipReceiveController extends ChangeNotifier implements ExternalReceiveSession {
  final Ref _ref;

  AppClipReceiveController(this._ref);

  StreamSubscription<AppClipHostState>? _hostSubscription;
  AppClipHostState _hostState = const AppClipHostState(state: 'idle', hceAvailable: false);
  AppClipReceivePhase _phase = AppClipReceivePhase.idle;
  String? _invocationUrl;
  String? _failureCode;

  AppClipBootstrap? _bootstrap;
  rust_http.RsPrepareDownloadResponse? _offer;
  rust_http.RsHttpClient? _client;
  RsCancellationToken? _prepareCancelToken;
  Map<String, _DirectFile> _files = const {};
  final Set<String> _createdDirectories = {};
  bool _nativeAcknowledged = false;
  bool _transferring = false;
  Future<void>? _teardownFuture;

  /// Increments per attempt so callbacks of an abandoned attempt are ignored.
  int _generation = 0;

  AppClipReceivePhase get phase => _phase;
  bool get hceAvailable => _hostState.hceAvailable;

  /// The short-lived invocation capability, only for rendering the QR code.
  /// Never log or persist it.
  String? get invocationUrl => _invocationUrl;
  String? get failureCode => _failureCode;

  @override
  String get sessionId => _offer?.sessionId ?? '';

  /// Starts a fresh attempt (also used for "Restart" after a failure).
  Future<void> start() async {
    final generation = await _reset();
    try {
      await _startHost(generation);
    } catch (e) {
      _logger.warning('App Clip host start failed: ${e.runtimeType}');
      _fail(generation, 'START_FAILED');
    }
  }

  /// The waiting screen was closed. Stops the attempt unless the offer
  /// was already handed to the regular receive pages.
  void leaveWaitingScreen() {
    if (_phase == AppClipReceivePhase.handedOff) return;
    _generation++;
    unawaited(_teardown(notifyPeer: true));
    _phase = AppClipReceivePhase.idle;
  }

  Future<int> _reset() async {
    final generation = ++_generation;
    await _teardown(notifyPeer: true);
    await _hostSubscription?.cancel();
    _hostSubscription = null;
    _teardownFuture = null;
    _createdDirectories.clear();
    _hostState = const AppClipHostState(state: 'idle', hceAvailable: false);
    _bootstrap = null;
    _offer = null;
    _client = null;
    _files = const {};
    _invocationUrl = null;
    _failureCode = null;
    _nativeAcknowledged = false;
    _transferring = false;
    _phase = AppClipReceivePhase.starting;
    notifyListeners();
    return generation;
  }

  Future<void> _startHost(int generation) async {
    if (_ref.read(serverProvider) == null) {
      _fail(generation, 'SERVER_OFFLINE');
      return;
    }

    var prerequisites = await getAppClipHostPrerequisitesAndroid();
    if (prerequisites.missing.contains('APP_CLIP_URL_NOT_CONFIGURED')) {
      _fail(generation, 'APP_CLIP_URL_NOT_CONFIGURED');
      return;
    }
    final permissions = <Permission>[
      if (prerequisites.missing.contains('android.permission.NEARBY_WIFI_DEVICES')) Permission.nearbyWifiDevices,
      if (prerequisites.missing.contains('android.permission.ACCESS_FINE_LOCATION')) Permission.location,
      if (prerequisites.missing.contains('android.permission.POST_NOTIFICATIONS')) Permission.notification,
    ];
    if (permissions.isNotEmpty) {
      await permissions.request();
      prerequisites = await getAppClipHostPrerequisitesAndroid();
    }
    if (generation != _generation) return;
    if (!prerequisites.available) {
      _fail(generation, prerequisites.missing.any((value) => value.startsWith('android.permission.')) ? 'PERMISSION_DENIED' : 'UNAVAILABLE');
      return;
    }

    _hostSubscription = watchAppClipHostStateAndroid().listen(
      (state) => _onHostState(generation, state),
      onError: (_) => _fail(generation, 'EVENT_CHANNEL_FAILED'),
    );
    final state = await startAppClipHostAndroid(_ref.read(settingsProvider).alias);
    _onHostState(generation, state);
  }

  void _onHostState(int generation, AppClipHostState state) {
    if (generation != _generation) return;
    final previousState = _hostState.state;
    _hostState = state;
    switch (state.state) {
      case 'failed':
        _fail(generation, state.message ?? 'FAILED');
        return;
      case 'unavailable':
        _fail(generation, state.message ?? 'UNAVAILABLE');
        return;
      case 'idle' when previousState != 'idle' && _phase != AppClipReceivePhase.handedOff:
        _fail(generation, 'SESSION_STOPPED');
        return;
      case 'readyForTap':
        unawaited(_loadInvocationUrl(generation));
      case 'waitingForApproval':
        unawaited(_loadOffer(generation));
    }
    notifyListeners();
  }

  Future<void> _loadInvocationUrl(int generation) async {
    try {
      final value = await getAppClipInvocationUrlAndroid();
      if (generation != _generation || value == null) return;
      _invocationUrl = value;
      _phase = AppClipReceivePhase.readyForTap;
      notifyListeners();
    } catch (_) {
      _fail(generation, 'INVOCATION_URL_UNAVAILABLE');
    }
  }

  Future<void> _loadOffer(int generation) async {
    if (_phase == AppClipReceivePhase.loadingOffer || _offer != null) return;
    _phase = AppClipReceivePhase.loadingOffer;
    notifyListeners();
    try {
      final bootstrap = await getAppClipBootstrapAndroid();
      if (bootstrap == null) throw StateError('BOOTSTRAP_MISSING');
      final client = _ref.read(httpProvider).appClipAuthenticated();
      final cancelToken = createCancellationToken();
      _prepareCancelToken = cancelToken;
      final offer = await client.prepareDownload(
        protocol: rust_model.ProtocolType.http,
        ip: bootstrap.peerIp,
        port: bootstrap.peerPort,
        pin: bootstrap.downloadToken,
        cancelToken: cancelToken,
      );
      final files = _validateOffer(offer);
      if (generation != _generation) return;
      _bootstrap = bootstrap;
      _client = client;
      _offer = offer;
      _files = {for (final file in files) file.source.id: file};
      await _handOff(generation, bootstrap, offer);
    } catch (e) {
      _logger.warning('App Clip offer failed: ${e.runtimeType}');
      _fail(generation, 'PREPARE_DOWNLOAD_FAILED');
    }
  }

  List<_DirectFile> _validateOffer(rust_http.RsPrepareDownloadResponse offer) {
    if (!offer.info.download || offer.files.isEmpty || offer.files.length > 10_000) {
      throw StateError('INVALID_OFFER');
    }
    final maxFileSize = BigInt.from(4) * BigInt.from(1024).pow(3);
    final maxSessionSize = BigInt.from(20) * BigInt.from(1024).pow(3);
    var total = BigInt.zero;
    final files = <_DirectFile>[];
    for (final entry in offer.files.entries) {
      final file = entry.value;
      final nameLength = utf8.encode(file.fileName).length;
      if (entry.key != file.id || file.size < BigInt.zero || file.size > maxFileSize || nameLength < 1 || nameLength > 255) {
        throw StateError('INVALID_FILE');
      }
      final direct = _DirectFile(file);
      if (direct.display.fileType != FileType.image && direct.display.fileType != FileType.video) {
        throw StateError('UNSUPPORTED_FILE_TYPE');
      }
      total += file.size;
      files.add(direct);
    }
    if (total > maxSessionSize) throw StateError('SESSION_TOO_LARGE');
    return files;
  }

  /// Puts the offer into the server's receive slot and opens LocalSend's regular [ReceivePage].
  Future<void> _handOff(int generation, AppClipBootstrap bootstrap, rust_http.RsPrepareDownloadResponse offer) async {
    final settings = _ref.read(settingsProvider);
    final displayFiles = _files.values.map((f) => f.display).toList();
    final session = ReceiveSessionState(
      sessionId: offer.sessionId,
      status: SessionStatus.waiting,
      sender: Device(
        signalingId: null,
        ip: bootstrap.peerIp,
        version: offer.info.version,
        port: bootstrap.peerPort,
        https: false,
        fingerprint: offer.info.fingerprint,
        alias: offer.info.alias,
        deviceModel: offer.info.deviceModel,
        deviceType: offer.info.deviceType?.toDart() ?? DeviceType.mobile,
        download: offer.info.download,
        channels: const [],
      ),
      senderAlias: offer.info.alias,
      files: {
        for (final file in displayFiles)
          file.id: ReceivingFile(
            file: file,
            token: null,
            desiredName: null,
            path: null,
            savedToGallery: false,
            errorMessage: null,
          ),
      },
      startTime: null,
      endTime: null,
      destinationDirectory: settings.destination ?? await getDefaultDestinationDirectory(),
      cacheDirectory: await getCacheDirectory(),
      saveToGallery: checkPlatformWithGallery() && settings.saveToGallery && displayFiles.every((f) => !f.fileName.contains('/')),
      createdDirectories: {},
    );
    if (generation != _generation) return;

    if (!_ref.notifier(serverProvider).startExternalReceiveSession(session, this)) {
      _fail(generation, 'RECEIVE_BUSY');
      return;
    }
    _ref
        .notifier(fileTransferProvider)
        .setStatuses(
          sessionId: offer.sessionId,
          statuses: {for (final file in displayFiles) file.id: FileStatus.queue},
        );
    _phase = AppClipReceivePhase.handedOff;
    notifyListeners();

    final vm = ViewProvider((ref) {
      // Same view model as a LAN request; decisions go through [ServerService],
      // which routes them back to this external session.
      final session = ref.watch(serverProvider)?.session;
      return ReceivePageVm(
        status: session?.status,
        sender: session?.sender ?? Device.empty,
        // The App Clip fingerprint is a per-attempt identifier, so there is nothing to verify.
        showSenderInfo: false,
        files: session?.files.values.map((f) => f.file).toList() ?? [],
        message: null,
        onAccept: () async {
          final sessionId = ref.read(serverProvider)?.session?.sessionId;
          if (sessionId == null) return;
          final selectedFiles = ref.read(selectedReceivingFilesProvider);
          unawaited(
            Routerino.context.pushAndRemoveUntilImmediately(
              removeUntil: ReceivePage,
              builder: () => ProgressPage(showAppBar: false, closeSessionOnClose: true, sessionId: sessionId),
            ),
          );
          await ref.notifier(serverProvider).acceptFileRequest(selectedFiles);
        },
        onDecline: () => ref.notifier(serverProvider).declineFileRequest(),
        onClose: () => ref.notifier(serverProvider).closeSession(),
      );
    });

    _ref.notifier(selectedReceivingFilesProvider).setFiles(displayFiles);
    // Replace the waiting screen so "back" from the offer leaves the flow like a LAN request.
    // ignore: use_build_context_synchronously
    unawaited(Routerino.context.pushReplacement(() => ReceivePage(vm)));
  }

  @override
  Future<void> accept(Map<String, String> fileNameMap) async {
    final bootstrap = _bootstrap;
    final offer = _offer;
    final session = _ref.read(serverProvider)?.session;
    if (_transferring || bootstrap == null || offer == null || session == null || session.status != SessionStatus.waiting) return;

    if (fileNameMap.isEmpty) {
      decline();
      return;
    }

    if (!_nativeAcknowledged) {
      if (!await acknowledgeAppClipBootstrapAndroid(bootstrap.sessionId)) {
        _finishWithErrors('BOOTSTRAP_EXPIRED');
        return;
      }
      _nativeAcknowledged = true;
    }

    final server = _ref.notifier(serverProvider);
    server.updateExternalReceiveSession(
      this,
      (s) => s.copyWith(
        status: SessionStatus.sending,
        startTime: DateTime.now().millisecondsSinceEpoch,
        files: {
          for (final entry in s.files.values) entry.file.id: entry.copyWith(desiredName: fileNameMap[entry.file.id]),
        },
      ),
    );
    _ref
        .notifier(fileTransferProvider)
        .setStatuses(
          sessionId: offer.sessionId,
          statuses: {
            for (final id in _files.keys) id: fileNameMap.containsKey(id) ? FileStatus.queue : FileStatus.skipped,
          },
        );

    final androidSdkInt = _ref.read(deviceInfoProvider).androidSdkInt;
    if (androidSdkInt != null && androidSdkInt < 33) {
      try {
        await Permission.storage.request();
      } catch (_) {}
    }

    _transferring = true;
    final accepted = _ref.read(serverProvider)?.session;
    if (accepted == null) return;
    for (final id in fileNameMap.keys) {
      final file = _files[id];
      if (file == null) continue;
      await _downloadFile(file, desiredName: fileNameMap[id]!, session: accepted, androidSdkInt: androidSdkInt);
      if (_offer?.sessionId != offer.sessionId) return; // cancelled or closed
    }
    _transferring = false;

    final statuses = _ref.read(fileTransferProvider).getStatuses(offer.sessionId);
    final hasError = statuses.any((status) => status == FileStatus.failed);
    server.updateExternalReceiveSession(
      this,
      (s) => s.copyWith(
        status: hasError ? SessionStatus.finishedWithErrors : SessionStatus.finished,
        endTime: DateTime.now().millisecondsSinceEpoch,
      ),
    );
    // The App Clip only reports success once every offered file was downloaded,
    // so a partial result is cancelled on the iPhone.
    await _teardown(notifyPeer: hasError);
  }

  Future<void> _downloadFile(
    _DirectFile file, {
    required String desiredName,
    required ReceiveSessionState session,
    required int? androidSdkInt,
  }) async {
    final bootstrap = _bootstrap!;
    final offer = _offer!;
    final client = _client!;
    final transfer = _ref.notifier(fileTransferProvider);
    final cancelToken = createCancellationToken();
    file.cancelToken = cancelToken;
    try {
      file.target = file.target == null
          ? await prepareFileSaveTarget(
              destinationDirectory: session.destinationDirectory,
              cacheDirectory: session.cacheDirectory,
              fileName: desiredName,
              saveToGallery: session.saveToGallery,
              isImage: file.display.fileType == FileType.image,
              createdDirectories: _createdDirectories,
              androidSdkInt: androidSdkInt,
            )
          : await reopenFileSaveTarget(file.target!);
      transfer.setStatus(sessionId: offer.sessionId, fileId: file.source.id, status: FileStatus.sending);
      var failed = false;
      await for (final event in client.downloadToTarget(
        protocol: rust_model.ProtocolType.http,
        ip: bootstrap.peerIp,
        port: bootstrap.peerPort,
        sessionId: offer.sessionId,
        fileId: file.source.id,
        path: file.target!.path,
        fileDescriptor: file.target!.fileDescriptor,
        expectedSize: file.source.size,
        cancelToken: cancelToken,
      )) {
        if (event is rust_http.RsDownloadEvent_Progress) {
          transfer.setProgress(sessionId: offer.sessionId, fileId: file.source.id, progress: event.progress.clamp(0, 1).toDouble());
        } else if (event is rust_http.RsDownloadEvent_Failed) {
          failed = true;
        }
      }
      if (failed) throw StateError('DOWNLOAD_FAILED');

      var finalPath = file.target!.displayPath;
      var savedToGallery = false;
      if (session.saveToGallery) {
        final gallery = await saveCachedFileToGallery(
          cachedPath: file.target!.path!,
          destinationDirectory: session.destinationDirectory,
          fileName: desiredName,
          isImage: file.display.fileType == FileType.image,
          createdDirectories: _createdDirectories,
        );
        savedToGallery = gallery.$1;
        finalPath = gallery.$2 ?? finalPath;
      }

      transfer.setStatus(sessionId: offer.sessionId, fileId: file.source.id, status: FileStatus.finished);
      _setFileResult(file.source.id, path: savedToGallery ? null : finalPath, savedToGallery: savedToGallery, errorMessage: null);
      await _ref
          .redux(receiveHistoryProvider)
          .dispatchAsync(
            AddHistoryEntryAction(
              entryId: const Uuid().v4(),
              fileName: desiredName,
              fileType: file.display.fileType,
              path: savedToGallery ? null : finalPath,
              savedToGallery: savedToGallery,
              isMessage: false,
              fileSize: file.display.size,
              senderAlias: session.senderAlias,
              timestamp: DateTime.now().toUtc(),
            ),
          );
    } catch (e) {
      // After cancel/close the session is already released; do not recreate its transfer state.
      if (_offer?.sessionId != offer.sessionId) return;
      _logger.warning('App Clip download failed: ${e.runtimeType}');
      transfer.setStatus(sessionId: offer.sessionId, fileId: file.source.id, status: FileStatus.failed);
      _setFileResult(file.source.id, path: null, savedToGallery: false, errorMessage: e.toString());
    } finally {
      file.cancelToken = null;
      if (_offer?.sessionId == offer.sessionId) {
        transfer.setProgress(sessionId: offer.sessionId, fileId: file.source.id, progress: 1);
      }
    }
  }

  void _setFileResult(String fileId, {required String? path, required bool savedToGallery, required String? errorMessage}) {
    _ref
        .notifier(serverProvider)
        .updateExternalReceiveSession(
          this,
          (s) => s.copyWith(
            files: {...s.files}
              ..update(
                fileId,
                (f) => f.copyWith(path: path, savedToGallery: savedToGallery, errorMessage: errorMessage),
              ),
          ),
        );
  }

  void _finishWithErrors(String code) {
    _logger.warning('App Clip session ended: $code');
    _ref
        .notifier(serverProvider)
        .updateExternalReceiveSession(
          this,
          (s) => s.copyWith(status: SessionStatus.finishedWithErrors, endTime: DateTime.now().millisecondsSinceEpoch),
        );
    unawaited(_teardown(notifyPeer: true));
  }

  @override
  void decline() {
    unawaited(_teardown(notifyPeer: true));
    _release();
  }

  @override
  void cancel() {
    unawaited(_teardown(notifyPeer: true));
    _release();
  }

  @override
  void close() {
    final status = _ref.read(serverProvider)?.session?.status;
    unawaited(_teardown(notifyPeer: status != SessionStatus.finished));
    _release();
  }

  /// Frees the receive slot and forgets this attempt.
  void _release() {
    _generation++;
    _ref.notifier(serverProvider).endExternalReceiveSession(this);
    _offer = null;
    _transferring = false;
    _phase = AppClipReceivePhase.idle;
    notifyListeners();
  }

  void _fail(int generation, String code) {
    if (generation != _generation) return;
    _logger.warning('App Clip receive failed: $code');
    _failureCode = code;
    _phase = AppClipReceivePhase.failed;
    notifyListeners();
    unawaited(_teardown(notifyPeer: true));
  }

  Future<void> _teardown({required bool notifyPeer}) {
    return _teardownFuture ??= _performTeardown(notifyPeer: notifyPeer);
  }

  Future<void> _performTeardown({required bool notifyPeer}) async {
    _prepareCancelToken?.cancel();
    for (final file in _files.values) {
      file.cancelToken?.cancel();
    }
    final bootstrap = _bootstrap;
    final offer = _offer;
    final client = _client;
    if (notifyPeer && bootstrap != null && offer != null && client != null) {
      try {
        await client.cancel(
          protocol: rust_model.ProtocolType.http,
          ip: bootstrap.peerIp,
          port: bootstrap.peerPort,
          sessionId: offer.sessionId,
        );
      } catch (_) {
        // Best effort: stopping the native host below still revokes the hotspot capability.
      }
    }
    await _hostSubscription?.cancel();
    _hostSubscription = null;
    try {
      await stopAppClipHostAndroid();
    } catch (_) {}
  }
}
