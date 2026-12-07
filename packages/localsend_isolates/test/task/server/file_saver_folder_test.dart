import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:localsend_isolates/util/content_uri_helper.dart';
import 'package:path/path.dart' as p;

const _localsendChannel = MethodChannel('org.localsend.localsend_app/localsend');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory destination;
  late Directory cacheDir;

  setUpAll(() {
    RustLib.initMock(api: _MockRustLibApi());
  });

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('file_saver_folder');
    destination = Directory(p.join(tempDir.path, 'downloads'))..createSync();
    cacheDir = Directory(p.join(tempDir.path, 'cache'))..createSync();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, null);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('merges into existing writable directory and renames colliding leaf files', () async {
    final existingDir = Directory(p.join(destination.path, 'Folder', 'sub'))..createSync(recursive: true);
    final existingRootFile = File(p.join(destination.path, 'Folder', 'existing.txt'))..writeAsStringSync('keep-root');
    final existingSubFile = File(p.join(existingDir.path, 'other.txt'))..writeAsStringSync('keep-sub');

    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/existing.txt', 'Folder/sub/new.txt', 'Folder/sub/other.txt'],
    );

    final target1 = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/existing.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );
    final target2 = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/sub/new.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );
    final target3 = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/sub/other.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );

    expect(target1.path, p.join(destination.path, 'Folder', 'existing (2).txt'));
    expect(target2.path, p.join(destination.path, 'Folder', 'sub', 'new.txt'));
    expect(target3.path, p.join(destination.path, 'Folder', 'sub', 'other (2).txt'));
    expect(existingRootFile.readAsStringSync(), 'keep-root');
    expect(existingSubFile.readAsStringSync(), 'keep-sub');
  });

  test('auto-renames colliding root folder without splitting on dots consistently across concurrent files', () async {
    File(p.join(destination.path, 'v1.0')).writeAsStringSync('blocking-file-1');
    File(p.join(destination.path, 'v1.0 (2)')).writeAsStringSync('blocking-file-2');

    final state = ReceiveDirectoryState(
      sessionFileNames: ['v1.0/readme.txt', 'v1.0/sub/data.json', 'v1.0/sub/deep/item.bin'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'v1.0/readme.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'v1.0/sub/data.json',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'v1.0/sub/deep/item.bin',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
    ]);

    expect(targets[0].path, p.join(destination.path, 'v1.0 (3)', 'readme.txt'));
    expect(targets[1].path, p.join(destination.path, 'v1.0 (3)', 'sub', 'data.json'));
    expect(targets[2].path, p.join(destination.path, 'v1.0 (3)', 'sub', 'deep', 'item.bin'));
  });

  test('renames entire incoming folder batch when a required nested subdirectory collides with a file', () async {
    final existingRoot = Directory(p.join(destination.path, 'Folder'))..createSync();
    File(p.join(existingRoot.path, 'sub')).writeAsStringSync('file-blocking-subdir');

    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/a.txt', 'Folder/sub/b.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/sub/b.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
    ]);

    expect(targets[0].path, p.join(destination.path, 'Folder (2)', 'a.txt'));
    expect(targets[1].path, p.join(destination.path, 'Folder (2)', 'sub', 'b.txt'));
  });

  test('reserves unique paths for concurrent duplicate filenames inside the same folder', () async {
    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/dup.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/dup.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/dup.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/dup.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
    ]);

    final paths = targets.map((t) => t.path).toSet();
    expect(
      paths,
      {
        p.join(destination.path, 'Folder', 'dup.txt'),
        p.join(destination.path, 'Folder', 'dup (2).txt'),
        p.join(destination.path, 'Folder', 'dup (3).txt'),
      },
    );
  });

  test('SAF merges into existing directory using resolved document URI', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    final dirCalls = <(String documentUri, String directoryName, bool allowExisting)>[];
    final fileCalls = <(String parentUri, String fileName)>[];
    var nextFd = 100;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final documentUri = args['documentUri'] as String;
          final directoryName = args['directoryName'] as String;
          final allowExisting = args['allowExisting'] as bool;
          dirCalls.add((documentUri, directoryName, allowExisting));
          if (directoryName == 'Folder') {
            return '$rootDocUri%2FFolder';
          }
          if (directoryName == 'sub') {
            return '$rootDocUri%2FFolder%2Fsub';
          }
          throw StateError('Unexpected directoryName: $directoryName');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          fileCalls.add((parentUri, fileName));
          return {'uri': '$parentUri%2F$fileName', 'fd': nextFd++};
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/a.txt', 'Folder/sub/b.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/sub/b.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
    ]);

    expect(targets[0].path, isNull);
    expect(targets[0].fileDescriptor, isNotNull);
    expect(targets[0].displayPath, '$rootDocUri%2FFolder%2Fa.txt');
    expect(targets[1].displayPath, '$rootDocUri%2FFolder%2Fsub%2Fb.txt');
    expect(
      dirCalls.where((call) => call.$2 == 'Folder').toList(),
      [(rootDocUri, 'Folder', true)],
    );
    expect(
      fileCalls,
      containsAll([
        ('$rootDocUri%2FFolder', 'a.txt'),
        ('$rootDocUri%2FFolder%2Fsub', 'b.txt'),
      ]),
    );
  });

  test('SAF auto-renames root folder cleanly when SAF returns collision or permission failure', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    final attemptedDirs = <String>[];
    final createdFiles = <(String parentUri, String fileName)>[];
    var nextFd = 200;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final documentUri = args['documentUri'] as String;
          final directoryName = args['directoryName'] as String;
          attemptedDirs.add(directoryName);
          if (directoryName == 'v1.0') {
            throw PlatformException(code: 'COLLISION_NOT_DIR', message: 'A file exists at v1.0');
          }
          if (directoryName == 'v1.0 (2)') {
            throw PlatformException(code: 'PERMISSION_DENIED', message: 'Unwritable existing folder');
          }
          if (directoryName == 'v1.0 (3)') {
            return '$rootDocUri%2Fv1.0%20(3)';
          }
          if (directoryName == 'sub' && documentUri == '$rootDocUri%2Fv1.0%20(3)') {
            return '$rootDocUri%2Fv1.0%20(3)%2Fsub';
          }
          throw StateError('Unexpected dir call: $documentUri / $directoryName');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          createdFiles.add((parentUri, fileName));
          return {'uri': '$parentUri%2F$fileName', 'fd': nextFd++};
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final state = ReceiveDirectoryState(
      sessionFileNames: ['v1.0/a.txt', 'v1.0/sub/b.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'v1.0/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'v1.0/sub/b.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
    ]);

    expect(attemptedDirs, ['v1.0', 'v1.0 (2)', 'v1.0 (3)', 'sub']);
    expect(targets[0].displayPath, '$rootDocUri%2Fv1.0%20(3)%2Fa.txt');
    expect(targets[1].displayPath, '$rootDocUri%2Fv1.0%20(3)%2Fsub%2Fb.txt');
    expect(
      createdFiles,
      containsAll([
        ('$rootDocUri%2Fv1.0%20(3)', 'a.txt'),
        ('$rootDocUri%2Fv1.0%20(3)%2Fsub', 'b.txt'),
      ]),
    );
  });
}

class _MockRustLibApi implements RustLibApi {
  @override
  String crateApiFilenameSanitizeFileName({required String name}) => name;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
