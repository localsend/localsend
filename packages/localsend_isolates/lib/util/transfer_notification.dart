import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:localsend_isolates/util/file_speed_helper.dart';
import 'package:localsend_isolates/util/foreground_service.dart';
import 'package:localsend_isolates/util/notification_strings.dart';

/// Drives the single foreground service notification on behalf of all running transfers.
///
/// There is one notification but there can be several transfers: receiving is limited to one
/// session, sending is not, and both directions can run at the same time. So the service is
/// reference counted here - it starts with the first transfer, ends with the last one, and the
/// notification shows the sum of everything in flight.
class TransferNotification {
  TransferNotification._();

  static final _transfers = <String, _Transfer>{};
  static NotificationStrings? _strings;
  static bool _peerLinkActive = false;
  static String? _peerLinkChannelName;
  static String? _peerLinkTitle;
  static String? _peerLinkText;

  /// Injects the translated strings. Must be called before the first transfer starts.
  /// The locale is pinned on app start, so one call is enough.
  static void init(NotificationStrings strings) {
    _strings = strings;
  }

  /// Whether [update] would reach the notification, so that callers can skip summing up the
  /// progress of every file for an update that gets throttled away.
  ///
  /// While several transfers run, they take turns passing this check, which means each of them
  /// refreshes its share of the total a bit less often. The numbers stay close enough: every
  /// running transfer reports progress continuously.
  static bool get shouldUpdate => ForegroundService.shouldUpdateNotification;

  /// Updates foreground service lease for an active peer link without disrupting transfers.
  static void setPeerLinkActive({
    required bool active,
    String? channelName,
    String? title,
    String? text,
  }) {
    _peerLinkActive = active;
    if (active) {
      _peerLinkChannelName = channelName ?? _peerLinkChannelName ?? 'LocalSend Connect';
      _peerLinkTitle = title ?? _peerLinkTitle ?? 'LocalSend Connect';
      _peerLinkText = text ?? _peerLinkText ?? '';
      if (_transfers.isEmpty) {
        ForegroundService.start(
          channelName: _peerLinkChannelName!,
          title: _peerLinkTitle!,
          text: _peerLinkText!,
        );
      }
      return;
    }

    _peerLinkChannelName = null;
    _peerLinkTitle = null;
    _peerLinkText = null;
    if (_transfers.isEmpty) {
      ForegroundService.stop();
    }
  }

  /// Registers a transfer, starting the service if it is the first one.
  ///
  /// Must be called while the app is in the foreground: Android 12+ rejects starting a foreground
  /// service from the background.
  static void start({required String sessionId, required bool receiving}) {
    if (_transfers.containsKey(sessionId)) {
      return;
    }

    final shouldStart = _transfers.isEmpty && !_peerLinkActive;
    _transfers[sessionId] = _Transfer(receiving: receiving);

    if (shouldStart) {
      ForegroundService.start(
        channelName: _requiredStrings.titleReceiving,
        title: _title(),
        text: _text(),
      );
    } else if (_peerLinkActive && _transfers.length == 1) {
      ForegroundService.updateNotification(title: _title(), text: _text());
    }
  }

  /// Reports the progress of a single transfer and refreshes the notification.
  /// Unknown sessions are ignored, so a late progress event cannot revive a finished transfer.
  static void update({
    required String sessionId,
    required int currentBytes,
    required int totalBytes,
    required int? startTime,
    required int? endTime,
  }) {
    final transfer = _transfers[sessionId];
    if (transfer == null) {
      return;
    }

    transfer.currentBytes = currentBytes;
    transfer.totalBytes = totalBytes;
    transfer.speedInBytes = measureSpeed(startTime: startTime, endTime: endTime, bytes: currentBytes);

    ForegroundService.updateNotification(title: _title(), text: _text());
  }

  /// Unregisters a transfer, stopping the service once the last one is gone.
  static void stop(String sessionId) {
    if (_transfers.remove(sessionId) == null) {
      return;
    }

    if (_transfers.isEmpty) {
      if (_peerLinkActive) {
        ForegroundService.updateNotification(
          title: _peerLinkTitle ?? 'LocalSend Connect',
          text: _peerLinkText ?? '',
        );
      } else {
        ForegroundService.stop();
      }
    } else {
      ForegroundService.updateNotification(title: _title(), text: _text());
    }
  }

  static NotificationStrings get _requiredStrings {
    final strings = _strings;
    if (strings == null) {
      throw StateError('TransferNotification.init() must be called before a transfer starts');
    }
    return strings;
  }

  static String _title() {
    final receiving = _transfers.values.any((transfer) => transfer.receiving);
    final sending = _transfers.values.any((transfer) => !transfer.receiving);
    final strings = _requiredStrings;

    if (receiving && sending) {
      return '${strings.titleReceiving} · ${strings.titleSending}';
    }
    return receiving ? strings.titleReceiving : strings.titleSending;
  }

  /// The combined progress of all running transfers:
  /// 42% (1.2 MB / 3.4 MB)
  /// 0:45 · 1.2 MB/s
  static String _text() {
    int currentBytes = 0;
    int totalBytes = 0;
    int? speedInBytes;
    for (final transfer in _transfers.values) {
      currentBytes += transfer.currentBytes;
      totalBytes += transfer.totalBytes;
      final speed = transfer.speedInBytes;
      if (speed != null) {
        speedInBytes = (speedInBytes ?? 0) + speed;
      }
    }

    final percentage = totalBytes == 0 ? 0 : (100 * currentBytes / totalBytes).floor();
    final text = StringBuffer('$percentage% (${currentBytes.asReadableFileSize} / ${totalBytes.asReadableFileSize})');

    if (speedInBytes != null) {
      text.write('\n${getRemainingTime(bytesPerSeconds: speedInBytes, remainingBytes: totalBytes - currentBytes, strings: _requiredStrings)}');
      text.write(' · ${speedInBytes.asReadableFileSize}/s');
    }

    return text.toString();
  }
}

class _Transfer {
  final bool receiving;
  int currentBytes = 0;
  int totalBytes = 0;
  int? speedInBytes;

  _Transfer({required this.receiving});
}
