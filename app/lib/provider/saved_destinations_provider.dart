import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

/// Stores the list of frequently used / starred destination folders.
/// Changes are automatically persisted to device storage.
final savedDestinationsProvider = ReduxProvider<SavedDestinationsService, List<String>>((ref) {
  return SavedDestinationsService(ref.read(persistenceProvider));
});

class SavedDestinationsService extends ReduxNotifier<List<String>> {
  final PersistenceService _persistence;

  SavedDestinationsService(this._persistence);

  @override
  List<String> init() => List<String>.unmodifiable(_persistence.getSavedDestinations());
}

/// Adds a destination folder path to the saved list if not already present.
class AddSavedDestinationAction extends AsyncReduxAction<SavedDestinationsService, List<String>> {
  final String path;

  AddSavedDestinationAction(this.path);

  @override
  Future<List<String>> reduce() async {
    if (path.isEmpty || state.contains(path)) {
      return state;
    }
    final updated = List<String>.unmodifiable([
      ...state,
      path,
    ]);
    await notifier._persistence.setSavedDestinations(updated);
    return updated;
  }
}

/// Removes a destination folder path from the saved list.
class RemoveSavedDestinationAction extends AsyncReduxAction<SavedDestinationsService, List<String>> {
  final String path;

  RemoveSavedDestinationAction(this.path);

  @override
  Future<List<String>> reduce() async {
    final index = state.indexOf(path);
    if (index == -1) {
      return state;
    }
    final updated = List<String>.unmodifiable(
      <String>[
        ...state,
      ]..removeAt(index),
    );
    await notifier._persistence.setSavedDestinations(updated);
    return updated;
  }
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

  final name = segments.last;
  final hasDuplicateName = allPaths.any((other) {
    if (other == path) {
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
      if (other == path) {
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
    final decoded = Uri.decodeComponent(path);
    final colonIndex = decoded.lastIndexOf(':');
    final suffix = colonIndex != -1 ? decoded.substring(colonIndex + 1) : decoded;
    return suffix.split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty).toList();
  }
  final segments = path.split(RegExp(r'[/\\]+')).where((s) => s.isNotEmpty).toList();
  // Treat bare Windows drive root like "C:\" as root (fall back to full path).
  if (segments.length == 1 && RegExp(r'^[A-Za-z]:$').hasMatch(segments.first)) {
    return const [];
  }
  return segments;
}
