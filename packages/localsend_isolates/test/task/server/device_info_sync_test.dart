import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:localsend_isolates/rust/api/model.dart' as rust;
import 'package:localsend_isolates/src/isolate/child/server_isolate.dart';
import 'package:localsend_isolates/src/isolate/child/sync_provider.dart';
import 'package:localsend_isolates/src/task/server/http_server.dart';
import 'package:refena_flutter/refena_flutter.dart';

class _Server extends HttpServerService {
  final updates = <(String?, rust.DeviceType)>[];
  final firstUpdate = Completer<void>();
  bool bound = true;

  @override
  Future<void> updateDeviceInfo({required String? deviceModel, required rust.DeviceType deviceType}) async {
    if (!bound) {
      return;
    }
    updates.add((deviceModel, deviceType));
    if (updates.length == 1) {
      await firstUpdate.future;
    }
  }
}

void main() {
  late SyncState initial;
  late _Server server;
  late RefenaContainer ref;
  late ServerDeviceInfoSync sync;

  setUp(() {
    initial = SyncState(
      rootIsolateToken: Object(),
      securityContext: const StoredSecurityContext(privateKey: '', publicKey: '', certificate: '', certificateHash: 'test'),
      deviceInfo: DeviceInfoResult(deviceType: DeviceType.desktop, deviceModel: 'Linux', androidSdkInt: null),
      alias: 'Birch',
      port: 53317,
      networkWhitelist: null,
      networkBlacklist: null,
      protocol: ProtocolType.http,
      multicastGroup: '224.0.0.167',
      discoveryTimeout: 4000,
      serverRunning: true,
      download: false,
    );
    server = _Server();
    ref = RefenaContainer(
      overrides: [
        syncProvider.overrideWithNotifier((_) => SyncService(initial: initial)),
        httpServerProvider.overrideWithValue(server),
      ],
    );
    addTearDown(ref.disposeContainer);
    sync = ServerDeviceInfoSync(ref);
  });

  Future<void> change(SyncState state) async {
    ref.redux(syncProvider).dispatch(UpdateSyncStateAction(state));
    await Future<void>.delayed(Duration.zero);
  }

  test('The startup catch-up replays an edit made before the server was bound', () async {
    server.bound = false;
    final starting = ref.read(syncProvider);
    await change(
      starting.copyWith(
        deviceInfo: DeviceInfoResult(deviceType: DeviceType.mobile, deviceModel: 'Quartz', androidSdkInt: null),
      ),
    );
    expect(server.updates, isEmpty);

    server.bound = true;
    sync.updateIfChanged(starting);
    server.firstUpdate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(server.updates, [('Quartz', rust.DeviceType.mobile)]);
  });

  test('The server isolate forwards device edits in order and ignores unrelated changes', () async {
    await change(initial.copyWith(download: true));
    expect(server.updates, isEmpty);

    await change(
      initial.copyWith(
        deviceInfo: DeviceInfoResult(deviceType: DeviceType.desktop, deviceModel: 'Quartz', androidSdkInt: null),
      ),
    );
    await change(
      initial.copyWith(
        deviceInfo: DeviceInfoResult(deviceType: DeviceType.mobile, deviceModel: 'Quartz', androidSdkInt: null),
      ),
    );
    expect(server.updates, [('Quartz', rust.DeviceType.desktop)]);

    server.firstUpdate.complete();
    await Future<void>.delayed(Duration.zero);
    expect(server.updates, [('Quartz', rust.DeviceType.desktop), ('Quartz', rust.DeviceType.mobile)]);
  });
}
