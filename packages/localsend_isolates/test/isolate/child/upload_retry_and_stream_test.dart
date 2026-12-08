import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/src/isolate/child/upload_isolate.dart';
import 'package:localsend_isolates/src/task/upload/http_upload.dart';

void main() {
  group('runUploadWithRetry', () {
    test('does not retry terminal HTTP 500 error', () async {
      var attempts = 0;
      var refreshes = 0;

      await expectLater(
        runUploadWithRetry<int>(
          initialClient: 1,
          refreshClient: () => ++refreshes + 1,
          isActive: () => true,
          uploadAttempt: (client, attempt) async {
            attempts++;
            throw const RsHttpClientError.statusCode(status: 500, message: 'Disk full');
          },
        ),
        throwsA(
          isA<RsHttpClientError_StatusCode>().having((e) => e.status, 'status', 500).having((e) => e.message, 'message', 'Disk full'),
        ),
      );

      expect(attempts, 1);
      expect(refreshes, 0);
    });

    test('preserves initial network error when retry is rejected with 403', () async {
      var attempts = 0;
      var refreshes = 0;
      final delayedAttempts = <int>[];

      await expectLater(
        runUploadWithRetry<int>(
          initialClient: 1,
          refreshClient: () => ++refreshes + 1,
          isActive: () => true,
          retryDelay: (attempt) async => delayedAttempts.add(attempt),
          uploadAttempt: (client, attempt) async {
            attempts++;
            if (attempt == 1) {
              throw const RsHttpClientError.reqwest('connection reset');
            }
            throw const RsHttpClientError.statusCode(status: 403, message: 'Invalid token or IP address');
          },
        ),
        throwsA(
          isA<RsHttpClientError_Reqwest>().having((e) => e.field0, 'message', 'connection reset'),
        ),
      );

      expect(attempts, 2);
      expect(refreshes, 1);
      expect(delayedAttempts, [1]);
    });

    test('retries 503 and reqwest errors with backoff and refreshed client until success', () async {
      final seenClients = <int>[];
      final delayedAttempts = <int>[];
      var nextClient = 1;

      await runUploadWithRetry<int>(
        initialClient: nextClient,
        refreshClient: () => ++nextClient,
        isActive: () => true,
        retryDelay: (attempt) async => delayedAttempts.add(attempt),
        uploadAttempt: (client, attempt) async {
          seenClients.add(client);
          if (attempt == 1) {
            throw const RsHttpClientError.reqwest('broken pipe');
          }
          if (attempt == 2) {
            throw const RsHttpClientError.statusCode(status: 503, message: 'Upload stream interrupted');
          }
        },
      );

      expect(seenClients, [1, 2, 3]);
      expect(delayedAttempts, [1, 2]);
    });

    test('retries 422 checksum mismatch immediately without refreshing client', () async {
      final seenClients = <int>[];
      final delayedAttempts = <int>[];
      var refreshes = 0;

      await runUploadWithRetry<int>(
        initialClient: 1,
        refreshClient: () => ++refreshes + 1,
        isActive: () => true,
        retryDelay: (attempt) async => delayedAttempts.add(attempt),
        uploadAttempt: (client, attempt) async {
          seenClients.add(client);
          if (attempt == 1) {
            throw const RsHttpClientError.statusCode(status: 422, message: 'Checksum mismatch');
          }
        },
      );

      expect(seenClients, [1, 1]);
      expect(refreshes, 0);
      expect(delayedAttempts, isEmpty);
    });
  });

  group('forwardUploadStream', () {
    test('does not cancel shared token when upload ends before in-memory chunk is added', () async {
      var cancelled = false;
      var closed = false;

      final uploadCompleter = Completer<void>();
      unawaited(uploadCompleter.future.catchError((_) {}));
      uploadCompleter.completeError(const RsHttpClientError.unreachable('connection reset'));

      await expectLater(
        forwardUploadStream(
          stream: Stream.value(const [1, 2, 3]),
          addChunk: (_) async {
            throw StateError('receiver dropped');
          },
          closeSink: () => closed = true,
          uploadFuture: uploadCompleter.future,
          onSourceError: () => cancelled = true,
        ),
        throwsA(isA<RsHttpClientError_Unreachable>()),
      );

      expect(cancelled, isFalse);
      expect(closed, isFalse);
    });

    test('cancels token when source stream itself fails', () async {
      var cancelled = false;
      final uploadCompleter = Completer<void>();

      await expectLater(
        forwardUploadStream(
          stream: Stream<List<int>>.error(Exception('source read error')),
          addChunk: (_) async {},
          closeSink: () {},
          uploadFuture: uploadCompleter.future,
          onSourceError: () {
            cancelled = true;
            if (!uploadCompleter.isCompleted) {
              uploadCompleter.completeError(const RsHttpClientError.other('Upload cancelled'));
            }
          },
        ),
        throwsA(isA<Exception>()),
      );

      expect(cancelled, isTrue);
    });
  });
}
