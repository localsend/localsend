import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/native/macos_channel.dart' as macos_channel;
import 'package:logging/logging.dart';

final _logger = Logger('ClipboardHelper');

/// Copies the received image at [filePath] to the system clipboard.
/// Currently supported on macOS.
Future<bool> copyImageToClipboard(String filePath) async {
  if (defaultTargetPlatform != TargetPlatform.macOS || filePath.isEmpty) {
    return false;
  }
  try {
    return await macos_channel.copyImageToClipboard(filePath);
  } catch (e, st) {
    _logger.warning('Failed to copy image to clipboard: $filePath', e, st);
    return false;
  }
}
