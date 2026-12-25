import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/rust/api/cancel.dart';
import 'package:localsend_isolates/rust/api/http.dart';
import 'package:localsend_isolates/rust/api/model.dart' show ProtocolType;
import 'package:localsend_isolates/rust/api/stream.dart';
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/task/upload/http_upload.dart';

void main() {
  setUpAll(() {
    RustLib.initMock(api: _RustLibApi());
  });

  test('an in-memory upload whose connection broke fails with that error and leaves the shared cancel token alone', () async {
    final cancelToken = _CancellationToken();

    final upload = const HttpUploadService().upload(
      client: _BrokenConnectionClient(),
      stream: Stream.value([1, 2, 3]),
      path: null,
      fileDescriptor: null,
      contentLength: 3,
      target: const Device(
        signalingId: null,
        ip: '192.168.1.2',
        version: '2.1',
        port: 53317,
        https: true,
        fingerprint: '',
        alias: '',
        deviceModel: null,
        deviceType: DeviceType.desktop,
        download: false,
        channels: [],
      ),
      remoteSessionId: 'session',
      fileId: 'file',
      token: 'token',
      onSendProgress: (_) {},
      cancelToken: cancelToken,
    );

    await expectLater(upload, throwsA(isA<RsHttpClientError_Unreachable>()));
    expect(cancelToken.cancelled, isFalse);
  });
}

/// A client whose upload request fails because its connection broke, before it has read any data.
class _BrokenConnectionClient extends Fake implements RsHttpClient {
  @override
  Stream<RsUploadEvent> upload({
    required ProtocolType protocol,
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
    return Stream.value(const RsUploadEvent.failed(error: RsHttpClientError.unreachable('connection reset')));
  }
}

class _CancellationToken extends Fake implements RsCancellationToken {
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }
}

/// A sink whose receiver was dropped by the ended upload request.
class _DroppedSink extends Fake implements Dart2RustStreamSink {
  @override
  Future<void> add({required List<int> data}) async {
    throw StateError('receiver dropped');
  }

  @override
  void close() {}
}

class _Receiver extends Fake implements Dart2RustStreamReceiver {}

class _RustLibApi extends Fake implements RustLibApi {
  @override
  Future<(Dart2RustStreamSink, Dart2RustStreamReceiver)> crateApiStreamCreateStream() async {
    return (_DroppedSink(), _Receiver());
  }
}
