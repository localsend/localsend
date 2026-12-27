import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';
import 'package:localsend_isolates/util/android_channel.dart';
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

  test('SAF merges into existing directory using opaque document URIs', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueFolderUri = '$treeUri/document/opaque-doc-folder-1';
    const opaqueSubUri = '$treeUri/document/opaque-doc-sub-2';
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
          if (directoryName == 'Folder' && documentUri == rootDocUri) {
            return opaqueFolderUri;
          }
          if (directoryName == 'sub' && documentUri == opaqueFolderUri) {
            return opaqueSubUri;
          }
          throw StateError('Unexpected directoryName: $directoryName in $documentUri');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          fileCalls.add((parentUri, fileName));
          final id = nextFd++;
          return {'uri': '$treeUri/document/opaque-file-$id', 'fd': id};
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
    expect(targets[0].displayPath, startsWith('$treeUri/document/opaque-file-'));
    expect(targets[1].displayPath, startsWith('$treeUri/document/opaque-file-'));
    expect(
      dirCalls.where((call) => call.$2 == 'Folder').toList(),
      [(rootDocUri, 'Folder', true)],
    );
    expect(
      fileCalls,
      containsAll([
        (opaqueFolderUri, 'a.txt'),
        (opaqueSubUri, 'b.txt'),
      ]),
    );
  });

  test('SAF auto-renames root folder cleanly when SAF returns collision or DIR_NOT_WRITABLE', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueRenamedUri = '$treeUri/document/opaque-v1-3';
    const opaqueRenamedSubUri = '$treeUri/document/opaque-v1-3-sub';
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
            throw PlatformException(code: 'DIR_NOT_WRITABLE', message: 'Directory v1.0 (2) is not writable');
          }
          if (directoryName == 'v1.0 (3)' && documentUri == rootDocUri) {
            return opaqueRenamedUri;
          }
          if (directoryName == 'sub' && documentUri == opaqueRenamedUri) {
            return opaqueRenamedSubUri;
          }
          throw StateError('Unexpected dir call: $documentUri / $directoryName');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          createdFiles.add((parentUri, fileName));
          final id = nextFd++;
          return {'uri': '$treeUri/document/opaque-created-$id', 'fd': id};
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
    expect(targets[0].fileDescriptor, isNotNull);
    expect(targets[1].fileDescriptor, isNotNull);
    expect(
      createdFiles,
      containsAll([
        (opaqueRenamedUri, 'a.txt'),
        (opaqueRenamedSubUri, 'b.txt'),
      ]),
    );
  });

  test('SAF fails immediately on parent-level PERMISSION_DENIED without retrying candidates', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final attemptedDirs = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'createDirectory') {
        attemptedDirs.add(args['directoryName'] as String);
        throw PlatformException(code: 'PERMISSION_DENIED', message: 'Tree grant revoked');
      }
      throw UnsupportedError('Unexpected method ${call.method}');
    });

    final state = ReceiveDirectoryState(sessionFileNames: ['Folder/a.txt']);
    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED'),
      ),
    );
    expect(attemptedDirs, ['Folder']);
  });

  test('SAF retries to numbered root on directory-local PERMISSION_DENIED and skips genuine collisions', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueDir1 = '$treeUri/document/opaque-local-1';
    const opaqueDir3 = '$treeUri/document/opaque-local-3';
    const opaqueSub3 = '$treeUri/document/opaque-local-3-sub';
    final dirCalls = <(String documentUri, String directoryName)>[];
    final createdFiles = <(String parentUri, String fileName)>[];
    var nextFd = 300;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final documentUri = args['documentUri'] as String;
          final directoryName = args['directoryName'] as String;
          dirCalls.add((documentUri, directoryName));
          if (directoryName == 'Folder' && documentUri == rootDocUri) {
            return opaqueDir1;
          }
          if (directoryName == 'sub' && documentUri == opaqueDir1) {
            throw PlatformException(code: 'PERMISSION_DENIED', message: 'Restricted subfolder in Folder');
          }
          if (directoryName == 'Folder (2)' && documentUri == rootDocUri) {
            throw PlatformException(code: 'COLLISION_NOT_DIR', message: 'Occupied by file');
          }
          if (directoryName == 'Folder (3)' && documentUri == rootDocUri) {
            return opaqueDir3;
          }
          if (directoryName == 'sub' && documentUri == opaqueDir3) {
            return opaqueSub3;
          }
          throw StateError('Unexpected dir call: $documentUri / $directoryName');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          createdFiles.add((parentUri, fileName));
          final id = nextFd++;
          return {'uri': '$treeUri/document/opaque-local-file-$id', 'fd': id};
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

    expect(targets[0].fileDescriptor, isNotNull);
    expect(targets[1].fileDescriptor, isNotNull);
    expect(
      dirCalls,
      [
        (rootDocUri, 'Folder'),
        (opaqueDir1, 'sub'),
        (rootDocUri, 'Folder (2)'),
        (rootDocUri, 'Folder (3)'),
        (opaqueDir3, 'sub'),
      ],
    );
    expect(
      createdFiles,
      containsAll([
        (opaqueDir3, 'a.txt'),
        (opaqueSub3, 'b.txt'),
      ]),
    );
  });

  test('SAF stops fast when deep nested paths repeat non-collision failures and caches session exhaustion', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueDir1 = '$treeUri/document/opaque-deep-1';
    const opaqueDir2 = '$treeUri/document/opaque-deep-2';
    const opaqueMid1 = '$treeUri/document/opaque-mid-1';
    const opaqueMid2 = '$treeUri/document/opaque-mid-2';
    final rootAttempts = <String>[];
    var totalDirCalls = 0;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'createDirectory') {
        totalDirCalls++;
        final documentUri = args['documentUri'] as String;
        final directoryName = args['directoryName'] as String;
        if (documentUri == rootDocUri) {
          rootAttempts.add(directoryName);
          return directoryName == 'Folder' ? opaqueDir1 : opaqueDir2;
        }
        if (directoryName == 'a' && documentUri == opaqueDir1) {
          return opaqueMid1;
        }
        if (directoryName == 'a' && documentUri == opaqueDir2) {
          return opaqueMid2;
        }
        if (directoryName == 'b' && (documentUri == opaqueMid1 || documentUri == opaqueMid2)) {
          throw PlatformException(code: 'PERMISSION_DENIED', message: 'Deep nested failure');
        }
        throw StateError('Unexpected dir call: $documentUri / $directoryName');
      }
      throw UnsupportedError('Unexpected method ${call.method}');
    });

    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/a/b/file.txt', 'Folder/a/b/second.txt'],
    );
    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a/b/file.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED'),
      ),
    );
    expect(rootAttempts, ['Folder', 'Folder (2)']);
    final callsAfterFirstFailure = totalDirCalls;

    // A later file for the same raw root in the same session fails fast without creating Folder (3).
    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a/b/second.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
        androidSdkInt: 33,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'PERMISSION_DENIED'),
      ),
    );
    expect(rootAttempts, ['Folder', 'Folder (2)']);
    expect(totalDirCalls, callsAfterFirstFailure);

    // A new receive session starts fresh and can resolve once the provider permits it.
    const opaqueMidFresh = '$treeUri/document/opaque-mid-fresh';
    const opaqueLeafFresh = '$treeUri/document/opaque-leaf-fresh';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final documentUri = args['documentUri'] as String;
          final directoryName = args['directoryName'] as String;
          if (directoryName == 'Folder' && documentUri == rootDocUri) {
            return opaqueDir1;
          }
          if (directoryName == 'a' && documentUri == opaqueDir1) {
            return opaqueMidFresh;
          }
          if (directoryName == 'b' && documentUri == opaqueMidFresh) {
            return opaqueLeafFresh;
          }
          throw StateError('Unexpected dir call: $documentUri / $directoryName');
        case 'createFile':
          return {'uri': '$treeUri/document/opaque-fresh-file', 'fd': 501};
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final freshState = ReceiveDirectoryState(sessionFileNames: ['Folder/a/b/file.txt']);
    final freshTarget = await prepareFileSaveTarget(
      destinationDirectory: treeUri,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/a/b/file.txt',
      saveToGallery: false,
      createdDirectories: freshState.createdDirectories,
      directoryState: freshState,
      androidSdkInt: 33,
    );
    expect(freshTarget.fileDescriptor, 501);
  });

  test('SAF allows a mixed directory-local PERMISSION_DENIED and CREATE_FAILED pair to reach Folder (3)', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueDir1 = '$treeUri/document/opaque-mixed-1';
    const opaqueDir2 = '$treeUri/document/opaque-mixed-2';
    const opaqueDir3 = '$treeUri/document/opaque-mixed-3';
    const opaqueSub3 = '$treeUri/document/opaque-mixed-3-sub';
    final createdFiles = <(String parentUri, String fileName)>[];
    var nextFd = 600;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final documentUri = args['documentUri'] as String;
          final directoryName = args['directoryName'] as String;
          if (directoryName == 'Folder' && documentUri == rootDocUri) {
            return opaqueDir1;
          }
          if (directoryName == 'sub' && documentUri == opaqueDir1) {
            throw PlatformException(code: 'PERMISSION_DENIED', message: 'Nested permission denied on Folder');
          }
          if (directoryName == 'Folder (2)' && documentUri == rootDocUri) {
            return opaqueDir2;
          }
          if (directoryName == 'sub' && documentUri == opaqueDir2) {
            throw PlatformException(code: 'CREATE_FAILED', message: 'Nested create failed on Folder (2)');
          }
          if (directoryName == 'Folder (3)' && documentUri == rootDocUri) {
            return opaqueDir3;
          }
          if (directoryName == 'sub' && documentUri == opaqueDir3) {
            return opaqueSub3;
          }
          throw StateError('Unexpected dir call: $documentUri / $directoryName');
        case 'createFile':
          final parentUri = args['parentUri'] as String;
          final fileName = args['fileName'] as String;
          createdFiles.add((parentUri, fileName));
          final id = nextFd++;
          return {'uri': '$treeUri/document/opaque-mixed-file-$id', 'fd': id};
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

    expect(targets[0].fileDescriptor, isNotNull);
    expect(targets[1].fileDescriptor, isNotNull);
    expect(
      createdFiles,
      containsAll([
        (opaqueDir3, 'a.txt'),
        (opaqueSub3, 'b.txt'),
      ]),
    );
  });

  test('SAF retries candidate-level CREATE_FAILED once and stops fast if parent repeats CREATE_FAILED', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    final rootDocUri = ContentUriHelper.convertTreeUriToDocumentUri(treeUri: treeUri, suffix: null);
    const opaqueRecoveredDir = '$treeUri/document/opaque-recovered-2';
    final recoveredAttempted = <String>[];
    var nextFd = 400;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'createDirectory':
          final directoryName = args['directoryName'] as String;
          recoveredAttempted.add(directoryName);
          if (directoryName == 'Folder') {
            throw PlatformException(code: 'CREATE_FAILED', message: 'Name blocked on provider');
          }
          if (directoryName == 'Folder (2)') {
            return opaqueRecoveredDir;
          }
          throw StateError('Unexpected dir: $directoryName in ${args['documentUri']}');
        case 'createFile':
          final id = nextFd++;
          return {'uri': '$treeUri/document/opaque-recovered-file-$id', 'fd': id};
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final state1 = ReceiveDirectoryState(sessionFileNames: ['Folder/a.txt']);
    final recoveredTarget = await prepareFileSaveTarget(
      destinationDirectory: treeUri,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/a.txt',
      saveToGallery: false,
      createdDirectories: state1.createdDirectories,
      directoryState: state1,
      androidSdkInt: 33,
    );
    expect(recoveredAttempted, ['Folder', 'Folder (2)']);
    expect(recoveredTarget.fileDescriptor, isNotNull);

    // If parent tree fails repeatedly with CREATE_FAILED, stop quickly instead of 1,000 retries.
    final brokenParentAttempts = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'createDirectory') {
        expect(args['documentUri'], rootDocUri);
        brokenParentAttempts.add(args['directoryName'] as String);
        throw PlatformException(code: 'CREATE_FAILED', message: 'Broken parent tree');
      }
      throw UnsupportedError('Unexpected method ${call.method}');
    });

    final state2 = ReceiveDirectoryState(sessionFileNames: ['Folder/a.txt']);
    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: treeUri,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a.txt',
        saveToGallery: false,
        createdDirectories: state2.createdDirectories,
        directoryState: state2,
        androidSdkInt: 33,
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'CREATE_FAILED'),
      ),
    );
    expect(brokenParentAttempts, ['Folder', 'Folder (2)']);
  });

  test('SAF directory ownership allows nested reuse by owner and rejects different incoming root', () async {
    const treeUri = 'content://com.android.externalstorage.documents/tree/primary%3ADownload';
    const opaqueRenamedUri = '$treeUri/document/opaque-owned-dir-2';
    const opaqueSubUri = '$treeUri/document/opaque-owned-sub-2';
    final createdDirectories = <String>{};
    final resolvedDirectoryUris = <String, String>{};
    final directoryOwners = <String, String>{};

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      if (call.method == 'createDirectory') {
        final documentUri = args['documentUri'] as String;
        final directoryName = args['directoryName'] as String;
        if (directoryName == 'Folder (2)') {
          return opaqueRenamedUri;
        }
        if (directoryName == 'sub' && documentUri == opaqueRenamedUri) {
          return opaqueSubUri;
        }
      }
      throw UnsupportedError('Unexpected call ${call.method}: ${call.arguments}');
    });

    final uri1 = await createMissingDirectoriesAndroid(
      parentUri: treeUri,
      fileName: 'Folder (2)/sub/a.txt',
      createdDirectories: createdDirectories,
      resolvedDirectoryUris: resolvedDirectoryUris,
      directoryOwners: directoryOwners,
      rootOwner: 'Folder',
      allowExistingRoot: false,
    );
    expect(uri1, opaqueSubUri);

    // Same incoming owner can nest more paths through Folder (2) without re-creating.
    final uri2 = await createMissingDirectoriesAndroid(
      parentUri: treeUri,
      fileName: 'Folder (2)/other.txt',
      createdDirectories: createdDirectories,
      resolvedDirectoryUris: resolvedDirectoryUris,
      directoryOwners: directoryOwners,
      rootOwner: 'Folder',
    );
    expect(uri2, opaqueRenamedUri);

    // A different incoming root literally named "Folder (2)" treats it as occupied.
    await expectLater(
      createMissingDirectoriesAndroid(
        parentUri: treeUri,
        fileName: 'Folder (2)/b.txt',
        createdDirectories: createdDirectories,
        resolvedDirectoryUris: resolvedDirectoryUris,
        directoryOwners: directoryOwners,
        rootOwner: 'Folder (2)',
      ),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'ALREADY_EXISTS'),
      ),
    );
  });

  test('scopes resolved roots by parent directory so gallery staging does not poison final destination', () async {
    File(p.join(destination.path, 'Folder')).writeAsStringSync('blocking-final-destination');
    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/photo.jpg', 'Folder/doc.txt'],
    );

    final stagedTarget = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/photo.jpg',
      saveToGallery: true,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );
    final finalTarget = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/doc.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );

    expect(stagedTarget.path, p.join(cacheDir.path, 'Folder', 'photo.jpg'));
    expect(finalTarget.path, p.join(destination.path, 'Folder (2)', 'doc.txt'));
    expect(state.resolvedRootFoldersFor(cacheDir.path)['Folder'], 'Folder');
    expect(state.resolvedRootFoldersFor(destination.path)['Folder'], 'Folder (2)');
  });

  test('excludes other incoming root names from fallback candidates and preserves destination ownership', () async {
    File(p.join(destination.path, 'Folder')).writeAsStringSync('blocking-folder');
    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/a.txt', 'Folder (2)/b.txt'],
    );

    final folderTarget = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/a.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );
    final siblingTarget = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder (2)/b.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );

    expect(folderTarget.path, p.join(destination.path, 'Folder (3)', 'a.txt'));
    expect(siblingTarget.path, p.join(destination.path, 'Folder (2)', 'b.txt'));
  });

  test('synchronous root resolution failure does not cache a stale rejected future', () async {
    final blocker = File(p.join(tempDir.path, 'blocked_parent'))..writeAsStringSync('file');
    final destPath = p.join(blocker.path, 'downloads');
    final state = ReceiveDirectoryState(sessionFileNames: ['Folder/a.txt']);

    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: destPath,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      throwsA(isA<FileSystemException>()),
    );

    blocker.deleteSync();
    Directory(destPath).createSync(recursive: true);

    final recoveredTarget = await prepareFileSaveTarget(
      destinationDirectory: destPath,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/a.txt',
      saveToGallery: false,
      createdDirectories: state.createdDirectories,
      directoryState: state,
    );
    expect(recoveredTarget.path, p.join(destPath, 'Folder', 'a.txt'));
  });

  test('separates concurrent case-variant incoming roots onto distinct directories', () async {
    final state = ReceiveDirectoryState(
      sessionFileNames: ['folder/a.txt', 'Folder/b.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'folder/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/b.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
    ]);

    final rootA = p.basename(p.dirname(targets[0].path!));
    final rootB = p.basename(p.dirname(targets[1].path!));
    expect(rootA, 'folder');
    expect(rootB, 'Folder (2)');
    expect(rootA.toLowerCase(), isNot(rootB.toLowerCase()));
  });

  test('separates concurrent distinct raw roots that collide after filename sanitization', () async {
    final state = ReceiveDirectoryState(
      sessionFileNames: ['foo:bar/a.txt', 'foo:bar/sub/c.txt', 'foo*bar/b.txt'],
    );

    final targets = await Future.wait([
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'foo:bar/a.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'foo:bar/sub/c.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'foo*bar/b.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
    ]);

    expect(targets[0].path, p.join(destination.path, 'foo_bar', 'a.txt'));
    expect(targets[1].path, p.join(destination.path, 'foo_bar', 'sub', 'c.txt'));
    expect(targets[2].path, p.join(destination.path, 'foo_bar (2)', 'b.txt'));
  });

  test('permanent nested filesystem failure cleans up empty root and fails fast without creating 1,000 dirs', () async {
    final tooLongSubdir = 'x' * 300;
    final state = ReceiveDirectoryState(
      sessionFileNames: ['Folder/$tooLongSubdir/file.txt', 'Folder/$tooLongSubdir/second.txt'],
    );

    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/$tooLongSubdir/file.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(destination.listSync(), isEmpty);

    // Subsequent files for the same exhausted root in this session fail fast too.
    await expectLater(
      prepareFileSaveTarget(
        destinationDirectory: destination.path,
        cacheDirectory: cacheDir.path,
        fileName: 'Folder/$tooLongSubdir/second.txt',
        saveToGallery: false,
        createdDirectories: state.createdDirectories,
        directoryState: state,
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(destination.listSync(), isEmpty);

    // A fresh session starts clean.
    final freshState = ReceiveDirectoryState(sessionFileNames: ['Folder/normal.txt']);
    final recovered = await prepareFileSaveTarget(
      destinationDirectory: destination.path,
      cacheDirectory: cacheDir.path,
      fileName: 'Folder/normal.txt',
      saveToGallery: false,
      createdDirectories: freshState.createdDirectories,
      directoryState: freshState,
    );
    expect(recovered.path, p.join(destination.path, 'Folder', 'normal.txt'));
  });

  test('recoverable ENOSPC allows later recovery in the same session while structural error stays cached', () async {
    final state1 = ReceiveDirectoryState(
      sessionFileNames: ['Folder/sub/file1.txt', 'Folder/sub/file2.txt'],
    );

    var simulateDiskFull = true;
    var subCreateAttempts = 0;

    await IOOverrides.runZoned(
      createDirectory: (path) {
        final realDir = Zone.root.run(() => Directory(path));
        if (p.basename(path) != 'sub') {
          return realDir;
        }
        return _InterceptingDirectory(
          realDir,
          onCreateSync: () {
            if (!realDir.existsSync()) {
              subCreateAttempts++;
            }
            if (simulateDiskFull) {
              throw FileSystemException(
                'No space left on device',
                path,
                OSError('No space left on device', Platform.isWindows ? 112 : 28),
              );
            }
          },
        );
      },
      () async {
        await expectLater(
          prepareFileSaveTarget(
            destinationDirectory: destination.path,
            cacheDirectory: cacheDir.path,
            fileName: 'Folder/sub/file1.txt',
            saveToGallery: false,
            createdDirectories: state1.createdDirectories,
            directoryState: state1,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(subCreateAttempts, 1);
        expect(destination.listSync(), isEmpty);

        // Once disk space is freed, a later file in the same session recovers cleanly.
        simulateDiskFull = false;
        final target2 = await prepareFileSaveTarget(
          destinationDirectory: destination.path,
          cacheDirectory: cacheDir.path,
          fileName: 'Folder/sub/file2.txt',
          saveToGallery: false,
          createdDirectories: state1.createdDirectories,
          directoryState: state1,
        );
        expect(target2.path, p.join(destination.path, 'Folder', 'sub', 'file2.txt'));
        expect(subCreateAttempts, 2);
      },
    );

    // Structural path-length error IS cached for the session so later files fail fast.
    final state2 = ReceiveDirectoryState(
      sessionFileNames: ['Folder2/bad/a.txt', 'Folder2/bad/b.txt'],
    );
    var badCreateAttempts = 0;

    await IOOverrides.runZoned(
      createDirectory: (path) {
        final realDir = Zone.root.run(() => Directory(path));
        if (p.basename(path) != 'bad') {
          return realDir;
        }
        return _InterceptingDirectory(
          realDir,
          onCreateSync: () {
            badCreateAttempts++;
            throw FileSystemException(
              'File name too long',
              path,
              OSError('File name too long', Platform.isWindows ? 206 : 36),
            );
          },
        );
      },
      () async {
        await expectLater(
          prepareFileSaveTarget(
            destinationDirectory: destination.path,
            cacheDirectory: cacheDir.path,
            fileName: 'Folder2/bad/a.txt',
            saveToGallery: false,
            createdDirectories: state2.createdDirectories,
            directoryState: state2,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(badCreateAttempts, 1);

        await expectLater(
          prepareFileSaveTarget(
            destinationDirectory: destination.path,
            cacheDirectory: cacheDir.path,
            fileName: 'Folder2/bad/b.txt',
            saveToGallery: false,
            createdDirectories: state2.createdDirectories,
            directoryState: state2,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(badCreateAttempts, 1);
      },
    );
  });
}

class _InterceptingDirectory implements Directory {
  final Directory _inner;
  final void Function() onCreateSync;

  _InterceptingDirectory(this._inner, {required this.onCreateSync});

  @override
  void createSync({bool recursive = false}) {
    onCreateSync();
    _inner.createSync(recursive: recursive);
  }

  @override
  bool existsSync() => _inner.existsSync();

  @override
  String get path => _inner.path;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}

class _MockRustLibApi implements RustLibApi {
  @override
  String crateApiFilenameSanitizeFileName({required String name}) => name.replaceAll(RegExp(r'[:*]'), '_');

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
