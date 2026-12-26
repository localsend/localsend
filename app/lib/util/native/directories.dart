import 'dart:io' show Directory, FileSystemException, Platform;

import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart';
import 'package:path_provider/path_provider.dart' as path;

Future<String> getDefaultDestinationDirectory() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      return await getDownloadsDirectoryAndroid() ?? '/storage/emulated/0/Download';
    case TargetPlatform.iOS:
      return (await path.getApplicationDocumentsDirectory()).path;
    case TargetPlatform.linux:
    case TargetPlatform.macOS:
    case TargetPlatform.windows:
    case TargetPlatform.fuchsia:
      var downloadDir = await path.getDownloadsDirectory();
      if (downloadDir == null) {
        if (defaultTargetPlatform == TargetPlatform.windows) {
          downloadDir = Directory('${Platform.environment['HOMEPATH']}/Downloads');
          if (!downloadDir.existsSync()) {
            downloadDir = Directory(Platform.environment['HOMEPATH']!);
          }
        } else {
          downloadDir = Directory('${Platform.environment['HOME']}/Downloads');
          if (!downloadDir.existsSync()) {
            downloadDir = Directory(Platform.environment['HOME']!);
          }
        }
      }
      try {
        // Downloads may be a link, including the macOS sandbox Downloads folder.
        return normalizeDirectoryPath(await downloadDir.resolveSymbolicLinks());
      } on FileSystemException {
        // Keep the path from the platform provider if it cannot be resolved.
      }
      return normalizeDirectoryPath(downloadDir.path);
  }
}

/// Uses forward slashes on Windows.
/// Elsewhere a backslash is a normal character in a folder name, so it is kept.
String normalizeDirectoryPath(String path) {
  return defaultTargetPlatform == TargetPlatform.windows ? path.replaceAll('\\', '/') : path;
}

Future<String> getCacheDirectory() async {
  final dir = await path.getTemporaryDirectory();
  await dir.create(recursive: true);
  return dir.path;
}
