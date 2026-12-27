import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/gen/strings.g.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/persistence/favorite_device.dart';
import 'package:localsend_app/model/state/peer_link_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/favorites_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/network/server/server_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/selection/selected_sending_files_provider.dart';
import 'package:localsend_app/util/determine_image_type.dart';
import 'package:localsend_app/util/image_converter.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/dialogs/connect_request_dialog.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart' as rust_cancel;
import 'package:localsend_isolates/rust/api/http.dart' as rust_http;
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/util/rust.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:logging/logging.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';
import 'package:uuid/uuid.dart';
import 'package:window_manager/window_manager.dart';

final _logger = Logger('PeerLink');
const _uuid = Uuid();

const _maxClipboardImageBytes = 10 * 1024 * 1024;
const _linkRequestTimeoutMs = 5000;
const _isolateThresholdBytes = 16 * 1024;

class _PreparedClipboardImage {
  final String rawHash;
  final String sendHash;
  final String encoded;

  const _PreparedClipboardImage({
    required this.rawHash,
    required this.sendHash,
    required this.encoded,
  });
}

Future<_PreparedClipboardImage?> _prepareOutgoingImage(
  Uint8List rawImage, {
  required bool force,
  required String? lastLocalHash,
  required String? lastRemoteHash,
}) async {
  Future<_PreparedClipboardImage?> work() async {
    final rawHash = sha256.convert(rawImage).toString();
    if (!force && (rawHash == lastLocalHash || rawHash == lastRemoteHash)) {
      return null;
    }

    Uint8List bytesToSend = rawImage;
    if (determineImageType(rawImage) == 'bmp') {
      try {
        bytesToSend = await convertBmpToPng(rawImage);
      } catch (_) {}
    }
    if (bytesToSend.length > _maxClipboardImageBytes) {
      return null;
    }
    final sendHash = sha256.convert(bytesToSend).toString();
    if (!force && (sendHash == lastLocalHash || sendHash == lastRemoteHash)) {
      return null;
    }
    final encoded = base64Encode(bytesToSend);
    return _PreparedClipboardImage(
      rawHash: rawHash,
      sendHash: sendHash,
      encoded: encoded,
    );
  }

  if (rawImage.length >= _isolateThresholdBytes) {
    return Isolate.run(work);
  }
  return work();
}

Future<Uint8List> _decodeBase64Payload(String encoded) async {
  if (encoded.length >= _isolateThresholdBytes) {
    return Isolate.run(() => base64Decode(encoded));
  }
  return base64Decode(encoded);
}

Future<String> _hashBytesAsync(Uint8List bytes) async {
  if (bytes.length >= _isolateThresholdBytes) {
    return Isolate.run(() => sha256.convert(bytes).toString());
  }
  return sha256.convert(bytes).toString();
}

final peerLinkProvider = NotifierProvider<PeerLinkNotifier, PeerLinkState>((ref) {
  return PeerLinkNotifier();
});

/// Manages an explicit, user-initiated device link (`Connect Device` mode):
/// manual pairing confirmation, immediate transfer sending/auto-accept,
/// and two-way text/image clipboard synchronization over TLS-pinned links.
class PeerLinkNotifier extends Notifier<PeerLinkState> with WidgetsBindingObserver {
  Timer? _heartbeatTimer;
  Timer? _clipboardTimer;
  Timer? _connectTimeoutTimer;
  StreamSubscription<Map<String, dynamic>>? _androidClipboardSub;

  int _linkGeneration = 0;
  int _syncGeneration = 0;
  int _connectAttemptId = 0;
  String? _pendingRequestId;
  final Map<String, ({Device sender, Timer timer})> _pendingConfirmations = {};

  bool _appInForeground = true;
  bool _clipboardPollInFlight = false;
  bool _heartbeatInFlight = false;
  int _missedHeartbeats = 0;

  int? _lastAndroidClipboardTs;
  DateTime? _suppressClipboardSyncUntil;

  String? _lastLocalTextHash;
  String? _lastRemoteTextHash;
  String? _lastLocalImageHash;
  String? _lastRemoteImageHash;

  rust_http.RsHttpClient? _cachedLinkClient;
  String? _cachedClientFingerprint;
  String? _cachedClientSecurityKey;

  @override
  PeerLinkState init() {
    WidgetsBinding.instance.addObserver(this);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(setPeerConnectedAndroid(false));
    }
    return PeerLinkState.initial;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _stopActiveTimersAndStreams();
    _clearPendingConfirmations();
    _invalidateCachedClient();
    super.dispose();
  }

  void _clearPendingConfirmations() {
    for (final entry in _pendingConfirmations.values) {
      entry.timer.cancel();
    }
    _pendingConfirmations.clear();
  }

  bool _isSyncAuthorized(int linkGen, int syncGen, String targetFingerprint) {
    return _linkGeneration == linkGen &&
        _syncGeneration == syncGen &&
        state.connectedDevice?.fingerprint == targetFingerprint &&
        state.clipboardSyncEnabled;
  }

  void onServerHttpsChanged(bool https) {
    if (https) return;
    if (state.connectedDevice != null || state.connectingDevice != null || _pendingConfirmations.isNotEmpty) {
      unawaited(disconnect(notifyPeer: false));
    }
  }

  void _invalidateCachedClient() {
    _cachedLinkClient = null;
    _cachedClientFingerprint = null;
    _cachedClientSecurityKey = null;
  }

  @override
  // ignore: avoid_renaming_method_parameters
  void didChangeAppLifecycleState(AppLifecycleState lifecycleState) {
    _appInForeground = lifecycleState == AppLifecycleState.resumed;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android && _appInForeground) {
      if (state.connectedDevice != null && state.clipboardSyncEnabled) {
        unawaited(syncClipboardNow());
      }
    }
  }

  void setMode(SendTabMode mode) {
    if (state.mode == mode) return;
    state = state.copyWith(mode: mode);
  }

  void setClipboardSyncEnabled(bool enabled) {
    _syncGeneration++;
    state = state.copyWith(clipboardSyncEnabled: enabled);
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(setPeerConnectedAndroid(state.connectedDevice != null, clipboardSyncEnabled: enabled));
    }
    if (enabled && state.connectedDevice != null) {
      final linkGen = _linkGeneration;
      final syncGen = _syncGeneration;
      final targetFingerprint = state.connectedDevice!.fingerprint;
      unawaited(
        _seedClipboardHashes().then((_) {
          if (_isSyncAuthorized(linkGen, syncGen, targetFingerprint)) {
            _startClipboardWatcher();
          }
        }),
      );
    } else {
      _clipboardTimer?.cancel();
      _clipboardTimer = null;
    }
  }

  Future<void> connectToDevice(Device device) async {
    if (device.ip == null) {
      Routerino.context.showSnackBar(t.sendTab.connectMode.noReachableIp);
      return;
    }
    if (!device.https || !(ref.read(serverProvider)?.https ?? true)) {
      Routerino.context.showSnackBar(
        t.sendTab.connectMode.failedToReach(alias: device.alias, error: 'HTTPS is required'),
      );
      return;
    }

    if (state.connectedDevice != null) {
      await disconnect(notifyPeer: true);
    }

    final attemptId = ++_connectAttemptId;
    final requestId = _uuid.v4();
    _pendingRequestId = requestId;

    state = state.copyWith(
      mode: SendTabMode.connect,
      connectingDevice: device,
      clearLastSyncStatus: true,
    );

    _connectTimeoutTimer?.cancel();
    _connectTimeoutTimer = Timer(const Duration(seconds: 25), () {
      if (_connectAttemptId == attemptId && _pendingRequestId == requestId && state.connectingDevice?.fingerprint == device.fingerprint) {
        _pendingRequestId = null;
        state = state.copyWith(clearConnectingDevice: true);
        Routerino.context.showSnackBar(t.sendTab.connectMode.timeout(alias: device.alias));
      }
    });

    try {
      await _sendLinkMessage(
        target: device,
        kind: 'connect_request',
        payload: {'version': 2, 'requestId': requestId},
      );
    } catch (e) {
      if (_connectAttemptId == attemptId) {
        _connectTimeoutTimer?.cancel();
        _pendingRequestId = null;
        if (state.connectingDevice?.fingerprint == device.fingerprint) {
          state = state.copyWith(clearConnectingDevice: true);
        }
        final ctx = Routerino.context;
        if (ctx.mounted) {
          ctx.showSnackBar(t.sendTab.connectMode.failedToReach(alias: device.alias, error: e.toString()));
        }
      }
    }
  }

  Future<void> disconnect({bool notifyPeer = true}) async {
    final target = state.connectedDevice;
    _linkGeneration++;
    _syncGeneration++;
    _connectAttemptId++;
    _pendingRequestId = null;
    _clearPendingConfirmations();
    _connectTimeoutTimer?.cancel();
    _stopActiveTimersAndStreams();
    state = state.copyWith(
      clearConnectedDevice: true,
      clearConnectingDevice: true,
      clearLastSyncStatus: true,
    );

    if (notifyPeer && target != null && target.ip != null) {
      try {
        await _sendLinkMessage(
          target: target,
          kind: 'disconnect',
          payload: const {},
        );
      } catch (e) {
        _logger.fine('Ignoring disconnect send error: $e');
      }
    }
    _invalidateCachedClient();

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      TransferNotification.setPeerLinkActive(active: false);
    }
  }

  bool get shouldSendImmediately => state.mode == SendTabMode.connect && state.connectedDevice != null;

  bool isConnectedTargetActive(Device? target) {
    return target != null && state.mode == SendTabMode.connect && state.connectedDevice?.fingerprint == target.fingerprint;
  }

  /// Extracts files added after [beforeCount] when Connect Device mode is active
  /// with a connected peer, detaching them without prematurely clearing cache.
  List<CrossFile> takeAddedSelectionIfConnected(int beforeCount) {
    if (!shouldSendImmediately) {
      return const [];
    }
    final allFiles = ref.read(selectedSendingFilesProvider);
    if (allFiles.length <= beforeCount) {
      return const [];
    }
    final added = allFiles.sublist(beforeCount);
    ref.redux(selectedSendingFilesProvider).dispatch(RemoveSelectionFromIndexAction(beforeCount));
    return added;
  }

  Future<void> sendFilesImmediately(List<CrossFile> files, {Device? target}) async {
    final dest = target ?? state.connectedDevice;
    if (dest == null || files.isEmpty || !isConnectedTargetActive(dest)) {
      return;
    }

    final linkGen = _linkGeneration;
    final sendingStatus = t.sendTab.connectMode.statusSending(count: files.length, alias: dest.alias);
    state = state.copyWith(
      lastSyncStatus: sendingStatus,
    );

    try {
      await ref
          .notifier(sendProvider)
          .startSession(
            target: dest,
            files: files,
            background: true,
          );
    } finally {
      if (_linkGeneration == linkGen && state.connectedDevice?.fingerprint == dest.fingerprint && state.lastSyncStatus == sendingStatus) {
        state = state.copyWith(
          lastSyncStatus: t.sendTab.connectMode.statusConnected(alias: dest.alias),
        );
      }
    }
  }

  Future<void> onIncomingLinkMessage(HttpServerLinkMessageEvent event) async {
    final discovered = ref.read(nearbyDevicesProvider).devices[event.senderFingerprint];
    final senderDevice = (discovered ?? event.info.toDevice(event.ip, withChannel: true)).copyWith(
      fingerprint: event.senderFingerprint,
      ip: event.ip,
    );

    Map<String, dynamic> data = const {};
    if (event.payload.isNotEmpty) {
      try {
        final decoded = jsonDecode(event.payload);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (e) {
        _logger.warning('Invalid link payload for ${event.kind}: $e');
      }
    }

    switch (event.kind) {
      case 'connect_request':
        final requestId = data['requestId']?.toString();
        await _handleConnectRequest(senderDevice, requestId: requestId);
      case 'connect_response':
        final accepted = data['accepted'] == true;
        final requestId = data['requestId']?.toString();
        final matchesPending =
            state.connectingDevice?.fingerprint == senderDevice.fingerprint && (_pendingRequestId == null || requestId == _pendingRequestId);
        if (matchesPending) {
          _connectTimeoutTimer?.cancel();
          _pendingRequestId = null;
          if (accepted) {
            await _activateConnection(senderDevice);
            if (requestId != null) {
              try {
                await _sendLinkMessage(
                  target: senderDevice,
                  kind: 'connect_confirm',
                  payload: {'requestId': requestId},
                );
              } catch (e) {
                _logger.warning('Failed to send connect_confirm', e);
              }
            }
          } else {
            state = state.copyWith(clearConnectingDevice: true);
            Routerino.context.showSnackBar(t.sendTab.connectMode.declined(alias: senderDevice.alias));
          }
        } else if (accepted) {
          // Stale or superseded acceptance: ensure the receiver does not remain half-connected.
          try {
            await _sendLinkMessage(
              target: senderDevice,
              kind: 'disconnect',
              payload: const {},
            );
          } catch (_) {}
        }
      case 'connect_confirm':
        final requestId = data['requestId']?.toString();
        if (requestId == null) return;
        final pending = _pendingConfirmations[requestId];
        if (pending == null || pending.sender.fingerprint != senderDevice.fingerprint) {
          return;
        }
        _pendingConfirmations.remove(requestId);
        pending.timer.cancel();
        await _activateConnection(senderDevice);
      case 'disconnect':
        if (state.connectedDevice?.fingerprint == senderDevice.fingerprint) {
          _linkGeneration++;
          _syncGeneration++;
          _stopActiveTimersAndStreams();
          state = state.copyWith(
            clearConnectedDevice: true,
            clearLastSyncStatus: true,
          );
          if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
            TransferNotification.setPeerLinkActive(active: false);
          }
          Routerino.context.showSnackBar(t.sendTab.connectMode.disconnected(alias: senderDevice.alias));
        }
      case 'ping':
        if (state.connectedDevice?.fingerprint == senderDevice.fingerprint) {
          _missedHeartbeats = 0;
          state = state.copyWith(connectedDevice: senderDevice);
        }
      case 'clipboard_text':
        final linkGen = _linkGeneration;
        final syncGen = _syncGeneration;
        if (!_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
          return;
        }
        final text = data['text']?.toString();
        final hash = data['hash']?.toString();
        if (text == null || text.isEmpty || hash == null) return;
        await Clipboard.setData(ClipboardData(text: text));
        if (!_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
          return;
        }
        _lastRemoteTextHash = hash;
        _lastLocalTextHash = hash;
        state = state.copyWith(
          lastSyncStatus: t.sendTab.connectMode.statusReceivedText(alias: senderDevice.alias),
        );
      case 'clipboard_image':
        final linkGen = _linkGeneration;
        final syncGen = _syncGeneration;
        if (!_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
          return;
        }
        final encoded = data['data']?.toString();
        final hash = data['hash']?.toString();
        if (encoded == null || encoded.isEmpty || hash == null) return;
        final Uint8List bytes;
        try {
          bytes = await _decodeBase64Payload(encoded);
        } catch (_) {
          _logger.fine('Discarded malformed clipboard image payload');
          return;
        }
        if (bytes.isEmpty || !_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
          return;
        }
        if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
          final writtenTs = await writeClipboardImageAndroid(bytes);
          if (writtenTs == null || !_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
            return;
          }
          _lastRemoteImageHash = hash;
          _lastLocalImageHash = hash;
          _suppressClipboardSyncUntil = DateTime.now().add(const Duration(seconds: 2));
          if (writtenTs > 0) {
            _lastAndroidClipboardTs = writtenTs;
          }
        } else {
          _suppressClipboardSyncUntil = DateTime.now().add(const Duration(seconds: 2));
          await Pasteboard.writeImage(bytes);
          if (!_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
            return;
          }
          _lastRemoteImageHash = hash;
          _lastLocalImageHash = hash;
          try {
            final written = await Pasteboard.image;
            if (written != null && written.isNotEmpty) {
              final writtenHash = await _hashBytesAsync(written);
              if (_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
                _lastLocalImageHash = writtenHash;
              }
            }
          } catch (_) {}
        }
        if (_isSyncAuthorized(linkGen, syncGen, senderDevice.fingerprint)) {
          state = state.copyWith(
            lastSyncStatus: t.sendTab.connectMode.statusReceivedImage(alias: senderDevice.alias),
          );
        }
    }
  }

  Future<void> _handleConnectRequest(Device sender, {String? requestId}) async {
    if (checkPlatformHasTray() && (await windowManager.isMinimized() || !(await windowManager.isVisible()))) {
      await showFromTray();
    }

    final context = Routerino.context;
    if (!context.mounted) return;
    final favorites = ref.read(favoritesProvider);
    final isFavorite = favorites.any((f) => f.fingerprint == sender.fingerprint);

    final decision = await showDialog<ConnectRequestDecision>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ConnectRequestDialog(
        device: sender,
        isAlreadyFavorite: isFavorite,
      ),
    );

    final accepted = decision?.accepted ?? false;
    if (accepted && (decision?.addToFavorites ?? false) && !isFavorite && sender.ip != null) {
      await ref
          .redux(favoritesProvider)
          .dispatchAsync(
            AddFavoriteAction(
              FavoriteDevice.fromValues(
                fingerprint: sender.fingerprint,
                ip: sender.ip!,
                port: sender.port,
                alias: sender.alias,
              ),
            ),
          );
    }

    if (accepted && requestId != null) {
      _pendingConfirmations.remove(requestId)?.timer.cancel();
      _pendingConfirmations[requestId] = (
        sender: sender,
        timer: Timer(const Duration(seconds: 12), () {
          _pendingConfirmations.remove(requestId);
        }),
      );
    }

    try {
      await _sendLinkMessage(
        target: sender,
        kind: 'connect_response',
        payload: {
          'accepted': accepted,
          'requestId': ?requestId,
        },
      );
    } catch (e) {
      if (requestId != null) {
        _pendingConfirmations.remove(requestId)?.timer.cancel();
      }
      _logger.warning('Failed to reply to connect_request', e);
      return;
    }

    if (accepted && requestId == null) {
      await _activateConnection(sender);
    }
  }

  Future<void> _activateConnection(Device device) async {
    _stopActiveTimersAndStreams();
    _missedHeartbeats = 0;
    final linkGen = ++_linkGeneration;
    final syncGen = ++_syncGeneration;
    _pendingRequestId = null;

    state = state.copyWith(
      mode: SendTabMode.connect,
      connectedDevice: device,
      clearConnectingDevice: true,
      lastSyncStatus: t.sendTab.connectMode.statusConnected(alias: device.alias),
    );

    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      await setPeerConnectedAndroid(true, clipboardSyncEnabled: state.clipboardSyncEnabled);
      TransferNotification.setPeerLinkActive(
        active: true,
        channelName: 'LocalSend Connect',
        title: t.sendTab.connectMode.statusConnected(alias: device.alias),
        text: t.sendTab.connectMode.clipboardSubtitleDesktop,
      );
      _startAndroidClipboardStream();
    }

    if (state.clipboardSyncEnabled) {
      await _seedClipboardHashes();
      if (_isSyncAuthorized(linkGen, syncGen, device.fingerprint)) {
        _startClipboardWatcher();
      }
    }

    _heartbeatInFlight = false;
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      final target = state.connectedDevice;
      if (target == null || _heartbeatInFlight) return;
      _heartbeatInFlight = true;
      try {
        await _sendLinkMessage(target: target, kind: 'ping', payload: const {});
        _missedHeartbeats = 0;
      } catch (e) {
        _missedHeartbeats++;
        if (_missedHeartbeats >= 3) {
          _logger.warning('Peer heartbeat lost: $e');
          await disconnect(notifyPeer: false);
          final ctx = Routerino.context;
          if (ctx.mounted) {
            ctx.showSnackBar(t.sendTab.connectMode.offline(alias: target.alias));
          }
        }
      } finally {
        _heartbeatInFlight = false;
      }
    });
  }

  void _stopActiveTimersAndStreams() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _heartbeatInFlight = false;
    _clipboardTimer?.cancel();
    _clipboardTimer = null;
    _lastAndroidClipboardTs = null;
    _suppressClipboardSyncUntil = null;
    unawaited(_androidClipboardSub?.cancel());
    _androidClipboardSub = null;
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
      unawaited(setPeerConnectedAndroid(false));
    }
  }

  Future<void> _seedClipboardHashes() async {
    try {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final snap = await readClipboardSnapshotAndroid();
        if (snap != null) {
          if (snap.timestamp > 0) {
            _lastAndroidClipboardTs = snap.timestamp;
          }
          final text = snap.text;
          if (text != null && text.isNotEmpty) {
            _lastLocalTextHash = _sha256Utf8(text);
          }
          final image = snap.imageBytes;
          if (image != null && image.isNotEmpty) {
            _lastLocalImageHash = await _hashBytesAsync(image);
          }
        }
        return;
      }

      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text;
      if (text != null && text.isNotEmpty) {
        _lastLocalTextHash = _sha256Utf8(text);
      }
      final image = await Pasteboard.image;
      if (image != null && image.isNotEmpty) {
        _lastLocalImageHash = await _hashBytesAsync(image);
      }
    } catch (e) {
      _logger.fine('Initial clipboard seed skipped: $e');
    }
  }

  void _startClipboardWatcher() {
    _clipboardTimer?.cancel();
    final interval = (!kIsWeb && defaultTargetPlatform == TargetPlatform.android)
        ? const Duration(milliseconds: 700)
        : const Duration(milliseconds: 600);
    _clipboardTimer = Timer.periodic(interval, (_) {
      if (state.connectedDevice == null || !state.clipboardSyncEnabled) return;
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android && !_appInForeground) {
        return;
      }
      unawaited(syncClipboardNow());
    });
  }

  Future<void> syncClipboardNow({bool force = false}) async {
    final target = state.connectedDevice;
    if (target == null || _clipboardPollInFlight) return;
    if (!force && !state.clipboardSyncEnabled) return;
    if (!force && _suppressClipboardSyncUntil != null && DateTime.now().isBefore(_suppressClipboardSyncUntil!)) {
      return;
    }

    final linkGen = _linkGeneration;
    final syncGen = _syncGeneration;
    _clipboardPollInFlight = true;
    try {
      String? text;
      Uint8List? rawImage;
      int androidSnapshotTs = 0;

      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final snap = await readClipboardSnapshotAndroid(sinceTimestamp: force ? null : _lastAndroidClipboardTs);
        if (snap == null) return;
        if (!force && !_isSyncAuthorized(linkGen, syncGen, target.fingerprint)) return;
        if (force && (_linkGeneration != linkGen || state.connectedDevice?.fingerprint != target.fingerprint)) return;
        if (snap.unchanged && !force) {
          if (snap.timestamp > 0) {
            _lastAndroidClipboardTs = snap.timestamp;
          }
          return;
        }
        androidSnapshotTs = snap.timestamp;
        text = snap.text;
        rawImage = snap.imageBytes;
      } else {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        text = data?.text;
        rawImage = await Pasteboard.image;
        if (!force && !_isSyncAuthorized(linkGen, syncGen, target.fingerprint)) return;
        if (force && (_linkGeneration != linkGen || state.connectedDevice?.fingerprint != target.fingerprint)) return;
      }

      var allSent = true;

      if (text != null && text.isNotEmpty) {
        final hash = _sha256Utf8(text);
        if (force || (hash != _lastLocalTextHash && hash != _lastRemoteTextHash)) {
          try {
            await _sendLinkMessage(
              target: target,
              kind: 'clipboard_text',
              payload: {'text': text, 'hash': hash},
            );
            if (_linkGeneration == linkGen && state.connectedDevice?.fingerprint == target.fingerprint) {
              _lastLocalTextHash = hash;
              state = state.copyWith(
                lastSyncStatus: t.sendTab.connectMode.statusSentText(alias: target.alias),
              );
            }
          } catch (e) {
            allSent = false;
            _logger.fine('Clipboard text send failed: $e');
          }
        }
      }

      if (rawImage != null && rawImage.isNotEmpty) {
        final prepared = await _prepareOutgoingImage(
          rawImage,
          force: force,
          lastLocalHash: _lastLocalImageHash,
          lastRemoteHash: _lastRemoteImageHash,
        );
        if (prepared != null) {
          if (!force && !_isSyncAuthorized(linkGen, syncGen, target.fingerprint)) return;
          if (force && (_linkGeneration != linkGen || state.connectedDevice?.fingerprint != target.fingerprint)) return;
          try {
            await _sendLinkMessage(
              target: target,
              kind: 'clipboard_image',
              payload: {
                'mime': 'image/png',
                'data': prepared.encoded,
                'hash': prepared.sendHash,
              },
            );
            if (_linkGeneration == linkGen && state.connectedDevice?.fingerprint == target.fingerprint) {
              _lastLocalImageHash = prepared.rawHash;
              _lastRemoteImageHash = prepared.sendHash;
              state = state.copyWith(
                lastSyncStatus: t.sendTab.connectMode.statusSentImage(alias: target.alias),
              );
            }
          } catch (e) {
            allSent = false;
            _logger.fine('Clipboard image send failed: $e');
          }
        }
      }

      if (allSent && androidSnapshotTs > 0 && _linkGeneration == linkGen && state.connectedDevice?.fingerprint == target.fingerprint) {
        _lastAndroidClipboardTs = androidSnapshotTs;
      }
    } catch (e) {
      _logger.fine('Clipboard sync cycle skipped: $e');
    } finally {
      _clipboardPollInFlight = false;
    }
  }

  void _startAndroidClipboardStream() {
    unawaited(_androidClipboardSub?.cancel());
    _androidClipboardSub = androidClipboardEventsStream().listen(
      (event) async {
        final linkGen = _linkGeneration;
        final syncGen = _syncGeneration;
        final target = state.connectedDevice;
        final type = event['type']?.toString();
        final imagePath = event['imagePath']?.toString();

        if (target == null || !state.clipboardSyncEnabled) {
          if (imagePath != null) {
            final f = File(imagePath);
            if (await f.exists()) await f.delete();
          }
          return;
        }
        if (type == 'changed') {
          if (_appInForeground) {
            unawaited(syncClipboardNow());
          }
          return;
        }
        if (type == 'quick_send') {
          final text = event['text']?.toString();
          if (text != null && text.isNotEmpty) {
            final hash = _sha256Utf8(text);
            try {
              await _sendLinkMessage(
                target: target,
                kind: 'clipboard_text',
                payload: {'text': text, 'hash': hash},
              );
              if (_isSyncAuthorized(linkGen, syncGen, target.fingerprint)) {
                _lastLocalTextHash = hash;
                state = state.copyWith(
                  lastSyncStatus: t.sendTab.connectMode.statusSentText(alias: target.alias),
                );
              }
            } catch (e) {
              _logger.fine('Quick-send clipboard text failed: $e');
            }
            return;
          }

          Uint8List? imageBytes = event['imageBytes'] is Uint8List ? event['imageBytes'] as Uint8List : null;
          if (imageBytes == null && imagePath != null) {
            final f = File(imagePath);
            if (await f.exists()) {
              try {
                imageBytes = await f.readAsBytes();
              } finally {
                await f.delete();
              }
            }
          }
          if (imageBytes != null && imageBytes.isNotEmpty) {
            final prepared = await _prepareOutgoingImage(
              imageBytes,
              force: true,
              lastLocalHash: _lastLocalImageHash,
              lastRemoteHash: _lastRemoteImageHash,
            );
            if (prepared != null && _isSyncAuthorized(linkGen, syncGen, target.fingerprint)) {
              try {
                await _sendLinkMessage(
                  target: target,
                  kind: 'clipboard_image',
                  payload: {
                    'mime': 'image/png',
                    'data': prepared.encoded,
                    'hash': prepared.sendHash,
                  },
                );
                if (_isSyncAuthorized(linkGen, syncGen, target.fingerprint)) {
                  _lastLocalImageHash = prepared.rawHash;
                  _lastRemoteImageHash = prepared.sendHash;
                  state = state.copyWith(
                    lastSyncStatus: t.sendTab.connectMode.statusSentImage(alias: target.alias),
                  );
                }
              } catch (e) {
                _logger.fine('Quick-send clipboard image failed: $e');
              }
            }
          }
        }
      },
      onError: (Object err) {
        _logger.warning('Clipboard event stream error: $err');
      },
    );
  }

  rust_http.RsHttpClient _getPinnedLinkClient(String fingerprint) {
    final sec = ref.read(securityProvider);
    final secKey = '${sec.privateKey}\n${sec.certificate}';
    final cached = _cachedLinkClient;
    if (cached != null && _cachedClientFingerprint == fingerprint && _cachedClientSecurityKey == secKey) {
      return cached;
    }
    final client = rust_http.createClient(
      privateKey: sec.privateKey,
      cert: sec.certificate,
      version: rust_http.LsHttpClientVersion.v2,
      expectedFingerprint: fingerprint,
      timeoutMs: _linkRequestTimeoutMs,
    );
    _cachedLinkClient = client;
    _cachedClientFingerprint = fingerprint;
    _cachedClientSecurityKey = secKey;
    return client;
  }

  Future<void> _sendLinkMessage({
    required Device target,
    required String kind,
    required Map<String, dynamic> payload,
  }) async {
    final ip = target.ip;
    if (ip == null) {
      throw StateError('Target device has no IP address');
    }

    final originDevice = ref.read(deviceFullInfoProvider);
    final infoDto = rust_model.RegisterDto(
      alias: originDevice.alias,
      version: originDevice.version,
      deviceModel: originDevice.deviceModel,
      deviceType: originDevice.deviceType.toRust(),
      token: originDevice.fingerprint,
      port: originDevice.port,
      protocol: originDevice.https ? rust_model.ProtocolType.https : rust_model.ProtocolType.http,
      hasWebInterface: originDevice.download,
    );

    final client = _getPinnedLinkClient(target.fingerprint);
    final cancelToken = rust_cancel.createCancellationToken();
    await client.sendLinkMessage(
      protocol: target.getProtocolType(),
      ip: ip,
      port: target.port,
      info: infoDto,
      kind: kind,
      payload: jsonEncode(payload),
      cancelToken: cancelToken,
    );
  }

  String _sha256Utf8(String text) => sha256.convert(utf8.encode(text)).toString();
}
