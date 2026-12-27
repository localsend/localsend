import 'dart:convert' show jsonDecode, utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/util/native/cache_helper.dart';
import 'package:localsend_app/util/native/channel/android_channel.dart' as android_channel;
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_app/util/send_ignore.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/rust/api/metadata.dart';
import 'package:localsend_isolates/util/content_uri_helper.dart';
import 'package:localsend_isolates/util/file_path_helper.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:share_handler/share_handler.dart';
import 'package:uuid/uuid.dart';

final _logger = Logger('SelectedSendingFiles');
const _uuid = Uuid();

bool _containsSamePath(List<CrossFile> list, CrossFile candidate) {
  final candidatePath = candidate.path;
  if (candidatePath == null) return false;
  return list.any((element) => element.path == candidatePath);
}

/// Pure stateless helpers to build [CrossFile] batches without mutating [selectedSendingFilesProvider].
Future<List<CrossFile>> collectCrossFiles<T>({
  required Iterable<T> files,
  required Future<CrossFile> Function(T) converter,
}) async {
  final result = <CrossFile>[];
  for (final file in files) {
    final crossFile = await converter(file);
    if (!_containsSamePath(result, crossFile)) {
      result.add(crossFile);
    }
  }
  return result;
}

Future<List<CrossFile>> collectDirectoryCrossFiles(String directoryPath) async {
  _logger.info('Reading files in $directoryPath');
  final result = <CrossFile>[];
  final directoryName = p.basename(directoryPath);
  final sendIgnore = SendIgnore();
  await for (final entity in Directory(directoryPath).list(recursive: true)) {
    if (entity is File) {
      final innerRelative = p.relative(entity.path, from: directoryPath).replaceAll('\\', '/');
      final relative = '$directoryName/$innerRelative';
      if (sendIgnore.isIgnoreFile(p.basename(entity.path))) {
        sendIgnore.loadIgnoreContent(
          parentPath: innerRelative.contains('/') ? p.dirname(innerRelative) : null,
          ignoreContents: await entity.readAsLines(),
        );
        continue;
      } else if (sendIgnore.isIgnored(innerRelative)) {
        continue;
      }

      final metadata = await readFileMetadata(path: entity.path);
      final file = CrossFile(
        name: relative,
        fileType: relative.guessFileType(),
        size: entity.lengthSync(),
        thumbnail: null,
        asset: null,
        path: entity.path,
        bytes: null,
        lastModified: metadata?.modified,
        lastAccessed: metadata?.accessed,
      );
      if (!_containsSamePath(result, file)) {
        result.add(file);
      }
    }
  }
  return result;
}

List<CrossFile> collectAndroidDirectoryCrossFiles(android_channel.PickDirectoryResult result) {
  final files = <CrossFile>[];
  final basePath = ContentUriHelper.getPathFromTreeUri(result.directoryUri);
  if (basePath == null) return files;
  final folderName = ContentUriHelper.getEntityNameFromPath(basePath);
  if (folderName == null) return files;

  for (final file in result.files) {
    final relative = ContentUriHelper.guessRelativePathFromPickedFileContentUri(
      folderContentUri: result.directoryUri,
      basePath: basePath,
      folderName: folderName,
      uri: file.uri,
    );
    if (relative == null) continue;
    final crossFile = CrossFile(
      name: relative,
      fileType: file.name.guessFileType(),
      size: file.size,
      thumbnail: null,
      asset: null,
      path: file.uri,
      bytes: null,
      lastModified: file.lastModified,
      lastAccessed: null,
    );
    if (!_containsSamePath(files, crossFile)) {
      files.add(crossFile);
    }
  }
  return files;
}

CrossFile createMessageCrossFile(String message) {
  final List<int> bytes = utf8.encode(message);
  return CrossFile(
    name: '${_uuid.v4()}.txt',
    fileType: FileType.text,
    size: bytes.length,
    thumbnail: null,
    asset: null,
    path: null,
    bytes: bytes,
    lastModified: null,
    lastAccessed: null,
  );
}

CrossFile createBinaryCrossFile({
  required Uint8List bytes,
  required FileType fileType,
  required String fileName,
}) {
  return CrossFile(
    name: fileName,
    fileType: fileType,
    size: bytes.length,
    thumbnail: fileType == FileType.image ? bytes : null,
    asset: null,
    path: null,
    bytes: bytes,
    lastModified: null,
    lastAccessed: null,
  );
}

Future<List<CrossFile>> collectSelectionFromArgs(List<String> args) async {
  final result = <CrossFile>[];
  bool nextShare = false;
  bool nextText = false;
  for (final arg in args) {
    if (arg == '--share') {
      nextShare = true;
      continue;
    }
    if (arg == '--text' || arg == '-t') {
      nextText = true;
      continue;
    }
    if (nextShare) {
      nextShare = false;
      final json = jsonDecode(arg);
      final SharedMedia payload = SharedMedia.decode(json);
      result.addAll(await collectSharedMediaCrossFiles(payload));
      continue;
    }
    if (nextText) {
      nextText = false;
      if (arg.trim().isNotEmpty) {
        result.add(createMessageCrossFile(arg.trim()));
      }
      continue;
    }
    if (arg.startsWith('-')) {
      continue;
    }

    final file = File(arg);
    final directory = Directory(arg);
    if (file.existsSync()) {
      result.add(await CrossFileConverters.convertFile(file));
    } else if (directory.existsSync()) {
      result.addAll(await collectDirectoryCrossFiles(arg));
    }
  }
  return result;
}

Future<List<CrossFile>> collectSharedMediaCrossFiles(SharedMedia payload) async {
  final result = <CrossFile>[];
  final message = payload.content;
  if (message != null && message.trim().isNotEmpty) {
    result.add(createMessageCrossFile(message));
  }
  final attachments = payload.attachments?.where((a) => a != null).cast<SharedAttachment>() ?? <SharedAttachment>[];
  result.addAll(
    await collectCrossFiles(
      files: attachments,
      converter: CrossFileConverters.convertSharedAttachment,
    ),
  );
  return result;
}

/// Manages files selected for sending.
/// Will stay alive even after a session has been completed to send the same files to another device.
final selectedSendingFilesProvider = ReduxProvider<SelectedSendingFilesNotifier, List<CrossFile>>((ref) {
  return SelectedSendingFilesNotifier();
});

class SelectedSendingFilesNotifier extends ReduxNotifier<List<CrossFile>> {
  @override
  List<CrossFile> init() => [];
}

/// Adds a message.
class AddMessageAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final String message;
  final int? index;

  AddMessageAction({
    required this.message,
    this.index,
  });

  @override
  List<CrossFile> reduce() {
    final List<int> bytes = utf8.encode(message);
    final file = CrossFile(
      name: '${_uuid.v4()}.txt',
      fileType: FileType.text,
      size: bytes.length,
      thumbnail: null,
      asset: null,
      path: null,
      bytes: bytes,
      lastModified: null,
      lastAccessed: null,
    );

    return List.unmodifiable(
      [
        ...state,
      ]..insert(index ?? state.length, file),
    );
  }
}

/// Updates a message.
class UpdateMessageAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final String message;
  final int index;

  UpdateMessageAction({
    required this.message,
    required this.index,
  });

  @override
  List<CrossFile> reduce() {
    dispatch(RemoveSelectedFileAction(index));
    dispatch(AddMessageAction(message: message, index: index));
    return state;
  }
}

/// Adds a binary file to the list.
/// During the sending process, the file will be read from the memory.
class AddBinaryAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final Uint8List bytes;
  final FileType fileType;
  final String fileName;

  AddBinaryAction({
    required this.bytes,
    required this.fileType,
    required this.fileName,
  });

  @override
  List<CrossFile> reduce() {
    final file = CrossFile(
      name: fileName,
      fileType: fileType,
      size: bytes.length,
      thumbnail: fileType == FileType.image ? bytes : null,
      asset: null,
      path: null,
      bytes: bytes,
      lastModified: null,
      lastAccessed: null,
    );

    return List.unmodifiable([
      ...state,
      file,
    ]);
  }
}

/// Adds one or more files to the list.
class AddFilesAction<T> extends AsyncReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final Iterable<T> files;
  final Future<CrossFile> Function(T) converter;

  AddFilesAction({
    required this.files,
    required this.converter,
  });

  @override
  Future<List<CrossFile>> reduce() async {
    final newFiles = <CrossFile>[];
    for (final file in files) {
      // we do it sequential because there are bugs
      //  https://github.com/fluttercandies/flutter_photo_manager/issues/589

      final crossFile = await converter(file);
      final isAlreadySelect = state.any((element) => element.isSameFile(otherFile: crossFile));
      if (!isAlreadySelect) {
        newFiles.add(crossFile);
      }
    }
    return List.unmodifiable([
      ...state,
      ...newFiles,
    ]);
  }
}

/// Adds files inside the directory recursively.
class AddDirectoryAction extends AsyncReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final String directoryPath;

  AddDirectoryAction(this.directoryPath);

  @override
  Future<List<CrossFile>> reduce() async {
    _logger.info('Reading files in $directoryPath');
    final newFiles = <CrossFile>[];
    final directoryName = p.basename(directoryPath);
    final sendIgnore = SendIgnore();
    await for (final entity in Directory(directoryPath).list(recursive: true)) {
      if (entity is File) {
        final innerRelative = p.relative(entity.path, from: directoryPath).replaceAll('\\', '/');
        final relative = '$directoryName/$innerRelative';
        if (sendIgnore.isIgnoreFile(p.basename(entity.path))) {
          sendIgnore.loadIgnoreContent(
            parentPath: innerRelative.contains('/') ? p.dirname(innerRelative) : null,
            ignoreContents: await entity.readAsLines(),
          );
          _logger.info('Loaded ignore file: $innerRelative');
          continue;
        } else if (sendIgnore.isIgnored(innerRelative)) {
          _logger.info('Ignored: $innerRelative');
          continue;
        }

        _logger.info('Add file $relative');

        final metadata = await readFileMetadata(path: entity.path);
        final file = CrossFile(
          name: relative,
          fileType: relative.guessFileType(),
          size: entity.lengthSync(),
          thumbnail: null,
          asset: null,
          path: entity.path,
          bytes: null,
          lastModified: metadata?.modified,
          lastAccessed: metadata?.accessed,
        );

        final isAlreadySelect = state.any((element) => element.isSameFile(otherFile: file));
        if (!isAlreadySelect) {
          newFiles.add(file);
        }
      }
    }

    return List.unmodifiable([
      ...state,
      ...newFiles,
    ]);
  }
}

/// A special [AddDirectoryAction] specifically for Android.
class AddAndroidDirectoryAction extends AsyncReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final android_channel.PickDirectoryResult result;

  AddAndroidDirectoryAction(this.result);

  @override
  Future<List<CrossFile>> reduce() async {
    final newFiles = <CrossFile>[];
    _logger.info('Reading files in ${result.directoryUri}');

    final basePath = ContentUriHelper.getPathFromTreeUri(result.directoryUri);
    if (basePath == null) {
      _logger.warning('Could not get base path from ${result.directoryUri}');
      return state;
    }
    final folderName = ContentUriHelper.getEntityNameFromPath(basePath);
    if (folderName == null) {
      _logger.warning('Could not get folder name from $basePath');
      return state;
    }

    for (final file in result.files) {
      final relative = ContentUriHelper.guessRelativePathFromPickedFileContentUri(
        folderContentUri: result.directoryUri,
        basePath: basePath,
        folderName: folderName,
        uri: file.uri,
      );
      if (relative == null) {
        _logger.warning('Could not get relative path from ${file.uri}');
        continue;
      }
      _logger.info('Add file $relative (${file.uri})');

      final crossFile = CrossFile(
        name: relative,
        fileType: file.name.guessFileType(),
        size: file.size,
        thumbnail: null,
        asset: null,
        path: file.uri,
        bytes: null,
        // SAF only provides milliseconds, so there is no point statting in Rust.
        lastModified: file.lastModified,
        lastAccessed: null,
      );

      final isAlreadySelect = state.any((element) => element.isSameFile(otherFile: crossFile));
      if (!isAlreadySelect) {
        newFiles.add(crossFile);
      }
    }

    return List.unmodifiable([
      ...state,
      ...newFiles,
    ]);
  }
}

/// Removes a file at the given [index].
class RemoveSelectedFileAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> with GlobalActions {
  final int index;

  RemoveSelectedFileAction(this.index);

  @override
  List<CrossFile> reduce() {
    return List<CrossFile>.unmodifiable([...state]..removeAt(index));
  }

  @override
  void after() {
    if (state.isEmpty) {
      global.dispatchAsync(ClearCacheAction()); // ignore: discarded_futures
    }
  }
}

/// Loads the selection from the arguments of the app start.
/// Returns `true` if files were added.
class LoadSelectionFromArgsAction extends AsyncReduxActionWithResult<SelectedSendingFilesNotifier, List<CrossFile>, bool> {
  final List<String> args;

  LoadSelectionFromArgsAction(this.args);

  @override
  Future<(List<CrossFile>, bool)> reduce() async {
    bool filesAdded = false;
    bool nextShare = false;
    bool nextText = false;
    for (final arg in args) {
      if (arg == '--share') {
        nextShare = true;
        continue;
      }
      if (arg == '--text' || arg == '-t') {
        nextText = true;
        continue;
      }
      if (nextShare) {
        nextShare = false;
        final json = jsonDecode(arg);
        final SharedMedia payload = SharedMedia.decode(json);
        final message = payload.content;
        if (message != null && message.trim().isNotEmpty) {
          dispatch(AddMessageAction(message: message));
        }
        await dispatchAsync(
          AddFilesAction(
            files: payload.attachments?.where((a) => a != null).cast<SharedAttachment>() ?? <SharedAttachment>[],
            converter: CrossFileConverters.convertSharedAttachment,
          ),
        );
        filesAdded = true;
        continue;
      }
      if (nextText) {
        nextText = false;
        if (arg.trim().isNotEmpty) {
          dispatch(AddMessageAction(message: arg.trim()));
          filesAdded = true;
        }
        continue;
      }
      if (arg.startsWith('-')) {
        continue;
      }

      final file = File(arg);
      final directory = Directory(arg);

      if (file.existsSync()) {
        await dispatchAsync(
          AddFilesAction(
            files: [file],
            converter: CrossFileConverters.convertFile,
          ),
        );
        filesAdded = true;
      } else if (directory.existsSync()) {
        await dispatchAsync(AddDirectoryAction(arg));
        filesAdded = true;
      }
    }

    return (state, filesAdded);
  }
}

/// Adds already-converted [CrossFile] instances while preserving deduplication.
class AddCrossFilesAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final List<CrossFile> files;

  AddCrossFilesAction(this.files);

  @override
  List<CrossFile> reduce() {
    if (files.isEmpty) {
      return state;
    }
    final newFiles = <CrossFile>[];
    for (final crossFile in files) {
      if (!_containsSamePath(state, crossFile) && !_containsSamePath(newFiles, crossFile)) {
        newFiles.add(crossFile);
      }
    }
    if (newFiles.isEmpty) {
      return state;
    }
    return List.unmodifiable([
      ...state,
      ...newFiles,
    ]);
  }
}

/// Removes items starting at [startIndex] without triggering cache cleanup.
/// Used by immediate-send flows before starting a background upload that may still read temp files.
class RemoveSelectionFromIndexAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> {
  final int startIndex;

  RemoveSelectionFromIndexAction(this.startIndex);

  @override
  List<CrossFile> reduce() {
    if (startIndex <= 0) {
      return const [];
    }
    if (startIndex >= state.length) {
      return state;
    }
    return List<CrossFile>.unmodifiable(state.sublist(0, startIndex));
  }
}

/// Removes all files from the list.
class ClearSelectionAction extends ReduxAction<SelectedSendingFilesNotifier, List<CrossFile>> with GlobalActions {
  @override
  List<CrossFile> reduce() {
    return const [];
  }

  @override
  void after() {
    global.dispatchAsync(ClearCacheAction()); // ignore: discarded_futures
  }
}
