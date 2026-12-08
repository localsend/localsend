import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/src/isolate/child/server_isolate.dart';

HttpServerReceiveConfig _config(String sessionId) {
  return HttpServerReceiveConfig(
    sessionId: sessionId,
    fileNameMap: const {'f1': 'a.bin', 'f2': 'b.bin'},
    destinationDirectory: 'content://tree/dest',
    cacheDirectory: '/tmp/cache',
    saveToGallery: false,
    androidSdkInt: 34,
  );
}

void main() {
  test('retireSession waits for accepted retry upload to succeed before deleting SAF URI', () async {
    final holder = ReceiveSessionHolder();
    final session = ReceiveSessionState(_config('s1'));
    holder.session = session;

    const safUri = 'content://tree/dest/document/a.bin';
    session.recordFailedSafUri(safUri);

    final retryGate = Completer<void>();
    session.enqueueUpload('f1', () async {
      await retryGate.future;
      session.clearFailedSafUri(safUri);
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
    final session = ReceiveSessionState(_config('s2'));
    holder.session = session;

    const safUri = 'content://tree/dest/document/b.bin';
    final failGate = Completer<void>();
    session.enqueueUpload('f2', () async {
      await failGate.future;
      session.recordFailedSafUri(safUri);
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

  test('receiver cancel cleans failed SAF URIs after uploads settle without blocking new session', () async {
    final holder = ReceiveSessionHolder();
    final oldSession = ReceiveSessionState(_config('s-old'));
    holder.session = oldSession;

    const earlierFailedUri = 'content://tree/dest/document/earlier.bin';
    const inFlightFailedUri = 'content://tree/dest/document/inflight.bin';
    oldSession.recordFailedSafUri(earlierFailedUri);

    final inFlightGate = Completer<void>();
    oldSession.enqueueUpload('f2', () async {
      await inFlightGate.future;
      oldSession.recordFailedSafUri(inFlightFailedUri);
    });

    final deleted = <String>[];
    final cancelCleanup = holder.retireSession(
      expectedSessionId: 's-old',
      enableSafCleanup: true,
      deleteDocument: (uri) async {
        deleted.add(uri);
        return true;
      },
    );

    expect(holder.session, isNull);

    await holder.replaceSession(
      _config('s-new'),
      enableSafCleanup: true,
      deleteDocument: (uri) async {
        deleted.add(uri);
        return true;
      },
    );
    expect(holder.session?.config.sessionId, 's-new');
    expect(deleted, isEmpty);

    inFlightGate.complete();
    await cancelCleanup;
    expect(deleted, unorderedEquals([earlierFailedUri, inFlightFailedUri]));
    expect(holder.session?.config.sessionId, 's-new');
  });
}
