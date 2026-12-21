import 'package:localsend_app/model/state/network_state.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/network/discovery_network_watcher.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:mockito/mockito.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

class _SyncState extends Fake implements SyncState {}

class _SettingsService extends Fake implements SettingsService {}

class _SetLocalIps extends ReduxAction<LocalIpService, NetworkState> {
  final List<String> localIps;

  _SetLocalIps(this.localIps);

  @override
  NetworkState reduce() => NetworkState(localIps: localIps, initialized: true);
}

void main() {
  late RefenaContainer ref;
  late int restarts;

  setUp(() {
    restarts = 0;
    ref = RefenaContainer(
      overrides: [
        localIpProvider.overrideWithReducer(
          notifier: (_) => LocalIpService(_SettingsService()),
          reducer: {
            InitLocalIpAction: null,
          },
        ),
        parentIsolateProvider.overrideWithReducer(
          notifier: (_) => IsolateController(initialState: ParentIsolateState.initial(_SyncState())),
          reducer: {
            IsolateDiscoveryRestartAction: (state) {
              restarts++;
              return state;
            },
          },
        ),
      ],
    );
    final subscription = restartDiscoveryOnNetworkChange(ref);
    addTearDown(subscription.cancel);
  });

  Future<void> setLocalIps(List<String> localIps) async {
    ref.redux(localIpProvider).dispatch(_SetLocalIps(localIps));
    await pumpEventQueue();
  }

  test('Should not restart on the first result', () async {
    await setLocalIps(['192.168.1.2']);

    expect(restarts, 0);
  });

  test('Should restart when the network comes up after the app start', () async {
    await setLocalIps([]);
    expect(restarts, 0);

    await setLocalIps(['192.168.1.2']);
    expect(restarts, 1);
  });

  test('Should restart when another interface comes up', () async {
    await setLocalIps(['100.64.0.1']);
    await setLocalIps(['192.168.1.2', '100.64.0.1']);

    expect(restarts, 1);
  });

  test('Should not restart when the addresses stay the same', () async {
    await setLocalIps(['192.168.1.2', '100.64.0.1']);
    await setLocalIps(['192.168.1.2', '100.64.0.1']);
    await setLocalIps(['100.64.0.1', '192.168.1.2']);

    expect(restarts, 0);
  });
}
