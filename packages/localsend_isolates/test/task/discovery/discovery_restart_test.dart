import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/discovery_event.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:localsend_isolates/rust/api/discovery.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/src/isolate/child/discovery_isolate.dart';
import 'package:localsend_isolates/src/isolate/child/sync_provider.dart';
import 'package:localsend_isolates/src/task/discovery/discovery.dart';
import 'package:refena_flutter/refena_flutter.dart';

SyncState _syncState({
  int port = 53317,
  String multicastGroup = '224.0.0.167',
  List<String>? whitelist,
  List<String>? blacklist,
  bool serverRunning = true,
}) {
  return SyncState(
    rootIsolateToken: Object(),
    securityContext: const StoredSecurityContext(
      privateKey: 'priv',
      publicKey: 'pub',
      certificate: 'cert',
      certificateHash: 'HASH',
    ),
    deviceInfo: DeviceInfoResult(
      deviceType: DeviceType.desktop,
      deviceModel: 'Test',
      androidSdkInt: null,
    ),
    alias: 'Test',
    port: port,
    networkWhitelist: whitelist,
    networkBlacklist: blacklist,
    protocol: ProtocolType.https,
    multicastGroup: multicastGroup,
    discoveryTimeout: 500,
    serverRunning: serverRunning,
    download: false,
  );
}

class _FakeDiscoveryHandle implements DiscoveryHandle {
  final int id;
  final int port;
  final Completer<String?>? multicastErrorGate;
  final _events = StreamController<DiscoveryEvent>.broadcast();
  bool stopped = false;
  int stagedScanCount = 0;

  _FakeDiscoveryHandle(this.id, {required this.port, this.multicastErrorGate});

  @override
  Future<String?> multicastError() async {
    if (multicastErrorGate != null) {
      return multicastErrorGate!.future;
    }
    return null;
  }

  @override
  Future<void> setAnswerAnnouncements({required bool answer}) async {}

  @override
  Future<void> announce() async {}

  @override
  Stream<DiscoveryEvent> listen() => _events.stream;

  @override
  Future<void> stop() async {
    stopped = true;
    if (!_events.isClosed) {
      await _events.close();
    }
  }

  @override
  Future<void> scanSubnet({
    required String interfaceIp,
    required int port,
    required rust_model.ProtocolType protocol,
  }) async {}

  @override
  Future<void> discoverStaged({
    required List<RsDeviceChannel> channels,
    required List<String> interfaceIps,
    required int port,
    required rust_model.ProtocolType protocol,
    required BigInt graceMs,
  }) async {
    stagedScanCount++;
  }

  @override
  Future<List<DeviceLog>> deviceLogs({required String fingerprint}) async => const [];

  @override
  Future<void> observeInbound({required RsDiscoveredDevice device}) async {}

  @override
  Future<bool> reportOutbound({
    required String fingerprint,
    required RsDeviceChannel channel,
    String? error,
  }) async => true;
}

void main() {
  test('preserves restart request arriving during successful initialization and discards stale handle', () async {
    final container = RefenaContainer(
      overrides: [
        syncProvider.overrideWithNotifier((ref) => SyncService(initial: _syncState(port: 53317))),
      ],
    );

    final firstStartGate = Completer<_FakeDiscoveryHandle>();
    final handles = <_FakeDiscoveryHandle>[];
    final startedPorts = <int>[];

    final service = DiscoveryService(
      container,
      startDiscoveryFn: (sync) async {
        startedPorts.add(sync.port);
        if (startedPorts.length == 1) {
          return firstStartGate.future;
        }
        final handle = _FakeDiscoveryHandle(handles.length + 1, port: sync.port);
        handles.add(handle);
        return handle;
      },
    );

    final sub = service.startListener().listen((_) {});
    addTearDown(sub.cancel);

    await Future<void>.delayed(Duration.zero);
    expect(startedPorts, [53317]);

    container.redux(syncProvider).dispatch(UpdateSyncStateAction(_syncState(port: 53318)));
    final restartFuture = service.restartListener();

    final staleHandle = _FakeDiscoveryHandle(0, port: 53317);
    firstStartGate.complete(staleHandle);

    await restartFuture.timeout(const Duration(seconds: 2));

    expect(staleHandle.stopped, isTrue);
    expect(startedPorts, [53317, 53318]);
    expect(handles.length, 1);
    expect(handles.first.port, 53318);
    expect(handles.first.stopped, isFalse);

    await service.discoverStaged(
      favorites: const [],
      networkInterfaces: const ['192.168.1.10'],
      port: 53318,
      https: true,
      grace: const Duration(seconds: 1),
    );
    expect(staleHandle.stagedScanCount, 0);
    expect(handles.first.stagedScanCount, 1);
  });

  test('preserves restart request arriving during failing initialization without waiting indefinitely', () async {
    final container = RefenaContainer(
      overrides: [
        syncProvider.overrideWithNotifier((ref) => SyncService(initial: _syncState(port: 53317))),
      ],
    );

    final firstStartGate = Completer<_FakeDiscoveryHandle>();
    final handles = <_FakeDiscoveryHandle>[];
    final startedPorts = <int>[];

    final service = DiscoveryService(
      container,
      startDiscoveryFn: (sync) async {
        startedPorts.add(sync.port);
        if (startedPorts.length == 1) {
          return firstStartGate.future;
        }
        final handle = _FakeDiscoveryHandle(handles.length + 1, port: sync.port);
        handles.add(handle);
        return handle;
      },
    );

    final sub = service.startListener().listen((_) {});
    addTearDown(sub.cancel);

    await Future<void>.delayed(Duration.zero);
    expect(startedPorts, [53317]);

    container.redux(syncProvider).dispatch(UpdateSyncStateAction(_syncState(port: 53319)));
    final restartFuture = service.restartListener();

    firstStartGate.completeError(Exception('transient bind error'));

    await restartFuture.timeout(const Duration(seconds: 2));

    expect(startedPorts, [53317, 53319]);
    expect(handles.length, 1);
    expect(handles.first.port, 53319);
  });

  test('restartListener completes only after replacement discovery is assigned', () async {
    final container = RefenaContainer(
      overrides: [
        syncProvider.overrideWithNotifier((ref) => SyncService(initial: _syncState(port: 53317))),
      ],
    );

    final secondMulticastGate = Completer<String?>();
    final handles = <_FakeDiscoveryHandle>[];

    final service = DiscoveryService(
      container,
      startDiscoveryFn: (sync) async {
        final handle = _FakeDiscoveryHandle(
          handles.length + 1,
          port: sync.port,
          multicastErrorGate: handles.isEmpty ? null : secondMulticastGate,
        );
        handles.add(handle);
        return handle;
      },
    );

    final sub = service.startListener().listen((_) {});
    addTearDown(sub.cancel);

    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(handles.length, 1);

    var restartCompleted = false;
    final restartFuture = service.restartListener().then((_) => restartCompleted = true);

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(handles.length, 2);
    expect(restartCompleted, isFalse);

    secondMulticastGate.complete(null);
    await restartFuture.timeout(const Duration(seconds: 2));
    expect(restartCompleted, isTrue);

    await service.discoverStaged(
      favorites: const [],
      networkInterfaces: const ['192.168.1.10'],
      port: 53317,
      https: true,
      grace: const Duration(seconds: 1),
    );
    expect(handles[0].stagedScanCount, 0);
    expect(handles[1].stagedScanCount, 1);
  });

  test('hasDiscoveryNetworkConfigChanged detects whitelist, blacklist, multicastGroup, and port changes', () {
    final base = _syncState();
    expect(hasDiscoveryNetworkConfigChanged(base, _syncState()), isFalse);
    expect(hasDiscoveryNetworkConfigChanged(base, _syncState(port: 53318)), isTrue);
    expect(hasDiscoveryNetworkConfigChanged(base, _syncState(multicastGroup: '224.0.0.168')), isTrue);
    expect(hasDiscoveryNetworkConfigChanged(base, _syncState(whitelist: ['192.168.1.*'])), isTrue);
    expect(hasDiscoveryNetworkConfigChanged(base, _syncState(blacklist: ['10.0.0.*'])), isTrue);
  });
}
