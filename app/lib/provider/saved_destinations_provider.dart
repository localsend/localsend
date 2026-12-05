import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/native/macos_channel.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Stores the list of frequently used / starred destination folders.
/// Changes are automatically persisted to device storage.
final savedDestinationsProvider = ReduxProvider<SavedDestinationsService, List<String>>((ref) {
  return SavedDestinationsService(ref.read(persistenceProvider));
});

class SavedDestinationsService extends ReduxNotifier<List<String>> {
  final PersistenceService _persistence;
  final Future<void> Function(String path) _persistMacOsAccess;
  final Future<void> Function(String path) _removeMacOsAccess;
  final Future<bool> Function(String path) _restoreMacOsAccess;

  Future<void> _mutationQueue = Future.value();
  late List<String> _latestState;

  SavedDestinationsService(
    this._persistence, {
    Future<void> Function(String path)? persistMacOsAccess,
    Future<void> Function(String path)? removeMacOsAccess,
    Future<bool> Function(String path)? restoreMacOsAccess,
  }) : _persistMacOsAccess = persistMacOsAccess ?? persistSavedDestinationFolderAccess,
       _removeMacOsAccess = removeMacOsAccess ?? removeSavedDestinationFolderAccess,
       _restoreMacOsAccess = restoreMacOsAccess ?? restoreSavedDestinationFolderAccess;

  @override
  List<String> init() {
    final normalized = <String>[];
    for (final raw in _persistence.getSavedDestinations()) {
      final path = normalizeSavedDestinationPath(raw);
      if (path.isNotEmpty && !normalized.contains(path)) {
        normalized.add(path);
      }
    }
    _latestState = List<String>.unmodifiable(normalized);
    return _latestState;
  }

  /// Restores sandboxed macOS folder access for a saved destination before selecting it.
  /// Always returns `true` on non-macOS platforms.
  Future<bool> restoreDestinationAccess(String path) async {
    if (defaultTargetPlatform != TargetPlatform.macOS) {
      return true;
    }
    final normalized = normalizeSavedDestinationPath(path);
    return await _restoreMacOsAccess(normalized);
  }

  Future<List<String>> _enqueue(Future<List<String>> Function(List<String> current) operation) {
    final completer = Completer<List<String>>();
    _mutationQueue = _mutationQueue.then((_) async {
      try {
        final next = await operation(_latestState);
        _latestState = next;
        completer.complete(next);
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }
}

/// Adds a destination folder path to the saved list if not already present.
class AddSavedDestinationAction extends AsyncReduxAction<SavedDestinationsService, List<String>> {
  final String path;

  AddSavedDestinationAction(this.path);

  @override
  Future<List<String>> reduce() {
    return notifier._enqueue((current) async {
      final normalized = normalizeSavedDestinationPath(path);
      if (normalized.isEmpty || current.contains(normalized)) {
        return current;
      }
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        await notifier._persistMacOsAccess(normalized);
      }
      final updated = List<String>.unmodifiable([
        ...current,
        normalized,
      ]);
      await notifier._persistence.setSavedDestinations(updated);
      return updated;
    });
  }
}

/// Removes a destination folder path from the saved list.
class RemoveSavedDestinationAction extends AsyncReduxAction<SavedDestinationsService, List<String>> {
  final String path;

  RemoveSavedDestinationAction(this.path);

  @override
  Future<List<String>> reduce() {
    return notifier._enqueue((current) async {
      final normalized = normalizeSavedDestinationPath(path);
      final index = current.indexOf(normalized);
      if (index == -1) {
        return current;
      }
      final updated = List<String>.unmodifiable(
        <String>[
          ...current,
        ]..removeAt(index),
      );
      await notifier._persistence.setSavedDestinations(updated);
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        try {
          await notifier._removeMacOsAccess(normalized);
        } catch (_) {
          // Best-effort cleanup of bookmark after preference removal.
        }
      }
      return updated;
    });
  }
}

bool _isWindowsPath(String path) {
  return RegExp(r'^[A-Za-z]:[/\\]').hasMatch(path) || path.startsWith(r'\\');
}

/// Normalizes a destination path so session paths and saved entries use a
/// consistent separator form (notably on Windows, where session paths use `/`).
String normalizeSavedDestinationPath(String path) {
  if (path.isEmpty) {
    return path;
  }
  if (path.startsWith('content://')) {
    return path;
  }
  if (_isWindowsPath(path)) {
    var normalized = path.replaceAll('\\', '/');
    while (normalized.length > 3 && normalized.endsWith('/')) {
      normalized = normalized.substring(0, normalized.length - 1);
    }
    return normalized;
  }
  var normalized = path;
  while (normalized.length > 1 && normalized.endsWith('/')) {
    normalized = normalized.substring(0, normalized.length - 1);
  }
  return normalized;
}

/// Formats a compact display label for a saved destination [path].
///
/// Uses the last path segment by default, disambiguating with the parent
/// segment when another entry in [allPaths] shares the same folder name.
String formatSavedDestinationLabel(String path, List<String> allPaths) {
  final segments = _pathSegments(path);
  if (segments.isEmpty) {
    return path;
  }

  final normalizedPath = normalizeSavedDestinationPath(path);
  final name = segments.last;
  final hasDuplicateName = allPaths.any((other) {
    if (normalizeSavedDestinationPath(other) == normalizedPath) {
      return false;
    }
    final otherSegments = _pathSegments(other);
    return otherSegments.isNotEmpty && otherSegments.last == name;
  });

  if (!hasDuplicateName) {
    return name;
  }

  if (segments.length >= 2) {
    final parentAndName = '${segments[segments.length - 2]}/$name';
    final hasDuplicateParentAndName = allPaths.any((other) {
      if (normalizeSavedDestinationPath(other) == normalizedPath) {
        return false;
      }
      final otherSegments = _pathSegments(other);
      return otherSegments.length >= 2 && '${otherSegments[otherSegments.length - 2]}/${otherSegments.last}' == parentAndName;
    });
    if (!hasDuplicateParentAndName) {
      return parentAndName;
    }
  }

  return path;
}

List<String> _pathSegments(String path) {
  if (path.startsWith('content://')) {
    const treeMarker = '/tree/';
    final treeIndex = path.indexOf(treeMarker);
    if (treeIndex != -1) {
      final afterTree = path.substring(treeIndex + treeMarker.length);
      final nextSlash = afterTree.indexOf('/');
      final encodedTreeId = nextSlash == -1 ? afterTree : afterTree.substring(0, nextSlash);
      final decodedTreeId = Uri.decodeComponent(encodedTreeId);
      final delimiterIndex = decodedTreeId.indexOf(':');
      final relativePath = delimiterIndex != -1 ? decodedTreeId.substring(delimiterIndex + 1) : decodedTreeId;
      return relativePath.split('/').where((s) => s.isNotEmpty).toList();
    }
    final decoded = Uri.decodeComponent(path);
    return decoded.split('/').where((s) => s.isNotEmpty).toList();
  }
  if (_isWindowsPath(path)) {
    final segments = path.split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty).toList();
    // Treat bare Windows drive root like "C:\" or "C:/" as root (fall back to full path).
    if (segments.length == 1 && RegExp(r'^[A-Za-z]:$').hasMatch(segments.first)) {
      return const [];
    }
    return segments;
  }
  return path.split('/').where((s) => s.isNotEmpty).toList();
}
