import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/rust/api/stream.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/isolate/child/http_provider.dart';
import 'package:localsend_isolates/src/isolate/child/upload_isolate.dart';
import 'package:localsend_isolates/src/task/upload/http_upload.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:typed_isolates/typed_isolates.dart';

const _localsendChannel = MethodChannel('org.localsend.localsend_app/localsend');
final _refProvider = Provider((ref) => ref);

const _targetDevice = Device(
  signalingId: null,
  ip: '192.168.1.2',
  version: '2.2',
  port: 53317,
  https: true,
  fingerprint: 'target-fp',
  alias: 'Receiver',
  deviceModel: 'Desktop',
  deviceType: DeviceType.desktop,
  download: false,
  channels: [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _MockRustLibApi mockRustApi;

  setUpAll(() {
    mockRustApi = _MockRustLibApi();
    RustLib.initMock(api: mockRustApi);
  });

  setUp(() {
    mockRustApi.createdTokens.clear();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, null);
  });

  test('processes remaining files and emits done when batch has HTTP 500 failures', () async {
    final tokensByFile = <String, _FakeCancellationToken>{};
    final client = _FakeHttpClient((fileId, cancelToken) {
      tokensByFile[fileId] = cancelToken as _FakeCancellationToken;
      if (fileId == 'f1' || fileId == 'f3') {
        return Stream.fromIterable([
          const RsUploadEvent.failed(
            error: RsHttpClientError.statusCode(status: 500, message: 'Internal Server Error'),
          ),
        ]);
      }
      return Stream.fromIterable([
        const RsUploadEvent.progress(progress: 0.5),
        const RsUploadEvent.progress(progress: 1.0),
      ]);
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    await runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 1,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-1',
        device: _targetDevice,
        files: [
          _makeFile('f1'),
          _makeFile('f2'),
          _makeFile('f3'),
          _makeFile('f4'),
        ],
      ),
      sendToMain: events.add,
    );

    final startedIds = events.map((e) => e.data).whereType<HttpUploadFileStartedEvent>().map((e) => e.fileId).toSet();
    final finishedIds = events.map((e) => e.data).whereType<HttpUploadFileFinishedEvent>().map((e) => e.fileId).toSet();
    final failedEvents = events.map((e) => e.data).whereType<HttpUploadFileFailedEvent>().toList();

    expect(startedIds, {'f1', 'f2', 'f3', 'f4'});
    expect(finishedIds, {'f2', 'f4'});
    expect(failedEvents.map((e) => e.fileId).toSet(), {'f1', 'f3'});
    expect(failedEvents.every((e) => e.error.contains('500')), isTrue);
    expect(tokensByFile.values.toSet().length, 4);
    expect(tokensByFile.values.any((token) => token.cancelled), isFalse);
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);
  });

  test('pre-upload error on one file emits started + failed and does not stall remaining files', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      if (call.method == 'getFileDescriptor') {
        throw PlatformException(code: 'OPEN_FAILED', message: 'Cannot open SAF URI');
      }
      throw UnsupportedError('Unexpected method ${call.method}');
    });

    final client = _FakeHttpClient((fileId, cancelToken) {
      return Stream.value(const RsUploadEvent.progress(progress: 1.0));
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    await runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 2,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-2',
        device: _targetDevice,
        files: [
          HttpUploadFile(
            remoteFileToken: 'tok-1',
            fileId: 'f1',
            filePath: 'content://com.android.externalstorage.documents/document/bad',
            fileBytes: null,
            fileSize: 10,
          ),
          _makeFile('f2'),
          _makeFile('f3'),
        ],
      ),
      sendToMain: events.add,
    );

    final startedIds = events.map((e) => e.data).whereType<HttpUploadFileStartedEvent>().map((e) => e.fileId).toSet();
    final failedIds = events.map((e) => e.data).whereType<HttpUploadFileFailedEvent>().map((e) => e.fileId).toSet();
    final finishedIds = events.map((e) => e.data).whereType<HttpUploadFileFinishedEvent>().map((e) => e.fileId).toSet();

    expect(startedIds, {'f1', 'f2', 'f3'});
    expect(failedIds, {'f1'});
    expect(finishedIds, {'f2', 'f3'});
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);
  });

  test('source stream failure cancels only its own token and aborts cleanly', () async {
    final tokenA = _FakeCancellationToken();
    final tokenB = _FakeCancellationToken();
    final client = _FakeHttpClient((fileId, cancelToken) {
      // Simulate Rust upload hanging until cancelToken triggers or timed out.
      final controller = StreamController<RsUploadEvent>();
      return controller.stream;
    });

    const service = HttpUploadService();
    await expectLater(
      service.upload(
        client: client,
        stream: Stream<List<int>>.error(StateError('stream read failure')),
        path: null,
        fileDescriptor: null,
        contentLength: 10,
        target: _targetDevice,
        remoteSessionId: 'session-stream',
        fileId: 'f1',
        token: 'tok-1',
        onSendProgress: (_) {},
        cancelToken: tokenA,
      ),
      throwsA(isA<StateError>()),
    );

    expect(tokenA.cancelled, isTrue);
    expect(tokenB.cancelled, isFalse);
  });

  test('stalled upload hits inactivityTimeout, cancels only that file, and completes batch with done', () async {
    final tokensByFile = <String, _FakeCancellationToken>{};
    final stalledController = StreamController<RsUploadEvent>();
    addTearDown(stalledController.close);

    final client = _FakeHttpClient((fileId, cancelToken) {
      tokensByFile[fileId] = cancelToken as _FakeCancellationToken;
      if (fileId == 'f1') {
        // Stalls without sending progress or completing.
        return stalledController.stream;
      }
      return Stream.fromIterable([
        const RsUploadEvent.progress(progress: 1.0),
      ]);
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    await runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 3,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-stall',
        device: _targetDevice,
        files: [
          _makeFile('f1'),
          _makeFile('f2'),
          _makeFile('f3'),
        ],
      ),
      sendToMain: events.add,
      inactivityTimeout: const Duration(milliseconds: 40),
    );

    final failed = events.map((e) => e.data).whereType<HttpUploadFileFailedEvent>().toList();
    final finishedIds = events.map((e) => e.data).whereType<HttpUploadFileFinishedEvent>().map((e) => e.fileId).toSet();

    expect(failed.map((e) => e.fileId).toList(), ['f1']);
    expect(finishedIds, {'f2', 'f3'});
    expect(tokensByFile['f1']?.cancelled, isTrue);
    expect(tokensByFile['f2']?.cancelled, isFalse);
    expect(tokensByFile['f3']?.cancelled, isFalse);
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);
  });

  test('cancelHttpUploadTask cancels active uploads, skips queued files, and still emits done', () async {
    final started = <String>[];
    final twoStarted = Completer<void>();
    final tokensByFile = <String, _FakeCancellationToken>{};

    final client = _FakeHttpClient((fileId, cancelToken) {
      final token = cancelToken as _FakeCancellationToken;
      tokensByFile[fileId] = token;
      started.add(fileId);
      if (started.length == 2 && !twoStarted.isCompleted) {
        twoStarted.complete();
      }

      late final StreamController<RsUploadEvent> controller;
      controller = StreamController<RsUploadEvent>();
      unawaited(
        token.onCancel.then((_) {
          if (!controller.isClosed) {
            controller.add(
              const RsUploadEvent.failed(
                error: RsHttpClientError.other('Cancelled'),
              ),
            );
            unawaited(controller.close());
          }
        }),
      );
      return controller.stream;
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    final taskFuture = runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 4,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-cancel',
        device: _targetDevice,
        files: [
          _makeFile('f1'),
          _makeFile('f2'),
          _makeFile('f3'),
          _makeFile('f4'),
        ],
      ),
      sendToMain: events.add,
    );

    await twoStarted.future;
    cancelHttpUploadTask(container.read(_refProvider), 4);
    await taskFuture;

    expect(started.toSet(), {'f1', 'f2'});
    expect(tokensByFile['f1']?.cancelled, isTrue);
    expect(tokensByFile['f2']?.cancelled, isTrue);
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);
  });

  test('content URI getFileDescriptor timeout unblocks remaining files and closes late descriptor', () async {
    final fdCompleter = Completer<int>();
    final closeCalled = Completer<void>();
    final closedFds = <int>[];
    final uploadedFileIds = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'getFileDescriptor':
          return fdCompleter.future;
        case 'closeFileDescriptor':
          closedFds.add(args['fileDescriptor'] as int);
          if (!closeCalled.isCompleted) {
            closeCalled.complete();
          }
          return null;
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final client = _FakeHttpClient((fileId, cancelToken) {
      uploadedFileIds.add(fileId);
      return Stream.value(const RsUploadEvent.progress(progress: 1.0));
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    await runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 5,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-fd-timeout',
        device: _targetDevice,
        files: [
          HttpUploadFile(
            remoteFileToken: 'tok-1',
            fileId: 'f1',
            filePath: 'content://com.android.externalstorage.documents/document/hung',
            fileBytes: null,
            fileSize: 10,
          ),
          _makeFile('f2'),
          _makeFile('f3'),
        ],
      ),
      sendToMain: events.add,
      inactivityTimeout: const Duration(milliseconds: 40),
    );

    expect(uploadedFileIds.toSet(), {'f2', 'f3'});
    expect(events.map((e) => e.data).whereType<HttpUploadFileFailedEvent>().map((e) => e.fileId).toList(), ['f1']);
    expect(events.map((e) => e.data).whereType<HttpUploadFileFinishedEvent>().map((e) => e.fileId).toSet(), {'f2', 'f3'});
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);

    // Resolving the platform descriptor late closes it instead of leaking or using it.
    fdCompleter.complete(77);
    await closeCalled.future;
    expect(closedFds, [77]);
  });

  test('cancelHttpUploadTask cancels pending getFileDescriptor immediately and closes late descriptor', () async {
    final fdStarted = Completer<void>();
    final f2Started = Completer<void>();
    final fdCompleter = Completer<int>();
    final closeCalled = Completer<void>();
    final closedFds = <int>[];
    final uploadedFileIds = <String>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'getFileDescriptor':
          if (!fdStarted.isCompleted) {
            fdStarted.complete();
          }
          return fdCompleter.future;
        case 'closeFileDescriptor':
          closedFds.add(args['fileDescriptor'] as int);
          if (!closeCalled.isCompleted) {
            closeCalled.complete();
          }
          return null;
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final client = _FakeHttpClient((fileId, cancelToken) {
      uploadedFileIds.add(fileId);
      if (fileId == 'f2') {
        if (!f2Started.isCompleted) {
          f2Started.complete();
        }
        final controller = StreamController<RsUploadEvent>();
        final token = cancelToken as _FakeCancellationToken;
        unawaited(
          token.onCancel.then((_) {
            if (!controller.isClosed) {
              controller.add(const RsUploadEvent.failed(error: RsHttpClientError.other('Cancelled')));
              unawaited(controller.close());
            }
          }),
        );
        return controller.stream;
      }
      return Stream.value(const RsUploadEvent.progress(progress: 1.0));
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    final taskFuture = runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 6,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-fd-cancel',
        device: _targetDevice,
        files: [
          HttpUploadFile(
            remoteFileToken: 'tok-1',
            fileId: 'f1',
            filePath: 'content://com.android.externalstorage.documents/document/hung-cancel',
            fileBytes: null,
            fileSize: 10,
          ),
          _makeFile('f2'),
          _makeFile('f3'),
        ],
      ),
      sendToMain: events.add,
      inactivityTimeout: const Duration(seconds: 30),
    );

    await Future.wait([fdStarted.future, f2Started.future]);
    cancelHttpUploadTask(container.read(_refProvider), 6);
    await taskFuture;

    expect(uploadedFileIds, ['f2']);
    expect(events.map((e) => e.data).whereType<HttpUploadFileFailedEvent>().map((e) => e.fileId).toSet(), {'f1', 'f2'});
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);

    fdCompleter.complete(88);
    await closeCalled.future;
    expect(closedFds, [88]);
  });

  test('content URI upload keeps resettable inactivity timer intact across active HTTP progress', () async {
    final closedFds = <int>[];

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(_localsendChannel, (call) async {
      final args = Map<Object?, Object?>.from(call.arguments as Map);
      switch (call.method) {
        case 'getFileDescriptor':
          return 42;
        case 'closeFileDescriptor':
          closedFds.add(args['fileDescriptor'] as int);
          return null;
        default:
          throw UnsupportedError('Unexpected method ${call.method}');
      }
    });

    final client = _FakeHttpClient((fileId, cancelToken) {
      final controller = StreamController<RsUploadEvent>();
      unawaited(() async {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        controller.add(const RsUploadEvent.progress(progress: 0.25));
        await Future<void>.delayed(const Duration(milliseconds: 25));
        controller.add(const RsUploadEvent.progress(progress: 0.6));
        await Future<void>.delayed(const Duration(milliseconds: 25));
        controller.add(const RsUploadEvent.progress(progress: 1.0));
        await controller.close();
      }());
      return controller.stream;
    });

    final container = RefenaContainer(
      overrides: [
        httpProvider.overrideWithBuilder((_) => _FakeHttpClientCollection(client)),
      ],
    );
    addTearDown(container.disposeContainer);

    final events = <IsolateTaskStreamResult<HttpUploadEvent>>[];
    await runHttpUploadTask(
      ref: container.read(_refProvider),
      taskId: 7,
      uploadTask: HttpUploadFilesTask(
        remoteSessionId: 'session-fd-progress',
        device: _targetDevice,
        files: [
          HttpUploadFile(
            remoteFileToken: 'tok-1',
            fileId: 'f1',
            filePath: 'content://com.android.externalstorage.documents/document/active',
            fileBytes: null,
            fileSize: 100,
          ),
        ],
      ),
      sendToMain: events.add,
      inactivityTimeout: const Duration(milliseconds: 50),
    );

    expect(events.map((e) => e.data).whereType<HttpUploadFileFinishedEvent>().map((e) => e.fileId).toList(), ['f1']);
    expect(closedFds, isEmpty);
    expect(events.last.done, isTrue);
    expect(events.last.error, isNull);
  });
}

HttpUploadFile _makeFile(String fileId) {
  return HttpUploadFile(
    remoteFileToken: 'token-$fileId',
    fileId: fileId,
    filePath: '/tmp/$fileId.txt',
    fileBytes: null,
    fileSize: 128,
  );
}

class _FakeHttpClientCollection extends Fake implements HttpClientCollection {
  final RsHttpClient client;

  _FakeHttpClientCollection(this.client);

  @override
  RsHttpClient pinnedTo(String fingerprint, {int? timeoutMs}) => client;
}

class _FakeHttpClient extends Fake implements RsHttpClient {
  final Stream<RsUploadEvent> Function(String fileId, RsCancellationToken cancelToken) _onUpload;

  _FakeHttpClient(this._onUpload);

  @override
  Stream<RsUploadEvent> upload({
    required rust_model.ProtocolType protocol,
    required String ip,
    required int port,
    String? publicKey,
    required String sessionId,
    required String fileId,
    required String token,
    Dart2RustStreamReceiver? binary,
    String? path,
    int? fileDescriptor,
    required BigInt contentLength,
    required RsCancellationToken cancelToken,
  }) {
    return _onUpload(fileId, cancelToken);
  }
}

class _FakeCancellationToken extends Fake implements RsCancellationToken {
  bool cancelled = false;
  final Completer<void> _cancelCompleter = Completer<void>();

  Future<void> get onCancel => _cancelCompleter.future;

  @override
  void cancel() {
    cancelled = true;
    if (!_cancelCompleter.isCompleted) {
      _cancelCompleter.complete();
    }
  }
}

class _FakeStreamSink extends Fake implements Dart2RustStreamSink {
  @override
  Future<void> add({required List<int> data}) async {}

  @override
  void close() {}
}

class _FakeStreamReceiver extends Fake implements Dart2RustStreamReceiver {}

class _MockRustLibApi implements RustLibApi {
  final List<_FakeCancellationToken> createdTokens = [];

  @override
  RsCancellationToken crateApiCancelCreateCancellationToken() {
    final token = _FakeCancellationToken();
    createdTokens.add(token);
    return token;
  }

  @override
  Future<(Dart2RustStreamSink, Dart2RustStreamReceiver)> crateApiStreamCreateStream() async {
    return (_FakeStreamSink(), _FakeStreamReceiver());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError('Not mocked: ${invocation.memberName}');
}
