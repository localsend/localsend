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
  static const _defaultPrefix = 'flutter.';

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
  Future<bool> clear() async {
    final updated = Map<String, Object>.from(_cache)..removeWhere((key, _) => key.startsWith(_defaultPrefix));
    _write(updated);
    _cache
      ..clear()
      ..addAll(updated);
    return true;
  }

  @override
  Future<Map<String, Object>> getAll() async {
    return {
      for (final entry in _cache.entries)
        if (entry.key.startsWith(_defaultPrefix)) entry.key: entry.value,
    };
  }

  Map<String, Object> _getAll() {
    final List<int> bytes;
    try {
      bytes = _file.readAsBytesSync();
    } on PathNotFoundException {
      return {};
    }
    if (bytes.isEmpty) {
      return {};
    }

    try {
      final content = utf8.decode(bytes).trim();
      if (content.isEmpty) {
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
  Future<bool> remove(String key) async {
    final updated = Map<String, Object>.from(_cache)..remove(key);
    _write(updated);
    _cache.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    final updated = Map<String, Object>.from(_cache)..[key] = value;
    _write(updated);
    _cache[key] = value;
    return true;
  }

  void _write(Map<String, Object> data) {
    final parent = _file.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }

    final isPosix = Platform.isLinux || Platform.isMacOS;
    final existingStat = isPosix ? _file.statSync() : null;
    final existingMode = existingStat != null && existingStat.type == FileSystemEntityType.file ? existingStat.mode & 0x1FF : null;
    final encoded = (beautify ? _beautyEncoder : _encoder).convert(data);
    final tempFile = File('${_file.path}.tmp');
    var createdTempFile = false;
    try {
      final tempType = FileSystemEntity.typeSync(tempFile.path, followLinks: false);
      if (tempType == FileSystemEntityType.link) {
        Link(tempFile.path).deleteSync();
      } else if (tempType == FileSystemEntityType.file) {
        tempFile.deleteSync();
      }
      tempFile.createSync(exclusive: true);
      createdTempFile = true;

      int? stagedMode;
      if (isPosix) {
        _chmod(tempFile.path, 0x180);
        final stagedStat = tempFile.statSync();
        if (FileSystemEntity.typeSync(tempFile.path, followLinks: false) != FileSystemEntityType.file ||
            stagedStat.type != FileSystemEntityType.file) {
          throw FileSystemException('Staging preferences file is not a regular file', tempFile.path);
        }
        stagedMode = stagedStat.mode & 0x1FF;
        // Refuse to widen group/other bits over a more restrictive target; fixed-mask mounts (e.g. FAT32/exFAT) share the same mode.
        if (existingMode != null && (stagedMode & ~existingMode & 0x3F) != 0) {
          throw FileSystemException('Could not preserve restricted permissions on preferences file', _file.path);
        }
      }
      tempFile.writeAsStringSync(encoded, flush: true);
      if (existingMode != null && stagedMode != existingMode) {
        _chmod(tempFile.path, existingMode);
      }
      // Flushing the temp file before renaming prevents partial writes from reaching the target;
      // Dart does not expose directory fsync, so durability across sudden power loss is not guaranteed.
      tempFile.renameSync(_file.path);
    } catch (_) {
      if (createdTempFile) {
        try {
          if (FileSystemEntity.typeSync(tempFile.path, followLinks: false) == FileSystemEntityType.file) {
            tempFile.deleteSync();
          }
        } catch (_) {}
      }
      rethrow;
    }
  }

  void _chmod(String filePath, int mode) {
    try {
      final result = Process.runSync('chmod', [mode.toRadixString(8).padLeft(4, '0'), '--', filePath]);
      if (result.exitCode != 0) {
        _logger.warning('chmod exited with ${result.exitCode} for $filePath: ${result.stderr.toString().trim()}');
      }
    } on ProcessException catch (e) {
      _logger.warning('Failed to set permissions on $filePath', e);
    }
  }
}
