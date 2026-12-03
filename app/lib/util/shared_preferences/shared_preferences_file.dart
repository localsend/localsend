import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _beautyEncoder = JsonEncoder.withIndent('  ');
const _encoder = JsonEncoder();
final _logger = Logger('SharedPreferencesFile');

/// Custom implementation of SharedPreferencesStorePlatform
/// that uses a custom file.
class SharedPreferencesFile extends SharedPreferencesStorePlatform {
  final File _file;
  final bool beautify;

  SharedPreferencesFile({
    required String filePath,
    this.beautify = false,
  }) : _file = File(filePath);

  late final Map<String, Object> _cache = _getAll();

  bool exists() {
    return _file.existsSync();
  }

  String getPath() {
    return _file.path;
  }

  @override
  Future<bool> clear() {
    final cache = _cache;
    _write({});
    cache.clear();
    return Future.value(true);
  }

  @override
  Future<Map<String, Object>> getAll() async {
    return Map<String, Object>.from(_cache);
  }

  Map<String, Object> _getAll() {
    if (!_file.existsSync()) {
      return {};
    }

    final bytes = _file.readAsBytesSync();
    if (bytes.isEmpty) {
      return {};
    }

    try {
      final content = utf8.decode(bytes);
      if (content.trim().isEmpty) {
        return {};
      }
      final decoded = json.decode(content);
      if (decoded is! Map) {
        throw const FormatException('Preferences file does not contain a JSON object');
      }
      final result = <String, Object>{};
      for (final entry in decoded.entries) {
        if (entry.key is String && entry.value != null) {
          result[entry.key as String] = entry.value as Object;
        }
      }
      return result;
    } on FormatException catch (e) {
      _logger.warning('Corrupted preferences file at ${_file.path}, resetting to defaults', e);
      _backupCorruptedFile();
      return {};
    }
  }

  void _backupCorruptedFile() {
    final backupPath = '${_file.path}.corrupted';
    try {
      _file.renameSync(backupPath);
      _logger.info('Moved corrupted preferences file to $backupPath');
    } catch (e) {
      _logger.warning('Failed to move corrupted preferences file to $backupPath', e);
    }
  }

  @override
  Future<bool> remove(String key) {
    final updated = Map<String, Object>.from(_cache)..remove(key);
    _write(updated);
    _cache.remove(key);
    return Future.value(true);
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    final updated = Map<String, Object>.from(_cache)..[key] = value;
    _write(updated);
    _cache[key] = value;
    return Future.value(true);
  }

  void _write(Map<String, dynamic> data) {
    final parent = _file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }

    final isPosix = Platform.isLinux || Platform.isMacOS;
    final existingMode = isPosix && _file.existsSync() ? _file.statSync().mode & 0x1FF : null;
    final encoded = (beautify ? _beautyEncoder : _encoder).convert(data);
    final tempFile = File('${_file.path}.tmp');
    try {
      tempFile.createSync();
      if (isPosix) {
        _chmod(tempFile.path, 0x180);
      }
      tempFile.writeAsStringSync(encoded, flush: true);
      if (existingMode != null && existingMode != 0x180) {
        _chmod(tempFile.path, existingMode);
      }
      tempFile.renameSync(_file.path);
    } catch (_) {
      try {
        if (tempFile.existsSync()) {
          tempFile.deleteSync();
        }
      } catch (_) {}
      rethrow;
    }
  }

  void _chmod(String filePath, int mode) {
    try {
      Process.runSync('chmod', [mode.toRadixString(8).padLeft(4, '0'), filePath]);
    } on ProcessException catch (e) {
      _logger.warning('Failed to set permissions on $filePath', e);
    }
  }
}
