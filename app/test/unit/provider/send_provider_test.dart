import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/model/state/settings_state.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/file_transfer_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/network/send_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/util/notification_strings.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/file_status.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/model/session_status.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show PrepareUploadRequestDto, PrepareUploadResponseDto, ProtocolType;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/util/transfer_notification.dart';
import 'package:refena_flutter/refena_flutter.dart';

import '../../mocks.mocks.dart';

class _SyncState extends Fake implements SyncState {}

class _Settings extends Fake implements SettingsState {
  @override
  bool get createChecksums => false;
}

class _TestSettingsService extends SettingsService {
  _TestSettingsService(super.persistence);

  @override
  SettingsState init() => _Settings();
}

class _CancellationToken extends Fake implements RsCancellationToken {
  @override
  void cancel() {}
}

class _RustLibApi extends Fake implements RustLibApi {
  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() => _CancellationToken();
}

/// A client whose prepare-upload request is answered by the test.
class _HttpClient extends Fake implements RsHttpClient {
  final prepareUploadResponse = Completer<PrepareUploadResult>();
  final prepareUploadCalled = Completer<void>();
  final canceledSessions = <String>[];
  PrepareUploadRequestDto? payload;

  @override
  Future<PrepareUploadResult> prepareUpload({
    required ProtocolType protocol,
    required String ip,
    required int port,
    required PrepareUploadRequestDto payload,
    String? publicKey,
    String? pin,
    required RsCancellationToken cancelToken,
  }) {
    this.payload = payload;
    prepareUploadCalled.complete();
    return prepareUploadResponse.future;
  }

  @override
  Future<void> cancel({required ProtocolType protocol, required String ip, required int port, required String sessionId}) async {
    canceledSessions.add(sessionId);
  }
}

class _HttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _HttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint) => client;
}

void main() {
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    TransferNotification.init(notificationStrings);
    RustLib.initMock(api: _RustLibApi());
  });

  test('Should cancel the remote session when the prepare-upload response arrives after a local cancel', () async {
    final client = _HttpClient();
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
          },
        ),
      ],
    );

    final session = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: [
            const CrossFile(
              name: 'a.txt',
              fileType: FileType.text,
              size: 1,
              thumbnail: null,
              asset: null,
              path: null,
              bytes: [97],
              lastModified: null,
              lastAccessed: null,
            ),
          ],
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;

    ref.notifier(sendProvider).cancelSession(sessionId);
    // The receiver had already answered.
    client.prepareUploadResponse.complete(
      const PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(sessionId: 'remote-session', files: {'file-id': 'token'}),
      ),
    );
    await session;

    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);
    expect(client.canceledSessions, ['remote-session']);
  });

  for (final text in ['Hello, 你好 👋', 'a' * 16384, 'a' * 105000, '中' * 6000]) {
    final bytes = utf8.encode(text);
    test('inline preview is bounded without losing ${bytes.length} bytes of text', () async {
      final client = _HttpClient();
      final ref = RefenaContainer(
        overrides: [
          settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
          httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
          deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
          parentIsolateProvider.overrideWithReducer(
            notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
            reducer: {IsolateDiscoveryReportOutboundAction: null},
          ),
        ],
      );
      addTearDown(ref.disposeContainer);
      final session = ref
          .notifier(sendProvider)
          .startSession(
            target: _createDevice(fingerprint: 'target'),
            files: [
              CrossFile(
                name: 'message.txt',
                fileType: FileType.text,
                size: bytes.length,
                thumbnail: null,
                asset: null,
                path: null,
                bytes: bytes,
                lastModified: null,
                lastAccessed: null,
              ),
            ],
            background: true,
          );
      await client.prepareUploadCalled.future;
      final sessionId = ref.read(sendProvider).keys.single;
      final sendingFile = ref.read(sendProvider)[sessionId]!.files.values.single;
      expect(client.payload!.files.values.single.preview, bytes.length <= 16384 ? text : isNull);
      expect(sendingFile.bytes, bytes);
      expect(sendingFile.file.size, bytes.length);

      ref.notifier(sendProvider).cancelSession(sessionId);
      client.prepareUploadResponse.complete(
        const PrepareUploadResult(
          statusCode: 200,
          response: PrepareUploadResponseDto(sessionId: 'remote', files: {}),
        ),
      );
      await session;
    });
  }

  Future<({RefenaContainer ref, String sessionId, List<String> fileIds})> runUploadBatchScenario({
    required List<String> fileNames,
    required Future<void> Function(StreamController<HttpUploadEvent> controller, List<String> fileIds) emitEvents,
  }) async {
    final client = _HttpClient();
    final uploadEvents = StreamController<HttpUploadEvent>();
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) => (
              state,
              IsolateHttpUploadActionResult(taskId: 1, events: uploadEvents.stream),
            ),
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in fileNames)
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );

    await emitEvents(uploadEvents, fileIds);
    await sessionFuture;
    return (ref: ref, sessionId: sessionId, fileIds: fileIds);
  }

  test('multi-file folder batch handles 500 failure events cleanly without stalling remaining files', () async {
    final result = await runUploadBatchScenario(
      fileNames: const ['Folder/a.txt', 'Folder/b.txt', 'Folder/c.txt'],
      emitEvents: (uploadEvents, fileIds) async {
        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
        uploadEvents.add(HttpUploadFileProgressEvent(fileId: fileIds[0], progress: 1.0));
        uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));

        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
        uploadEvents.add(HttpUploadFileFailedEvent(fileId: fileIds[1], error: '[500] Internal Server Error'));

        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[2]));
        uploadEvents.add(HttpUploadFileProgressEvent(fileId: fileIds[2], progress: 1.0));
        uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[2]));

        await uploadEvents.close();
      },
    );

    final sessionState = result.ref.read(sendProvider)[result.sessionId]!;
    final transferNotifier = result.ref.read(fileTransferProvider);

    expect(sessionState.status, SessionStatus.finishedWithErrors);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[0]), FileStatus.finished);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[1]), FileStatus.failed);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[2]), FileStatus.finished);
    expect(sessionState.files[result.fileIds[1]]!.errorMessage, '[500] Internal Server Error');
    expect(
      transferNotifier.getStatuses(result.sessionId).where((s) => s == FileStatus.queue || s == FileStatus.sending),
      isEmpty,
    );
  });

  test('prematurely closed upload stream marks queued and sending files as failed instead of stalling', () async {
    final result = await runUploadBatchScenario(
      fileNames: const ['Folder/a.txt', 'Folder/b.txt', 'Folder/c.txt'],
      emitEvents: (uploadEvents, fileIds) async {
        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
        uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
        // Close without finishing fileIds[1] (sending) or starting fileIds[2] (queued).
        await uploadEvents.close();
      },
    );

    final sessionState = result.ref.read(sendProvider)[result.sessionId]!;
    final transferNotifier = result.ref.read(fileTransferProvider);

    expect(sessionState.status, SessionStatus.finishedWithErrors);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[0]), FileStatus.finished);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[1]), FileStatus.failed);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[2]), FileStatus.failed);
    expect(sessionState.files[result.fileIds[1]]!.errorMessage, 'Upload did not complete');
    expect(sessionState.files[result.fileIds[2]]!.errorMessage, 'Upload did not complete');
    expect(
      transferNotifier.getStatuses(result.sessionId).where((s) => s == FileStatus.queue || s == FileStatus.sending),
      isEmpty,
    );
  });

  test('errored upload stream marks remaining queued and sending files as failed and finishes session', () async {
    final result = await runUploadBatchScenario(
      fileNames: const ['Folder/a.txt', 'Folder/b.txt'],
      emitEvents: (uploadEvents, fileIds) async {
        uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
        uploadEvents.addError(StateError('Isolate crash'));
        await uploadEvents.close();
      },
    );

    final sessionState = result.ref.read(sendProvider)[result.sessionId]!;
    final transferNotifier = result.ref.read(fileTransferProvider);

    expect(sessionState.status, SessionStatus.finishedWithErrors);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[0]), FileStatus.failed);
    expect(transferNotifier.getStatus(sessionId: result.sessionId, fileId: result.fileIds[1]), FileStatus.failed);
    expect(
      transferNotifier.getStatuses(result.sessionId).where((s) => s == FileStatus.queue || s == FileStatus.sending),
      isEmpty,
    );
  });

  test('completing initial task does not clobber active retry or finalize session while retry task is still running', () async {
    final client = _HttpClient();
    final task1Events = StreamController<HttpUploadEvent>();
    final task2Events = StreamController<HttpUploadEvent>();
    var nextTaskId = 1;

    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) {
              final taskId = nextTaskId++;
              final stream = taskId == 1 ? task1Events.stream : task2Events.stream;
              return (
                state,
                IsolateHttpUploadActionResult(taskId: taskId, events: stream),
              );
            },
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await pumpEventQueue();

    // Task 1: file 0 fails (terminal in task 1), file 1 starts sending.
    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    task1Events.add(HttpUploadFileFailedEvent(fileId: fileIds[0], error: '[500] Internal Server Error'));
    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    await pumpEventQueue();

    // Start retry task 2 for file 0 while task 1 is still active on file 1.
    final retryFuture = ref
        .notifier(sendProvider)
        .sendFile(
          sessionId: sessionId,
          file: ref.read(sendProvider)[sessionId]!.files[fileIds[0]]!,
          isRetry: true,
        );
    task2Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    await pumpEventQueue();

    // Task 1 exits prematurely while retry task 2 is still running for file 0.
    await task1Events.close();
    await sessionFuture;

    final transferNotifier = ref.read(fileTransferProvider);
    expect(ref.read(sendProvider)[sessionId]?.status, SessionStatus.sending);
    expect(transferNotifier.getStatus(sessionId: sessionId, fileId: fileIds[0]), FileStatus.sending);
    expect(transferNotifier.getStatus(sessionId: sessionId, fileId: fileIds[1]), FileStatus.failed);
    expect(ref.read(sendProvider)[sessionId]?.files[fileIds[1]]?.errorMessage, 'Upload did not complete');

    // Now retry task 2 succeeds and closes; the session should finalize cleanly.
    task2Events.add(HttpUploadFileProgressEvent(fileId: fileIds[0], progress: 1.0));
    task2Events.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
    await task2Events.close();
    await retryFuture;

    expect(transferNotifier.getStatus(sessionId: sessionId, fileId: fileIds[0]), FileStatus.finished);
    expect(transferNotifier.getStatus(sessionId: sessionId, fileId: fileIds[1]), FileStatus.failed);
    expect(ref.read(sendProvider)[sessionId]?.status, SessionStatus.finishedWithErrors);
  });

  test('retry task finishing first waits for remaining initial task before finalizing session', () async {
    final client = _HttpClient();
    final task1Events = StreamController<HttpUploadEvent>();
    final task2Events = StreamController<HttpUploadEvent>();
    var nextTaskId = 1;

    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) {
              final taskId = nextTaskId++;
              final stream = taskId == 1 ? task1Events.stream : task2Events.stream;
              return (
                state,
                IsolateHttpUploadActionResult(taskId: taskId, events: stream),
              );
            },
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await pumpEventQueue();

    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    task1Events.add(HttpUploadFileFailedEvent(fileId: fileIds[0], error: '[500] Internal Server Error'));
    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    await pumpEventQueue();

    final retryFuture = ref
        .notifier(sendProvider)
        .sendFile(
          sessionId: sessionId,
          file: ref.read(sendProvider)[sessionId]!.files[fileIds[0]]!,
          isRetry: true,
        );

    // Retry finishes first while task 1 is still active on file 1.
    task2Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    task2Events.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
    await task2Events.close();
    await retryFuture;

    expect(ref.read(sendProvider)[sessionId]?.status, SessionStatus.sending);
    expect(ref.read(fileTransferProvider).getStatus(sessionId: sessionId, fileId: fileIds[0]), FileStatus.finished);

    // Now task 1 completes file 1; background session removes itself only now.
    task1Events.add(HttpUploadFileFinishedEvent(fileId: fileIds[1]));
    await task1Events.close();
    await sessionFuture;

    expect(ref.read(sendProvider)[sessionId], isNull);
  });

  test('late upload events are ignored after session removal and do not recreate transfer state', () async {
    final client = _HttpClient();
    final uploadEvents = StreamController<HttpUploadEvent>();

    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) => (
              state,
              IsolateHttpUploadActionResult(taskId: 1, events: uploadEvents.stream),
            ),
            IsolateHttpUploadCancelAction: null,
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await pumpEventQueue();

    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    await pumpEventQueue();

    ref.notifier(sendProvider).cancelSession(sessionId);
    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);

    // Late events arrive after the session was removed.
    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    uploadEvents.add(HttpUploadFileProgressEvent(fileId: fileIds[0], progress: 0.5));
    uploadEvents.add(HttpUploadFileFailedEvent(fileId: fileIds[0], error: 'late failure'));
    uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[1]));
    await uploadEvents.close();
    await sessionFuture;

    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);
  });

  test('late upload stream error after session removal does not recreate transfer records', () async {
    final client = _HttpClient();
    final uploadEvents = StreamController<HttpUploadEvent>();

    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) => (
              state,
              IsolateHttpUploadActionResult(taskId: 1, events: uploadEvents.stream),
            ),
            IsolateHttpUploadCancelAction: null,
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await pumpEventQueue();

    // Finish file 0 cleanly, leave file 1 without a terminal event, then remove the session.
    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    uploadEvents.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
    uploadEvents.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    await pumpEventQueue();

    ref.notifier(sendProvider).cancelSession(sessionId);
    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);

    // Emit a stream error while file 1 never reached a terminal event.
    uploadEvents.addError(StateError('Late stream failure'));
    await uploadEvents.close();
    await sessionFuture;

    expect(ref.read(sendProvider), isEmpty);
    expect(ref.read(fileTransferProvider).getData(), isEmpty);
  });

  test('duplicate sendFile retry calls are ignored once the file is no longer failed', () async {
    final client = _HttpClient();
    final task1Events = StreamController<HttpUploadEvent>();
    final task2Events = StreamController<HttpUploadEvent>();
    var uploadDispatchCount = 0;

    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(MockPersistenceService()),
        settingsProvider.overrideWithNotifier((ref) => _TestSettingsService(MockPersistenceService())),
        httpProvider.overrideWithBuilder((_) => _HttpClientCollection(client)),
        deviceFullInfoProvider.overrideWithBuilder((_) => _createDevice(fingerprint: 'self')),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryReportOutboundAction: null,
            IsolateHttpUploadFilesAction: (state) {
              uploadDispatchCount++;
              final stream = uploadDispatchCount == 1 ? task1Events.stream : task2Events.stream;
              return (
                state,
                IsolateHttpUploadActionResult(taskId: uploadDispatchCount, events: stream),
              );
            },
          },
        ),
      ],
    );
    addTearDown(ref.disposeContainer);

    final crossFiles = [
      for (final name in ['Folder/a.txt', 'Folder/b.txt'])
        CrossFile(
          name: name,
          fileType: FileType.text,
          size: 5,
          thumbnail: null,
          asset: null,
          path: null,
          bytes: utf8.encode('hello'),
          lastModified: null,
          lastAccessed: null,
        ),
    ];

    final sessionFuture = ref
        .notifier(sendProvider)
        .startSession(
          target: _createDevice(fingerprint: 'target'),
          files: crossFiles,
          background: true,
        );

    await client.prepareUploadCalled.future;
    final sessionId = ref.read(sendProvider).keys.single;
    final fileIds = client.payload!.files.keys.toList();

    client.prepareUploadResponse.complete(
      PrepareUploadResult(
        statusCode: 200,
        response: PrepareUploadResponseDto(
          sessionId: 'remote-session',
          files: {
            for (var i = 0; i < fileIds.length; i++) fileIds[i]: 'token-$i',
          },
        ),
      ),
    );
    await pumpEventQueue();

    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    task1Events.add(HttpUploadFileFailedEvent(fileId: fileIds[0], error: '[500] Internal Server Error'));
    task1Events.add(HttpUploadFileStartedEvent(fileId: fileIds[1]));
    await pumpEventQueue();

    final failedFile = ref.read(sendProvider)[sessionId]!.files[fileIds[0]]!;
    final retry1 = ref.notifier(sendProvider).sendFile(sessionId: sessionId, file: failedFile, isRetry: true);
    // Double-tap retry while queued.
    await ref.notifier(sendProvider).sendFile(sessionId: sessionId, file: failedFile, isRetry: true);
    expect(uploadDispatchCount, 2);

    // Retry while already sending.
    task2Events.add(HttpUploadFileStartedEvent(fileId: fileIds[0]));
    await pumpEventQueue();
    await ref.notifier(sendProvider).sendFile(sessionId: sessionId, file: failedFile, isRetry: true);
    expect(uploadDispatchCount, 2);

    task2Events.add(HttpUploadFileFinishedEvent(fileId: fileIds[0]));
    task1Events.add(HttpUploadFileFinishedEvent(fileId: fileIds[1]));
    await task2Events.close();
    await task1Events.close();
    await retry1;
    await sessionFuture;

    expect(uploadDispatchCount, 2);
  });
}

Device _createDevice({required String fingerprint}) {
  return Device(
    signalingId: null,
    ip: '192.168.1.2',
    version: '2.1',
    port: 53317,
    https: true,
    fingerprint: fingerprint,
    alias: 'Nice Banana',
    deviceModel: 'Pixel',
    deviceType: DeviceType.mobile,
    download: false,
    channels: [HttpChannel(host: '192.168.1.2', port: 53317, https: true)],
  );
}
