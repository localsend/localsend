import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/isolate/child/server_isolate.dart';
import 'package:localsend_isolates/src/task/server/file_saver.dart';

HttpServerReceiveConfig _config(String sessionId, {String destinationDirectory = 'content://tree/dest'}) {
  return HttpServerReceiveConfig(
    sessionId: sessionId,
    fileNameMap: const {'f1': 'a.bin', 'f2': 'b.bin'},
    destinationDirectory: destinationDirectory,
    cacheDirectory: '/tmp/cache',
    saveToGallery: false,
    androidSdkInt: 34,
  );
}

void main() {
  setUpAll(() {
    RustLib.initMock(api: _MockRustLibApi());
  });

  test('retireSession waits for accepted retry upload to succeed before deleting SAF URI', () async {
    final holder = ReceiveSessionHolder();
    final session = ReceiveSessionState(_config('s1'), reservedPaths: holder.reservedPaths);
    holder.session = session;

    const safUri = 'content://tree/dest/document/a.bin';
    session.recordFailedSafUri('f1', safUri);

    final retryGate = Completer<void>();
    session.enqueueUpload('f1', () async {
      await retryGate.future;
      session.clearFailedSafUri('f1');
    });

    final deleted = <String>[];
    final cleanupFuture = holder.retireSession(
      expectedSessionId: 's1',
      enableSafCleanup: true,
      deleteDocument: (uri) async {
        deleted.add(uri);
        return true;
      },
    );

    expect(holder.session, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(deleted, isEmpty);

    retryGate.complete();
    await cleanupFuture;
    expect(deleted, isEmpty);
  });

  test('retireSession waits for in-flight failure recorded after SessionEnd', () async {
    final holder = ReceiveSessionHolder();
    final session = ReceiveSessionState(_config('s2'), reservedPaths: holder.reservedPaths);
    holder.session = session;

    const safUri = 'content://tree/dest/document/b.bin';
    final failGate = Completer<void>();
    session.enqueueUpload('f2', () async {
      await failGate.future;
      session.recordFailedSafUri('f2', safUri);
    });

    final deleted = <String>[];
    final cleanupFuture = holder.retireSession(
      expectedSessionId: 's2',
      enableSafCleanup: true,
      deleteDocument: (uri) async {
        deleted.add(uri);
        return true;
      },
    );

    expect(holder.session, isNull);
    await Future<void>.delayed(Duration.zero);
    expect(deleted, isEmpty);

    failGate.complete();
    await cleanupFuture;
    expect(deleted, [safUri]);
  });

  test('unrelated open upload does not delay SAF cleanup of another failed file', () async {
    final holder = ReceiveSessionHolder();
    final session = ReceiveSessionState(_config('s-per-file'), reservedPaths: holder.reservedPaths);
    holder.session = session;

    const failedF1Uri = 'content://tree/dest/document/a.bin';
    session.recordFailedSafUri('f1', failedF1Uri);

    final openF2Gate = Completer<void>();
    session.enqueueUpload('f2', () async {
      await openF2Gate.future;
    });

    final deleted = <String>[];
    final cleanupFuture = holder.retireSession(
      expectedSessionId: 's-per-file',
      enableSafCleanup: true,
      deleteDocument: (uri) async {
        deleted.add(uri);
        return true;
      },
    );

    await Future<void>.delayed(Duration.zero);
    expect(deleted, [failedF1Uri]);

    openF2Gate.complete();
    await cleanupFuture;
    expect(deleted, [failedF1Uri]);
  });

  test('receiver cancel keeps destination path reserved across new session until writer settles', () async {
    final tempDir = await Directory.systemTemp.createTemp('localsend-reserve-');
    addTearDown(() => tempDir.delete(recursive: true));

    final holder = ReceiveSessionHolder();
    await holder.replaceSession(_config('s-old', destinationDirectory: tempDir.path), enableSafCleanup: false);
    final oldSession = holder.session!;

    final writerGate = Completer<void>();
    final targetA = await prepareFileSaveTarget(
      destinationDirectory: tempDir.path,
      cacheDirectory: tempDir.path,
      fileName: 'report.pdf',
      saveToGallery: false,
      createdDirectories: oldSession.createdDirectories,
      reservedPaths: oldSession.reservedPaths,
    );
    oldSession.trackReservedPath('f1', targetA.path!);

    oldSession.enqueueUpload('f1', () async {
      await writerGate.future;
    });

    final cancelCleanup = holder.retireSession(expectedSessionId: 's-old', enableSafCleanup: false);
    await holder.replaceSession(_config('s-new', destinationDirectory: tempDir.path), enableSafCleanup: false);
    final newSession = holder.session!;

    final targetB = await prepareFileSaveTarget(
      destinationDirectory: tempDir.path,
      cacheDirectory: tempDir.path,
      fileName: 'report.pdf',
      saveToGallery: false,
      createdDirectories: newSession.createdDirectories,
      reservedPaths: newSession.reservedPaths,
    );
    newSession.trackReservedPath('f1', targetB.path!);

    expect(targetB.path, isNot(targetA.path));
    expect(holder.reservedPaths, containsAll([targetA.path, targetB.path]));

    writerGate.complete();
    await cancelCleanup;
    expect(holder.reservedPaths, isNot(contains(targetA.path)));
    expect(holder.reservedPaths, contains(targetB.path));

    await holder.retireSession(expectedSessionId: 's-new', enableSafCleanup: false);
    expect(holder.reservedPaths, isEmpty);
  });
}

class _MockRustLibApi implements RustLibApi {
  @override
  String crateApiFilenameSanitizeFileName({required String name}) => name;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
