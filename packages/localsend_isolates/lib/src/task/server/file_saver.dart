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
  /// Serializes distinct root-folder resolutions for this parent destination so
  /// concurrent case-variant or post-sanitization colliding roots cannot race.
  Future<void>? resolutionLock;

  /// Maps an incoming raw top-level folder name to the resolved
  /// top-level folder name for this parent destination (e.g. `Folder` -> `Folder (2)`).
  final Map<String, String> resolvedRootFolders = {};

  /// Maps a normalized (lowercased) destination root folder name to the incoming
  /// raw root name that claimed it, preventing cross-root collisions on
  /// case-insensitive and sanitized-name destinations.
  final Map<String, String> destinationRootOwners = {};

  /// Synchronizes concurrent uploads resolving the same incoming raw root folder.
  final Map<String, Future<String>> inFlightRootResolutions = {};

  /// Caches non-collision / permanent root resolution failures per incoming raw
  /// root for this scope so later files in the same session fail fast without
  /// repeating the candidate walk or creating unusable directories.
  final Map<String, ({Object error, StackTrace stackTrace})> failedRootResolutions = {};

  /// Tracks created relative SAF/filesystem directory paths for this destination.
  final Set<String> createdDirectories = {};

  /// Maps a SAF relative directory path to its resolved Android document URI.
  final Map<String, String> resolvedSafDirectoryUris = {};

  /// Synchronizes concurrent SAF directory creation per relative directory path.
  final Map<String, Future<String>> inFlightSafDirectories = {};

  /// Maps a normalized (lowercased) SAF root directory name to the incoming
  /// raw root folder that owns it.
  final Map<String, String> safDirectoryOwners = {};
}

/// Session-scoped directory and collision resolution state shared across all
/// files of a receive session so files belonging to the same incoming folder
/// land consistently under the same resolved root directory per destination.
class ReceiveDirectoryState {
  final Map<String, List<List<String>>> _sessionPrefixesByRoot = {};
  final Map<String, Set<String>> _sessionRawRootsByNormalizedName = {};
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
      final _RelativeNameParts nameParts;
      try {
        nameParts = _extractRelativeNameParts(name);
      } catch (_) {
        // Traversal or invalid paths are rejected individually during target prep.
        continue;
      }
      if (nameParts.sanitized.length <= 1) {
        continue;
      }

      final rawRoot = nameParts.raw.first;
      final normalizedSanitizedRoot = nameParts.sanitized.first.toLowerCase();
      _sessionRawRootsByNormalizedName.putIfAbsent(normalizedSanitizedRoot, () => {}).add(rawRoot);
      final prefixes = _sessionPrefixesByRoot.putIfAbsent(rawRoot, () => []);
      final seenKeys = seenKeysByRoot.putIfAbsent(rawRoot, () => {});
      for (int len = 1; len < nameParts.sanitized.length; len++) {
        final prefix = nameParts.sanitized.sublist(0, len);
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

  /// Returns all unique sanitized directory prefix chains under [rawRoot]
  /// required by `sessionFileNames` plus [extraSanitized], sorted shallowest-first.
  List<List<String>> directoryPrefixesForRoot(
    String rawRoot,
    String sanitizedRoot,
    List<String> extraSanitized,
  ) {
    final indexed = _sessionPrefixesByRoot[rawRoot];
    if (extraSanitized.length <= 1 || extraSanitized.first != sanitizedRoot) {
      return indexed ?? const [];
    }

    final result = indexed == null ? <List<String>>[] : List<List<String>>.from(indexed);
    final seen = {for (final prefix in result) prefix.join('/')};
    var added = false;
    for (int len = 1; len < extraSanitized.length; len++) {
      final prefix = extraSanitized.sublist(0, len);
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
class _RelativeNameParts {
  final List<String> raw;
  final List<String> sanitized;

  const _RelativeNameParts({required this.raw, required this.sanitized});
}

_RelativeNameParts _extractRelativeNameParts(String fileName) {
  final parts = p.split(fileName);

  final raw = <String>[];
  final sanitized = <String>[];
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
    raw.add(part);
    sanitized.add(rust_filename.sanitizeFileName(name: part));
  }

  // Everything collapsed, e.g. the name was empty or just '.'.
  if (sanitized.isEmpty) {
    raw.add('');
    sanitized.add(rust_filename.sanitizeFileName(name: ''));
  }

  return _RelativeNameParts(raw: raw, sanitized: sanitized);
}

List<String> sanitizeRelativeName(String fileName) => _extractRelativeNameParts(fileName).sanitized;

/// If the name is already occupied, appends a number to the file name (or to
/// the incoming root folder when merging into an existing folder conflicts).
Future<(String, String?, String)> digestFilePathAndPrepareDirectory({
  required String parentDirectory,
  required String fileName,
  required Set<String> createdDirectories,
  ReceiveDirectoryState? directoryState,
}) async {
  final nameParts = _extractRelativeNameParts(fileName);
  final components = nameParts.sanitized;
  final effectiveState = directoryState ?? ReceiveDirectoryState(createdDirectories: createdDirectories);
  final scope = effectiveState._scopeFor(parentDirectory);

  if (parentDirectory.startsWith('content://')) {
    if (components.length > 1) {
      final resolvedRoot = await _resolveSafRootFolder(
        parentDirectory: parentDirectory,
        nameParts: nameParts,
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
        rootOwner: nameParts.raw.first,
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
      nameParts: nameParts,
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
  required _RelativeNameParts nameParts,
  required ReceiveDirectoryState state,
  required Future<String> Function(
    _DirectoryScopeState scope,
    String rawRoot,
    String sanitizedRoot,
    List<List<String>> allPrefixes,
  )
  resolveCandidate,
}) {
  final scope = state._scopeFor(parentDirectory);
  final rawRoot = nameParts.raw.first;
  final sanitizedRoot = nameParts.sanitized.first;
  final cached = scope.resolvedRootFolders[rawRoot];
  if (cached != null) {
    return Future.value(cached);
  }
  final cachedFailure = scope.failedRootResolutions[rawRoot];
  if (cachedFailure != null) {
    return Future.error(cachedFailure.error, cachedFailure.stackTrace);
  }

  final existingInFlight = scope.inFlightRootResolutions[rawRoot];
  if (existingInFlight != null) {
    return existingInFlight;
  }

  final allPrefixes = state.directoryPrefixesForRoot(rawRoot, sanitizedRoot, nameParts.sanitized);
  final resolutionFuture = () async {
    final prevLock = scope.resolutionLock;
    final currentDone = Completer<void>();
    scope.resolutionLock = currentDone.future;
    try {
      if (prevLock != null) {
        await prevLock.then<void>((_) {}, onError: (Object _) {});
      }
      final cachedAfterWait = scope.resolvedRootFolders[rawRoot];
      if (cachedAfterWait != null) {
        return cachedAfterWait;
      }
      final failedAfterWait = scope.failedRootResolutions[rawRoot];
      if (failedAfterWait != null) {
        Error.throwWithStackTrace(failedAfterWait.error, failedAfterWait.stackTrace);
      }
      return await resolveCandidate(scope, rawRoot, sanitizedRoot, allPrefixes);
    } finally {
      if (!currentDone.isCompleted) {
        currentDone.complete();
      }
      if (identical(scope.resolutionLock, currentDone.future)) {
        scope.resolutionLock = null;
      }
    }
  }();

  scope.inFlightRootResolutions[rawRoot] = resolutionFuture;
  unawaited(
    resolutionFuture.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
      if (identical(scope.inFlightRootResolutions[rawRoot], resolutionFuture)) {
        unawaited(scope.inFlightRootResolutions.remove(rawRoot));
      }
    }),
  );
  return resolutionFuture;
}

void _recordRootResolution(_DirectoryScopeState scope, String rawRoot, String candidate) {
  scope.resolvedRootFolders[rawRoot] = candidate;
  scope.destinationRootOwners[candidate.toLowerCase()] = rawRoot;
}

bool _isCandidateOwnedByOtherRoot(
  _DirectoryScopeState scope,
  ReceiveDirectoryState state,
  String rawRoot,
  String candidate, {
  required bool isFallback,
}) {
  final normalized = candidate.toLowerCase();
  final destOwner = scope.destinationRootOwners[normalized];
  if (destOwner != null && destOwner != rawRoot) {
    return true;
  }
  final safOwner = scope.safDirectoryOwners[normalized];
  if (safOwner != null && safOwner != rawRoot) {
    return true;
  }
  if (isFallback) {
    final claimants = state._sessionRawRootsByNormalizedName[normalized];
    if (claimants != null && (claimants.length > 1 || !claimants.contains(rawRoot))) {
      return true;
    }
  }
  return false;
}

Future<String> _resolveFilesystemRootFolder({
  required String parentDirectory,
  required _RelativeNameParts nameParts,
  required ReceiveDirectoryState state,
}) {
  return _resolveRootFolder(
    parentDirectory: parentDirectory,
    nameParts: nameParts,
    state: state,
    resolveCandidate: (scope, rawRoot, sanitizedRoot, allPrefixes) async {
      Directory(parentDirectory).createSync(recursive: true);

      var rootCreateFailures = 0;
      var mergeSubdirFailures = 0;

      for (int counter = 1; counter <= _maxCollisionAttempts; counter++) {
        final candidate = counter == 1 ? sanitizedRoot : sanitizedRoot.withFolderCount(counter);
        if (counter > 1 && candidate.toLowerCase() == sanitizedRoot.toLowerCase()) {
          continue;
        }
        if (_isCandidateOwnedByOtherRoot(scope, state, rawRoot, candidate, isFallback: counter > 1)) {
          continue;
        }

        final candidateRoot = p.join(parentDirectory, candidate);
        if (!p.isWithin(parentDirectory, candidateRoot)) {
          throw 'Path traversal detected';
        }

        final rootType = await FileSystemEntity.type(candidateRoot, followLinks: false);
        final canCreateNew = rootType == FileSystemEntityType.notFound;
        final canMergeExisting =
            counter == 1 && rootType == FileSystemEntityType.directory && await _canMergeIntoDirectory(parentDirectory, candidate, allPrefixes);
        if (!canCreateNew && !canMergeExisting) {
          continue;
        }

        var createdNewRoot = false;
        final createdSubdirs = <String>[];
        try {
          if (canCreateNew) {
            try {
              Directory(candidateRoot).createSync();
              createdNewRoot = true;
            } on PathExistsException {
              // Concurrent race created this entry after type inspection; try next sibling.
              continue;
            } on FileSystemException catch (e, st) {
              rootCreateFailures++;
              if (!_isDirectoryWritable(parentDirectory) || _isNonRetryableFilesystemError(e) || rootCreateFailures >= 2) {
                if (_isStructuralFilesystemError(e)) {
                  scope.failedRootResolutions[rawRoot] = (error: e, stackTrace: st);
                }
                rethrow;
              }
              continue;
            }
          }

          _createSubdirectoriesForCandidate(
            parentDirectory,
            candidate,
            allPrefixes,
            createdSubdirs: createdNewRoot ? createdSubdirs : null,
          );
          _recordRootResolution(scope, rawRoot, candidate);
          return candidate;
        } on FileSystemException catch (e, st) {
          _cleanupEmptyCreatedDirectories(candidateRoot, createdSubdirs, removeRoot: createdNewRoot);
          if (createdNewRoot || _isNonRetryableFilesystemError(e) || !_isDirectoryWritable(parentDirectory)) {
            if (_isStructuralFilesystemError(e)) {
              scope.failedRootResolutions[rawRoot] = (error: e, stackTrace: st);
            }
            rethrow;
          }
          // Merging into an existing directory failed while creating a nested folder;
          // allow falling back to a fresh numbered sibling once.
          mergeSubdirFailures++;
          if (mergeSubdirFailures >= 2) {
            rethrow;
          }
          continue;
        }
      }

      final exhausted = FileSystemException('Could not resolve destination directory for folder', sanitizedRoot);
      scope.failedRootResolutions[rawRoot] = (error: exhausted, stackTrace: StackTrace.current);
      throw exhausted;
    },
  );
}

/// Errors that cannot succeed for this incoming folder path within the same
/// session (name too long or invalid path syntax), making session-wide failure
/// caching safe.
bool _isStructuralFilesystemError(FileSystemException e) {
  final code = e.osError?.errorCode;
  if (code == null) {
    return false;
  }
  final structuralCodes = Platform.isWindows
      ? const {123, 161, 206} // ERROR_INVALID_NAME, ERROR_BAD_PATHNAME, ERROR_FILENAME_EXCED_RANGE
      : const {22, 36, 63}; // EINVAL, ENAMETOOLONG (Linux/Darwin)
  return structuralCodes.contains(code);
}

/// Errors where trying numbered sibling folders in the current resolution call
/// cannot help (structural errors plus disk full, quota exceeded, or read-only
/// volume), while recoverable storage errors remain uncached across files.
bool _isNonRetryableFilesystemError(FileSystemException e) {
  if (_isStructuralFilesystemError(e)) {
    return true;
  }
  final code = e.osError?.errorCode;
  if (code == null) {
    return false;
  }
  final recoverableStorageCodes = Platform.isWindows
      ? const {19, 112} // ERROR_WRITE_PROTECT, ERROR_DISK_FULL
      : const {28, 30, 69, 122}; // ENOSPC, EROFS, EDQUOT (Darwin/Linux)
  return recoverableStorageCodes.contains(code);
}

void _cleanupEmptyCreatedDirectories(
  String candidateRoot,
  List<String> createdSubdirs, {
  required bool removeRoot,
}) {
  for (final dirPath in createdSubdirs.reversed) {
    try {
      Directory(dirPath).deleteSync();
    } catch (_) {}
  }
  if (removeRoot) {
    try {
      Directory(candidateRoot).deleteSync();
    } catch (_) {}
  }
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
  List<List<String>> allPrefixes, {
  List<String>? createdSubdirs,
}) {
  for (final prefix in allPrefixes) {
    if (prefix.length <= 1) {
      continue;
    }
    final dirPath = p.joinAll([parentDirectory, candidate, ...prefix.skip(1)]);
    if (!p.isWithin(parentDirectory, dirPath)) {
      throw 'Path traversal detected';
    }
    final directory = Directory(dirPath);
    final existed = createdSubdirs != null && directory.existsSync();
    directory.createSync(recursive: true);
    if (createdSubdirs != null && !existed) {
      createdSubdirs.add(dirPath);
    }
  }
}

Future<String> _resolveSafRootFolder({
  required String parentDirectory,
  required _RelativeNameParts nameParts,
  required ReceiveDirectoryState state,
}) {
  return _resolveRootFolder(
    parentDirectory: parentDirectory,
    nameParts: nameParts,
    state: state,
    resolveCandidate: (scope, rawRoot, sanitizedRoot, allPrefixes) async {
      // Bound non-collision failures per error code (max 1 retry per kind, max 2
      // retries total) so repeated deep failures fail fast while allowing a mixed
      // directory-local PERMISSION_DENIED -> CREATE_FAILED pair to reach Folder (3).
      final nonCollisionCounts = <String, int>{};
      var totalNonCollisionFailures = 0;

      for (int counter = 1; counter <= _maxCollisionAttempts; counter++) {
        final candidate = counter == 1 ? sanitizedRoot : sanitizedRoot.withFolderCount(counter);
        if (counter > 1 && candidate.toLowerCase() == sanitizedRoot.toLowerCase()) {
          continue;
        }
        if (_isCandidateOwnedByOtherRoot(scope, state, rawRoot, candidate, isFallback: counter > 1)) {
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
              rootOwner: rawRoot,
              allowExistingRoot: counter == 1,
            );
          }
          _recordRootResolution(scope, rawRoot, candidate);
          return candidate;
        } on PlatformException catch (e, st) {
          _clearSafCacheForRoot(scope, candidate, rawRoot);
          var countForKind = 0;
          if (e.code == 'CREATE_FAILED' || (isNestedDirectory && e.code == 'PERMISSION_DENIED')) {
            countForKind = (nonCollisionCounts[e.code] ?? 0) + 1;
            nonCollisionCounts[e.code] = countForKind;
            totalNonCollisionFailures++;
          }
          if (_isSafRetryableError(
                e,
                isNestedDirectory: isNestedDirectory,
                countForKind: countForKind,
                totalNonCollisionFailures: totalNonCollisionFailures,
              ) &&
              counter < _maxCollisionAttempts) {
            _logger.info('SAF folder collision/error for "$candidate" (${e.code}), trying next name');
            continue;
          }
          scope.failedRootResolutions[rawRoot] = (error: e, stackTrace: st);
          rethrow;
        }
      }

      final exhausted = StateError('Could not resolve SAF destination directory for $sanitizedRoot');
      scope.failedRootResolutions[rawRoot] = (error: exhausted, stackTrace: StackTrace.current);
      throw exhausted;
    },
  );
}

void _clearSafCacheForRoot(_DirectoryScopeState scope, String candidateRoot, String incomingRawRoot) {
  final normalized = candidateRoot.toLowerCase();
  final owner = scope.safDirectoryOwners[normalized];
  if (owner != null && owner != incomingRawRoot) {
    return;
  }
  scope.createdDirectories.removeWhere((dir) => dir == candidateRoot || dir.startsWith('$candidateRoot/'));
  scope.resolvedSafDirectoryUris.removeWhere((dir, _) => dir == candidateRoot || dir.startsWith('$candidateRoot/'));
  scope.safDirectoryOwners.remove(normalized);
}

bool _isSafRetryableError(
  PlatformException e, {
  required bool isNestedDirectory,
  required int countForKind,
  required int totalNonCollisionFailures,
}) {
  if (const {'ALREADY_EXISTS', 'COLLISION_NOT_DIR', 'DIR_NOT_WRITABLE'}.contains(e.code)) {
    return true;
  }
  if (e.code == 'CREATE_FAILED' || (isNestedDirectory && e.code == 'PERMISSION_DENIED')) {
    return countForKind < 2 && totalNonCollisionFailures < 3;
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
