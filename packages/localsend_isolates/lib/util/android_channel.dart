import 'dart:async';

import 'package:flutter/services.dart';
import 'package:localsend_isolates/util/content_uri_helper.dart';
import 'package:logging/logging.dart';

const _methodChannel = MethodChannel('org.localsend.localsend_app/localsend');
final _logger = Logger('AndroidSaf');

/// Scans a saved file at an absolute filesystem [path]
Future<void> scanFileAndroid({required String path}) async {
  try {
    final scanned = await _methodChannel
        .invokeMethod<bool>('scanFile', {
          'path': path,
        })
        .timeout(const Duration(seconds: 30));
    if (scanned != true) {
      _logger.warning('Android media scan returned no URI for the saved file: $path');
    }
  } on TimeoutException {
    _logger.warning('Android media scan timed out after 30 seconds for the saved file: $path');
  } catch (e, st) {
    _logger.warning('Android media scan failed for the saved file: $path', e, st);
  }
}

/// Opens [uri] for reading and returns an owned Linux file descriptor.
///
/// The descriptor stays open after this call and must be closed by the native
/// consumer it is passed to.
Future<int> getFileDescriptorAndroid({required String uri}) async {
  final fileDescriptor = await _methodChannel.invokeMethod<int>('getFileDescriptor', {
    'uri': uri,
  });
  if (fileDescriptor == null) {
    throw StateError('Android returned no file descriptor for $uri');
  }
  return fileDescriptor;
}

/// Closes a detached Linux [fileDescriptor] that was not consumed natively.
Future<void> closeFileDescriptorAndroid({required int fileDescriptor}) async {
  try {
    await _methodChannel.invokeMethod<void>('closeFileDescriptor', {
      'fileDescriptor': fileDescriptor,
    });
  } catch (e, st) {
    _logger.warning('Failed to close unused file descriptor $fileDescriptor', e, st);
  }
}

Future<String?> createDirectory({
  required String documentUri,
  required String directoryName,
  bool allowExisting = true,
}) async {
  _logger.info('Creating directory "$directoryName" in $documentUri');
  return await _methodChannel.invokeMethod<String>('createDirectory', {
    'documentUri': documentUri,
    'directoryName': directoryName,
    'allowExisting': allowExisting,
  });
}

Future<String> createMissingDirectoriesAndroid({
  required String parentUri,
  required String fileName,
  required Set<String> createdDirectories,
  Map<String, String>? resolvedDirectoryUris,
  Map<String, Future<String>>? inFlightDirectories,
  Map<String, String>? directoryOwners,
  String? rootOwner,
  bool allowExistingRoot = true,
}) async {
  final parts = fileName.split('/');
  if (parts.length <= 1) {
    return ContentUriHelper.convertTreeUriToDocumentUri(
      treeUri: parentUri,
      suffix: null,
    );
  }

  final uriCache = resolvedDirectoryUris ?? <String, String>{};
  final inFlight = inFlightDirectories ?? <String, Future<String>>{};
  final owners = directoryOwners ?? <String, String>{};
  final effectiveOwner = rootOwner ?? parts.first;

  var currentParentUri = ContentUriHelper.convertTreeUriToDocumentUri(
    treeUri: parentUri,
    suffix: null,
  );

  for (int i = 0; i < parts.length - 1; i++) {
    final subDirPath = parts.sublist(0, i + 1).join('/');
    if (i == 0) {
      final existingOwner = owners[subDirPath.toLowerCase()];
      if (existingOwner != null && existingOwner != effectiveOwner) {
        throw PlatformException(
          code: 'ALREADY_EXISTS',
          message: 'Directory $subDirPath is already owned by $existingOwner',
        );
      }
    }

    final cachedUri = uriCache[subDirPath];
    if (cachedUri != null && createdDirectories.contains(subDirPath)) {
      currentParentUri = cachedUri;
      continue;
    }

    final existingFuture = inFlight[subDirPath];
    if (existingFuture != null) {
      currentParentUri = await existingFuture;
      if (i == 0) {
        final ownerAfterAwait = owners[subDirPath.toLowerCase()];
        if (ownerAfterAwait != null && ownerAfterAwait != effectiveOwner) {
          throw PlatformException(
            code: 'ALREADY_EXISTS',
            message: 'Directory $subDirPath is already owned by $ownerAfterAwait',
          );
        }
      }
      continue;
    }

    final parentForStep = currentParentUri;
    final allowExisting = i == 0 ? allowExistingRoot : true;
    final stepFuture = () async {
      final createdUri = await createDirectory(
        documentUri: parentForStep,
        directoryName: parts[i],
        allowExisting: allowExisting,
      );
      final resolvedUri =
          createdUri ??
          ContentUriHelper.convertTreeUriToDocumentUri(
            treeUri: parentUri,
            suffix: subDirPath,
          );
      uriCache[subDirPath] = resolvedUri;
      createdDirectories.add(subDirPath);
      if (i == 0) {
        owners[subDirPath.toLowerCase()] = effectiveOwner;
      }
      return resolvedUri;
    }();
    inFlight[subDirPath] = stepFuture;
    unawaited(
      stepFuture.then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        if (identical(inFlight[subDirPath], stepFuture)) {
          unawaited(inFlight.remove(subDirPath));
        }
      }),
    );

    currentParentUri = await stepFuture;
  }

  return currentParentUri;
}

class CreatedFileAndroid {
  /// The URI of the created document. Android may rename the file on collisions.
  final String uri;

  /// An owned writable Linux file descriptor. It stays open after this call and
  /// must be closed by the native consumer it is passed to.
  final int fileDescriptor;

  CreatedFileAndroid({required this.uri, required this.fileDescriptor});
}

/// Creates a new file inside a SAF directory (a tree or document URI)
/// and opens it for writing.
Future<CreatedFileAndroid> createFileAndroid({
  required String parentUri,
  required String fileName,
}) async {
  final result = await _methodChannel.invokeMethod<Map>('createFile', {
    'parentUri': parentUri,
    'fileName': fileName,
  });
  if (result == null) {
    throw StateError('Android could not create $fileName in $parentUri');
  }
  return CreatedFileAndroid(
    uri: result['uri'] as String,
    fileDescriptor: result['fd'] as int,
  );
}

/// Opens an existing document created by [createFileAndroid] for writing and
/// discards its current content.
///
/// The descriptor stays open after this call and must be closed by the native
/// consumer it is passed to.
Future<int> openFileForWritingAndroid({required String uri}) async {
  final fileDescriptor = await _methodChannel.invokeMethod<int>('openFileForWriting', {
    'uri': uri,
  });
  if (fileDescriptor == null) {
    throw StateError('Android returned no file descriptor for $uri');
  }
  return fileDescriptor;
}
