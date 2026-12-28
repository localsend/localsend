import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/device_info_result.dart';
import 'package:localsend_isolates/model/dto/multicast_dto.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

import '../../mocks.mocks.dart';

class _Persistence extends MockPersistenceService {
  @override
  bool getAlwaysOnTop() => false;
}

void main() {
  test('Device model and type update the parent sync state without a debug observer', () async {
    final persistence = _Persistence();
    final raw = DeviceInfoResult(deviceType: DeviceType.desktop, deviceModel: 'Linux', androidSdkInt: null);
    final initial = SyncState(
      rootIsolateToken: Object(),
      securityContext: persistence.getSecurityContext(),
      deviceInfo: raw,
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
    final ref = RefenaContainer(
      overrides: [
        persistenceProvider.overrideWithValue(persistence),
        deviceRawInfoProvider.overrideWithValue(raw),
        parentIsolateProvider.overrideWithNotifier((_) => IsolateController(initialState: ParentIsolateState.initial(initial))),
      ],
    );
    addTearDown(ref.disposeContainer);
    syncDeviceInfoToIsolates(ref);

    await ref.notifier(settingsProvider).setDeviceModel('Quartz Notebook');
    await Future<void>.delayed(Duration.zero);
    final modelOnly = ref.read(parentIsolateProvider).syncState.deviceInfo;
    expect(modelOnly.deviceModel, 'Quartz Notebook');
    expect(modelOnly.deviceType, DeviceType.desktop);

    await ref.notifier(settingsProvider).setDeviceType(DeviceType.mobile);
    await Future<void>.delayed(Duration.zero);

    final info = ref.read(parentIsolateProvider).syncState.deviceInfo;
    expect(info.deviceModel, 'Quartz Notebook');
    expect(info.deviceType, DeviceType.mobile);
  });
}
