import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:localsend_isolates/rust/api/discovery.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/rust/frb_generated.dart';
import 'package:localsend_isolates/src/isolate/child/sync_provider.dart';
import 'package:localsend_isolates/src/task/discovery/discovery.dart';
import 'package:refena_flutter/refena_flutter.dart';

void main() {
  final api = _FakeRustApi();

  setUpAll(() => RustLib.initMock(api: api));

  setUp(api.starts.clear);

  DiscoveryService startService() {
    final container = RefenaContainer(
      overrides: [
        syncProvider.overrideWithNotifier((ref) => SyncService(initial: _syncState)),
      ],
    );
    final service = container.read(discoveryProvider);
    service.startListener();
    return service;
  }

  test('Should restart a running discovery', () async {
    final service = startService();
    final first = _FakeDiscovery();
    api.starts[0].complete(first);
    await pumpEventQueue();
    expect(api.starts, hasLength(1));

    service.restartListener();
    await pumpEventQueue();

    expect(first.stopped, isTrue);
    expect(api.starts, hasLength(2));
  });

  test('Should keep a restart request that arrives while starting', () async {
    final service = startService();
    service.restartListener();

    final first = _FakeDiscovery();
    api.starts[0].complete(first);
    await pumpEventQueue();
    expect(first.stopped, isTrue);
    expect(api.starts, hasLength(2));

    // The request is served by the second start.
    final second = _FakeDiscovery();
    api.starts[1].complete(second);
    await pumpEventQueue();
    expect(second.stopped, isFalse);
    expect(api.starts, hasLength(2));
  });

  test('Should keep a restart request that arrives while a start is failing', () async {
    final service = startService();
    service.restartListener();

    api.starts[0].completeError('failed');
    await pumpEventQueue();
    expect(api.starts, hasLength(2));

    // Without another request, a failed start is not repeated.
    api.starts[1].completeError('failed');
    await pumpEventQueue();
    expect(api.starts, hasLength(2));

    service.restartListener();
    await pumpEventQueue();
    expect(api.starts, hasLength(3));
  });
}

final _syncState = SyncState(
  rootIsolateToken: Object(),
  securityContext: const StoredSecurityContext(
    privateKey: '',
    publicKey: '',
    certificate: '',
    certificateHash: '',
  ),
  deviceInfo: DeviceInfoResult(deviceType: DeviceType.desktop, deviceModel: null, androidSdkInt: null),
  alias: 'Test',
  port: 53317,
  networkWhitelist: null,
  networkBlacklist: null,
  protocol: ProtocolType.https,
  multicastGroup: '224.0.0.167',
  discoveryTimeout: 500,
  serverRunning: true,
  download: false,
);

class _FakeRustApi extends Fake implements RustLibApi {
  /// One entry per started discovery, completed by the test.
  final starts = <Completer<RsDiscovery>>[];

  @override
  Future<RsDiscovery> crateApiDiscoveryStartDiscovery({
    required String group,
    required int port,
    List<String>? networkWhitelist,
    List<String>? networkBlacklist,
    required String alias,
    required String version,
    String? deviceModel,
    rust_model.DeviceType? deviceType,
    required String fingerprint,
    required rust_model.ProtocolType protocol,
    required bool download,
    required String certPem,
    required String privateKeyPem,
    required BigInt timeoutMs,
  }) {
    final completer = Completer<RsDiscovery>();
    starts.add(completer);
    return completer.future;
  }
}

class _FakeDiscovery extends Fake implements RsDiscovery {
  final _events = StreamController<RsDiscoveryEvent>();
  bool stopped = false;

  @override
  Future<String?> multicastError() async => null;

  @override
  Future<void> announce() async {}

  @override
  Stream<RsDiscoveryEvent> listen() => _events.stream;

  @override
  Future<void> stop() async {
    stopped = true;
    await _events.close();
  }
}
