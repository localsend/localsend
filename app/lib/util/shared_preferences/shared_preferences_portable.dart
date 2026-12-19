import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/util/shared_preferences/shared_preferences_file.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as path;

final _logger = Logger('SharedPreferencesPortable');

/// Stores portable settings next to the executable.
class SharedPreferencesPortable extends SharedPreferencesFile {
  SharedPreferencesPortable._(String filePath) : super(filePath: filePath, beautify: true);

  static SharedPreferencesPortable? tryCreate({String? executablePath}) {
    final settingsPath = buildSettingsPath(
      executablePath: executablePath ?? _resolveExecutable(),
      fallbackDirectory: () => Directory.current.path,
    );
    if (File(settingsPath).existsSync()) {
      return SharedPreferencesPortable._(settingsPath);
    }

    // Windows ZIPs ship a marker so extracting an update never replaces settings.json.
    final marker = File(path.join(path.dirname(settingsPath), 'localsend.portable'));
    if (defaultTargetPlatform != TargetPlatform.windows || !marker.existsSync()) {
      return null;
    }

    // Scoop persists settings.json as a directory on a fresh install if the ZIP omits the file.
    final file = File(Directory(settingsPath).existsSync() ? path.join(settingsPath, 'settings.json') : settingsPath);
    try {
      // Create the file before selecting this store so a read-only folder can fall back to AppData.
      file.createSync();
    } on FileSystemException catch (e) {
      _logger.warning('Could not create portable settings, using the default location', e);
      return null;
    }
    return SharedPreferencesPortable._(file.path);
  }
}

/// Returns [Platform.resolvedExecutable], or null when the VM cannot resolve it.
/// The getter throws a [TypeError] on some virtual disks (e.g. an ImDisk RAM disk),
/// where reading it would crash the app before it even starts.
/// See https://github.com/localsend/localsend/issues/3021
/// and https://github.com/dart-lang/sdk/issues/53424
String? _resolveExecutable() {
  try {
    final executablePath = Platform.resolvedExecutable;
    return executablePath.isEmpty ? null : executablePath;
  } catch (e) {
    _logger.warning('Could not resolve the executable path', e);
    return null;
  }
}

/// Returns the absolute path to the settings.json file next to [executablePath],
/// falling back to [fallbackDirectory] when the executable path is unknown.
/// [fallbackDirectory] is only called when the fallback is actually taken.
@visibleForTesting
String buildSettingsPath({
  required String? executablePath,
  required String Function() fallbackDirectory,
}) {
  final directory = executablePath == null ? fallbackDirectory() : File(executablePath).parent.path;
  return path.join(directory, 'settings.json');
}
