import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:localsend_isolates/util/logger.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path_provider_foundation/path_provider_foundation.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:wechat_assets_picker/wechat_assets_picker.dart';

final _logger = Logger('ClearCacheAction');
final _webDownloadTempFileName = RegExp(r'^web-download-[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$');

/// Clears the cache.
/// It runs on a separate isolate to avoid blocking the UI.
class ClearCacheAction extends AsyncGlobalAction {
  @override
  Future<void> reduce() async {
    // The token statement must be outside the lambda because it must be executed on the root isolate.
    final token = ServicesBinding.rootIsolateToken!;
    await Isolate.run(() => _clear(token));
  }
}

Future<void> _clear(RootIsolateToken token) async {
  initLogger(Level.ALL);
  BackgroundIsolateBinaryMessenger.ensureInitialized(token);

  final futures = (
    checkPlatform([TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.macOS]) ? FilePicker.clearTemporaryFiles() : Future.value(),
    checkPlatform([TargetPlatform.iOS, TargetPlatform.android, TargetPlatform.macOS]) ? PhotoManager.clearFileCache() : Future.value(),
    checkPlatform([TargetPlatform.iOS, TargetPlatform.android]) ? getTemporaryDirectory().then(clearTemporaryCacheFiles) : Future.value(),
    checkPlatform([TargetPlatform.linux, TargetPlatform.windows, TargetPlatform.macOS])
        ? getCacheDirectory().then((path) => clearWebDownloadTempFiles(Directory(path)))
        : Future.value(),
    checkPlatform([TargetPlatform.iOS])
        ? PathProviderFoundation()
              .getContainerPath(
                appGroupIdentifier: 'group.org.localsend.localsendApp',
              )
              .then((directoryPath) async {
                if (directoryPath == null) {
                  _logger.warning('Failed to get app group directory');
                  return;
                }

                final directory = Directory(directoryPath);

                // delete contents of the directory (only files, not directories)
                await for (final entry in directory.list(recursive: false, followLinks: false)) {
                  if (entry is File && !entry.path.fileName.startsWith('.')) {
                    _logger.info('Deleting ${entry.path}');
                    entry.deleteSync();
                  }
                }
              })
        : Future.value(),
  ).wait;

  try {
    await futures;
  } catch (e) {
    _logger.warning('Failed to clear cache: $e');
  }
}

Future<void> clearTemporaryCacheFiles(Directory cacheDir) async {
  await for (final event in cacheDir.list()) {
    if (event is File) {
      try {
        await event.delete();
      } catch (error) {
        _logger.warning('Failed to delete cache file: $error');
      }
    }
  }
}

Future<void> clearWebDownloadTempFiles(Directory cacheDir) async {
  await for (final event in cacheDir.list(followLinks: false)) {
    if (event is File && _webDownloadTempFileName.hasMatch(event.path.fileName)) {
      try {
        await event.delete();
      } catch (error) {
        _logger.warning('Failed to delete web download file: $error');
      }
    }
  }
}
