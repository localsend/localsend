import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:localsend_isolates/rust/api/filename.dart' as rust_filename;
import 'package:localsend_isolates/util/android_channel.dart' as android_channel;
import 'package:localsend_isolates/util/content_uri_helper.dart';
import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

final _logger = Logger('FileSaver');
const _maxCollisionAttempts = 1000;
int _probeCounter = 0;

class _DirectoryScopeState {
  /// Maps an incoming sanitized top-level folder name to the resolved
  /// top-level folder name for this parent destination (e.g. `Folder` -> `Folder (2)`).
  final Map<String, String> resolvedRootFolders = {};

  /// Maps a selected destination root folder name to the incoming root folder
  /// name that claimed it, preventing cross-root collisions.
  final Map<String, String> destinationRootOwners = {};

  /// Synchronizes concurrent uploads resolving the same incoming root folder.
  final Map<String, Future<String>> inFlightRootResolutions = {};

  /// Tracks created relative SAF/filesystem directory paths for this destination.
  final Set<String> createdDirectories = {};

  /// Maps a SAF relative directory path to its resolved Android document URI.
  final Map<String, String> resolvedSafDirectoryUris = {};

  /// Synchronizes concurrent SAF directory creation per relative directory path.
  final Map<String, Future<String>> inFlightSafDirectories = {};

  /// Maps a SAF root directory name to the incoming root folder that owns it.
  final Map<String, String> safDirectoryOwners = {};
}

/// Session-scoped directory and collision resolution state shared across all
/// files of a receive session so files belonging to the same incoming folder
/// land consistently under the same resolved root directory per destination.
class ReceiveDirectoryState {
  final Map<String, List<List<String>>> _sessionPrefixesByRoot = {};
  final Set<String> _sessionRootFolders = {};
  final Map<String, _DirectoryScopeState> _scopes = {};
  final Set<String> createdDirectories;

  ReceiveDirectoryState({
    Iterable<String> sessionFileNames = const [],
    Set<String>? createdDirectories,
  }) : createdDirectories = createdDirectories ?? {} {
    _indexSessionPaths(sessionFileNames);
  }

  void _indexSessionPaths(Iterable<String> names) {
    final seenKeysByRoot = <String, Set<String>>{};
    for (final name in names) {
      final List<String> components;
      try {
        components = sanitizeRelativeName(name);
      } catch (_) {
        // Traversal or invalid paths are rejected individually during target prep.
        continue;
      }
      if (components.length <= 1) {
        continue;
      }

      final topFolder = components.first;
      _sessionRootFolders.add(topFolder);
      final prefixes = _sessionPrefixesByRoot.putIfAbsent(topFolder, () => []);
      final seenKeys = seenKeysByRoot.putIfAbsent(topFolder, () => {});
      for (int len = 1; len < components.length; len++) {
        final prefix = components.sublist(0, len);
        if (seenKeys.add(prefix.join('/'))) {
          prefixes.add(prefix);
        }
      }
    }

    for (final prefixes in _sessionPrefixesByRoot.values) {
      prefixes.sort((a, b) => a.length.compareTo(b.length));
    }
  }

  _DirectoryScopeState _scopeFor(String parentDirectory) {
    final key = parentDirectory.startsWith('content://') ? parentDirectory : p.normalize(parentDirectory);
    return _scopes.putIfAbsent(key, _DirectoryScopeState.new);
  }

  /// Returns an unmodifiable view of cached incoming-root -> destination-root
  /// mappings resolved for [parentDirectory].
  Map<String, String> resolvedRootFoldersFor(String parentDirectory) {
    return Map.unmodifiable(_scopeFor(parentDirectory).resolvedRootFolders);
  }

  /// Returns all unique directory prefix chains under [topFolder] required by
  /// [sessionFileNames] plus [extraComponents], sorted shallowest-first.
  List<List<String>> directoryPrefixesForRoot(String topFolder, List<String> extraComponents) {
    final indexed = _sessionPrefixesByRoot[topFolder];
    if (extraComponents.length <= 1 || extraComponents.first != topFolder) {
      return indexed ?? const [];
    }

    final result = indexed == null ? <List<String>>[] : List<List<String>>.from(indexed);
    final seen = {for (final prefix in result) prefix.join('/')};
    var added = false;
    for (int len = 1; len < extraComponents.length; len++) {
      final prefix = extraComponents.sublist(0, len);
      if (seen.add(prefix.join('/'))) {
        result.add(prefix);
        added = true;
      }
    }
    if (added) {
      result.sort((a, b) => a.length.compareTo(b.length));
    }
    return result;
  }
}

/// Where an incoming file should be written to.
/// The actual writing is done by the Rust server which receives either a
/// plain file [path] or a writable [fileDescriptor] (Android SAF).
class FileSaveTarget {
  /// The path to write the file to. `null` when [fileDescriptor] is used.
  final String? path;

  /// A writable file descriptor (Android SAF). `null` when [path] is used.
  final int? fileDescriptor;

  /// The path or content URI of the destination, used for the history
  /// and to locate the file after it has been written.
  final String displayPath;

  FileSaveTarget({
    required this.path,
    required this.fileDescriptor,
    required this.displayPath,
  });
}

/// Prepares the destination for an incoming file with [fileName].
///
/// When [saveToGallery] is true, the file is first written to the
/// [cacheDirectory]; call [saveCachedFileToGallery] after the file has been
/// written.
///
/// On Android, destinations that cannot be written directly (SAF content URIs
/// and SD cards) are created via the Storage Access Framework and a writable
/// file descriptor is returned instead of a path.
Future<FileSaveTarget> prepareFileSaveTarget({
  required String destinationDirectory,
  required String cacheDirectory,
  required String fileName,
  required bool saveToGallery,
  required Set<String> createdDirectories,
  ReceiveDirectoryState? directoryState,
  int? androidSdkInt,
}) async {
  final parentDirectory = saveToGallery ? cacheDirectory : destinationDirectory;
  final effectiveDirectoryState = directoryState ?? ReceiveDirectoryState(createdDirectories: createdDirectories);

  final (destinationPath, documentUri, finalName) = await digestFilePathAndPrepareDirectory(
    parentDirectory: parentDirectory,
    fileName: fileName,
    createdDirectories: effectiveDirectoryState.createdDirectories,
    directoryState: effectiveDirectoryState,
  );

  // When saveToGallery is enabled, the cache directory is used so SAF is not needed
  if (!saveToGallery && androidSdkInt != null) {
    String? parentUri;
    if (documentUri != null || destinationPath.startsWith('content://')) {
      parentUri = documentUri ?? destinationPath;
    } else {
      final sdCardPath = getSdCardPath(destinationPath);
      if (sdCardPath != null) {
        final relativeParent = sdCardPath.path.parentPath();
        final docId = relativeParent.isEmpty ? '${sdCardPath.sdCardId}:' : '${sdCardPath.sdCardId}:$relativeParent';
        parentUri = 'content://com.android.externalstorage.documents/tree/${Uri.encodeComponent(docId)}';
      }
    }

    if (parentUri != null) {
      _logger.info('Using SAF to save file to $parentUri as $finalName');
      final createdFile = await android_channel.createFileAndroid(
        parentUri: parentUri,
        fileName: finalName,
      );
      return FileSaveTarget(
        path: null,
        fileDescriptor: createdFile.fileDescriptor,
        displayPath: createdFile.uri,
      );
    }
  }

  final reservedPath = await _reserveUniqueFilePath(destinationPath);
  return FileSaveTarget(
    path: reservedPath,
    fileDescriptor: null,
    displayPath: reservedPath,
  );
}

/// Atomically claims [initialPath] on the local filesystem, advancing the
/// collision counter if a concurrent upload or a hidden Android Scoped Storage
/// entry occupies the name.
Future<String> _reserveUniqueFilePath(String initialPath) async {
  final dir = p.dirname(initialPath);
  final baseName = p.basename(initialPath);
  var candidatePath = initialPath;

  for (int attempt = 1; attempt <= _maxCollisionAttempts; attempt++) {
    if (attempt > 1) {
      final numbered = p.join(dir, baseName.withCount(attempt));
      if (numbered == initialPath) {
        continue;
      }
      candidatePath = numbered;
      if (await FileSystemEntity.type(candidatePath, followLinks: false) != FileSystemEntityType.notFound) {
        continue;
      }
    }

    try {
      File(candidatePath).createSync(exclusive: true);
      return candidatePath;
    } on PathExistsException {
      // Occupied by a concurrent upload or a Scoped Storage file hidden from stat/lstat.
      continue;
    } on PathAccessException {
      // On Android Scoped Storage, attempting to open a file owned by another app
      // can fail with EACCES even when the directory itself allows new files.
      if (!_isDirectoryWritable(dir)) {
        rethrow;
      }
      continue;
    }
  }

  throw FileSystemException('Could not reserve a unique destination file path', initialPath);
}

bool _isDirectoryWritable(String dirPath) {
  final seq = _probeCounter++;
  final probePath = p.join(dirPath, '.localsend_write_probe_${DateTime.now().microsecondsSinceEpoch}_$seq');
  final probeFile = File(probePath);
  try {
    probeFile.createSync(exclusive: true);
    try {
      probeFile.deleteSync();
    } catch (_) {}
    return true;
  } on FileSystemException {
    return false;
  }
}

/// Prepares [target] for another attempt at the same file, e.g. after the
/// previous attempt was rejected because of a checksum mismatch.
///
/// The destination is kept, so the file is overwritten instead of being
/// created a second time under a numbered name.
Future<FileSaveTarget> reopenFileSaveTarget(FileSaveTarget target) async {
  final path = target.path;
  if (path != null) {
    // The server opens (and truncates) the path itself.
    return target;
  }

  // The descriptor of the previous attempt was consumed by it, so the SAF
  // document has to be opened again.
  _logger.info('Reopening ${target.displayPath}');
  return FileSaveTarget(
    path: null,
    fileDescriptor: await android_channel.openFileForWritingAndroid(uri: target.displayPath),
    displayPath: target.displayPath,
  );
}

/// Moves a file that has been written to the cache directory into the
/// OS gallery (Photos/Videos).
///
/// If the gallery rejects the file (unsupported format, missing permission,
/// not enough space, ...), the cached file is moved to [destinationDirectory]
/// as fallback. At this point the file is already fully received and the
/// sender was already told success, so failing the transfer would lose it.
///
/// Returns (savedToGallery, filePath):
/// - savedToGallery: true if saved to gallery, false if saved to directory
/// - filePath: absolute path to file (null when saved to gallery)
Future<(bool, String?)> saveCachedFileToGallery({
  required String cachedPath,
  required String destinationDirectory,
  required String fileName,
  required bool isImage,
  required Set<String> createdDirectories,
  ReceiveDirectoryState? directoryState,
}) async {
  try {
    isImage ? await Gal.putImage(cachedPath) : await Gal.putVideo(cachedPath);
  } on GalException catch (e) {
    _logger.warning('Could not save to gallery (${e.type.name}), moving to destination directory', e);

    final (fallbackPath, _, _) = await digestFilePathAndPrepareDirectory(
      parentDirectory: destinationDirectory,
      fileName: fileName,
      createdDirectories: createdDirectories,
      directoryState: directoryState,
    );

    _logger.info('Moving file from $cachedPath to $fallbackPath');
    await File(cachedPath).rename(fallbackPath);
    return (false, fallbackPath);
  }

  try {
    await File(cachedPath).delete();
  } catch (e) {
    _logger.warning('Could not delete cached file after saving to gallery', e);
  }
  return (true, null);
}

/// Turns the peer-supplied [fileName] into a relative name that stays inside
/// the destination directory.
///
/// Protocol v2 lets a name carry directory components, for folder transfers.
/// The peer chooses them, so they get the same treatment as the base name:
/// `..` and absolute names are refused outright rather than rewritten, since a
/// name that tries to leave the destination is not a name to guess at, and
/// every remaining component is sanitized. Without that, only the base name
/// was checked and a directory could still be named `con`, end in a dot or
/// carry control characters.
///
/// Throws `'Path traversal detected'` when the name tries to leave the
/// destination.
List<String> sanitizeRelativeName(String fileName) {
  final parts = p.split(fileName);

  final components = <String>[];
  for (final part in parts) {
    // `p.split` keeps the root of an absolute name ('/', 'C:\\', ...) as the
    // first component, so this catches absolute names as well.
    if (part == '..' || p.rootPrefix(part).isNotEmpty) {
      throw 'Path traversal detected';
    }
    // A '.' component (and the empty ones `p.split` can produce) addresses the
    // directory it is in, so it simply drops out.
    if (part == '.' || part.isEmpty) {
      continue;
    }
    components.add(rust_filename.sanitizeFileName(name: part));
  }

  // Everything collapsed, e.g. the name was empty or just '.'.
  if (components.isEmpty) {
    components.add(rust_filename.sanitizeFileName(name: ''));
  }

  return components;
}

/// If the name is already occupied, appends a number to the file name (or to
/// the incoming root folder when merging into an existing folder conflicts).
Future<(String, String?, String)> digestFilePathAndPrepareDirectory({
  required String parentDirectory,
  required String fileName,
  required Set<String> createdDirectories,
  ReceiveDirectoryState? directoryState,
}) async {
  final components = sanitizeRelativeName(fileName);
  final effectiveState = directoryState ?? ReceiveDirectoryState(createdDirectories: createdDirectories);
  final scope = effectiveState._scopeFor(parentDirectory);

  if (parentDirectory.startsWith('content://')) {
    if (components.length > 1) {
      final resolvedRoot = await _resolveSafRootFolder(
        parentDirectory: parentDirectory,
        components: components,
        state: effectiveState,
      );
      final effectiveComponents = [resolvedRoot, ...components.skip(1)];
      final effectiveFileName = effectiveComponents.join('/');
      final documentUri = await android_channel.createMissingDirectoriesAndroid(
        parentUri: parentDirectory,
        fileName: effectiveFileName,
        createdDirectories: scope.createdDirectories,
        resolvedDirectoryUris: scope.resolvedSafDirectoryUris,
        inFlightDirectories: scope.inFlightSafDirectories,
        directoryOwners: scope.safDirectoryOwners,
        rootOwner: components.first,
      );
      final destinationUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: parentDirectory, suffix: effectiveFileName);
      return (destinationUri, documentUri, effectiveComponents.last);
    }

    // root directory
    final singleFileName = components.last;
    final documentUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: parentDirectory, suffix: null);
    final destinationUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: parentDirectory, suffix: singleFileName);
    return (destinationUri, documentUri, singleFileName);
  }

  final List<String> effectiveComponents;
  if (components.length > 1) {
    final resolvedRoot = await _resolveFilesystemRootFolder(
      parentDirectory: parentDirectory,
      components: components,
      state: effectiveState,
    );
    effectiveComponents = [resolvedRoot, ...components.skip(1)];
  } else {
    effectiveComponents = components;
  }

  final actualFileName = effectiveComponents.last;
  final dir = p.joinAll([parentDirectory, ...effectiveComponents.take(effectiveComponents.length - 1)]);

  if (effectiveComponents.length > 1) {
    // Second gate: the components above cannot escape on their own, but the
    // resulting directory is what is about to be created.
    if (!p.isWithin(parentDirectory, dir)) {
      throw 'Path traversal detected';
    }
  }

  // The destination directory may not exist anymore, e.g. because it was deleted
  // or is on a drive that is no longer mounted. This also creates the
  // sub-directories of a folder transfer. Errors are propagated so that the
  // caller fails the upload instead of writing to a path that cannot be opened.
  Directory(dir).createSync(recursive: true);

  String destinationPath;
  int counter = 1;
  do {
    destinationPath = counter == 1 ? p.join(dir, actualFileName) : p.join(dir, actualFileName.withCount(counter));
    counter++;
  } while (await FileSystemEntity.type(destinationPath, followLinks: false) != FileSystemEntityType.notFound);
  return (destinationPath, null, p.basename(destinationPath));
}

Future<String> _resolveRootFolder({
  required String parentDirectory,
  required List<String> components,
  required ReceiveDirectoryState state,
  required Future<String> Function(_DirectoryScopeState scope, String topFolder, List<List<String>> allPrefixes) resolveCandidate,
}) {
  final scope = state._scopeFor(parentDirectory);
  final topFolder = components.first;
  final cached = scope.resolvedRootFolders[topFolder];
  if (cached != null) {
    return Future.value(cached);
  }

  final existingInFlight = scope.inFlightRootResolutions[topFolder];
  if (existingInFlight != null) {
    return existingInFlight;
  }

  final allPrefixes = state.directoryPrefixesForRoot(topFolder, components);
  final resolutionFuture = resolveCandidate(scope, topFolder, allPrefixes);
  scope.inFlightRootResolutions[topFolder] = resolutionFuture;
  unawaited(
    resolutionFuture.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(scope.inFlightRootResolutions[topFolder], resolutionFuture)) {
        unawaited(scope.inFlightRootResolutions.remove(topFolder));
      }
    }),
  );
  return resolutionFuture;
}

bool _isCandidateOwnedByOtherRoot(
  _DirectoryScopeState scope,
  ReceiveDirectoryState state,
  String topFolder,
  String candidate, {
  required bool isFallback,
}) {
  final destOwner = scope.destinationRootOwners[candidate];
  if (destOwner != null && destOwner != topFolder) {
    return true;
  }
  final safOwner = scope.safDirectoryOwners[candidate];
  if (safOwner != null && safOwner != topFolder) {
    return true;
  }
  if (isFallback && candidate != topFolder && state._sessionRootFolders.contains(candidate)) {
    return true;
  }
  return false;
}

Future<String> _resolveFilesystemRootFolder({
  required String parentDirectory,
  required List<String> components,
  required ReceiveDirectoryState state,
}) {
  return _resolveRootFolder(
    parentDirectory: parentDirectory,
    components: components,
    state: state,
    resolveCandidate: (scope, topFolder, allPrefixes) async {
      Directory(parentDirectory).createSync(recursive: true);

      for (int counter = 1; counter <= _maxCollisionAttempts; counter++) {
        final candidate = counter == 1 ? topFolder : topFolder.withFolderCount(counter);
        if (counter > 1 && candidate == topFolder) {
          continue;
        }
        if (_isCandidateOwnedByOtherRoot(scope, state, topFolder, candidate, isFallback: counter > 1)) {
          continue;
        }

        final candidateRoot = p.join(parentDirectory, candidate);
        if (!p.isWithin(parentDirectory, candidateRoot)) {
          throw 'Path traversal detected';
        }

        final rootType = await FileSystemEntity.type(candidateRoot, followLinks: false);
        if (counter > 1) {
          if (rootType != FileSystemEntityType.notFound) {
            continue;
          }
          try {
            Directory(candidateRoot).createSync();
            _createSubdirectoriesForCandidate(parentDirectory, candidate, allPrefixes);
            scope.resolvedRootFolders[topFolder] = candidate;
            scope.destinationRootOwners[candidate] = topFolder;
            return candidate;
          } on FileSystemException {
            if (!_isDirectoryWritable(parentDirectory)) {
              rethrow;
            }
            continue;
          }
        }

        if (rootType == FileSystemEntityType.notFound) {
          try {
            Directory(candidateRoot).createSync();
            _createSubdirectoriesForCandidate(parentDirectory, candidate, allPrefixes);
            scope.resolvedRootFolders[topFolder] = candidate;
            scope.destinationRootOwners[candidate] = topFolder;
            return candidate;
          } on FileSystemException {
            if (!_isDirectoryWritable(parentDirectory)) {
              rethrow;
            }
            continue;
          }
        }

        if (rootType != FileSystemEntityType.directory) {
          // Existing file or symlink occupies the incoming folder name.
          continue;
        }

        if (await _canMergeIntoDirectory(parentDirectory, candidate, allPrefixes)) {
          try {
            _createSubdirectoriesForCandidate(parentDirectory, candidate, allPrefixes);
            scope.resolvedRootFolders[topFolder] = candidate;
            scope.destinationRootOwners[candidate] = topFolder;
            return candidate;
          } on FileSystemException {
            if (!_isDirectoryWritable(parentDirectory)) {
              rethrow;
            }
            continue;
          }
        }
      }

      throw FileSystemException('Could not resolve destination directory for folder', topFolder);
    },
  );
}

Future<bool> _canMergeIntoDirectory(
  String parentDirectory,
  String candidate,
  List<List<String>> allPrefixes,
) async {
  final candidateRoot = p.join(parentDirectory, candidate);
  if (!_isDirectoryWritable(candidateRoot)) {
    return false;
  }

  for (final prefix in allPrefixes) {
    if (prefix.length <= 1) {
      continue;
    }
    final dirPath = p.joinAll([parentDirectory, candidate, ...prefix.skip(1)]);
    if (!p.isWithin(parentDirectory, dirPath)) {
      throw 'Path traversal detected';
    }
    final type = await FileSystemEntity.type(dirPath, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      continue;
    }
    if (type != FileSystemEntityType.directory || !_isDirectoryWritable(dirPath)) {
      return false;
    }
  }
  return true;
}

void _createSubdirectoriesForCandidate(
  String parentDirectory,
  String candidate,
  List<List<String>> allPrefixes,
) {
  for (final prefix in allPrefixes) {
    final dirPath = p.joinAll([parentDirectory, candidate, ...prefix.skip(1)]);
    if (!p.isWithin(parentDirectory, dirPath)) {
      throw 'Path traversal detected';
    }
    Directory(dirPath).createSync(recursive: true);
  }
}

Future<String> _resolveSafRootFolder({
  required String parentDirectory,
  required List<String> components,
  required ReceiveDirectoryState state,
}) {
  return _resolveRootFolder(
    parentDirectory: parentDirectory,
    components: components,
    state: state,
    resolveCandidate: (scope, topFolder, allPrefixes) async {
      var parentCreateFailures = 0;

      for (int counter = 1; counter <= _maxCollisionAttempts; counter++) {
        final candidate = counter == 1 ? topFolder : topFolder.withFolderCount(counter);
        if (counter > 1 && candidate == topFolder) {
          continue;
        }
        if (_isCandidateOwnedByOtherRoot(scope, state, topFolder, candidate, isFallback: counter > 1)) {
          continue;
        }

        var isNestedDirectory = false;
        try {
          for (final prefix in allPrefixes) {
            isNestedDirectory = prefix.length > 1;
            final candidatePrefix = [candidate, ...prefix.skip(1)].join('/');
            await android_channel.createMissingDirectoriesAndroid(
              parentUri: parentDirectory,
              fileName: '$candidatePrefix/_',
              createdDirectories: scope.createdDirectories,
              resolvedDirectoryUris: scope.resolvedSafDirectoryUris,
              inFlightDirectories: scope.inFlightSafDirectories,
              directoryOwners: scope.safDirectoryOwners,
              rootOwner: topFolder,
              allowExistingRoot: counter == 1,
            );
            if (!isNestedDirectory) {
              parentCreateFailures = 0;
            }
          }
          scope.resolvedRootFolders[topFolder] = candidate;
          scope.destinationRootOwners[candidate] = topFolder;
          return candidate;
        } on PlatformException catch (e) {
          _clearSafCacheForRoot(scope, candidate, topFolder);
          if (!isNestedDirectory && e.code == 'CREATE_FAILED') {
            parentCreateFailures++;
          }
          if (_isSafRetryableError(
                e,
                isNestedDirectory: isNestedDirectory,
                parentCreateFailures: parentCreateFailures,
              ) &&
              counter < _maxCollisionAttempts) {
            _logger.info('SAF folder collision/error for "$candidate" (${e.code}), trying next name');
            continue;
          }
          rethrow;
        }
      }

      throw StateError('Could not resolve SAF destination directory for $topFolder');
    },
  );
}

void _clearSafCacheForRoot(_DirectoryScopeState scope, String candidateRoot, String incomingRoot) {
  final owner = scope.safDirectoryOwners[candidateRoot];
  if (owner != null && owner != incomingRoot) {
    return;
  }
  scope.createdDirectories.removeWhere((dir) => dir == candidateRoot || dir.startsWith('$candidateRoot/'));
  scope.resolvedSafDirectoryUris.removeWhere((dir, _) => dir == candidateRoot || dir.startsWith('$candidateRoot/'));
  scope.safDirectoryOwners.remove(candidateRoot);
}

bool _isSafRetryableError(
  PlatformException e, {
  required bool isNestedDirectory,
  required int parentCreateFailures,
}) {
  if (const {'ALREADY_EXISTS', 'COLLISION_NOT_DIR', 'DIR_NOT_WRITABLE'}.contains(e.code)) {
    return true;
  }
  if (isNestedDirectory) {
    return e.code == 'PERMISSION_DENIED' || e.code == 'CREATE_FAILED';
  }
  if (e.code == 'CREATE_FAILED') {
    return parentCreateFailures < 2;
  }
  return false;
}

final _sdCardPathRegex = RegExp(r'^/storage/([A-Fa-f0-9]{4}-[A-Fa-f0-9]{4})/(.*)$');

class SdCardPath {
  final String sdCardId;
  final String path;

  SdCardPath(this.sdCardId, this.path);
}

/// Checks if the [path] is on the SD card and returns the SD card path.
/// Returns `null` if the [path] is not on the SD card.
/// Only works on Android.
SdCardPath? getSdCardPath(String path) {
  final match = _sdCardPathRegex.firstMatch(path);
  if (match == null) {
    return null;
  }
  return SdCardPath(match.group(1)!, match.group(2)!);
}
